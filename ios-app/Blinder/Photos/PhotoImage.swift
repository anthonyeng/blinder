import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A photo made ready to describe: at most `maxPixels` on its long side, the right way up, and
/// re-encoded as a JPEG from its pixels only — so EXIF (GPS position, camera, date) never leaves
/// the phone. The server accepts up to 6 MB; a 1600 px JPEG at 0.8 is usually 150–500 KB.
nonisolated struct PhotoImage: @unchecked Sendable {
    static let maxPixels = 1600
    static let quality = 0.8

    /// For the on-phone model (FastVLM) when the server can't be reached.
    let image: CGImage
    /// What is sent to POST /api/describe.
    let jpeg: Data

    /// Decodes any image the phone can read (HEIC, JPEG, PNG, GIF…). Nil when it isn't one.
    init?(data: Data, maxPixels: Int = maxPixels) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, // EXIF orientation applied
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let jpeg = Self.jpeg(image)
        else { return nil }
        self.image = image
        self.jpeg = jpeg
    }

    static func jpeg(_ image: CGImage, quality: Double = quality) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        // Only the pixels: no metadata dictionary is copied over.
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
