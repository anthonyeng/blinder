import CoreML
import Vision

/// Finds doors in a frame with our fine-tuned YOLO model (Open Images "Door" class),
/// running through Core ML on the Neural Engine.
///
/// The model file (`DoorYOLO.mlpackage`, compiled by Xcode to `DoorYOLO.mlmodelc`) is
/// produced by `models/door-yolo` and copied into Resources. The app loads it in the background
/// (`ModelStore`, first in line); `init?(bundle:)` loads it synchronously, for the tests. Without
/// it the app still builds and runs — door warnings are then simply off.
nonisolated final class DoorDetector {
    static let modelName = "DoorYOLO"
    private let request: VNCoreMLRequest

    init?(bundle: Bundle = .main) {
        guard let url = bundle.url(forResource: Self.modelName, withExtension: "mlmodelc") else {
            Log.warnings.notice("DoorYOLO model not bundled: door warnings disabled")
            return nil
        }
        do {
            let configuration = MLModelConfiguration()
            configuration.computeUnits = .all // lets Core ML use the Neural Engine
            let model = try MLModel(contentsOf: url, configuration: configuration)
            let request = VNCoreMLRequest(model: try VNCoreMLModel(for: model))
            request.imageCropAndScaleOption = .scaleFill
            self.request = request
        } catch {
            Log.warnings.error("DoorYOLO failed to load: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// The door model the app loaded in the background (Detection/ModelStore.swift): the frame
    /// pipeline makes its detector from it once it is ready, and checks no doors until then.
    init(model: MLModel) throws {
        let request = VNCoreMLRequest(model: try VNCoreMLModel(for: model))
        request.imageCropAndScaleOption = .scaleFill
        self.request = request
    }

    /// Runs the model synchronously (called about 5 times per second by the frame pipeline).
    func detect(in pixelBuffer: CVPixelBuffer) -> [DoorAlertPolicy.Detection] {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up)
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        let observations = request.results as? [VNRecognizedObjectObservation] ?? []
        return observations.compactMap { observation in
            // Single-class model; still check the label in case a multi-class model is dropped in.
            guard let label = observation.labels.first,
                  label.identifier.lowercased().contains("door") || observation.labels.count == 1
            else { return nil }
            return DoorAlertPolicy.Detection(
                confidence: Double(label.confidence),
                box: Self.topLeft(observation.boundingBox)
            )
        }
    }

    /// Vision boxes have their origin at the bottom-left; the rest of Blinder uses top-left.
    static func topLeft(_ box: CGRect) -> CGRect {
        CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
    }
}
