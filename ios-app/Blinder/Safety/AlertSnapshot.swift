import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The picture sent with a danger alert: the frame pipeline's latest processed frame (faces were
/// blurred before it was kept), scaled down to about 720 px tall, JPEG quality 0.6. A 720 × 405
/// portrait frame comes to about 30–80 KB, far below the server's 600 KB limit.
nonisolated enum AlertSnapshot {
    static let maxHeight = 720
    static let quality = 0.6
    static let maxBytes = 600 * 1024

    /// Base64 JPEG for `snapshot_jpeg`, or nil if the image cannot be encoded small enough.
    static func base64JPEG(from image: CGImage) -> String? {
        for quality in [quality, 0.4, 0.25] {
            guard let jpeg = jpeg(from: image, quality: quality) else { return nil }
            let base64 = jpeg.base64EncodedString()
            if base64.utf8.count <= maxBytes { return base64 }
        }
        return nil
    }

    /// Scaled so the longer side is at most 720 px (the height, for the phone's portrait frames).
    static func jpeg(from image: CGImage, quality: Double = quality) -> Data? {
        let scale = min(1, Double(maxHeight) / Double(max(image.width, image.height)))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = context.makeImage() else { return nil }

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, scaled, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
