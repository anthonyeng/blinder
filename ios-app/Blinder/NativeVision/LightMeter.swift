import CoreMedia
import CoreVideo
import Foundation
import ImageIO

/// How the camera exposed a frame, from the frame's own EXIF attachment.
nonisolated struct CameraExposure: Sendable, Equatable {
    var iso: Double
    /// Shutter time in seconds.
    var seconds: Double
    var fNumber: Double
    /// The camera's own APEX brightness estimate, when it gives one.
    var brightnessValue: Double?

    /// Exposure value at ISO 100: log2(N² / t) − log2(ISO / 100). Higher = a brighter scene.
    var ev100: Double? {
        guard iso > 0, seconds > 0, fNumber > 0 else { return nil }
        return log2(fNumber * fNumber / seconds) - log2(iso / 100)
    }

    /// Reads ISOSpeedRatings, ExposureTime, FNumber and BrightnessValue from an EXIF dictionary.
    init?(exif: [String: Any]) {
        let isoValue = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first?.doubleValue
            ?? (exif[kCGImagePropertyExifISOSpeedRatings as String] as? NSNumber)?.doubleValue
        guard let isoValue,
              let seconds = (exif[kCGImagePropertyExifExposureTime as String] as? NSNumber)?.doubleValue,
              let fNumber = (exif[kCGImagePropertyExifFNumber as String] as? NSNumber)?.doubleValue
        else { return nil }
        self.init(iso: isoValue, seconds: seconds, fNumber: fNumber,
                  brightnessValue: (exif[kCGImagePropertyExifBrightnessValue as String] as? NSNumber)?.doubleValue)
    }

    init(iso: Double, seconds: Double, fNumber: Double, brightnessValue: Double? = nil) {
        self.iso = iso
        self.seconds = seconds
        self.fNumber = fNumber
        self.brightnessValue = brightnessValue
    }
}

/// One light measurement from a raw camera frame (before any brightening).
nonisolated struct LightSample: Sendable, Equatable {
    var exposure: CameraExposure?
    /// Mean luma of the frame, 0 … 1 (gamma-encoded, what the picture looks like).
    var meanLuma: Double
    /// Mean luma of the middle square (where the camera points): the light detector's input.
    var centreLuma: Double
    /// Share of near-white (clipped) samples in the left, middle and right thirds of the frame.
    var clippedShare: [Double]
    /// Host-clock seconds of the frame.
    var at: Double
}

/// "Are the lights on?": scene brightness from the camera's exposure and the picture's luminance.
///
/// The camera's auto exposure brings every scene to about the same picture brightness, so the picture
/// alone cannot tell a dim room from a bright one; the exposure it needed can. With f-number N, shutter t
/// and ISO S, EV₁₀₀ = log₂(N²/t) − log₂(S/100); when the camera runs out of exposure (the 1/60 s cap,
/// maximum ISO) the picture gets darker, so the mean luminance corrects it:
/// scene EV = EV₁₀₀ + log₂(linear mean / 0.18). Roughly, lux ≈ 2.5 × 2^EV: EV 5.5 ≈ 110 lux, EV 1.5 ≈ 7 lux.
nonisolated enum LightMeter {
    enum Level: Sendable, Equatable {
        case bright, dim, dark, veryDark
    }

    enum Side: Sendable, Equatable {
        case left, ahead, right
    }

    struct Reading: Sendable, Equatable {
        let level: Level?
        let brightLight: Side?
        let sceneEV: Double?
    }

    /// At or above: "bright" (≈ 110 lux, a lit room). Below `darkEV` (≈ 7 lux): "dark".
    /// Checked on 25 real photos' EXIF (tools/native-eval, 2026-12-02): every lit room and street was ≥ EV 6.3 and
    /// every dim or dark scene ≤ 4.5, so 5.5 stays; restaurants and corridors with their lamps on measured EV 1.6–4.4,
    /// so "dark" ("the lights seem to be off") starts at 1.5, not 2.5 (dim 4/8 → 6/8 right, dark unchanged 7/8).
    static let brightEV = 5.5
    static let darkEV = 1.5
    /// Below this with a nearly black picture: "very dark, or the camera is covered".
    static let veryDarkEV = 0.5
    /// A third of the frame holds a bright light when ≥ 2 % of it is clipped white and it has at
    /// least twice as much as the other thirds.
    static let brightLightShare = 0.02

    /// The scene's brightness in EV at ISO 100 (nil without exposure data).
    static func sceneEV(_ sample: LightSample) -> Double? {
        ev(sample.exposure, luma: sample.meanLuma)
    }

    /// The brightness where the camera points (the middle square): what the light detector plays.
    static func pointEV(_ sample: LightSample) -> Double? {
        ev(sample.exposure, luma: sample.centreLuma)
    }

    static func ev(_ exposure: CameraExposure?, luma: Double) -> Double? {
        guard let base = exposure?.ev100 else { return nil }
        let linear = max(ColorScience.linear(min(max(luma, 0), 1)), 0.001)
        return base + log2(linear / 0.18)
    }

    static func reading(_ sample: LightSample) -> Reading {
        let ev = sceneEV(sample)
        var level: Level?
        if let ev {
            if ev < veryDarkEV, sample.meanLuma < 0.08 {
                level = .veryDark
            } else if ev < darkEV {
                level = .dark
            } else if ev < brightEV {
                level = .dim
            } else {
                level = .bright
            }
        } else if sample.meanLuma < 0.03 {
            level = .veryDark // no exposure data, but the picture is black
        }
        return Reading(level: level, brightLight: brightSide(sample.clippedShare), sceneEV: ev)
    }

    static func brightSide(_ shares: [Double]) -> Side? {
        guard shares.count == 3, let maximum = shares.max(), maximum >= brightLightShare,
              let index = shares.firstIndex(of: maximum)
        else { return nil }
        let others = shares.enumerated().filter { $0.offset != index }.map(\.element)
        guard others.allSatisfy({ $0 * 2 <= maximum }) else { return nil }
        return [Side.left, .ahead, .right][index]
    }

    /// The spoken answer: the level, then where a bright light is.
    static func sentence(_ reading: Reading, language: AppLanguage) -> String {
        var parts: [String] = []
        switch reading.level {
        case .bright: parts.append(NativeVisionText.text(.roomBright, language))
        case .dim: parts.append(NativeVisionText.text(.roomDim, language))
        case .dark: parts.append(NativeVisionText.text(.roomDark, language))
        case .veryDark: parts.append(NativeVisionText.text(.veryDark, language))
        case nil: parts.append(NativeVisionText.text(.lightUnknown, language))
        }
        switch reading.brightLight {
        case .left: parts.append(NativeVisionText.text(.lightLeft, language))
        case .ahead: parts.append(NativeVisionText.text(.lightAhead, language))
        case .right: parts.append(NativeVisionText.text(.lightRight, language))
        case nil: break
        }
        return parts.joined(separator: " ")
    }

    // MARK: - Measuring a camera frame

    /// Measures a raw BGRA camera frame: every 12th pixel in both directions (about 14,000 samples at
    /// 1080x1920), plus the EXIF exposure attached to the sample buffer.
    static func sample(_ sampleBuffer: CMSampleBuffer, pixelBuffer: CVPixelBuffer, at time: Double) -> LightSample? {
        let exif = CMGetAttachment(sampleBuffer, key: kCGImagePropertyExifDictionary, attachmentModeOut: nil)
            as? [String: Any]
        return sample(pixelBuffer: pixelBuffer, exposure: exif.flatMap(CameraExposure.init(exif:)), at: time)
    }

    static func sample(pixelBuffer: CVPixelBuffer, exposure: CameraExposure?, at time: Double) -> LightSample? {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(pixelBuffer)
        return measure(width: width, height: height, exposure: exposure, at: time) { x, y in
            let pixel = base + y * rowBytes + x * 4
            return RGB8(pixel[2], pixel[1], pixel[0])
        }
    }

    /// The same measurement on a `PixelImage` (tests).
    static func sample(_ image: PixelImage, exposure: CameraExposure?, at time: Double = 0) -> LightSample {
        measure(width: image.width, height: image.height, exposure: exposure, at: time) { x, y in image.rgb(x, y) }
    }

    private static func measure(width: Int, height: Int, exposure: CameraExposure?, at time: Double,
                                pixel: (Int, Int) -> RGB8) -> LightSample {
        let step = max(1, min(width, height) / 90)
        var total = 0.0, count = 0
        var centre = 0.0, centreCount = 0
        var clipped = [0, 0, 0], thirds = [0, 0, 0]
        let centreX = (width * 7 / 20)..<(width * 13 / 20)
        let centreY = (height / 2 - width * 3 / 20)..<(height / 2 + width * 3 / 20)
        for y in stride(from: step / 2, to: height, by: step) {
            for x in stride(from: step / 2, to: width, by: step) {
                let luma = ColorScience.luma(pixel(x, y))
                total += luma
                count += 1
                let third = min(2, x * 3 / max(width, 1))
                thirds[third] += 1
                if luma >= 0.96 { clipped[third] += 1 }
                if centreX.contains(x), centreY.contains(y) {
                    centre += luma
                    centreCount += 1
                }
            }
        }
        let shares = (0..<3).map { thirds[$0] > 0 ? Double(clipped[$0]) / Double(thirds[$0]) : 0 }
        return LightSample(exposure: exposure, meanLuma: count > 0 ? total / Double(count) : 0,
                           centreLuma: centreCount > 0 ? centre / Double(centreCount) : 0,
                           clippedShare: shares, at: time)
    }
}
