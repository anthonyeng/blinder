import CoreGraphics
import Foundation

/// One Depth Anything V2 output (Depth/DepthEstimator.swift): relative inverse depth, 0 = the
/// farthest thing in the picture, 1 = the nearest (Apple's Core ML conversion normalises every frame
/// to 0…1, measured 2026-12-02), on the model's fixed 518 x 392 grid.
///
/// The phone's portrait frame is stretched over the whole grid (closest to the model's own upright view
/// of the same scene, depth_anything.py `padding`), so `contentRect` is the whole grid; a letterboxed
/// input would set it to the middle columns. All lookups take frame-normalised coordinates (top-left
/// origin, like the detection boxes).
nonisolated struct DepthMap: Sendable, Equatable {
    let width: Int
    let height: Int
    /// Row-major, `width * height` values.
    let values: [Float]
    /// Where the camera frame lies in the grid, in grid pixels.
    let contentRect: CGRect

    /// The letterbox of a `frame`-sized picture in a `grid`-sized input (aspect kept, centred), for a
    /// letterboxed input (the depth_anything.py experiment); the app stretches instead.
    static func contentRect(frame: CGSize, grid: CGSize) -> CGRect {
        guard frame.width > 0, frame.height > 0 else { return .zero }
        let scale = min(grid.width / frame.width, grid.height / frame.height)
        let size = CGSize(width: frame.width * scale, height: frame.height * scale)
        return CGRect(x: (grid.width - size.width) / 2, y: (grid.height - size.height) / 2, width: size.width, height: size.height)
    }

    /// The value at a frame-normalised point (nearest grid cell).
    func value(atX u: Double, y v: Double) -> Float {
        let x = Int((contentRect.minX + CGFloat(u) * contentRect.width).rounded(.down))
        let y = Int((contentRect.minY + CGFloat(v) * contentRect.height).rounded(.down))
        return values[min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)]
    }

    /// The grid cells under a frame-normalised rectangle.
    func cells(in rect: CGRect) -> [Float] {
        let x0 = Int((contentRect.minX + rect.minX * contentRect.width).rounded(.down))
        let x1 = Int((contentRect.minX + rect.maxX * contentRect.width).rounded(.up))
        let y0 = Int((contentRect.minY + rect.minY * contentRect.height).rounded(.down))
        let y1 = Int((contentRect.minY + rect.maxY * contentRect.height).rounded(.up))
        let xs = max(0, x0)..<min(width, max(x1, x0 + 1))
        let ys = max(0, y0)..<min(height, max(y1, y0 + 1))
        guard !xs.isEmpty, !ys.isEmpty else { return [] }
        var out: [Float] = []
        out.reserveCapacity(xs.count * ys.count)
        for y in ys {
            for x in xs { out.append(values[y * width + x]) }
        }
        return out
    }

    /// The `fraction` quantile (0.5 = median) of the values under a frame-normalised rectangle.
    func quantile(_ fraction: Double, in rect: CGRect) -> Float? {
        let cells = cells(in: rect)
        guard !cells.isEmpty else { return nil }
        let sorted = cells.sorted()
        return sorted[min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * fraction).rounded())))]
    }

    /// The median of each grid row between two frame-normalised heights, over the columns `columns`
    /// (frame-normalised), top to bottom, with each row's frame-normalised height.
    func rowMedians(columns: ClosedRange<Double>, rows: ClosedRange<Double>) -> [(v: Double, value: Float)] {
        let y0 = max(0, Int((contentRect.minY + CGFloat(rows.lowerBound) * contentRect.height).rounded(.down)))
        let y1 = min(height - 1, Int((contentRect.minY + CGFloat(rows.upperBound) * contentRect.height).rounded(.down)))
        guard y0 <= y1 else { return [] }
        let x0 = max(0, Int((contentRect.minX + CGFloat(columns.lowerBound) * contentRect.width).rounded(.down)))
        let x1 = min(width - 1, Int((contentRect.minX + CGFloat(columns.upperBound) * contentRect.width).rounded(.down)))
        guard x0 <= x1 else { return [] }
        return (y0...y1).map { y in
            let row = values[(y * width + x0)...(y * width + x1)].sorted()
            let v = (Double(y) + 0.5 - Double(contentRect.minY)) / Double(contentRect.height)
            return (v, row[row.count / 2])
        }
    }
}

/// Metres from relative depth, scaled by things of a known size in the same frame (Detection/
/// Distance.swift: a door 2.03 × 0.85 m, a person 1.7 m, cars, bicycles…): their pinhole distance and
/// their depth value give the scale. Inverse depth is affine (d = s / Z + t): with two references at
/// clearly different distances both are fitted (least squares); with one, the shift is taken as 0
/// (the model's far end is 0 after its normalisation). No reference in the frame: no metres.
nonisolated struct DepthScale: Sendable, Equatable {
    let scale: Double
    let shift: Double
    /// How many references the fit used.
    let references: Int

    struct Reference: Sendable, Equatable {
        let depth: Double
        let metres: Double
    }

    /// Two references must be this far apart (ratio of distances) to fit the shift too.
    static let minSpread = 1.3
    /// Distances are reported only in this range (closer or farther, the pinhole guess is weak).
    static let usable = 0.4...8.0

    static func fit(_ references: [Reference]) -> DepthScale? {
        let refs = references.filter { $0.depth > 0.02 && usable.contains($0.metres) }
        guard !refs.isEmpty else { return nil }
        let inverse = refs.map { 1 / $0.metres }
        if refs.count >= 2, let far = refs.map(\.metres).max(), let near = refs.map(\.metres).min(), far / near >= minSpread {
            // d = s·x + t with x = 1/Z, least squares.
            let n = Double(refs.count)
            let meanX = inverse.reduce(0, +) / n
            let meanD = refs.map(\.depth).reduce(0, +) / n
            let sxx = inverse.map { ($0 - meanX) * ($0 - meanX) }.reduce(0, +)
            let sxd = zip(inverse, refs).map { ($0 - meanX) * ($1.depth - meanD) }.reduce(0, +)
            if sxx > 0, sxd / sxx > 0 {
                let scale = sxd / sxx
                return DepthScale(scale: scale, shift: meanD - scale * meanX, references: refs.count)
            }
        }
        // One reference (or a fit that makes no sense): d = s / Z, s from their median.
        let scales = zip(refs, inverse).map { $0.depth / $1 }.sorted()
        return DepthScale(scale: scales[scales.count / 2], shift: 0, references: refs.count)
    }

    /// Metres for a depth value, or nil outside `usable`.
    func metres(_ depth: Double) -> Double? {
        let inverse = (depth - shift) / scale
        guard inverse > 0 else { return nil }
        let metres = 1 / inverse
        return Self.usable.contains(metres) ? metres : nil
    }

    /// The references in a detection packet: confident boxes of known size, their pinhole distance
    /// against the median depth of the middle of their box (a person's torso, a door's panel).
    static func references(_ items: [DetectionPacket.Item], map: DepthMap, optics: CameraOptics) -> [Reference] {
        items.compactMap { item in
            guard item.conf >= 0.5, let box = item.box, let size = RealSize.of(item.id) else { return nil }
            let metres = Distance.metres(to: box, size: size, optics: optics)
            guard metres > Distance.fillsTheView, let depth = map.quantile(0.5, in: box.insetBy(dx: box.width / 4, dy: box.height / 4))
            else { return nil }
            return Reference(depth: Double(depth), metres: metres)
        }
    }
}
