#if DEBUG
import CoreImage
import CoreML
import UIKit

/// DEBUG only: measures Depth Anything on the phone itself, before anyone turns `feature.depth` on.
/// Launch with the argument `-depthBenchmark` (e.g. `xcrun devicectl device process launch --console
/// --terminate-existing --device <iPhone> <bundle id> -- -depthBenchmark`): the app's demo photo, made into a 1080x1920 frame,
/// goes through the very code the pipeline uses, 10 warm-up runs then 50 timed ones, for the Neural
/// Engine (what the app uses) and for CPU + GPU + Neural Engine. Lines start with "DEPTH-BENCH" on
/// standard output (what `--console` shows) and in the log.
enum DepthBenchmark {
    static let argument = "-depthBenchmark"

    static func runIfAsked() {
        guard ProcessInfo.processInfo.arguments.contains(argument) else { return }
        Task.detached(priority: .utility) { await run() }
    }

    static func run(warmup: Int = 10, runs: Int = 50) async {
        guard let frame = demoFrame() else {
            report("DemoScene.jpg missing: nothing to measure")
            return
        }
        report("start: \(ProcessInfo.processInfo.thermalState.apiName), low power \(ProcessInfo.processInfo.isLowPowerModeEnabled)")
        for (name, units) in [("cpuAndNeuralEngine", MLComputeUnits.cpuAndNeuralEngine), ("all", MLComputeUnits.all)] {
            let estimator = DepthEstimator(computeUnits: units)
            guard let loadMs = await estimator.loadNow() else {
                report("\(name): the model did not load")
                continue
            }
            var model: [Double] = []
            var total: [Double] = []
            for index in 0..<(warmup + runs) {
                guard let timing = await estimator.timedRun(frame) else { break }
                if index >= warmup {
                    model.append(timing.model)
                    total.append(timing.total)
                }
            }
            report("\(name): load \(Int(loadMs)) ms; model \(summary(model)); with letterbox + read-out \(summary(total))")
        }
        report("done: \(ProcessInfo.processInfo.thermalState.apiName)")
    }

    private static func summary(_ values: [Double]) -> String {
        guard !values.isEmpty else { return "no runs" }
        let sorted = values.sorted()
        let mean = values.reduce(0, +) / Double(values.count)
        let p90 = sorted[Int(Double(sorted.count - 1) * 0.9)]
        return String(format: "mean %.1f ms, median %.1f ms, p90 %.1f ms (%ld runs)", mean, sorted[sorted.count / 2], p90, values.count)
    }

    private static func report(_ line: String) {
        print("DEPTH-BENCH \(line)")
        Log.pipeline.notice("DEPTH-BENCH \(line, privacy: .public)")
    }

    /// The bundled demo photo as the pipeline's portrait 1080x1920 BGRA frame (aspect fill).
    private static func demoFrame() -> SharpFrame? {
        guard let url = Bundle.main.url(forResource: "DemoScene", withExtension: "jpg"), let image = CIImage(contentsOf: url)
        else { return nil }
        let size = CGSize(width: 1080, height: 1920)
        let scale = max(size.width / image.extent.width, size.height / image.extent.height)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let fitted = scaled.transformed(by: CGAffineTransform(translationX: (size.width - scaled.extent.width) / 2,
                                                              y: (size.height - scaled.extent.height) / 2))
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()] as CFDictionary
        CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA, attributes, &buffer)
        guard let buffer else { return nil }
        CIContext().render(fitted, to: buffer, bounds: CGRect(origin: .zero, size: size), colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return SharpFrame(buffer: buffer, sharpness: 0, brightness: 0)
    }
}

extension DepthEstimator {
    /// Loads the model now, on this actor's queue; the milliseconds it took (nil: not loaded).
    func loadNow() -> Double? {
        let started = ContinuousClock.now
        loadModel()
        return readyOrLoad() ? Double((ContinuousClock.now - started) / .microseconds(1)) / 1000 : nil
    }

    /// One run on a frame: the model alone, and letterbox + model + reading the map out.
    func timedRun(_ frame: SharpFrame) -> (model: Double, total: Double)? {
        let started = ContinuousClock.now
        guard let model, let input = letterboxed(frame.buffer) else { return nil }
        let modelStart = ContinuousClock.now
        guard let output = try? model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: input)])),
              let depth = output.featureValue(for: "depth")?.imageBufferValue
        else { return nil }
        let modelMs = Double((ContinuousClock.now - modelStart) / .microseconds(1)) / 1000
        _ = Self.map(from: depth, contentRect: .zero)
        return (modelMs, Double((ContinuousClock.now - started) / .microseconds(1)) / 1000)
    }
}
#endif
