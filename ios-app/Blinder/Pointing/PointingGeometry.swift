import CoreGraphics
import Foundation

/// The geometry of "What am I pointing at?" (Pointing/PointingFinder.swift), in pixels of the portrait
/// frame (top-left origin) so that directions are not squashed by the 9:16 aspect; pure and unit-tested.
///
/// The index finger's tip, DIP, PIP and MCP joints come from Vision's hand pose. The finger points along
/// PIP → tip; its length (MCP → tip) sets the scale of everything else, so it works near and far:
/// - the **reading region** starts a fifth of a finger behind the tip (the nail can cover part of the
///   word) and reaches 1.4 fingers beyond it, one finger wide;
/// - the **word** is the one whose centre is closest to the point a third of a finger beyond the tip,
///   and not behind the fingertip;
/// - else the **object** is the first detection box the ray from the tip runs into (a box the tip is
///   already in counts first; then the smaller box); people are never named this way.
nonisolated enum PointingGeometry {
    struct Pointer: Sendable, Equatable {
        /// The fingertip, in pixels.
        let tip: CGPoint
        /// Unit vector, the way the finger points.
        let direction: CGVector
        /// MCP → tip, in pixels.
        let length: CGFloat
    }

    /// Joints below this confidence don't count.
    static let minJointConfidence: Float = 0.3
    /// The finger must be straight: PIP → tip within this many degrees of MCP → PIP.
    static let maxBendDegrees: Double = 40
    /// A finger shorter than this share of the frame's height is too small to point with.
    static let minLengthFraction: CGFloat = 0.02

    static let regionBehind: CGFloat = 0.2
    static let regionAhead: CGFloat = 1.4
    static let regionWidth: CGFloat = 1.0
    static let targetAhead: CGFloat = 0.33
    /// Object ids never named by pointing: the person's own hand and arm, and people (rule 4).
    static let excludedObjects: Set<String> = ["person", "hand", "finger", "arm", "glove", "face"]

    /// The pointing index finger, or nil when it is bent, too small, or its joints are unsure.
    static func pointer(tip: CGPoint, pip: CGPoint, mcp: CGPoint, imageHeight: CGFloat) -> Pointer? {
        let distal = CGVector(dx: tip.x - pip.x, dy: tip.y - pip.y)
        let proximal = CGVector(dx: pip.x - mcp.x, dy: pip.y - mcp.y)
        let length = hypot(tip.x - mcp.x, tip.y - mcp.y)
        guard length >= minLengthFraction * imageHeight, norm(distal) > 0, norm(proximal) > 0 else { return nil }
        let cosine = (distal.dx * proximal.dx + distal.dy * proximal.dy) / (norm(distal) * norm(proximal))
        guard Double(cosine) >= cos(maxBendDegrees * .pi / 180) else { return nil }
        return Pointer(tip: tip, direction: CGVector(dx: distal.dx / norm(distal), dy: distal.dy / norm(distal)), length: length)
    }

    /// Where to read: a rectangle along the finger, from just behind the tip to beyond it, as an
    /// axis-aligned box in normalised top-left coordinates, clamped to the frame.
    static func readingRegion(_ pointer: Pointer, imageSize: CGSize) -> CGRect {
        let along = pointer.direction
        let across = CGVector(dx: -along.dy, dy: along.dx)
        let back = -regionBehind * pointer.length
        let ahead = regionAhead * pointer.length
        let half = regionWidth * pointer.length / 2
        let corners = [(back, -half), (back, half), (ahead, -half), (ahead, half)].map { step, side in
            CGPoint(x: pointer.tip.x + along.dx * step + across.dx * side, y: pointer.tip.y + along.dy * step + across.dy * side)
        }
        let xs = corners.map(\.x)
        let ys = corners.map(\.y)
        let pixels = CGRect(x: xs.min() ?? 0, y: ys.min() ?? 0, width: (xs.max() ?? 0) - (xs.min() ?? 0),
                            height: (ys.max() ?? 0) - (ys.min() ?? 0))
        let normalised = CGRect(x: pixels.minX / imageSize.width, y: pixels.minY / imageSize.height,
                                width: pixels.width / imageSize.width, height: pixels.height / imageSize.height)
        return normalised.intersection(CGRect(x: 0, y: 0, width: 1, height: 1)).standardized
    }

    /// The point just beyond the fingertip that the word should be closest to, in pixels.
    static func target(_ pointer: Pointer) -> CGPoint {
        CGPoint(x: pointer.tip.x + pointer.direction.dx * targetAhead * pointer.length,
                y: pointer.tip.y + pointer.direction.dy * targetAhead * pointer.length)
    }

    /// The index of the word (boxes normalised, top-left) under or just beyond the fingertip.
    static func closestWord(_ boxes: [CGRect], pointer: Pointer, imageSize: CGSize) -> Int? {
        let aim = target(pointer)
        var best: (index: Int, distance: CGFloat)?
        for (index, box) in boxes.enumerated() {
            let centre = CGPoint(x: box.midX * imageSize.width, y: box.midY * imageSize.height)
            let ahead = (centre.x - pointer.tip.x) * pointer.direction.dx + (centre.y - pointer.tip.y) * pointer.direction.dy
            guard ahead >= -regionBehind * pointer.length else { continue } // behind the fingertip
            let distance = hypot(centre.x - aim.x, centre.y - aim.y)
            if best.map({ distance < $0.distance }) ?? true { best = (index, distance) }
        }
        return best?.index
    }

    /// The detection the finger points into: smallest ray distance from the tip (0 when the tip is in
    /// the box), then the smaller box; never a person or the hand itself.
    static func pointedObject(_ items: [DetectionPacket.Item], pointer: Pointer, imageSize: CGSize) -> DetectionPacket.Item? {
        var best: (item: DetectionPacket.Item, distance: CGFloat, area: CGFloat)? // swiftlint:disable:this large_tuple
        for item in items where !excludedObjects.contains(item.id) {
            guard let box = item.box else { continue }
            let pixels = CGRect(x: box.minX * imageSize.width, y: box.minY * imageSize.height,
                                width: box.width * imageSize.width, height: box.height * imageSize.height)
            guard let distance = rayDistance(from: pointer.tip, direction: pointer.direction, to: pixels) else { continue }
            let area = pixels.width * pixels.height
            let tolerance = 0.05 * pointer.length
            if let current = best {
                let nearer = distance < current.distance - tolerance
                let tieSmaller = abs(distance - current.distance) <= tolerance && area < current.area
                guard nearer || tieSmaller else { continue }
            }
            best = (item, distance, area)
        }
        return best?.item
    }

    /// How far along the ray it first meets the box (0 when it starts inside); nil when it misses.
    static func rayDistance(from origin: CGPoint, direction: CGVector, to box: CGRect) -> CGFloat? {
        if box.contains(origin) { return 0 }
        var near = -CGFloat.infinity
        var far = CGFloat.infinity
        for (start, step, low, high) in [(origin.x, direction.dx, box.minX, box.maxX), (origin.y, direction.dy, box.minY, box.maxY)] {
            if abs(step) < 1e-9 {
                guard start >= low, start <= high else { return nil }
                continue
            }
            let first = (low - start) / step
            let second = (high - start) / step
            near = max(near, min(first, second))
            far = min(far, max(first, second))
        }
        guard near <= far, far >= 0 else { return nil }
        return max(near, 0)
    }

    /// A box Vision found in a crop (normalised to the crop, bottom-left origin) → the whole frame
    /// (normalised, top-left origin).
    static func fromCrop(_ rect: CGRect, crop: CGRect) -> CGRect {
        CGRect(x: crop.minX + rect.minX * crop.width, y: crop.minY + (1 - rect.maxY) * crop.height,
               width: rect.width * crop.width, height: rect.height * crop.height)
    }

    private static func norm(_ vector: CGVector) -> CGFloat {
        hypot(vector.dx, vector.dy)
    }
}
