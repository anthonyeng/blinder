import CoreML
import os
import Vision

/// A processed frame handed to the item detector. The frame pipeline renders every frame into a
/// fresh pool buffer and never writes to it again, so reading it on the detector's queue is safe
/// (LiveKit reads the very same buffer on its own queue).
nonisolated struct DetectionFrame: @unchecked Sendable {
    let buffer: CVPixelBuffer
    let capturedAt: Date
    /// MobileCLIP runs on fewer frames than YOLO (about 2 vs 5 per second).
    let runClip: Bool
    /// On those slower frames: YOLOE-Blinder, and Apple Vision's scene labels and signs. The
    /// frame pipeline's heat ladder switches them off first when the phone warms up
    /// (docs/STREAMING.md); YOLO11 and MobileCLIP keep naming things.
    var runOpen = true
    var runAppleVision = true

    init(buffer: CVPixelBuffer, capturedAt: Date, runClip: Bool, runOpen: Bool = true, runAppleVision: Bool = true) {
        self.buffer = buffer
        self.capturedAt = capturedAt
        self.runClip = runClip
        self.runOpen = runOpen
        self.runAppleVision = runAppleVision
    }
}

/// Names what is around the user, on the phone (docs/API.md → Item detection):
///
/// - **YOLO11m** (Ultralytics, Core ML, 8-bit) → the vocabulary's COCO items, with boxes
///   (models/apple-detection: mAP@.5:.95 50.0 on unseen COCO photos; Apple's YOLOv3 had 32.8);
/// - **YOLOE-Blinder** (YOLOE-11m, 8-bit, 1,360 names) → boxes for what YOLO11 cannot name
///   (phone charger, door handle, handrail…), on the slower frames only, to keep the phone cool;
///   see `mergedOpen` for how its boxes and YOLO11's are combined;
/// - Apple's **MobileCLIP-S0** image encoder on the whole frame and a 3x3 grid → the current
///   focus items, matched against the precomputed text embeddings (`ClipMatcher`), named for the
///   whole scene: a grid cell is not where the thing is, so it is not drawn as a box;
/// - Apple's built-in **Vision** models (`AppleVision`) → scene labels, and signs read as text
///   with real boxes.
///
/// Runs on its own utility queue, so the camera pipeline never waits for it: the pipeline hands
/// it a frame only when the previous one is done. The models load on the first frame. Both
/// models come from models/apple-detection; without them the detector simply returns nothing.
actor ItemDetector {
    nonisolated let queue = DispatchSerialQueue(label: "edu.blinder.items", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    static let yoloModelName = "YOLO11"
    static let openModelName = "YOLOE-Blinder"
    static let clipModelName = "MobileCLIPImage"
    static let minimumConfidence: Float = 0.4

    private let vocabulary: Vocabulary
    private let embeddings: TextEmbeddings?
    private let bundle: Bundle
    /// 0.7 rather than the calibrated 0.4: now that Apple's scene labels name the place,
    /// MobileCLIP only adds the focus items it is sure of (door calibration: 73 % of its names
    /// right instead of 66 %, wrong on 0.2 % of door-free regions instead of 1.1 %). At 0.5 it
    /// still called the demo supermarket an "exit sign".
    private let matcher = ClipMatcher(threshold: 0.7)
    private var loaded = false
    private var yoloRequest: VNCoreMLRequest?
    private var openRequest: VNCoreMLRequest?
    /// The ids YOLO11 reports: YOLOE's boxes for these are dropped.
    private let yoloIDs: Set<String>
    private var clipRequests: [(box: CGRect?, request: VNCoreMLRequest)] = []
    private let sceneRequest = VNClassifyImageRequest()
    private let textRequest: VNRecognizeTextRequest = {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        return request
    }()
    private var focus: [String]
    /// The last MobileCLIP, Apple Vision and YOLOE results: packets in between reuse them for a
    /// moment, so names and boxes do not blink between their runs.
    private var lastClip: (at: Date, items: [DetectionPacket.Item], open: [DetectionPacket.Item])?
    private static let clipReuse: TimeInterval = 0.7

    init(vocabulary: Vocabulary = .bundled, embeddings: TextEmbeddings? = .bundled, bundle: Bundle = .main) {
        self.vocabulary = vocabulary
        self.embeddings = embeddings
        self.bundle = bundle
        yoloIDs = vocabulary.yoloIDs
        focus = vocabulary.defaultFocus
    }

    /// The items MobileCLIP scores (from GET /api/vocabulary, every 10 s).
    func setFocus(_ ids: [String]) {
        focus = ids
    }

    var currentFocus: [String] { focus }

    var modelsAvailable: Bool {
        loadIfNeeded()
        return yoloRequest != nil || !clipRequests.isEmpty
    }

    /// Whether YOLOE-Blinder is bundled and loaded.
    var openModelAvailable: Bool {
        loadIfNeeded()
        return openRequest != nil
    }

    func detect(_ frame: DetectionFrame, language: AppLanguage) async -> DetectionResult {
        let started = ContinuousClock.now
        loadIfNeeded()
        let handler = VNImageRequestHandler(cvPixelBuffer: frame.buffer, orientation: .up)
        var items = yoloItems(handler)

        var ranClip = false
        if frame.runClip {
            ranClip = !clipRequests.isEmpty
            // A frame without YOLOE keeps the last YOLOE boxes for their usual moment.
            let open = frame.runOpen ? openItems(handler) : (lastClip?.open ?? [])
            lastClip = (frame.capturedAt, slowItems(handler, appleVision: frame.runAppleVision), open)
        }
        if let lastClip, frame.capturedAt.timeIntervalSince(lastClip.at) <= Self.clipReuse {
            items = Self.merged(boxed: Self.mergedOpen(yolo: items, open: lastClip.open, yoloIDs: yoloIDs),
                                slow: lastClip.items)
        } else {
            items = Self.mergedOpen(yolo: items, open: [], yoloIDs: yoloIDs)
        }

        let size = CGSize(width: CVPixelBufferGetWidth(frame.buffer), height: CVPixelBufferGetHeight(frame.buffer))
        let milliseconds = (ContinuousClock.now - started) / .milliseconds(1)
        return DetectionResult(
            packet: DetectionPacket(capturedAt: frame.capturedAt, language: language, items: items),
            frameSize: size,
            ranClip: ranClip,
            milliseconds: milliseconds,
            lensSmudge: await lensSmudgeIfDue(frame)
        )
    }

    private var lastLensCheck: Date?

    /// Apple Vision's lens smudge score, about every 10 s (nil otherwise, and where it cannot
    /// run: the simulator has no Neural Engine).
    private func lensSmudgeIfDue(_ frame: DetectionFrame) async -> Float? {
        if let lastLensCheck, frame.capturedAt.timeIntervalSince(lastLensCheck) < LensCheckPolicy.interval {
            return nil
        }
        lastLensCheck = frame.capturedAt
        do {
            return try await DetectLensSmudgeRequest().perform(on: frame.buffer).confidence
        } catch {
            Self.reportOnce("lens smudge", error)
            return nil
        }
    }

    // MARK: - Models

    private func yoloItems(_ handler: VNImageRequestHandler) -> [DetectionPacket.Item] {
        guard let yoloRequest, (try? handler.perform([yoloRequest])) != nil else { return [] }
        let observations = yoloRequest.results as? [VNRecognizedObjectObservation] ?? []
        return observations.compactMap { observation in
            guard let label = observation.labels.first, label.confidence >= Self.minimumConfidence,
                  let id = vocabulary.id(forYOLOLabel: label.identifier)
            else { return nil }
            return DetectionPacket.Item(id: id, conf: Double(label.confidence),
                                        box: DoorDetector.topLeft(observation.boundingBox), src: .yolo)
        }
        .sorted { $0.conf > $1.conf }
    }

    /// YOLOE-Blinder's boxes (about twice a second), named by `OpenVocabulary`: a vocabulary id
    /// when the label has one, else the label's snake_case id.
    private func openItems(_ handler: VNImageRequestHandler) -> [DetectionPacket.Item] {
        guard let openRequest else { return [] }
        do {
            try handler.perform([openRequest])
        } catch {
            Self.reportOnce("YOLOE", error)
            return []
        }
        let observations = openRequest.results as? [VNRecognizedObjectObservation] ?? []
        return observations.compactMap { observation in
            guard let label = observation.labels.first, Double(label.confidence) >= Self.openOverrideConfidence else { return nil }
            return DetectionPacket.Item(id: vocabulary.open.id(forLabel: label.identifier), conf: Double(label.confidence),
                                        box: DoorDetector.topLeft(observation.boundingBox), src: .open)
        }
    }

    /// Apple Vision's scene labels and signs, then MobileCLIP's focus items (about twice a second).
    /// `appleVision: false` (a hot phone) runs MobileCLIP only.
    private func slowItems(_ handler: VNImageRequestHandler, appleVision: Bool = true) -> [DetectionPacket.Item] {
        guard appleVision else { return clipItems(handler) }
        // Separately, so one that cannot run (no Neural Engine in the simulator) leaves the other.
        var scene: [DetectionPacket.Item] = []
        do {
            try handler.perform([sceneRequest])
            scene = AppleVision.sceneItems(sceneRequest.results ?? [], vocabulary: vocabulary)
        } catch {
            Self.reportOnce("scene", error)
        }
        var signs: [DetectionPacket.Item] = []
        do {
            try handler.perform([textRequest])
            let shopping = !AppleVision.shoppingScenes.isDisjoint(with: scene.map(\.id))
            signs = AppleVision.signItems(AppleVision.textLines(textRequest.results ?? []), shopping: shopping)
        } catch {
            Self.reportOnce("text", error)
        }
        // MobileCLIP only adds focus items Apple did not already name.
        let named = Set(scene.map(\.id))
        let clip = clipItems(handler).filter { !named.contains($0.id) }
        return signs + scene + clip
    }

    private static let reported = OSAllocatedUnfairLock(initialState: Set<String>())

    private static func reportOnce(_ what: String, _ error: any Error) {
        guard reported.withLock({ $0.insert(what).inserted }) else { return }
        Log.pipeline.error("Item detection: \(what, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
    }

    /// At most this many boxes from the two detectors together.
    static let maxBoxes = 12
    /// Two boxes this alike are one object (YOLOE's per-class NMS can name one thing twice:
    /// "door" and "garage door").
    static let sameObjectIoU: CGFloat = 0.7

    /// A YOLOE box and a YOLO11 box this alike are one object: boxes from two models for the
    /// same thing rarely reach 0.7.
    static let crossModelIoU: CGFloat = 0.5
    /// YOLOE's specific name replaces YOLO11's on the same object from this score on (YOLO11's
    /// confident wrong name used to win: "cell phone" 0.83 over YOLOE's right "wallet" 0.35).
    static let openOverrideConfidence = 0.3
    /// A YOLOE box with no YOLO11 box under it needs this score.
    static let openAloneConfidence = 0.4

    /// YOLO11's boxes and YOLOE-Blinder's:
    /// 1. for each YOLO11 box, the YOLOE boxes on the same object (IoU ≥ 0.5) leave the pool; if
    ///    the best of them names something else (not one of YOLO11's own classes, where YOLO11 is
    ///    better: mAP@.5:.95 50.0 vs 36.1) with a score ≥ 0.3, its name and score go out on YOLO11's
    ///    box (src "open"); otherwise YOLO11's item stays;
    /// 2. the YOLOE boxes left alone: not a YOLO11 class, score ≥ 0.4;
    /// 3. best first, a box that overlaps a kept one with IoU ≥ 0.7 (either from YOLOE) is a
    ///    duplicate (YOLOE's per-class NMS can name one thing twice); two YOLO11 boxes stay;
    /// 4. at most `maxBoxes` boxes, the highest scores.
    static func mergedOpen(yolo: [DetectionPacket.Item], open: [DetectionPacket.Item], yoloIDs: Set<String>,
                           maxBoxes: Int = maxBoxes) -> [DetectionPacket.Item] {
        var pool = open
        var combined: [DetectionPacket.Item] = []
        for item in yolo {
            let overlapping = pool.indices.filter { iou(pool[$0].box, item.box) >= crossModelIoU }
            let best = overlapping.map { pool[$0] }.max { $0.conf < $1.conf }
            pool = pool.indices.filter { !overlapping.contains($0) }.map { pool[$0] }
            if let best, best.id != item.id, !yoloIDs.contains(best.id), best.conf >= openOverrideConfidence {
                combined.append(DetectionPacket.Item(id: best.id, conf: best.conf, box: item.box, src: .open))
            } else {
                combined.append(item)
            }
        }
        combined += pool.filter { !yoloIDs.contains($0.id) && $0.conf >= openAloneConfidence }

        let candidates = combined.enumerated().sorted { lhs, rhs in
            lhs.element.conf != rhs.element.conf ? lhs.element.conf > rhs.element.conf : lhs.offset < rhs.offset
        }.map(\.element)
        var kept: [DetectionPacket.Item] = []
        for item in candidates where kept.count < maxBoxes {
            let duplicate = kept.contains { other in
                (item.src == .open || other.src == .open)
                    && iou(item.box, other.box) >= sameObjectIoU
            }
            if !duplicate { kept.append(item) }
        }
        return kept
    }

    static func iou(_ lhs: CGRect?, _ rhs: CGRect?) -> CGFloat {
        guard let lhs, let rhs else { return 0 }
        let overlap = lhs.intersection(rhs)
        guard !overlap.isNull, overlap.width > 0, overlap.height > 0 else { return 0 }
        let shared = overlap.width * overlap.height
        let union = lhs.width * lhs.height + rhs.width * rhs.height - shared
        return union > 0 ? shared / union : 0
    }

    /// YOLO's boxes, then the slower names; a name without a box is dropped when the same item
    /// already has a box.
    static func merged(boxed: [DetectionPacket.Item], slow: [DetectionPacket.Item]) -> [DetectionPacket.Item] {
        let all = boxed + slow
        let withBox = Set(all.filter { $0.box != nil }.map(\.id))
        return all.filter { $0.box != nil || !withBox.contains($0.id) }
    }

    private func clipItems(_ handler: VNImageRequestHandler) -> [DetectionPacket.Item] {
        guard !clipRequests.isEmpty, let embeddings,
              (try? handler.perform(clipRequests.map(\.request))) != nil else { return [] }
        let regions: [(box: CGRect?, embedding: [Float])] = clipRequests.compactMap { region in
            guard let observation = region.request.results?.first as? VNCoreMLFeatureValueObservation,
                  let array = observation.featureValue.multiArrayValue
            else { return nil }
            return (region.box, Self.normalized(array))
        }
        // One whole-scene name per item, at its best region's probability.
        var best: [String: Float] = [:]
        for match in matcher.matches(regions: regions, focus: focus, embeddings: embeddings) {
            best[match.id] = max(best[match.id] ?? 0, match.probability)
        }
        return best.sorted { $0.value > $1.value }.map { id, probability in
            DetectionPacket.Item(id: id, conf: Double(probability), box: nil, src: .clip)
        }
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        if let model = Self.loadModel(named: Self.yoloModelName, bundle: bundle) {
            // The thresholds are REQUIRED inputs of this export (without them Core ML would use
            // its own IoU 0.7 / confidence 0.25); Vision passes them along.
            model.featureProvider = try? MLDictionaryFeatureProvider(dictionary: [
                "iouThreshold": 0.45, "confidenceThreshold": Double(Self.minimumConfidence),
            ])
            let request = VNCoreMLRequest(model: model)
            request.imageCropAndScaleOption = .scaleFill
            yoloRequest = request
        }
        if let model = Self.loadModel(named: Self.openModelName, bundle: bundle) {
            // Required inputs here too: IoU 0.45 like YOLO11, but confidence 0.3, so a specific
            // name can replace YOLO11's on the same object (mergedOpen).
            model.featureProvider = try? MLDictionaryFeatureProvider(dictionary: [
                "iouThreshold": 0.45, "confidenceThreshold": Self.openOverrideConfidence,
            ])
            let request = VNCoreMLRequest(model: model)
            request.imageCropAndScaleOption = .scaleFill
            openRequest = request
        }
        if embeddings != nil, let model = Self.loadModel(named: Self.clipModelName, bundle: bundle) {
            clipRequests = ClipRegions.all.map { box in
                let request = VNCoreMLRequest(model: model)
                request.imageCropAndScaleOption = .scaleFill // each region stretched to 256 x 256
                request.regionOfInterest = ClipRegions.visionRegion(for: box)
                return (box, request)
            }
        }
        Log.pipeline.info("Item detection: YOLO \(self.yoloRequest != nil), YOLOE \(self.openRequest != nil), MobileCLIP \(!self.clipRequests.isEmpty)")
    }

    private static func loadModel(named name: String, bundle: Bundle) -> VNCoreMLModel? {
        guard let url = bundle.url(forResource: name, withExtension: "mlmodelc") else {
            Log.pipeline.notice("\(name, privacy: .public) is not bundled: that part of item detection is off")
            return nil
        }
        do {
            let configuration = MLModelConfiguration()
            configuration.computeUnits = .all // the Neural Engine when it can
            return try VNCoreMLModel(for: MLModel(contentsOf: url, configuration: configuration))
        } catch {
            Log.pipeline.error("\(name, privacy: .public) failed to load: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// The embedding as an L2-normalized Float array (the text embeddings are normalized too).
    static func normalized(_ array: MLMultiArray) -> [Float] {
        var values = (0..<array.count).map { array[$0].floatValue }
        let norm = values.reduce(0) { $0 + $1 * $1 }.squareRoot()
        if norm > 0 {
            values = values.map { $0 / norm }
        }
        return values
    }
}
