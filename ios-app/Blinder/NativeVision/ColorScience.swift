import Foundation

/// A colour in CIELAB (D65 white): `l` is lightness 0 (black) … 100 (white), `a` green (−) … red (+),
/// `b` blue (−) … yellow (+). Distances in Lab follow what people see much better than in RGB, which is
/// why the colour clustering and the colour names work here.
nonisolated struct Lab: Sendable, Equatable {
    var l: Double
    var a: Double
    var b: Double

    /// How colourful (0 = grey).
    var chroma: Double { (a * a + b * b).squareRoot() }

    /// Hue angle in degrees, 0 ..< 360 (red ≈ 40, yellow ≈ 100, green ≈ 135, blue ≈ 300).
    var hue: Double {
        let degrees = atan2(b, a) * 180 / .pi
        return degrees < 0 ? degrees + 360 : degrees
    }

    /// CIE76 colour difference (ΔE*ab): about 2.3 is "just noticeable".
    func distance(to other: Lab) -> Double {
        let dl = l - other.l, da = a - other.a, db = b - other.b
        return (dl * dl + da * da + db * db).squareRoot()
    }
}

/// An 8-bit sRGB pixel.
nonisolated struct RGB8: Sendable, Equatable {
    var r: UInt8
    var g: UInt8
    var b: UInt8

    init(_ r: UInt8, _ g: UInt8, _ b: UInt8) {
        self.r = r
        self.g = g
        self.b = b
    }

    /// 0xRRGGBB
    init(hex: Int) {
        self.init(UInt8((hex >> 16) & 0xFF), UInt8((hex >> 8) & 0xFF), UInt8(hex & 0xFF))
    }
}

/// Hue in degrees (0 ..< 360), saturation and value (0 … 1).
nonisolated struct HSV: Sendable, Equatable {
    var h: Double
    var s: Double
    var v: Double
}

/// The colour maths shared by the colour, light and traffic-light readers: sRGB ↔ linear light,
/// linear RGB → XYZ → CIELAB, HSV and luma.
nonisolated enum ColorScience {
    /// sRGB 8-bit value → linear light 0 … 1 (the sRGB transfer curve), precomputed.
    static let linearTable: [Double] = (0..<256).map { linear(Double($0) / 255) }

    /// The sRGB transfer curve, gamma-encoded 0 … 1 → linear light 0 … 1.
    static func linear(_ value: Double) -> Double {
        value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    /// Linear light → gamma-encoded sRGB 0 … 1.
    static func gamma(_ value: Double) -> Double {
        let clamped = min(max(value, 0), 1)
        return clamped <= 0.0031308 ? clamped * 12.92 : 1.055 * pow(clamped, 1 / 2.4) - 0.055
    }

    /// 8-bit sRGB → CIELAB.
    static func lab(r: UInt8, g: UInt8, b: UInt8) -> Lab {
        lab(linearR: linearTable[Int(r)], linearG: linearTable[Int(g)], linearB: linearTable[Int(b)])
    }

    static func lab(_ pixel: RGB8) -> Lab {
        lab(r: pixel.r, g: pixel.g, b: pixel.b)
    }

    /// Linear sRGB (0 … 1) → XYZ (D65) → CIELAB.
    static func lab(linearR r: Double, linearG g: Double, linearB b: Double) -> Lab {
        let x = (0.4124564 * r + 0.3575761 * g + 0.1804375 * b) / 0.95047
        let y = 0.2126729 * r + 0.7151522 * g + 0.0721750 * b
        let z = (0.0193339 * r + 0.1191920 * g + 0.9503041 * b) / 1.08883
        let fx = labF(x), fy = labF(y), fz = labF(z)
        return Lab(l: 116 * fy - 16, a: 500 * (fx - fy), b: 200 * (fy - fz))
    }

    private static func labF(_ t: Double) -> Double {
        let delta = 6.0 / 29.0
        return t > delta * delta * delta ? cbrt(t) : t / (3 * delta * delta) + 4.0 / 29.0
    }

    /// Relative luminance of linear RGB (Rec. 709 weights), 0 … 1.
    static func luminance(linearR r: Double, linearG g: Double, linearB b: Double) -> Double {
        0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    /// Luma of gamma-encoded 8-bit RGB, 0 … 1 (what "how bright does this pixel look" means here).
    static func luma(_ pixel: RGB8) -> Double {
        (0.2126 * Double(pixel.r) + 0.7152 * Double(pixel.g) + 0.0722 * Double(pixel.b)) / 255
    }

    /// Hue (degrees 0 ..< 360), saturation and value (0 … 1) of 8-bit RGB.
    static func hsv(_ pixel: RGB8) -> HSV {
        let red = Double(pixel.r) / 255, green = Double(pixel.g) / 255, blue = Double(pixel.b) / 255
        let maximum = max(red, green, blue), minimum = min(red, green, blue)
        let delta = maximum - minimum
        var hue = 0.0
        if delta > 0 {
            if maximum == red {
                hue = 60 * ((green - blue) / delta).truncatingRemainder(dividingBy: 6)
            } else if maximum == green {
                hue = 60 * ((blue - red) / delta + 2)
            } else {
                hue = 60 * ((red - green) / delta + 4)
            }
        }
        if hue < 0 { hue += 360 }
        return HSV(h: hue, s: maximum > 0 ? delta / maximum : 0, v: maximum)
    }
}
