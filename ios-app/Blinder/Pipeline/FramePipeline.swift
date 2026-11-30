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
}

/// Where the pipeline reports to. All closures are called on the pipeline's queue and must
/// hop to the main actor themselves.
nonisolated struct PipelineCallbacks: Sendable {
    var onStats: @Sendable (StreamStatsPacket) -> Void = { _ in }
    var onUpload: (@Sendable (FrameUpload) -> Void)?
    var onDoorAlert: (@Sendable (DoorAlert) -> Void)?
    /// Item detection results (YOLO + MobileCLIP), about 5 per second while streaming.
    var onDetections: (@Sendable (DetectionResult) -> Void)?
}

/// Everything that happens to a camera frame on the phone, in order:
///
///  1. Metal quick filter → sharpness, brightness, novelty (≤ 15 / s)  (Filters/)
///  2. Keep policy → is this frame worth analysing? (sharp and new, ≥ 5 fps)  (D2)
///  3. Vision face detection → drop the frame if it fails             (Privacy/, fail closed)
///  4. Core Image: brighten / sharpen, then blur every face           (rule 4)
///  5. Render into a fresh buffer — the raw camera buffer never leaves this function
///  6. Every frame goes to LiveKit, at a steady 30 fps (15 when the phone is hot), so the
///     family's live view is smooth. Only the frames the keep policy chose go on to the HTTP
///     uploader, the walk recorder, the door detector and the item detector (YOLO +
///     MobileCLIP, on its own queue): their rates are the same as before.
///
/// The actor runs on its own serial dispatch queue, which is also the queue the camera
/// delivers frames on — so the capture callback can enter the actor synchronously with
/// `assumeIsolated`, without copying or hopping threads 30 times a second.
actor FramePipeline {
    nonisolated let queue = DispatchSerialQueue(label: "edu.blinder.frames", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let filter: MetalQuickFilter?
    private let context: CIContext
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
    private var callbacks = PipelineCallbacks()
    private var uploadInterval: Double?
    private var lastUploadAt = -Double.infinity

    private var doorDetector: DoorDetector?
    private var doorPolicy = DoorAlertPolicy()
    private var lastDoorCheckAt = -Double.infinity
    /// Door detection rate: about 5 times per second is plenty at walking speed.
    private let doorCheckInterval = 0.2

    private var itemDetector: ItemDetector?
    private var itemLanguage = AppLanguage.english
    private var itemsInFlight = false
    private var lastItemsAt = -Double.infinity
    private var lastClipAt = -Double.infinity
    /// YOLO about 5 times a second (the contract allows at most 5 packets per second),
    /// MobileCLIP about twice.
    private let itemsInterval = 0.2
    private let clipInterval = 0.45

    private var wantsRecording = false
    private var recorder: WalkRecorder?
    /// The last analysed frame (faces blurred) and its host time, for offline descriptions.
    private var latestFrame: (buffer: CVPixelBuffer, at: Double)?

    init() {
        let filter = MetalQuickFilter()
        self.filter = filter
        if let device = filter?.device {
            context = CIContext(mtlDevice: device)
        } else {
            context = CIContext()
        }
    }

    /// "Metal 4", "Metal 3" or "none" — shown on the status screen.
    var gpuAPIName: String { filter?.apiName ?? "none" }

    var doorDetectionAvailable: Bool { doorDetector != nil }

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
        if doorWarnings, doorDetector == nil {
            doorDetector = DoorDetector()
        } else if !doorWarnings {
            doorDetector = nil
        }
        doorPolicy = DoorAlertPolicy()
        policy = KeepPolicy()
        lastLiveAt = -.infinity
        lastAnalysedAt = -.infinity
        lastScores = nil
        filter?.reset()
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
        stats.cameraFrame(at: time)
        defer { reportStatsIfDue(at: time) }

        // The live video's pace (a hot phone halves it). Small tolerance so a 30 fps camera
        // really reaches 30 / 15 fps.
        guard time - lastLiveAt + 0.004 >= 1 / liveFPS else { return }

        // 1–2. Quick filter on the GPU, then: is this frame worth analysing? Only as often as
        //      the keep policy can take a frame (15 / s, 8 when hot): the live frames in between
        //      reuse the last scores for their enhancement, which halves the GPU filter work
        //      (heat was the live video's main problem, docs/STREAMING.md).
        let scores: FrameScores
        let decision: KeepPolicy.Decision
        if time - lastAnalysedAt + 0.004 >= 1 / policy.configuration.maxFPS || lastScores == nil {
            scores = filter?.analyze(pixelBuffer) ?? FrameScores(sharpness: 1000, brightness: 0.5, novelty: 1)
            decision = policy.decide(scores, at: time)
            lastAnalysedAt = time
            lastScores = scores
        } else {
            scores = lastScores ?? FrameScores(sharpness: 1000, brightness: 0.5, novelty: 1)
            decision = .drop(.tooSoon)
        }

        // 3. Faces. If detection fails we cannot promise the frame is anonymous: drop it.
        let faces: [CGRect]
        do {
            faces = try blurrer.detectFaces(in: pixelBuffer)
        } catch {
            stats.droppedForPrivacy()
            Log.pipeline.error("Face detection failed, frame dropped: \(String(describing: error), privacy: .public)")
            return
        }

        // 4. Enhance, then blur faces (blur last, so enhancement can never undo it).
        let plan = enhancer.plan(for: scores)
        var image = CIImage(cvPixelBuffer: pixelBuffer)
        image = enhancer.apply(plan, to: image)
        image = blurrer.blur(faces, in: image)

        // 5. Render into our own buffer.
        guard let output = render(image, width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        else { return }

        // 6. Live video: every frame, evenly paced (the timestamp is the camera's own).
        capturer?.capture(output, timeStampNs: Int64(time * 1_000_000_000), rotation: ._0)
        lastLiveAt = time
        stats.sent(scores, faces: faces.count, enhanced: !plan.isNone)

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
        detectItems(in: output, at: time)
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

    private func checkForDoors(in output: CVPixelBuffer, sharpness: Double, at time: Double) {
        guard let doorDetector, let onDoorAlert = callbacks.onDoorAlert, time - lastDoorCheckAt >= doorCheckInterval
        else { return }
        lastDoorCheckAt = time
        let detections = doorDetector.detect(in: output)
        if let door = doorPolicy.update(detections: detections, sharpness: sharpness, at: time) {
            onDoorAlert(DoorAlert(detection: door, at: Date()))
        }
    }

    /// Hands a frame to the item detector when it is free and one is due. It runs on its own
    /// queue, so the camera never waits for it; a busy detector just skips frames.
    private func detectItems(in output: CVPixelBuffer, at time: Double) {
        guard let itemDetector, let onDetections = callbacks.onDetections, !itemsInFlight else { return }
        let info = ProcessInfo.processInfo
        // Heat and battery: a hot phone keeps only the door warnings; Low Power Mode keeps YOLO
        // at 2 frames per second and skips MobileCLIP.
        guard info.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue else { return }
        let lowPower = info.isLowPowerModeEnabled
        guard time - lastItemsAt >= (lowPower ? 0.5 : itemsInterval) else { return }
        let runClip = !lowPower && time - lastClipAt >= clipInterval
        lastItemsAt = time
        if runClip {
            lastClipAt = time
        }
        itemsInFlight = true
        let frame = DetectionFrame(buffer: output, capturedAt: Self.captureDate(hostTime: time), runClip: runClip)
        let language = itemLanguage
        Task {
            let result = await itemDetector.detect(frame, language: language)
            itemsInFlight = false
            onDetections(result)
        }
    }

    /// A frame's presentation time (host clock, seconds) as a wall-clock date: the packet's `t`
    /// is the capture time, so the dashboard can line the boxes up with the video.
    static func captureDate(hostTime: Double) -> Date {
        let now = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        return Date().addingTimeInterval(-max(0, now - hostTime))
    }

    private func reportStatsIfDue(at time: Double) {
        let thermal = ProcessInfo.processInfo.thermalState
        // A hot phone sends and analyses fewer frames rather than shutting the camera down.
        let hot = thermal.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        liveFPS = hot ? 15 : 30
        policy.configuration.maxFPS = hot ? 8 : 15
        if let packet = stats.snapshotIfDue(at: time, thermal: thermal.apiName) {
            callbacks.onStats(packet)
        }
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
