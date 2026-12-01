import CoreGraphics
import Foundation
import Vision

/// Apple's own on-device Vision models, next to YOLO and MobileCLIP (no model to bundle):
///
/// - **Scene classification** (`VNClassifyImageRequest`, 1,303 labels) names the place and the
///   things in the whole frame — "door", "escalator", "crosswalk", "supermarket"… — with no box.
///   On the 244 held-out photos of models/door-yolo it names the door in 68 % of the door photos at
///   confidence ≥ 0.2 with no false door on the 49 door-free ones (MobileCLIP on the whole frame:
///   36 %). See models/apple-detection/README.md.
/// - **Text recognition** (`VNRecognizeTextRequest`, fast) reads signs with a real box around
///   each line; the words decide which kind of sign it is (exit, restroom, pharmacy, stop…).
nonisolated enum AppleVision {
    /// Scene labels at or above this confidence are named (door photos: 68 % found, 0 % wrong).
    static let sceneThreshold: Float = 0.2
    static let maxSceneItems = 4

    /// Apple's taxonomy id → Blinder vocabulary id. Ids that are the same in both are matched
    /// directly (74 of them since stove, computer_monitor and watch joined the vocabulary for
    /// Everyday); these are the ones that differ.
    static let renamed: [String: String] = [
        "oranges": "orange",
        "toilet_seat": "toilet",
        "computer_mouse": "mouse",
        "computer_keyboard": "keyboard",
        "kitchen_sink": "sink",
        "eyeglasses": "glasses",
        "sunglasses": "glasses",
        "cardboard_box": "box",
        "shoes": "shoe",
        "drinking_glass": "glass",
        "parking_lot": "parking",
        "electric_fan": "fan",
        "sofa": "couch",
        "television": "tv",
        "phone": "cell_phone",
        "decorative_plant": "potted_plant",
        "purse": "handbag",
        "kitchen_countertop": "counter",
        "bookshelf": "shelf",
        "interior_shop": "supermarket",
        "storefront": "shop_sign",
        "crane_construction": "construction",
    ]

    /// Apple ids that are too broad or too easily confused to say out loud as items.
    static let ignored: Set<String> = ["money", "coin", "food", "medicine", "window", "pole", "road"]

    /// The vocabulary id for an Apple scene label, or nil when Blinder has no such item.
    static func vocabularyID(forScene identifier: String, in vocabulary: Vocabulary) -> String? {
        guard !ignored.contains(identifier) else { return nil }
        let id = renamed[identifier] ?? identifier
        return vocabulary.contains(id) ? id : nil
    }

    /// The scene labels worth naming: mapped to vocabulary ids, best first, one entry per id.
    static func sceneItems(_ observations: [VNClassificationObservation], vocabulary: Vocabulary)
        -> [DetectionPacket.Item] {
        var seen: Set<String> = []
        var items: [DetectionPacket.Item] = []
        for observation in observations.sorted(by: { $0.confidence > $1.confidence })
            where observation.confidence >= sceneThreshold {
            guard let id = vocabularyID(forScene: observation.identifier, in: vocabulary),
                  seen.insert(id).inserted
            else { continue }
            items.append(DetectionPacket.Item(id: id, conf: Double(observation.confidence), box: nil, src: .vision))
            if items.count == maxSceneItems { break }
        }
        return items
    }

    // MARK: - Signs

    /// A line of text read on the frame: what it says, how sure, and where (top-left origin).
    struct TextLine: Equatable, Sendable {
        let text: String
        let confidence: Float
        let box: CGRect
    }

    static let textConfidence: Float = 0.5
    /// Lines smaller than this share of the frame's height are too far away to matter.
    static let minimumTextHeight: CGFloat = 0.025
    static let maxSigns = 4

    /// Words that say what a sign is, in English, French and Arabic (lowercased).
    static let signWords: [(id: String, words: [String])] = [
        ("exit_sign", ["exit", "sortie", "خروج", "مخرج"]),
        ("restroom_sign", ["wc", "toilet", "toilets", "restroom", "restrooms", "toilettes", "حمام", "حمامات", "مرحاض", "دورة المياه"]),
        ("pharmacy", ["pharmacy", "pharmacie", "صيدلية"]),
        ("bus_stop", ["bus stop", "arrêt de bus", "موقف"]), // before "stop"
        ("stop_sign", ["stop", "قف"]),
        ("hospital", ["hospital", "hôpital", "مستشفى"]),
        ("cafe", ["cafe", "café", "coffee", "مقهى"]),
        ("bank", ["bank", "banque", "بنك", "مصرف"]),
    ]

    /// Which sign a line of text is: a known kind from its words, else a shop sign indoors or
    /// in a shopping street, else a street sign.
    static func signID(for text: String, shopping: Bool) -> String {
        let lowered = text.lowercased()
        let words = Set(lowered.split(whereSeparator: { !$0.isLetter }).map(String.init))
        for (id, keys) in signWords
            where keys.contains(where: { $0.contains(" ") ? lowered.contains($0) : words.contains($0) }) {
            return id
        }
        return shopping ? "shop_sign" : "street_sign"
    }

    /// Words, not noise: at least two letters, and mostly letters or digits ("tjf ._" is not).
    /// The fast recognizer gives every line about the same confidence, so this does the sorting.
    static func looksLikeWords(_ text: String) -> Bool {
        let visible = text.filter { !$0.isWhitespace }
        let letters = visible.filter(\.isLetter).count
        let wordy = visible.filter { $0.isLetter || $0.isNumber }.count
        return letters >= 2 && Double(wordy) >= 0.8 * Double(visible.count)
    }

    /// Lines worth showing as signs: confident, big enough to read, words rather than noise;
    /// the largest first.
    static func signItems(_ lines: [TextLine], shopping: Bool) -> [DetectionPacket.Item] {
        lines
            .filter { line in
                line.confidence >= textConfidence && line.box.height >= minimumTextHeight && looksLikeWords(line.text)
            }
            .sorted { $0.box.height > $1.box.height }
            .prefix(maxSigns)
            .map { line in
                DetectionPacket.Item(id: signID(for: line.text, shopping: shopping), conf: Double(line.confidence),
                                     box: line.box, src: .vision, text: line.text)
            }
    }

    static func textLines(_ observations: [VNRecognizedTextObservation]) -> [TextLine] {
        observations.compactMap { observation in
            guard let best = observation.topCandidates(1).first else { return nil }
            let text = best.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return TextLine(text: String(text.prefix(60)), confidence: best.confidence,
                            box: DoorDetector.topLeft(observation.boundingBox))
        }
    }

    /// Scene ids that mean "shops around": unknown text there is a shop sign.
    static let shoppingScenes: Set<String> = ["supermarket", "shop_sign", "shopping_cart", "cash_register", "shelf"]
}
