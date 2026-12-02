import CoreGraphics
import CoreVideo
import Foundation
import ImageIO

/// Loading test photos the way the camera would hand them over.
enum Images {
    /// The photo upright (EXIF orientation applied), its long side at most `maxSide` pixels (the app's
    /// camera frames are 1080 × 1920).
    static func load(_ url: URL, maxSide: Int = 1920) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// EXIF of the original file (ISO, shutter, f-number).
    static func exif(_ url: URL) -> [String: Any]? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else { return nil }
        return properties[kCGImagePropertyExifDictionary as String] as? [String: Any]
    }

    /// A BGRA pixel buffer, like the camera's (kCVPixelFormatType_32BGRA).
    static func pixelBuffer(_ image: CGImage) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [kCVPixelBufferCGImageCompatibilityKey: true,
                                           kCVPixelBufferCGBitmapContextCompatibilityKey: true,
                                           kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]]
        guard CVPixelBufferCreate(kCFAllocatorDefault, image.width, image.height, kCVPixelFormatType_32BGRA,
                                  attributes as CFDictionary, &buffer) == kCVReturnSuccess, let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return buffer
    }

    /// Mean luma 0…1 (the Metal brightness score's scale).
    static func meanLuma(_ image: PixelImage) -> Double {
        var total = 0.0, count = 0
        let step = max(1, min(image.width, image.height) / 60)
        for y in stride(from: 0, to: image.height, by: step) {
            for x in stride(from: 0, to: image.width, by: step) {
                total += ColorScience.luma(image.rgb(x, y))
                count += 1
            }
        }
        return count > 0 ? total / Double(count) : 0
    }
}

/// One entry of the image manifests written while collecting the media.
struct ManifestEntry: Decodable {
    let file: String
    let feature: String
    let source: String?
    let licence: String?
    let label: [String: JSONValue]
    let notes: String?
}

/// Enough of JSON to read the labels.
enum JSONValue: Decodable {
    case string(String), number(Double), bool(Bool), array([JSONValue]), object([String: JSONValue]), null

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else { self = .object(try container.decode([String: JSONValue].self)) }
    }

    var string: String? { if case let .string(value) = self { value } else { nil } }
    var number: Double? { if case let .number(value) = self { value } else { nil } }
    var bool: Bool? { if case let .bool(value) = self { value } else { nil } }
    var strings: [String] { if case let .array(values) = self { values.compactMap(\.string) } else { [] } }
    var numbers: [Double] { if case let .array(values) = self { values.compactMap(\.number) } else { [] } }
}

enum Manifest {
    static func entries(_ media: URL, feature: String) -> [ManifestEntry] {
        let dir = media.appendingPathComponent("images")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return files.filter { $0.hasPrefix("manifest") && $0.hasSuffix(".json") }.sorted().flatMap { name -> [ManifestEntry] in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)) else { return [] }
            do {
                return try JSONDecoder().decode([ManifestEntry].self, from: data).filter { $0.feature == feature }
            } catch {
                print("manifest \(name): \(error)")
                return []
            }
        }
    }

    static func url(_ media: URL, _ entry: ManifestEntry) -> URL {
        media.appendingPathComponent("images").appendingPathComponent(entry.file)
    }
}

/// Markdown table cell text.
func cell(_ text: String, max: Int = 90) -> String {
    let flat = text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "|", with: "/")
    return flat.count > max ? String(flat.prefix(max)) + "…" : flat
}
