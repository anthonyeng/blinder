import CoreImage
import CoreML
import os
import Synchronization

/// What one depth run found (Depth/): the warnings to give and how long it took.
nonisolated struct DepthReading: Sendable, Equatable {
    let warnings: [DepthWarning]
    /// Metres to the detected things in the same frame, when a known-size thing gave the scale.
    let distances: [ItemDistance]
    let milliseconds: Double
    /// The packet the distances belong to (its capture time, ms).
    let packetTime: Int64

    struct ItemDistance: Sendable, Equatable {
        let id: String
        let box: CGRect
        let metres: Double
    }

    /// The measured distance to a packet item (same id and box), if any.
    func metres(to item: DetectionPacket.Item) -> Double? {
        distances.first { $0.id == item.id && $0.box == item.box }?.metres
    }
}

/// Apple's Core ML Depth Anything V2 Small (8-bit palettized, models/apple-detection/depth_anything.py:
/// 18.5 ms per frame on the M5 Mac's Neural Engine) on the slow frames, about twice a second, on its own
/// queue. Relative depth only: `DepthScale` turns it into metres with the things of known size in the
/// same frame, `DepthHazardPolicy` decides the head-height and step-down warnings.
///
/// The model loads the first time the switch is on (`feature.depth`, off by default), in the
/// background; until it is ready the pipeline just skips depth. The heat ladder turns depth off first
/// (FramePipeline: only while the phone is cool, never in Low Power Mode).
actor DepthEstimator {
    nonisolated let queue = DispatchSerialQueue(label: "edu.blinder.depth", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    static let modelName = "DepthAnything"
    /// The model's fixed input (landscape): the portrait frame is letterboxed into it.
    static let inputSize = CGSize(width: 518, height: 392)

    nonisolated private enum Load { case idle, loading, ready, failed }
    private let state = Mutex(Load.idle)
    private(set) var model: MLModel?
    private var pool: CVPixelBufferPool?
    /// Made on the first depth run: nothing is allocated while `feature.depth` stays off.
    private lazy var context = CIContext(options: [.cacheIntermediates: false])
    private var policy = DepthHazardPolicy()
    private let bundle: Bundle
    private let computeUnits: MLComputeUnits

    /// `.cpuAndNeuralEngine` keeps the GPU for the live video's filters and face blur.
    init(bundle: Bundle = .main, computeUnits: MLComputeUnits = .cpuAndNeuralEngine) {
        self.bundle = bundle
        self.computeUnits = computeUnits
    }

    /// Ready to run; otherwise starts loading the model once (in the background) and says no.
    nonisolated func readyOrLoad() -> Bool {
        let start = state.withLock { load -> Bool in
            guard load == .idle else { return false }
            load = .loading
            return true
        }
        if start { Task { await self.loadModel() } }
        return state.withLock { $0 == .ready }
    }

    func loadModel() {
        guard let url = bundle.url(forResource: Self.modelName, withExtension: "mlmodelc") else {
            Log.pipeline.notice("DepthAnything is not bundled: depth warnings are off")
            state.withLock { $0 = .failed }
            return
        }
        let started = ContinuousClock.now
        do {
            let configuration = MLModelConfiguration()
            configuration.computeUnits = computeUnits
            model = try MLModel(contentsOf: url, configuration: configuration)
            state.withLock { $0 = .ready }
            Log.pipeline.info("DepthAnything loaded in \((ContinuousClock.now - started) / .milliseconds(1)) ms")
            LaunchTimeline.modelReady(Self.modelName, loadMilliseconds: Int((ContinuousClock.now - started) / .milliseconds(1)))
        } catch {
            state.withLock { $0 = .failed }
            Log.pipeline.error("DepthAnything failed to load: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Depth for one slow frame, the scale from its known-size boxes, and the warnings.
    func analyse(_ frame: DetectionFrame, items: [DetectionPacket.Item], packetTime: Int64, // swiftlint:disable:this function_parameter_count
                 attitude: CameraAttitude?,
                 optics: CameraOptics, at time: Double) -> DepthReading? {
        let started = ContinuousClock.now
        guard let map = depthMap(frame.buffer) else { return nil }
        let scale = DepthScale.fit(DepthScale.references(items, map: map, optics: optics))
        let warnings = policy.update(map: map, items: items, attitude: attitude, optics: optics, scale: scale, at: time)
        let distances: [DepthReading.ItemDistance] = scale.map { scale in
            items.compactMap { item in
                guard let box = item.box, let depth = map.quantile(0.5, in: box.insetBy(dx: box.width / 4, dy: box.height / 4)),
                      let metres = scale.metres(Double(depth)) else { return nil }
                return DepthReading.ItemDistance(id: item.id, box: box, metres: metres)
            }
        } ?? []
        return DepthReading(warnings: warnings, distances: distances,
                            milliseconds: Double((ContinuousClock.now - started) / .microseconds(1)) / 1000, packetTime: packetTime)
    }

    /// The model's output for a frame (nil when the model is not loaded or fails).
    func depthMap(_ buffer: CVPixelBuffer) -> DepthMap? {
        guard let model, let input = letterboxed(buffer) else { return nil }
        do {
            let output = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: input)]))
            guard let depth = output.featureValue(for: "depth")?.imageBufferValue else { return nil }
            return Self.map(from: depth, contentRect: CGRect(origin: .zero, size: Self.inputSize)) // stretched: the whole grid
        } catch {
            Log.pipeline.error("Depth failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// The portrait frame stretched to the whole landscape input. Measured against the model's own
    /// upright view of the same strip on 7 landscape photos (depth_anything.py `padding`): stretched
    /// abs-rel 0.166 / r 0.989, black bars 0.210 / 0.982, edge pixels 0.579 / 0.948; black bars also read
    /// as a near wall and squeeze the frame's 0…1 range.
    func letterboxed(_ buffer: CVPixelBuffer) -> CVPixelBuffer? {
        let size = Self.inputSize
        if pool == nil {
            let attributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            ]
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &pool)
        }
        guard let pool else { return nil }
        var output: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &output)
        guard let output else { return nil }
        let frame = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        let image = CIImage(cvPixelBuffer: buffer)
            .transformed(by: CGAffineTransform(scaleX: size.width / frame.width, y: size.height / frame.height))
        context.render(image, to: output, bounds: CGRect(origin: .zero, size: size), colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return output
    }

    /// The model's Float16 grayscale image as a `DepthMap`.
    static func map(from buffer: CVPixelBuffer, contentRect: CGRect) -> DepthMap? {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent16Half else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        var values = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            let row = base.advanced(by: y * rowBytes).assumingMemoryBound(to: Float16.self)
            for x in 0..<width { values[y * width + x] = Float(row[x]) }
        }
        return DepthMap(width: width, height: height, values: values, contentRect: contentRect)
    }
}
