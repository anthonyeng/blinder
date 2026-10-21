import CoreVideo
import Metal
import XCTest
@testable import Blinder

/// The GPU kernels on synthetic images whose answers we know.
/// (The simulator runs the Metal 3 path; the Metal 4 path needs a real iPhone.)
final class MetalQuickFilterTests: XCTestCase {
    private func makeFilter() throws -> MetalQuickFilter {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
        return try XCTUnwrap(MetalQuickFilter(), "QuickFilter.metal should compile into the app")
    }

    func testFlatGreyImageHasNoEdgesAndKnownBrightness() throws {
        let filter = try makeFilter()
        let texture = try makeTexture(width: 320, height: 180, filter: filter) { _, _ in 128 }
        let scores = try XCTUnwrap(filter.analyze(texture: texture))
        XCTAssertEqual(scores.sharpness, 0, accuracy: 0.5)
        XCTAssertEqual(scores.brightness, 128.0 / 255.0, accuracy: 0.01)
        XCTAssertEqual(scores.novelty, 1, "no reference frame yet")
    }

    func testCheckerboardIsSharpAndItsBlurIsNot() throws {
        let filter = try makeFilter()
        let sharp = try makeTexture(width: 320, height: 180, filter: filter) { x, y in (x / 4 + y / 4).isMultiple(of: 2) ? 255 : 0 }
        // A smooth ramp: same brightness range, almost no second derivative.
        let soft = try makeTexture(width: 320, height: 180, filter: filter) { x, _ in UInt8(x * 255 / 319) }
        let sharpScore = try XCTUnwrap(filter.analyze(texture: sharp)).sharpness
        let softScore = try XCTUnwrap(filter.analyze(texture: soft)).sharpness
        XCTAssertGreaterThan(sharpScore, 10_000)
        XCTAssertLessThan(softScore, 40, "below the KeepPolicy blur threshold")
    }

    func testNoveltyComparesWithTheLastKeptFrame() throws {
        let filter = try makeFilter()
        let first = try makeTexture(width: 320, height: 180, filter: filter) { x, _ in x < 160 ? 40 : 200 }
        let same = try makeTexture(width: 320, height: 180, filter: filter) { x, _ in x < 160 ? 40 : 200 }
        let different = try makeTexture(width: 320, height: 180, filter: filter) { x, _ in x < 160 ? 200 : 40 }

        _ = filter.analyze(texture: first)
        filter.markKept()
        let repeatScore = try XCTUnwrap(filter.analyze(texture: same)).novelty
        let newScore = try XCTUnwrap(filter.analyze(texture: different)).novelty
        XCTAssertLessThan(repeatScore, 0.01)
        XCTAssertGreaterThan(newScore, 0.5) // half the image changed by 160/255
    }

    func testCameraSizedPixelBufferPath() throws {
        let filter = try makeFilter()
        let buffer = try makePixelBuffer(width: 720, height: 1280, grey: 64)
        let scores = try XCTUnwrap(filter.analyze(buffer))
        XCTAssertEqual(scores.brightness, 64.0 / 255.0, accuracy: 0.01)
        XCTAssertEqual(scores.sharpness, 0, accuracy: 0.5)
    }

    func testReportsWhichMetalAPIRuns() throws {
        let filter = try makeFilter()
        #if targetEnvironment(simulator)
        XCTAssertEqual(filter.apiName, "Metal 3")
        #else
        XCTAssertEqual(filter.apiName, filter.device.supportsFamily(.metal4) ? "Metal 4" : "Metal 3")
        #endif
    }

    // MARK: - Synthetic images

    private func makeTexture(width: Int, height: Int, filter: MetalQuickFilter,
                             grey: (Int, Int) -> UInt8) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width,
                                                                  height: height, mipmapped: false)
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        let texture = try XCTUnwrap(filter.device.makeTexture(descriptor: descriptor))
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let value = grey(x, y)
                let index = (y * width + x) * 4
                pixels[index] = value
                pixels[index + 1] = value
                pixels[index + 2] = value
            }
        }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                        withBytes: pixels, bytesPerRow: width * 4)
        return texture
    }

    private func makePixelBuffer(width: Int, height: Int, grey: UInt8) throws -> CVPixelBuffer {
        let attributes: [String: Any] = [
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                            attributes as CFDictionary, &buffer)
        let pixelBuffer = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixelBuffer))
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        for row in 0..<height {
            let line = base.advanced(by: row * bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for column in 0..<width {
                line[column * 4] = grey
                line[column * 4 + 1] = grey
                line[column * 4 + 2] = grey
                line[column * 4 + 3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
        return pixelBuffer
    }
}
