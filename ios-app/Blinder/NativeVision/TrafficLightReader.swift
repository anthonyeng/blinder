import Foundation

/// Which lamp of a traffic light is lit.
nonisolated enum LampColor: String, Sendable, Equatable {
    case red, amber, green
}

/// The lit lamp's shape: a pedestrian figure, a round lamp, or too small / unclear to tell.
nonisolated enum LampShape: String, Sendable, Equatable {
    case figure, round, unknown
}

/// What one frame's traffic-light crop shows. `color` is nil when it is unclear.
nonisolated struct LampReading: Sendable, Equatable {
    var color: LampColor?
    var shape: LampShape
}

/// Reads a traffic light from the crop of YOLO11's "traffic light" box (pure image processing):
///
/// 1. **Lit pixels**: bright (HSV value ≥ 0.55 and 0.25 above the housing's median, at most 0.8) and either coloured
///    (saturation ≥ 0.35, or ≥ 0.2 when very bright: washed-out lamps keep their hue) or a white-hot core.
/// 2. **Colour votes** from the coloured lit pixels by hue: red (≥ 330° or < 10°), amber (10–65°),
///    green (75–195°, LED greens are bluish; the sky starts above). Over-exposed red lamps have a yellow-orange core and a deep-red,
///    dimmer halo: the halo votes red too, a red share of 15 % is enough for red, and amber needs almost no red.
/// 3. **One lamp**: the biggest connected patch of that colour must hold at least half of it (colour
///    scattered over the box, such as sunlit leaves, is not a lamp).
/// 4. **Position in the housing**: in an upright housing (box at least 1.5 times taller than wide) red
///    must sit in the upper part and green in the lower part, or the frame is "unclear".
/// 5. **Shape**: the lamp's bounding box (2nd–98th percentile) and how much of it is lit. A figure
///    is tall and gappy (height ≥ 1.3 × width, ≤ 62 % filled); a round lamp is about square and ≥ 50 %
///    filled. Under 10 sample rows it is "unknown".
nonisolated enum TrafficLightReader {
    static func read(_ crop: PixelImage) -> LampReading {
        let step = max(1, Int((Double(max(crop.width, crop.height)) / 160).rounded(.up)))
        let columns = (crop.width + step - 1) / step
        let rows = (crop.height + step - 1) / step
        var hsv: [HSV] = []
        hsv.reserveCapacity(columns * rows)
        for y in stride(from: 0, to: crop.height, by: step) {
            for x in stride(from: 0, to: crop.width, by: step) {
                hsv.append(ColorScience.hsv(crop.rgb(x, y)))
            }
        }
        guard hsv.count >= 16 else { return LampReading(color: nil, shape: .unknown) }
        let votes = Votes(hsv)
        guard let color = votes.color(sampleCount: hsv.count) else { return LampReading(color: nil, shape: .unknown) }

        // The lamp: the biggest connected patch of its colour (red lamps: their orange core too). A lamp is
        // one compact patch; colour scattered over the box (leaves, reflections) is not.
        var coloured = votes.pixels[color] ?? []
        if color == .red { coloured += votes.pixels[.amber] ?? [] }
        var lamp = largestPatch(coloured, columns: columns)
        // A dim red lens with nothing lit (only "halo" pixels) is not a red lamp: measured on an unlit light, 2026-12-02.
        guard !lamp.isEmpty, Double(lamp.count) >= 0.5 * Double(coloured.count) else { return LampReading(color: nil, shape: .unknown) }
        let lampRows = lamp.map { $0 / columns }
        let boxX = percentileRange(lamp.map { $0 % columns }), boxY = percentileRange(lampRows)
        lamp += votes.cores.filter { boxX.contains($0 % columns) && boxY.contains($0 / columns) }

        // Position: red at the top, green at the bottom of an upright housing.
        let centreY = (Double(lampRows.reduce(0, +)) / Double(max(lampRows.count, 1)) + 0.5) / Double(rows)
        if Double(crop.height) >= 1.5 * Double(crop.width) {
            if color == .red, centreY > 0.6 { return LampReading(color: nil, shape: .unknown) }
            if color == .green, centreY < 0.4 { return LampReading(color: nil, shape: .unknown) }
        }
        return LampReading(color: color, shape: shape(of: lamp, columns: columns))
    }

    /// The lit pixels of a crop sorted by colour (indices into the sample grid).
    struct Votes {
        var pixels: [LampColor: [Int]] = [:]
        /// White-hot lamp centres (no colour left).
        var cores: [Int] = []
        /// Deep-red halo pixels around an over-exposed red lamp: they vote, but are not the lamp's shape.
        var redHalo = 0

        init(_ hsv: [HSV]) {
            let values = hsv.map(\.v).sorted()
            // Well above the housing; capped, so a close-up where the lamp fills the crop still counts as lit.
            let litThreshold = max(0.55, min(values[values.count / 2] + 0.25, 0.8))
            let haloThreshold = max(0.4, litThreshold - 0.35)
            for (index, pixel) in hsv.enumerated() where pixel.v >= haloThreshold {
                guard pixel.v >= litThreshold else {
                    if pixel.s >= 0.6, Self.hueColor(pixel.h) == .red { redHalo += 1 }
                    continue
                }
                // Bright lamps wash out towards white but keep their hue: less saturation is needed then.
                if pixel.s >= (pixel.v >= 0.75 ? 0.2 : 0.35) {
                    if let color = Self.hueColor(pixel.h) { pixels[color, default: []].append(index) }
                } else if pixel.v >= 0.9 {
                    cores.append(index)
                }
            }
        }

        /// Red below 10°: real amber lamps photographed light up 10–30° (measured on 7 amber and 12 red lamps,
        /// tools/native-eval), red lamps 340–10° with at most an orange core.
        static func hueColor(_ hue: Double) -> LampColor? {
            if hue >= 330 || hue < 10 { return .red }
            if hue < 65 { return .amber }
            if hue >= 75, hue < 195 { return .green }
            return nil
        }

        /// The lit colour, or nil when the votes are too few or mixed.
        func color(sampleCount: Int) -> LampColor? {
            let red = (pixels[.red]?.count ?? 0) + redHalo
            let amber = pixels[.amber]?.count ?? 0
            let green = pixels[.green]?.count ?? 0
            let total = red + amber + green
            guard total >= max(4, sampleCount / 100) else { return nil }
            let share = { (count: Int) in Double(count) / Double(total) }
            if share(green) >= 0.6, share(red) < 0.15 { return .green }
            if share(red) >= 0.15, share(green) < 0.25 { return .red }
            if share(amber) >= 0.6, share(red) < 0.05, share(green) < 0.1 { return .amber }
            return nil
        }
    }

    /// The biggest group of pixels (indices into a grid `columns` wide) that touch, counting pixels up to 2
    /// apart as touching (LED lamps are dots with gaps). Union-find over a lookup of the grid.
    static func largestPatch(_ pixels: [Int], columns: Int) -> [Int] {
        guard pixels.count > 1 else { return pixels }
        var slot: [Int: Int] = [:]
        for (index, pixel) in pixels.enumerated() { slot[pixel] = index }
        var parent = Array(pixels.indices)
        func root(_ index: Int) -> Int {
            var index = index
            while parent[index] != index {
                parent[index] = parent[parent[index]]
                index = parent[index]
            }
            return index
        }
        for (index, pixel) in pixels.enumerated() {
            let x = pixel % columns, y = pixel / columns
            for dy in -2...2 {
                for dx in -2...2 where (dx, dy) != (0, 0) && x + dx >= 0 && x + dx < columns {
                    guard let other = slot[(y + dy) * columns + x + dx] else { continue }
                    let lhs = root(index), rhs = root(other)
                    if lhs != rhs { parent[lhs] = rhs }
                }
            }
        }
        var groups: [Int: [Int]] = [:]
        for (index, pixel) in pixels.enumerated() { groups[root(index), default: []].append(pixel) }
        return groups.values.max { $0.count < $1.count } ?? []
    }

    /// Figure, round lamp or unknown, from the lit pixels' bounding box and fill.
    static func shape(of pixels: [Int], columns: Int) -> LampShape {
        guard pixels.count >= 12 else { return .unknown }
        let xs = percentileRange(pixels.map { $0 % columns })
        let ys = percentileRange(pixels.map { $0 / columns })
        let width = Double(xs.count), height = Double(ys.count)
        guard height >= 10, width >= 3 else { return .unknown }
        let inside = pixels.filter { xs.contains($0 % columns) && ys.contains($0 / columns) }.count
        let fill = Double(inside) / (width * height)
        let aspect = height / width
        if aspect >= 1.3, fill <= 0.62 { return .figure }
        if aspect >= 0.75, aspect <= 1.35, fill >= 0.5 { return .round }
        return .unknown
    }

    /// The 2nd to 98th percentile of the values, as a closed range of indices.
    private static func percentileRange(_ values: [Int]) -> ClosedRange<Int> {
        guard !values.isEmpty else { return 0...0 }
        let sorted = values.sorted()
        let low = sorted[Int(Double(sorted.count - 1) * 0.02)]
        let high = sorted[Int(Double(sorted.count - 1) * 0.98)]
        return low...max(low, high)
    }
}

/// "Only after the same state in several consecutive frames": the readings of the last frames that had a
/// traffic light, and the state they agree on.
///
/// - **Stable** when the last 3 readings (frames with a traffic light, within 2 s) have the same colour;
///   the shape is the one at least 2 of them saw.
/// - **Not seen** when no traffic light was read in the last 1.5 s; otherwise **unsure**.
/// - A **change** (red ⇄ green, amber in between is skipped) is reported when a new stable colour follows a
///   different stable colour of the same light, seen without a gap of more than 8 s.
nonisolated struct TrafficLightTracker: Sendable {
    enum Status: Sendable, Equatable {
        case notSeen
        case unsure
        case stable(LampColor, LampShape)
    }

    struct Observation: Sendable, Equatable {
        let reading: LampReading
        let at: Double
    }

    static let required = 3
    static let window = 2.0
    static let seenWithin = 1.5
    static let changeGap = 8.0

    private(set) var observations: [Observation] = []
    private var lastStable: (color: LampColor, at: Double)?

    /// Adds one frame's reading (nil: no traffic light in that frame). Returns the new colour when the
    /// light changed between red and green.
    mutating func add(_ reading: LampReading?, at time: Double) -> LampColor? {
        guard let reading else { return nil } // a missed frame does not break the run; the window does
        observations.append(Observation(reading: reading, at: time))
        if observations.count > 8 { observations.removeFirst(observations.count - 8) }
        guard case let .stable(color, _) = status(now: time), color != .amber else { return nil }
        defer { lastStable = (color, time) }
        guard let previous = lastStable, time - previous.at <= Self.changeGap, previous.color != color else { return nil }
        return color
    }

    func status(now: Double) -> Status {
        guard let last = observations.last, now - last.at <= Self.seenWithin else { return .notSeen }
        let recent = observations.suffix(Self.required)
        guard recent.count == Self.required, let first = recent.first, last.at - first.at <= Self.window,
              let color = recent.first?.reading.color, recent.allSatisfy({ $0.reading.color == color })
        else { return .unsure }
        let shapes = recent.map(\.reading.shape)
        let shape: LampShape = if shapes.count(where: { $0 == .figure }) >= 2 {
            .figure
        } else if shapes.count(where: { $0 == .round }) >= 2 {
            .round
        } else {
            .unknown
        }
        return .stable(color, shape)
    }

    /// The spoken answer for a status.
    static func sentence(_ status: Status, language: AppLanguage) -> String {
        switch status {
        case .notSeen:
            NativeVisionText.text(.trafficNotSeen, language)
        case .unsure:
            NativeVisionText.text(.trafficUnsure, language)
        case let .stable(color, shape):
            switch (color, shape) {
            case (.red, .figure): NativeVisionText.text(.pedestrianRed, language)
            case (.green, .figure): NativeVisionText.text(.pedestrianGreen, language)
            case (.red, _): NativeVisionText.text(.trafficRed, language)
            case (.green, _): NativeVisionText.text(.trafficGreen, language)
            case (.amber, _): NativeVisionText.text(.trafficAmber, language)
            }
        }
    }
}
