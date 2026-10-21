import CoreImage
import CoreImage.CIFilterBuiltins
import Vision

/// Hard rule 4: no face recognition, ever. Faces are blurred on the phone before a frame
/// leaves it.
///
/// - Detection only: `VNDetectFaceRectanglesRequest` returns *where* faces are, nothing about
///   who they are. No landmarks, no face prints, no identity of any kind.
/// - Each face rectangle is padded and replaced by a heavy pixellate + blur.
/// - Fail closed: if detection fails, the caller drops the frame instead of sending it.
nonisolated struct FaceBlurrer: Sendable {
    enum Failure: Error {
        case detectionFailed(String)
    }

    /// Extra margin around each detected face (fraction of its size), so hair, ears and
    /// partly detected faces are covered too.
    var padding: Double = 0.35

    /// Returns face rectangles in Core Image coordinates (pixels, origin bottom-left).
    func detectFaces(in pixelBuffer: CVPixelBuffer) throws -> [CGRect] {
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up)
        do {
            try handler.perform([request])
        } catch {
            throw Failure.detectionFailed(error.localizedDescription)
        }
        let width = Double(CVPixelBufferGetWidth(pixelBuffer))
        let height = Double(CVPixelBufferGetHeight(pixelBuffer))
        // Vision's normalized boxes also use a bottom-left origin, like Core Image.
        return (request.results ?? []).map { face in
            Self.padded(face.boundingBox, by: padding, imageWidth: width, imageHeight: height)
        }
    }

    /// Hides every face region in `image`.
    func blur(_ faces: [CGRect], in image: CIImage) -> CIImage {
        guard !faces.isEmpty else { return image }
        let extent = image.extent

        // A fully obscured copy of the frame: big pixel blocks, then blurred. The block size
        // follows the largest face, so a face close to the camera is never more than ~6 blocks
        // wide (the server's second pass uses the same 6-block rule).
        let strength = Self.strength(for: faces, in: extent)
        let pixellate = CIFilter.pixellate()
        pixellate.inputImage = image.clampedToExtent()
        pixellate.scale = Float(strength.blockSize)
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = pixellate.outputImage
        blur.radius = Float(strength.blurRadius)
        guard let obscured = blur.outputImage?.cropped(to: extent) else { return image }

        // White where faces are, black elsewhere: the mask that picks the obscured copy.
        var mask = CIImage(color: .black).cropped(to: extent)
        for face in faces {
            mask = CIImage(color: .white).cropped(to: face).composited(over: mask)
        }

        let blend = CIFilter.blendWithMask()
        blend.inputImage = obscured
        blend.backgroundImage = image
        blend.maskImage = mask.cropped(to: extent)
        return blend.outputImage?.cropped(to: extent) ?? image
    }

    /// Pixel-block size and blur radius for these faces: at least 1/24 of the frame (small,
    /// far faces) and at least 1/6 of the largest face (close faces), blur = half a block.
    static func strength(for faces: [CGRect], in extent: CGRect) -> (blockSize: Double, blurRadius: Double) {
        let largestFace = faces.map { max($0.width, $0.height) }.max() ?? 0
        let blockSize = max(max(extent.width, extent.height) / 24, largestFace / 6)
        return (blockSize, max(18, blockSize / 2))
    }

    /// Normalized Vision box → padded pixel rectangle, clipped to the image.
    static func padded(_ box: CGRect, by padding: Double, imageWidth: Double, imageHeight: Double) -> CGRect {
        let rect = CGRect(x: box.minX * imageWidth, y: box.minY * imageHeight,
                          width: box.width * imageWidth, height: box.height * imageHeight)
        let grown = rect.insetBy(dx: -rect.width * padding, dy: -rect.height * padding)
        return grown.intersection(CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight))
    }
}
