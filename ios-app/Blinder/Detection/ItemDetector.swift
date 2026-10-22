import CoreML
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
/// - Apple's **YOLOv3** (Core ML, 8-bit) → the vocabulary's COCO items, with boxes;
/// - Apple's **MobileCLIP-S0** image encoder on the whole frame and a 3x3 grid → the current
///   focus items, matched against the precomputed text embeddings (`ClipMatcher`).
///
/// Runs on its own utility queue, so the camera pipeline never waits for it: the pipeline hands
/// it a frame only when the previous one is done. The models load on the first frame. Both
/// models come from models/apple-detection; without them the detector simply returns nothing.
actor ItemDetector {
    nonisolated let queue = DispatchSerialQueue(label: "edu.blinder.items", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    static let yoloModelName = "YOLOv3"
    static let clipModelName = "MobileCLIPImage"
    static let minimumConfidence: Float = 0.4

    private let vocabulary: Vocabulary
    private let embeddings: TextEmbeddings?
    private let bundle: Bundle
    private let matcher = ClipMatcher()
    private var loaded = false
    private var yoloRequest: VNCoreMLRequest?
    private var clipRequests: [(box: CGRect?, request: VNCoreMLRequest)] = []
    private var focus: [String]
    /// The last MobileCLIP matches: packets in between reuse them for a moment, so the boxes on
    /// the dashboard do not blink between MobileCLIP runs.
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

    func detect(_ frame: DetectionFrame, language: AppLanguage) -> DetectionResult {
        let started = ContinuousClock.now
        loadIfNeeded()
        let handler = VNImageRequestHandler(cvPixelBuffer: frame.buffer, orientation: .up)
        var items = yoloItems(handler)

        var ranClip = false
        if frame.runClip, !clipRequests.isEmpty {
            ranClip = true
            lastClip = (frame.capturedAt, clipItems(handler))
        }
        if let lastClip, frame.capturedAt.timeIntervalSince(lastClip.at) <= Self.clipReuse {
            items += lastClip.items
        }

        let size = CGSize(width: CVPixelBufferGetWidth(frame.buffer), height: CVPixelBufferGetHeight(frame.buffer))
        return DetectionResult(
            packet: DetectionPacket(capturedAt: frame.capturedAt, language: language, items: items),
            frameSize: size,
            ranClip: ranClip,
            milliseconds: (ContinuousClock.now - started) / .milliseconds(1)
        )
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

    private func clipItems(_ handler: VNImageRequestHandler) -> [DetectionPacket.Item] {
        guard let embeddings, (try? handler.perform(clipRequests.map(\.request))) != nil else { return [] }
        let regions: [(box: CGRect?, embedding: [Float])] = clipRequests.compactMap { region in
            guard let observation = region.request.results?.first as? VNCoreMLFeatureValueObservation,
                  let array = observation.featureValue.multiArrayValue
            else { return nil }
            return (region.box, Self.normalized(array))
        }
        return matcher.matches(regions: regions, focus: focus, embeddings: embeddings).map { match in
            DetectionPacket.Item(id: match.id, conf: Double(match.probability), box: match.box, src: .clip)
        }
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        if let model = Self.loadModel(named: Self.yoloModelName, bundle: bundle) {
            // Apple's YOLOv3 takes its thresholds as optional inputs; Vision passes them along.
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
