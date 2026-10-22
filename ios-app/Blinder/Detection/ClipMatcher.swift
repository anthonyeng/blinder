import CoreGraphics
import Foundation

/// The regions MobileCLIP looks at: the whole frame, then a 3x3 grid. Boxes are normalized
/// `[x1, y1, x2, y2]`-style rects with a top-left origin, like every box Blinder sends.
nonisolated enum ClipRegions {
    static let gridSize = 3

    /// nil (the whole frame) first, then the 9 cells row by row.
    static let all: [CGRect?] = [nil] + (0..<gridSize * gridSize).map { cell in
        let side = 1.0 / Double(gridSize)
        return CGRect(x: Double(cell % gridSize) * side, y: Double(cell / gridSize) * side, width: side, height: side)
    }

    /// Vision's `regionOfInterest` has its origin at the bottom-left.
    static func visionRegion(for box: CGRect?) -> CGRect {
        guard let box else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        return CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
    }
}

/// Names the focus items MobileCLIP sees in a frame.
///
/// Each region's image embedding is compared (cosine) with the text embeddings of the focus ids
/// and the "_bg:" background prompts; a softmax over `scale × cosine` gives each focus item a
/// probability, and the region names it when that is at least `threshold`. Background prompts
/// are there so a plain wall does not have to "win" as some item. Calibrated on real photos in
/// models/apple-detection (calibrate_clip.py: scale 100, threshold 0.4).
nonisolated struct ClipMatcher: Sendable {
    struct Match: Equatable, Sendable {
        let id: String
        let probability: Float
        /// The grid cell, or nil for a whole-frame match.
        let box: CGRect?
    }

    var scale: Float = 100
    var threshold: Float = 0.4
    /// The contract allows at most 5 MobileCLIP items per packet.
    var maxItems = 5
    var maxRegionsPerItem = 2

    func matches(regions: [(box: CGRect?, embedding: [Float])], focus: [String], embeddings: TextEmbeddings) -> [Match] {
        let focusRows = focus.compactMap { id in embeddings.row(of: id).map { (id, $0) } }
        guard !focusRows.isEmpty else { return [] }
        let backgroundRows = embeddings.backgroundIDs.compactMap(embeddings.row(of:))

        var found: [Match] = []
        for region in regions where region.embedding.count == embeddings.dimension {
            let logits = (focusRows.map(\.1) + backgroundRows).map { scale * embeddings.cosine(region.embedding, row: $0) }
            let top = logits.max() ?? 0
            let exps = logits.map { exp($0 - top) }
            let total = exps.reduce(0, +)
            for (offset, (id, _)) in focusRows.enumerated() {
                let probability = exps[offset] / total
                if probability >= threshold {
                    found.append(Match(id: id, probability: probability, box: region.box))
                }
            }
        }
        return Self.select(found, maxItems: maxItems, perItem: maxRegionsPerItem)
    }

    /// Best first; per item at most `perItem` grid regions, and its whole-frame match only when no
    /// region named it; at most `maxItems` in all.
    static func select(_ found: [Match], maxItems: Int, perItem: Int) -> [Match] {
        let withRegion = Set(found.filter { $0.box != nil }.map(\.id))
        var perID: [String: Int] = [:]
        var chosen: [Match] = []
        for match in found.sorted(by: { $0.probability > $1.probability }) {
            if match.box == nil, withRegion.contains(match.id) { continue }
            guard perID[match.id, default: 0] < perItem else { continue }
            perID[match.id, default: 0] += 1
            chosen.append(match)
            if chosen.count == maxItems { break }
        }
        return chosen
    }
}
