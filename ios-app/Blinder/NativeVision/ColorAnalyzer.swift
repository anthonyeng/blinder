import CoreGraphics
import Foundation

/// "What colour is this?": the dominant colours of what the camera points at, by k-means in CIELAB.
///
/// 1. **Where**: the detection box nearest the centre when one covers the centre (its middle part, a
///    person's torso), otherwise a square in the middle of the frame (`region`).
/// 2. **White balance**: when the brightest near-white surfaces of the whole frame share one tint (a
///    warm bulb the camera did not fully correct), the pixels are scaled in linear light so those
///    surfaces become neutral again (white-patch / von Kries; `whiteBalanceGains`).
/// 3. **Pixels**: up to ~6,000 from the region; clipped highlights (reflections) and near-black
///    shadows are left out unless they are most of the region (then the thing *is* white or black).
/// 4. **k-means** (k = 3, k-means++ seeding with a fixed seed, so the same frame always gives the same
///    answer) in Lab; clusters with the same name are merged, the biggest first.
/// 5. **Light**: below `minimumSceneEV` (≈ 20 lux) or on a near-black region the reading is flagged,
///    and Blinder says "I'm not sure".
nonisolated enum ColorAnalyzer {
    /// One colour found in the region.
    struct Cluster: Sendable, Equatable {
        let lab: Lab
        let share: Double
        let color: NamedColor
    }

    struct Reading: Sendable, Equatable {
        /// Biggest first; shares add up to 1.
        let clusters: [Cluster]
        /// Too dark (or too few usable pixels) to trust the colours.
        let poorLight: Bool
        /// A colour cast was corrected.
        let castCorrected: Bool

        var primary: Cluster? { clusters.first }

        /// The second colour, if it is big enough to mention (≥ 20 % of the region).
        var secondary: Cluster? {
            guard clusters.count > 1, clusters[1].share >= 0.2 else { return nil }
            return clusters[1]
        }
    }

    /// Scene brightness (EV at ISO 100) below which colours are not trusted: about 20 lux.
    static let minimumSceneEV = 3.0

    // MARK: - Where to look

    /// The part of the frame to read (normalized, top-left origin). `boxes` are the latest detections
    /// (vocabulary id and box); the one nearest the centre that covers the centre wins.
    static func region(boxes: [(id: String, box: CGRect)], frameAspect: Double = 1080.0 / 1920.0) -> CGRect {
        let centre = CGPoint(x: 0.5, y: 0.5)
        let covering = boxes.filter { item in
            let area = item.box.width * item.box.height
            return item.box.contains(centre) && area >= 0.004 && area <= 0.85
        }
        let nearest = covering.min { lhs, rhs in
            hypot(lhs.box.midX - 0.5, lhs.box.midY - 0.5) < hypot(rhs.box.midX - 0.5, rhs.box.midY - 0.5)
        }
        if let nearest {
            let box = nearest.box
            if nearest.id == "person" {
                // Clothes, not the face: the middle half across, 25–60 % down.
                return CGRect(x: box.minX + box.width * 0.25, y: box.minY + box.height * 0.25,
                              width: box.width * 0.5, height: box.height * 0.35)
            }
            return box.insetBy(dx: box.width * 0.2, dy: box.height * 0.2)
        }
        // A square 30 % of the frame's width, in the middle.
        let width = 0.3
        let height = width * frameAspect
        return CGRect(x: 0.5 - width / 2, y: 0.5 - height / 2, width: width, height: height)
    }

    // MARK: - Reading

    static func analyze(_ image: PixelImage, region: CGRect, sceneEV: Double?) -> Reading {
        let gains = whiteBalanceGains(image)
        guard let rect = image.pixelRect(region) else {
            return Reading(clusters: [], poorLight: true, castCorrected: gains != nil)
        }
        let step = max(1, Int((Double(rect.width * rect.height) / 6000).squareRoot().rounded(.up)))
        var kept: [Lab] = []
        var clipped: [Lab] = []
        var dark: [Lab] = []
        var linearLuminance = 0.0
        var count = 0
        for y in stride(from: rect.y, to: rect.y + rect.height, by: step) {
            for x in stride(from: rect.x, to: rect.x + rect.width, by: step) {
                let pixel = image.rgb(x, y)
                var r = ColorScience.linearTable[Int(pixel.r)]
                var g = ColorScience.linearTable[Int(pixel.g)]
                var b = ColorScience.linearTable[Int(pixel.b)]
                if let gains {
                    r = min(1, r * gains.r)
                    g = min(1, g * gains.g)
                    b = min(1, b * gains.b)
                }
                linearLuminance += ColorScience.luminance(linearR: r, linearG: g, linearB: b)
                count += 1
                let lab = ColorScience.lab(linearR: r, linearG: g, linearB: b)
                if max(pixel.r, pixel.g, pixel.b) >= 250, lab.chroma < 20 {
                    clipped.append(lab)
                } else if lab.l < 10 {
                    dark.append(lab)
                } else {
                    kept.append(lab)
                }
            }
        }
        guard count > 0 else { return Reading(clusters: [], poorLight: true, castCorrected: gains != nil) }
        // Reflections and deep shadows are noise, unless they are most of the region.
        if Double(clipped.count) >= 0.4 * Double(count) { kept += clipped }
        if Double(dark.count) >= 0.5 * Double(count) { kept += dark }
        let meanLuminance = linearLuminance / Double(count)
        let tooDark = (sceneEV.map { $0 < minimumSceneEV } ?? false) || meanLuminance < 0.004
        guard kept.count >= 20 else { return Reading(clusters: [], poorLight: true, castCorrected: gains != nil) }

        var merged: [Cluster] = []
        for cluster in kMeans(kept, k: 3) where cluster.size > 0 {
            let share = Double(cluster.size) / Double(kept.count)
            let color = ColorNames.name(for: cluster.center)
            if let index = merged.firstIndex(where: { $0.color == color }) {
                let old = merged[index]
                merged[index] = Cluster(lab: mix(old.lab, old.share, cluster.center, share), share: old.share + share,
                                        color: color)
            } else {
                merged.append(Cluster(lab: cluster.center, share: share, color: color))
            }
        }
        merged.sort { $0.share > $1.share }
        return Reading(clusters: merged, poorLight: tooDark, castCorrected: gains != nil)
    }

    private static func mix(_ lhs: Lab, _ lhsWeight: Double, _ rhs: Lab, _ rhsWeight: Double) -> Lab {
        let total = lhsWeight + rhsWeight
        guard total > 0 else { return lhs }
        return Lab(l: (lhs.l * lhsWeight + rhs.l * rhsWeight) / total,
                   a: (lhs.a * lhsWeight + rhs.a * rhsWeight) / total,
                   b: (lhs.b * lhsWeight + rhs.b * rhsWeight) / total)
    }

    // MARK: - White balance

    /// Gains in linear light that make the frame's brightest near-white surfaces neutral, or nil when
    /// there is no obvious cast. Only a moderate, uniform, warm or greenish tint counts (mean chroma 6–20,
    /// little spread, b* > 0): a brightly coloured object is not mistaken for a tinted white, nor the sky
    /// for a blue cast. The correction is 80 % of the full one and each gain stays within 0.7–1.4.
    static func whiteBalanceGains(_ image: PixelImage) -> LinearRGB? {
        let step = max(1, Int((Double(image.width * image.height) / 20000).squareRoot().rounded(.up)))
        var samples: [(luminance: Double, color: LinearRGB)] = []
        for y in stride(from: 0, to: image.height, by: step) {
            for x in stride(from: 0, to: image.width, by: step) {
                let pixel = image.rgb(x, y)
                guard max(pixel.r, pixel.g, pixel.b) < 250 else { continue } // clipped: no colour left
                let r = ColorScience.linearTable[Int(pixel.r)]
                let g = ColorScience.linearTable[Int(pixel.g)]
                let b = ColorScience.linearTable[Int(pixel.b)]
                let luminance = ColorScience.luminance(linearR: r, linearG: g, linearB: b)
                guard luminance > 0.02 else { continue }
                samples.append((luminance, LinearRGB(r: r, g: g, b: b)))
            }
        }
        guard samples.count >= 100 else { return nil }
        samples.sort { $0.luminance > $1.luminance }
        let top = samples.prefix(max(50, samples.count / 20)).map(\.color)
        let labs = top.map { ColorScience.lab(linearR: $0.r, linearG: $0.g, linearB: $0.b) }
        let meanA = labs.map(\.a).reduce(0, +) / Double(labs.count)
        let meanB = labs.map(\.b).reduce(0, +) / Double(labs.count)
        let spread = (labs.map { pow($0.a - meanA, 2) + pow($0.b - meanB, 2) }.reduce(0, +) / Double(labs.count))
            .squareRoot()
        let tint = (meanA * meanA + meanB * meanB).squareRoot()
        // Warm (bulbs) or greenish (tubes) tints only: a bright blue patch is usually the sky, not a cast.
        guard tint >= 6, tint <= 20, spread <= 8, meanB > 0 else { return nil }
        let r = top.map(\.r).reduce(0, +), g = top.map(\.g).reduce(0, +), b = top.map(\.b).reduce(0, +)
        guard r > 0, g > 0, b > 0 else { return nil }
        let grey = (r + g + b) / 3
        func gain(_ channel: Double) -> Double { min(1.4, max(0.7, 1 + 0.8 * (grey / channel - 1))) }
        return LinearRGB(r: gain(r), g: gain(g), b: gain(b))
    }

    // MARK: - k-means

    /// k-means in Lab with k-means++ seeding (fixed seed: the same pixels always give the same clusters).
    static func kMeans(_ points: [Lab], k: Int, iterations: Int = 12) -> [(center: Lab, size: Int)] {
        guard !points.isEmpty else { return [] }
        var random = SeededRandom(seed: 0x5EED)
        var centers = [points[random.next(below: points.count)]]
        while centers.count < min(k, points.count) {
            let weights = points.map { point in centers.map { point.squaredDistance(to: $0) }.min() ?? 0 }
            let total = weights.reduce(0, +)
            guard total > 0 else { break } // every point is already a centre
            var target = random.nextUnit() * total
            var chosen = points.count - 1
            for (index, weight) in weights.enumerated() {
                target -= weight
                if target <= 0 {
                    chosen = index
                    break
                }
            }
            centers.append(points[chosen])
        }
        var assignment = [Int](repeating: 0, count: points.count)
        for _ in 0..<iterations {
            var changed = false
            for (index, point) in points.enumerated() {
                var best = 0
                var bestDistance = Double.infinity
                for (centerIndex, center) in centers.enumerated() {
                    let distance = point.squaredDistance(to: center)
                    if distance < bestDistance {
                        bestDistance = distance
                        best = centerIndex
                    }
                }
                if assignment[index] != best {
                    assignment[index] = best
                    changed = true
                }
            }
            var sums = [(l: Double, a: Double, b: Double, n: Int)](repeating: (0, 0, 0, 0), count: centers.count)
            for (index, point) in points.enumerated() {
                let cluster = assignment[index]
                sums[cluster].l += point.l
                sums[cluster].a += point.a
                sums[cluster].b += point.b
                sums[cluster].n += 1
            }
            for (index, sum) in sums.enumerated() where sum.n > 0 {
                let n = Double(sum.n)
                centers[index] = Lab(l: sum.l / n, a: sum.a / n, b: sum.b / n)
            }
            if !changed { break }
        }
        var counts = [Int](repeating: 0, count: centers.count)
        for cluster in assignment { counts[cluster] += 1 }
        return zip(centers, counts).map { ($0, $1) }.sorted { $0.size > $1.size }
    }
}

/// Linear-light red, green and blue (or per-channel gains).
nonisolated struct LinearRGB: Sendable, Equatable {
    var r: Double
    var g: Double
    var b: Double
}

nonisolated extension Lab {
    func squaredDistance(to other: Lab) -> Double {
        let dl = l - other.l, da = a - other.a, db = b - other.b
        return dl * dl + da * da + db * db
    }
}

/// A small deterministic random generator (SplitMix64), so clustering is repeatable.
nonisolated struct SeededRandom {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }

    /// 0 ..< 1
    mutating func nextUnit() -> Double {
        Double(next() >> 11) / Double(1 << 53)
    }

    mutating func next(below bound: Int) -> Int {
        Int(next() % UInt64(max(bound, 1)))
    }
}
