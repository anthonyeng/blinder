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
}

/// Names what is around the user, on the phone (docs/API.md → Item detection):
///
/// - **YOLO11m** (Ultralytics, Core ML, 8-bit) → the vocabulary's COCO items, with boxes
///   (models/apple-detection: mAP@.5:.95 50.0 on unseen COCO photos; Apple's YOLOv3 had 32.8);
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
    /// The last MobileCLIP and Apple Vision results: packets in between reuse them for a moment,
    /// so names and sign boxes do not blink between their runs.
    private var lastClip: (at: Date, items: [DetectionPacket.Item])?
    private static let clipReuse: TimeInterval = 0.7

    init(vocabulary: Vocabulary = .bundled, embeddings: TextEmbeddings? = .bundled, bundle: Bundle = .main) {
        self.vocabulary = vocabulary
        self.embeddings = embeddings
        self.bundle = bundle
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

    func detect(_ frame: DetectionFrame, language: AppLanguage) async -> DetectionResult {
        let started = ContinuousClock.now
        loadIfNeeded()
        let handler = VNImageRequestHandler(cvPixelBuffer: frame.buffer, orientation: .up)
        var items = yoloItems(handler)

        var ranClip = false
        if frame.runClip {
            ranClip = !clipRequests.isEmpty
            lastClip = (frame.capturedAt, slowItems(handler))
        }
        if let lastClip, frame.capturedAt.timeIntervalSince(lastClip.at) <= Self.clipReuse {
            items = Self.merged(boxed: items, slow: lastClip.items)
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

    /// Apple Vision's scene labels and signs, then MobileCLIP's focus items (about twice a second).
    private func slowItems(_ handler: VNImageRequestHandler) -> [DetectionPacket.Item] {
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
        Log.pipeline.error("Apple Vision \(what, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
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
        if embeddings != nil, let model = Self.loadModel(named: Self.clipModelName, bundle: bundle) {
            clipRequests = ClipRegions.all.map { box in
                let request = VNCoreMLRequest(model: model)
                request.imageCropAndScaleOption = .scaleFill // each region stretched to 256 x 256
                request.regionOfInterest = ClipRegions.visionRegion(for: box)
                return (box, request)
            }
        }
        Log.pipeline.info("Item detection: YOLO \(self.yoloRequest != nil), MobileCLIP \(!self.clipRequests.isEmpty)")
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
