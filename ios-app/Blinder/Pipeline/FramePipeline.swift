// swiftlint:disable file_length
import AVFoundation
import CoreImage
import LiveKit

/// A processed frame for lite mode (HTTP upload, about once per second).
nonisolated struct FrameUpload: Sendable {
    let jpeg: Data
    let capturedAt: Date
    let scores: FrameScores
}

/// A door that passed `DoorAlertPolicy`.
nonisolated struct DoorAlert: Sendable {
    let detection: DoorAlertPolicy.Detection
    let at: Date
    /// The estimated distance in metres; nil when not known.
    var metres: Double?
    /// `.headsUp` (within 2 m): the watch taps, the phone stays quiet. `.close` (within 1.3 m):
    /// "Take care, door about one meter ahead.", the phone vibrates, the watch taps.
    var stage: DoorAlertPolicy.Stage = .close
    /// From Apple Vision's scene label alone (no box, no distance): "Take care, door ahead."
    var sceneOnly = false

    /// The phone speaks and vibrates for this one (the heads-up is the watch's alone).
    var speaks: Bool { stage == .close }
}

/// Where the pipeline reports to. All closures are called on the pipeline's queue and must
/// hop to the main actor themselves.
nonisolated struct PipelineCallbacks: Sendable {
    var onStats: @Sendable (StreamStatsPacket) -> Void = { _ in }
    var onUpload: (@Sendable (FrameUpload) -> Void)?
    var onDoorAlert: (@Sendable (DoorAlert) -> Void)?
    /// Item detection results (YOLO + MobileCLIP), about 5 per second while streaming.
    var onDetections: (@Sendable (DetectionResult) -> Void)?
    /// Depth warnings and distances (Depth/), about twice a second while `feature.depth` is on.
    var onDepth: (@Sendable (DepthReading) -> Void)?
    /// "Something right in front of you" (Warnings/ObstacleAhead.swift), the lens's distance in metres.
    var onObstacle: (@Sendable (Double) -> Void)?
}

/// Everything that happens to a camera frame on the phone, in order:
///
///  1. Metal quick filter → sharpness, brightness, novelty (≤ 15 / s)  (Filters/)
///  2. Keep policy → is this frame worth analysing? (sharp and new, ≥ 5 fps)  (D2)
///  3. Vision face detection → drop the frame if it fails             (Privacy/, fail closed)
///  4. Core Image: brighten / sharpen, then blur every face           (rule 4)
///  5. Render into a fresh buffer — the raw camera buffer never leaves this function
///  6. Every frame goes to LiveKit, always at a steady 30 fps: heat only cuts the analysis, and
///     at "critical" the picture drops to 720p, never the frame rate (docs/STREAMING.md).
///     Only the frames the keep policy chose go on to the HTTP
///     uploader, the walk recorder, the door detector and the item detector (YOLO +
///     MobileCLIP, on its own queue): their rates are the same as before.
///
/// The actor runs on its own serial dispatch queue, which is also the queue the camera
/// delivers frames on — so the capture callback can enter the actor synchronously with
/// `assumeIsolated`, without copying or hopping threads 30 times a second.
actor FramePipeline {
    nonisolated let queue = DispatchSerialQueue(label: "edu.blinder.frames", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// Made on the pipeline's queue the first time it is needed (the first `configure`), not on the
    /// main thread while the app opens: compiling its Metal pipelines takes a moment.
    private lazy var filter: MetalQuickFilter? = MetalQuickFilter()
    private lazy var context: CIContext = filter.map { CIContext(mtlDevice: $0.device) } ?? CIContext()
    private let enhancer = ImageEnhancer()
    private let blurrer = FaceBlurrer()
    private var policy = KeepPolicy()
    private var stats = StreamStatsCollector()

    private var pool: CVPixelBufferPool?
    private var poolWidth = 0
    private var poolHeight = 0

    private var capturer: BufferCapturer?
    /// The live video's frame rate: every camera frame at 30 fps; 15 when the phone is hot.
    private var liveFPS: Double = 30
    private var lastLiveAt = -Double.infinity
    private var lastAnalysedAt = -Double.infinity
    private var lastScores: FrameScores?
    /// The heat ladder (docs/STREAMING.md): heat cuts the analysis first, the live video last.
    private var heat = Heat.nominal
    /// Face boxes from the last detection, reused (widened) on the frame in between when hot.
    private var lastFaces: (rects: [CGRect], at: Double)?
    private var faceFrameCounter = 0
    private var openCounter = 0
    private var callbacks = PipelineCallbacks()
    private var uploadInterval: Double?
    private var lastUploadAt = -Double.infinity

    private var doorWarnings = false
    /// Made from the store's door model once it has loaded in the background; until then no door
    /// checks (the frames go on as usual).
    private var doorDetector: DoorDetector?
    private let models: ModelStore
    private var doorPolicy = DoorAlertPolicy()
    /// The same rules for the item detectors' "door" boxes (a door warns whichever model saw it).
    private var itemDoorPolicy = DoorAlertPolicy()
    /// Apple Vision's "door" scene label when no model has a box (an open doorway): no distance.
    private var sceneDoorPolicy = SceneDoorPolicy()
    private var lastDoorCheckAt = -Double.infinity
    /// Door detection rate: about 5 times per second is plenty at walking speed (3 when hot).
    private var doorCheckInterval: Double { heat >= .serious ? 0.33 : 0.2 }

    private var itemDetector: ItemDetector?
    private var itemLanguage = AppLanguage.english
    private var itemsInFlight = false
    private var lastItemsAt = -Double.infinity
    private var lastClipAt = -Double.infinity
    /// YOLO about 5 times a second (the contract allows at most 5 packets per second),
    /// MobileCLIP about twice.
    private var itemsInterval: Double { heat >= .serious ? 0.5 : heat == .fair ? 0.25 : 0.2 }
    private var clipInterval: Double { heat >= .serious ? 1.0 : heat == .fair ? 0.6 : 0.45 }

    private var wantsRecording = false
    private var recorder: WalkRecorder?
    /// The last analysed frame (faces blurred) and its host time, for offline descriptions.
    private var latestFrame: (buffer: CVPixelBuffer, at: Double)?

    // MARK: Native vision (NativeVision/FrameBurst.swift: "Read this", "What am I pointing at?")
    var burst: FrameBurst?
    var burstWaiter: CheckedContinuation<SharpFrame?, Never>?
    var burstCounter = 0
    /// Depth Anything on the slow frames (Depth/): loaded the first time `feature.depth` is on.
    private let depth = DepthEstimator()
    private var lastDepthAt = -Double.infinity
    /// "Something right in front of you": the autofocus lens + a steady frame, about 5 checks a second.
    private var obstaclePolicy = ObstaclePolicy()
    private var lastObstacleCheckAt = -Double.infinity

    init(models: ModelStore = .shared) {
        self.models = models
    }

    /// "Metal 4", "Metal 3" or "none" — shown on the status screen.
    var gpuAPIName: String { filter?.apiName ?? "none" }

    /// Door warnings are on and the door model is bundled (loaded, or still loading).
    var doorDetectionAvailable: Bool {
        doorWarnings && (doorDetector != nil || models.status(.door) != .unavailable)
    }

    /// The last analysed frame as an image, if the camera took it in the last `maxAge` seconds
    /// (Ask/Offline/OfflineDescriber). Converted only when asked, not for every frame.
    func latestFrameImage(maxAge: Double = 2) -> CGImage? {
        guard let latestFrame, CMClockGetTime(CMClockGetHostTimeClock()).seconds - latestFrame.at <= maxAge
        else { return nil }
        let image = CIImage(cvPixelBuffer: latestFrame.buffer)
        return context.createCGImage(image, from: image.extent)
    }

    /// Connects the outputs. `uploadInterval` is nil when frames go to LiveKit instead.
    func configure(capturer: BufferCapturer?, uploadInterval: Double?, doorWarnings: Bool, callbacks: PipelineCallbacks) {
        self.capturer = capturer
        self.uploadInterval = uploadInterval
        self.callbacks = callbacks
        self.doorWarnings = doorWarnings
        if !doorWarnings {
            doorDetector = nil
        }
        doorPolicy = DoorAlertPolicy()
        itemDoorPolicy = DoorAlertPolicy()
        sceneDoorPolicy = SceneDoorPolicy()
        obstaclePolicy = ObstaclePolicy()
        policy = KeepPolicy()
        lastLiveAt = -.infinity
        lastAnalysedAt = -.infinity
        lastScores = nil
        filter?.reset()
    }

    /// Where the frames go once the server's stream mode is known (StreamController.connect): the
    /// camera already runs, so the LiveKit capturer gets frames before its track is published.
    func setOutputs(capturer: BufferCapturer?, uploadInterval: Double?) {
        self.capturer = capturer
        self.uploadInterval = uploadInterval
        lastUploadAt = -.infinity
    }

    /// The server's config can turn door alerts off after the camera started.
    func setDoorWarnings(_ enabled: Bool) {
        doorWarnings = enabled
        if !enabled { doorDetector = nil }
    }

    /// The door detector, made from the store's model the first time it is ready.
    private func readyDoorDetector() -> DoorDetector? {
        if let doorDetector { return doorDetector }
        guard doorWarnings, let loaded = models.model(.door) else { return nil }
        do {
            doorDetector = try DoorDetector(model: loaded.model)
        } catch {
            Log.warnings.error("DoorYOLO could not be used: \(error.localizedDescription, privacy: .public)")
        }
        return doorDetector
    }

    /// Item detection on (with the language its packets say) or off.
    func setItemDetection(_ detector: ItemDetector?, language: AppLanguage) {
        itemDetector = detector
        itemLanguage = language
        lastItemsAt = -.infinity
        lastClipAt = -.infinity
    }

    func setItemLanguage(_ language: AppLanguage) {
        itemLanguage = language
    }

    /// Test mode: start or stop recording processed frames. Returns the finished file.
    func setRecording(_ enabled: Bool) async -> URL? {
        wantsRecording = enabled
        guard !enabled, let recorder else { return nil }
        self.recorder = nil
        return await recorder.finish()
    }

    /// Called for every camera frame (30 per second) on `queue`.
    func process(_ sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let time = pts.seconds
        NativeVisionTap.shared.cameraFrame(sampleBuffer, pixelBuffer: pixelBuffer, at: time) // native-color: light, colours
        stats.cameraFrame(at: time)
        defer { reportStatsIfDue(at: time) }

        // The live video's pace: 30 fps. Small tolerance so a 30 fps camera really reaches it.
        guard time - lastLiveAt + 0.004 >= 1 / liveFPS else { return }

        // 1–2. Quick filter on the GPU, then: is this frame worth analysing? Only as often as
        //      the keep policy can take a frame (15 / s, 8 when hot): the live frames in between
        //      reuse the last scores for their enhancement, which halves the GPU filter work
        //      (heat was the live video's main problem, docs/STREAMING.md).
        let scores: FrameScores
        let decision: KeepPolicy.Decision
        if time - lastAnalysedAt + 0.004 >= 1 / policy.configuration.maxFPS || lastScores == nil {
            let filterStart = ContinuousClock.now
            scores = filter?.analyze(pixelBuffer) ?? FrameScores(sharpness: 1000, brightness: 0.5, novelty: 1)
            PipelineTimings.shared.record(.filter, milliseconds: Self.ms(since: filterStart))
            decision = policy.decide(scores, at: time)
            lastAnalysedAt = time
            lastScores = scores
            checkObstacle(scores, at: time) // every frame the filter scored, kept or not (a wall is a "repeat")
        } else {
            scores = lastScores ?? FrameScores(sharpness: 1000, brightness: 0.5, novelty: 1)
            decision = .drop(.tooSoon)
        }

        // 3. Faces. If detection fails we cannot promise the frame is anonymous: drop it.
        //    Hot phone: Vision runs on every 2nd frame; the frame in between reuses the boxes of
        //    the frame 33 ms earlier, widened by 25 % on every side for movement, so every frame
        //    is still blurred.
        let faces: [CGRect]
        faceFrameCounter += 1
        if heat >= .serious, faceFrameCounter % 2 == 0, let last = lastFaces, time - last.at < 0.07 {
            faces = last.rects.map {
                Self.widened($0, by: 0.25, within: CGSize(width: CVPixelBufferGetWidth(pixelBuffer),
                                                          height: CVPixelBufferGetHeight(pixelBuffer)))
            }
        } else {
            let faceStart = ContinuousClock.now
            do {
                faces = try blurrer.detectFaces(in: pixelBuffer)
            } catch {
                stats.droppedForPrivacy()
                Log.pipeline.error("Face detection failed, frame dropped: \(String(describing: error), privacy: .public)")
                return
            }
            PipelineTimings.shared.record(.face, milliseconds: Self.ms(since: faceStart))
            lastFaces = (faces, time)
        }

        // 4. Enhance, then blur faces (blur last, so enhancement can never undo it).
        let plan = enhancer.plan(for: scores)
        var image = CIImage(cvPixelBuffer: pixelBuffer)
        image = enhancer.apply(plan, to: image)
        image = blurrer.blur(faces, in: image)

        // 5. Render into our own buffer: full size, or 720p (two thirds) when the phone is
        //    critical. Faces are already blurred, so scaling cannot uncover one.
        let renderStart = ContinuousClock.now
        let scale: CGFloat = heat >= .critical ? 2.0 / 3.0 : 1
        if scale != 1 {
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        guard let output = render(
            image,
            width: Int((CGFloat(CVPixelBufferGetWidth(pixelBuffer)) * scale).rounded()) & ~1,
            height: Int((CGFloat(CVPixelBufferGetHeight(pixelBuffer)) * scale).rounded()) & ~1
        )
        else { return }
        PipelineTimings.shared.record(.render, milliseconds: Self.ms(since: renderStart))

        // 6. Live video: every frame, evenly paced (the timestamp is the camera's own).
        capturer?.capture(output, timeStampNs: Int64(time * 1_000_000_000), rotation: ._0)
        lastLiveAt = time
        stats.sent(scores, faces: faces.count, enhanced: !plan.isNone)
        if burst != nil, lastAnalysedAt == time { offerToBurst(output, scores: scores, at: time) } // Native vision

        // Analysis: only the sharp, new frames the keep policy chose.
        guard decision.shouldSend else {
            if case let .drop(reason) = decision { stats.dropped(reason) }
            return
        }
        filter?.markKept()
        latestFrame = (output, time)
        uploadIfDue(output, scores: scores, at: time)
        record(output, pts: pts, scores: scores, faces: faces.count)
        checkForDoors(in: output, sharpness: scores.sharpness, at: time)
        detectItems(in: output, sharpness: scores.sharpness, at: time)
    }

    // MARK: - Steps

    private func render(_ image: CIImage, width: Int, height: Int) -> CVPixelBuffer? {
        if pool == nil || poolWidth != width || poolHeight != height {
            pool = Self.makePool(width: width, height: height)
            poolWidth = width
            poolHeight = height
        }
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        guard let buffer else { return nil }
        context.render(image, to: buffer, bounds: CGRect(x: 0, y: 0, width: width, height: height),
                       colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return buffer
    }

    private func uploadIfDue(_ output: CVPixelBuffer, scores: FrameScores, at time: Double) {
        guard let uploadInterval, let onUpload = callbacks.onUpload, time - lastUploadAt >= uploadInterval,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let jpeg = context.jpegRepresentation(
                  of: CIImage(cvPixelBuffer: output), colorSpace: colorSpace,
                  options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.7]
              )
        else { return }
        lastUploadAt = time
        onUpload(FrameUpload(jpeg: jpeg, capturedAt: Date(), scores: scores))
    }

    private func record(_ output: CVPixelBuffer, pts: CMTime, scores: FrameScores, faces: Int) {
        guard wantsRecording else { return }
        if recorder == nil {
            recorder = try? WalkRecorder(width: CVPixelBufferGetWidth(output), height: CVPixelBufferGetHeight(output))
        }
        recorder?.append(output, pts: pts, scores: scores, facesBlurred: faces)
    }

    /// Hands a frame to the item detector when it is free and one is due. It runs on its own
    /// queue, so the camera never waits for it; a busy detector just skips frames.
    private func detectItems(in output: CVPixelBuffer, sharpness: Double, at time: Double) {
        guard let itemDetector, let onDetections = callbacks.onDetections, !itemsInFlight else { return }
        let info = ProcessInfo.processInfo
        // Heat ladder: fair → Everyday off, YOLOE on every 2nd slow frame, YOLO11 4/s; serious →
        // YOLO11 2/s and MobileCLIP 1/s only (no Everyday, no YOLOE, no Apple scene/text); critical
        // → door warnings only. Low Power Mode keeps YOLO11 at 2 frames per second and skips the
        // slow models.
        guard heat < .critical else { return }
        let lowPower = info.isLowPowerModeEnabled
        guard time - lastItemsAt >= (lowPower ? 0.5 : itemsInterval) else { return }
        let runClip = !lowPower && time - lastClipAt >= clipInterval
        lastItemsAt = time
        var slow = (open: false, everyday: false)
        if runClip {
            lastClipAt = time
            openCounter += 1
            slow = Self.slowDetectors(heat: heat, slowFrame: openCounter)
        }
        // Depth: the slow frames only, at most 2.5 a second, and the FIRST thing the heat ladder turns
        // off (only while the phone is cool, never in Low Power Mode); its switch is read every time.
        let runDepth = runClip && Self.depthAllowed(heat: heat, lowPower: lowPower) && time - lastDepthAt >= 0.4
            && callbacks.onDepth != nil && VisionFeature.depth.isOn() && depth.readyOrLoad()
        if runDepth { lastDepthAt = time }
        itemsInFlight = true
        let frame = DetectionFrame(
            buffer: output, capturedAt: Self.captureDate(hostTime: time), runClip: runClip,
            runOpen: slow.open, runEveryday: slow.everyday, runAppleVision: heat < .serious
        )
        let language = itemLanguage
        Task {
            let result = await itemDetector.detect(frame, language: language)
            PipelineTimings.shared.record(.detect, milliseconds: result.milliseconds)
            onDetections(result)
            NativeVisionTap.shared.detections(result, frame: frame.buffer, at: time) // native-color: traffic lights
            checkItemDoors(in: result.packet, sharpness: sharpness, at: time,
                           freshScene: frame.runClip && frame.runAppleVision) // Apple's scene labels ran on this frame
            if runDepth, let reading = await depth.analyse(frame, items: result.packet.items, packetTime: result.packet.t,
                                                           attitude: CameraAttitude.current, optics: CameraOptics.current, at: time) {
                callbacks.onDepth?(reading)
            }
            itemsInFlight = false // after depth: the Neural Engine runs one model at a time anyway
        }
    }

    private func reportStatsIfDue(at time: Double) {
        let thermal = ProcessInfo.processInfo.thermalState
        // The heat ladder: the analysis gives way (see detectItems and the face step); the live
        // video is always 30 fps, and only "critical" lowers it to 720p (measured 2026-12-01:
        // dropping to 15 fps at "serious" made the family's view stutter for 7 of 10 minutes).
        let newHeat = Heat(thermal)
        if newHeat != heat {
            heat = newHeat
            PipelineTimings.shared.setHeat(thermal.apiName)
        }
        liveFPS = 30 // always: the user's rule (docs/STREAMING.md, "Heat ladder")
        policy.configuration.maxFPS = heat >= .serious ? 8 : 15
        if let packet = stats.snapshotIfDue(at: time, thermal: thermal.apiName) {
            callbacks.onStats(packet)
        }
    }

    private static func ms(since start: ContinuousClock.Instant) -> Double {
        Double((ContinuousClock.now - start) / .microseconds(1)) / 1000
    }

    private static func makePool(width: Int, height: Int) -> CVPixelBufferPool? {
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(kCFAllocatorDefault, [kCVPixelBufferPoolMinimumBufferCountKey: 6] as CFDictionary,
                                attributes as CFDictionary, &pool)
        return pool
    }
}

// MARK: - Pure rules (the heat ladder, timestamps, face boxes), tested on their own

nonisolated extension FramePipeline {
    /// Which slow detectors run on the `slowFrame`-th slow frame (about 2 per second when cool):
    /// both when nominal (Everyday adds about 2 runs per second to the Neural Engine); when the
    /// phone warms up Everyday goes first (fair: YOLOE alone, on every 2nd slow frame, as before
    /// Everyday), then YOLOE (serious and up: neither).
    static func slowDetectors(heat: Heat, slowFrame: Int) -> (open: Bool, everyday: Bool) {
        switch heat {
        case .nominal: (true, true)
        case .fair: (slowFrame % 2 == 0, false)
        case .serious, .critical: (false, false)
        }
    }

    /// Depth runs only on a cool phone outside Low Power Mode: the heat ladder's first step ("fair")
    /// turns it off, with Everyday, before YOLOE, YOLO11's rate or the live video are touched.
    static func depthAllowed(heat: Heat, lowPower: Bool) -> Bool {
        heat == .nominal && !lowPower
    }

    /// A frame's presentation time (host clock, seconds) as a wall-clock date: the packet's `t`
    /// is the capture time, so the dashboard can line the boxes up with the video.
    static func captureDate(hostTime: Double) -> Date {
        let now = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        return Date().addingTimeInterval(-max(0, now - hostTime))
    }

    /// A face box widened on every side (clamped to the frame), for the frame that reuses it.
    static func widened(_ rect: CGRect, by fraction: CGFloat, within size: CGSize) -> CGRect {
        rect.insetBy(dx: -rect.width * fraction, dy: -rect.height * fraction)
            .intersection(CGRect(origin: .zero, size: size))
    }
}

/// Receives camera frames on the pipeline's queue and enters the pipeline actor directly.
nonisolated final class FrameDelegate: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, Sendable {
    let pipeline: FramePipeline

    init(pipeline: FramePipeline) {
        self.pipeline = pipeline
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        // The camera was given `pipeline.queue`, which is the actor's executor, so we are
        // already isolated to the actor here; assumeIsolated checks that and runs synchronously.
        // The sample buffer is used on this one thread, during this call only: nothing else
        // can touch it concurrently, which the compiler cannot see through the AVFoundation
        // callback — hence `nonisolated(unsafe)`.
        nonisolated(unsafe) let frame = sampleBuffer
        pipeline.assumeIsolated { pipeline in
            pipeline.process(frame)
        }
    }
}

// MARK: - Door warnings (the door model and the item detectors' "door" boxes, same rules)

extension FramePipeline {
    private func checkForDoors(in output: CVPixelBuffer, sharpness: Double, at time: Double) {
        guard callbacks.onDoorAlert != nil, time - lastDoorCheckAt >= doorCheckInterval,
              let doorDetector = readyDoorDetector() // loaded in the background at launch (ModelStore)
        else { return }
        lastDoorCheckAt = time
        doorPolicy.optics = CameraOptics.current
        let doors = doorDetector.detect(in: output)
        logDoorCandidates(doors, source: "door_model", policy: doorPolicy, sharpness: sharpness)
        let door = doorPolicy.update(detections: doors, sharpness: sharpness, at: time)
        announce(door, source: "door_model", at: time)
    }

    /// The item detectors' "door" boxes, one packet at a time, through the same door rules.
    private func checkItemDoors(in packet: DetectionPacket, sharpness: Double, at time: Double, freshScene: Bool) {
        guard doorWarnings, callbacks.onDoorAlert != nil else { return }
        itemDoorPolicy.optics = CameraOptics.current
        let doors = DoorAlertPolicy.detections(in: packet)
        // Everyday owns "door" (detector_routing.json); without Everyday's boxes (heat ladder) YOLOE's stand.
        let source = packet.items.contains { $0.id == "door" && $0.src == .open } ? "yoloe" : "everyday"
        logDoorCandidates(doors, source: source, policy: itemDoorPolicy, sharpness: sharpness)
        announce(itemDoorPolicy.update(detections: doors, sharpness: sharpness, at: time), source: source, at: time)
        if freshScene { checkSceneDoor(in: packet, boxes: doors, at: time) }
    }

    /// Apple Vision's "door" scene label (no box) when no door box exists: an open doorway (12-02 walk test).
    /// Only the packets whose scene labels were classified on this frame count (the others reuse them).
    private func checkSceneDoor(in packet: DetectionPacket, boxes: [DoorAlertPolicy.Detection], at time: Double) {
        let confidence = SceneDoorPolicy.confidence(in: packet)
        let modelBox = doorPolicy.lastSeenAt.map { time - $0 < 1 } ?? false // the door model saw one within 1 s
        let hasBox = !boxes.isEmpty || modelBox
        let fire = sceneDoorPolicy.update(sceneConfidence: confidence, doorBox: hasBox, at: time)
        if confidence != nil {
            let line = sceneDoorPolicy.logLine(confidence: confidence, doorBox: hasBox, fired: fire)
            Log.warnings.notice("\(line, privacy: .public)")
        }
        guard fire else { return }
        Log.warnings.notice("door.alert stage=close source=vision_scene dist_steps=none")
        doorPolicy.rest(.close, from: time)
        itemDoorPolicy.rest(.close, from: time)
        obstaclePolicy.noteDoorWarning(at: time)
        let detection = DoorAlertPolicy.Detection(confidence: confidence ?? 0, box: CGRect(x: 0, y: 0, width: 1, height: 1))
        callbacks.onDoorAlert?(DoorAlert(detection: detection, at: Date(), metres: nil, stage: .close, sceneOnly: true))
    }

    /// `door.candidate` for every door box (12-02: the next device test shows why a door did or didn't warn).
    private func logDoorCandidates(_ doors: [DoorAlertPolicy.Detection], source: String, policy: DoorAlertPolicy,
                                   sharpness: Double) {
        for door in doors {
            let line = policy.candidateLine(door, source: source, sharpness: sharpness, heat: String(describing: heat))
            Log.warnings.notice("\(line, privacy: .public)")
        }
    }

    /// One warning of each kind per door: after either source warned, both count it as given.
    private func announce(_ alert: DoorAlertPolicy.Alert?, source: String, at time: Double) {
        guard let alert else { return }
        let stage = alert.stage == .close ? "close" : "heads_up"
        let steps = Steps.count(metres: alert.metres)
        Log.warnings.notice("door.alert stage=\(stage, privacy: .public) source=\(source, privacy: .public) dist_steps=\(steps)")
        doorPolicy.rest(alert.stage, from: time)
        itemDoorPolicy.rest(alert.stage, from: time)
        if alert.stage == .close {
            obstaclePolicy.noteDoorWarning(at: time) // the door has its own sentence
            sceneDoorPolicy.rest(from: time) // and the scene label does not say it again
        }
        callbacks.onDoorAlert?(DoorAlert(detection: alert.detection, at: Date(), metres: alert.metres, stage: alert.stage))
    }
}

// MARK: - Something right in front of you (Warnings/ObstacleAhead.swift)

extension FramePipeline {
    /// About 5 checks a second, on every frame the quick filter scored (before the keep policy: facing
    /// a wall, most frames are dropped as repeats). Each check is logged as `obstacle.check …`.
    private func checkObstacle(_ scores: FrameScores, at time: Double) {
        guard let onObstacle = callbacks.onObstacle, time - lastObstacleCheckAt >= 0.2 else { return }
        lastObstacleCheckAt = time
        let enabled = ObstacleSwitch.isOn()
        // The blank-surface rule reads the same scores: these run on the frames the keep policy then
        // drops as blurry too (a plain wall up close is exactly such a frame).
        let check = ObstaclePolicy.Check(lens: LensReading.current, novelty: scores.novelty, depthAgrees: nil,
                                         enabled: enabled, time: time, sharpness: scores.sharpness,
                                         brightness: scores.brightness, pitchDown: CameraAttitude.current?.pitchDown)
        let outcome = obstaclePolicy.check(check)
        guard enabled else { return }
        let line = ObstaclePolicy.logLine(check, outcome, depthCentreNearest: nil)
        Log.warnings.notice("\(line, privacy: .public)")
        // Both rules, one path: the phone's sentence and three taps (AppModel), the watch's obstacle alert (WatchLink).
        if let metres = outcome.alertMetres(near: obstaclePolicy.configuration.nearMetres) { onObstacle(metres) }
    }
}

/// The phone's thermal state as the pipeline's heat ladder (ordered, so `heat >= .serious` works).
nonisolated enum Heat: Int, Comparable, Sendable {
    case nominal, fair, serious, critical

    init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .serious
        }
    }

    static func < (lhs: Heat, rhs: Heat) -> Bool { lhs.rawValue < rhs.rawValue }
}
