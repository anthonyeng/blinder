import CoreGraphics
import CoreVideo
import Foundation

/// A rectangle of whole pixels.
nonisolated struct PixelRect: Sendable, Equatable {
    var x: Int
    var y: Int
    var width: Int
    var height: Int
}

/// A copy of an image's 8-bit pixels, safe to hand from the camera queue to any other thread.
/// Camera buffers are BGRA; images loaded for the tests are RGBA — `isBGRA` says which, so a
/// camera frame is copied row by row without touching each pixel.
nonisolated struct PixelImage: Sendable {
    let width: Int
    let height: Int
    /// Four bytes per pixel, row after row, no padding.
    let bytes: [UInt8]
    let isBGRA: Bool

    init(width: Int, height: Int, bytes: [UInt8], isBGRA: Bool = false) {
        precondition(bytes.count == width * height * 4, "4 bytes per pixel")
        self.width = width
        self.height = height
        self.bytes = bytes
        self.isBGRA = isBGRA
    }

    /// One flat colour (tests).
    init(width: Int, height: Int, fill: RGB8) {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for index in stride(from: 0, to: bytes.count, by: 4) {
            bytes[index] = fill.r
            bytes[index + 1] = fill.g
            bytes[index + 2] = fill.b
        }
        self.init(width: width, height: height, bytes: bytes)
    }

    /// Red, green and blue of one pixel.
    @inline(__always)
    func rgb(_ x: Int, _ y: Int) -> RGB8 {
        let index = (y * width + x) * 4
        return isBGRA ? RGB8(bytes[index + 2], bytes[index + 1], bytes[index])
            : RGB8(bytes[index], bytes[index + 1], bytes[index + 2])
    }

    /// The pixel rectangle for a normalized rectangle (top-left origin), clamped to the image.
    func pixelRect(_ normalized: CGRect) -> PixelRect? {
        Self.pixelRect(normalized, width: width, height: height)
    }

    static func pixelRect(_ normalized: CGRect, width: Int, height: Int) -> PixelRect? {
        let clamped = normalized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !clamped.isNull, clamped.width > 0, clamped.height > 0 else { return nil }
        let x0 = Int((clamped.minX * CGFloat(width)).rounded(.down))
        let y0 = Int((clamped.minY * CGFloat(height)).rounded(.down))
        let x1 = min(width, Int((clamped.maxX * CGFloat(width)).rounded(.up)))
        let y1 = min(height, Int((clamped.maxY * CGFloat(height)).rounded(.up)))
        guard x1 > x0, y1 > y0 else { return nil }
        return PixelRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// A part of the image (normalized, top-left origin); nil when it is empty.
    func cropped(_ normalized: CGRect) -> PixelImage? {
        guard let rect = pixelRect(normalized) else { return nil }
        var out = [UInt8](repeating: 0, count: rect.width * rect.height * 4)
        for row in 0..<rect.height {
            let source = ((rect.y + row) * width + rect.x) * 4
            out.replaceSubrange(row * rect.width * 4..<(row + 1) * rect.width * 4,
                                with: bytes[source..<source + rect.width * 4])
        }
        return PixelImage(width: rect.width, height: rect.height, bytes: out, isBGRA: isBGRA)
    }

    /// Copies a BGRA camera buffer (or the `normalizedCrop` part of it) row by row.
    init?(pixelBuffer: CVPixelBuffer, normalizedCrop: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else { return nil }
        let fullWidth = CVPixelBufferGetWidth(pixelBuffer)
        let fullHeight = CVPixelBufferGetHeight(pixelBuffer)
        guard let rect = Self.pixelRect(normalizedCrop, width: fullWidth, height: fullHeight) else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let rowLength = rect.width * 4
        let bytes = [UInt8](unsafeUninitializedCapacity: rowLength * rect.height) { buffer, count in
            guard let destination = buffer.baseAddress else { return }
            for row in 0..<rect.height {
                let source = base.advanced(by: (rect.y + row) * rowBytes + rect.x * 4)
                memcpy(destination.advanced(by: row * rowLength), source, rowLength)
            }
            count = rowLength * rect.height
        }
        self.init(width: rect.width, height: rect.height, bytes: bytes, isBGRA: true)
    }

    /// Draws a Core Graphics image into sRGB RGBA bytes (tests, photos).
    init?(cgImage: CGImage) {
        let width = cgImage.width, height = cgImage.height
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        self.init(width: width, height: height, bytes: bytes)
    }
}
