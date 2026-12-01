import Foundation

/// YOLOE-Blinder's 1,360 labels (models/apple-detection, README "YOLOE-Blinder") as ids the phone
/// sends, and the names of the ones `shared/vocabulary.json` does not have.
///
/// - `yoloe_labels.json` (the model's label file, bundled as-is) maps 161 labels to a vocabulary id
///   ("phone charger" → `charger`, "television" → `tv`): those use the vocabulary's names.
/// - Every other label becomes a stable snake_case id ("door handle" → `door_handle`,
///   "bow (weapon)" → `bow_weapon`), named in English, French and Arabic by `open_vocabulary.json`
///   (written by models/apple-detection/translate_labels.py, which makes the same ids).
nonisolated struct OpenVocabulary: Sendable {
    struct Names: Codable, Sendable, Equatable {
        let en: String
        let fr: String
        let ar: String
    }

    /// id → names, for the ids that are not in vocabulary.json.
    let names: [String: Names]
    /// YOLOE label → vocabulary.json id, for the labels that are the same thing.
    let vocabularyIDs: [String: String]

    static let empty = OpenVocabulary(names: [:], vocabularyIDs: [:])

    init(names: [String: Names], vocabularyIDs: [String: String]) {
        self.names = names
        self.vocabularyIDs = vocabularyIDs
    }

    init(namesJSON: Data, labelsJSON: Data) throws {
        struct Labels: Decodable {
            // swiftlint:disable:next identifier_name
            let vocab_id: [String: String?]
        }
        let labels = try JSONDecoder().decode(Labels.self, from: labelsJSON)
        self.init(names: try JSONDecoder().decode([String: Names].self, from: namesJSON),
                  vocabularyIDs: labels.vocab_id.compactMapValues { $0 })
    }

    /// The bundled open_vocabulary.json + yoloe_labels.json (empty without them: YOLOE's ids then
    /// show as themselves).
    static let bundled: OpenVocabulary = {
        guard let names = Bundle.main.url(forResource: "open_vocabulary", withExtension: "json"),
              let labels = Bundle.main.url(forResource: "yoloe_labels", withExtension: "json"),
              let vocabulary = try? OpenVocabulary(namesJSON: Data(contentsOf: names), labelsJSON: Data(contentsOf: labels))
        else {
            assertionFailure("open_vocabulary.json / yoloe_labels.json missing from the app bundle")
            return .empty
        }
        return vocabulary
    }()

    /// The id the phone sends for a YOLOE label.
    func id(forLabel label: String) -> String {
        vocabularyIDs[label] ?? Self.snakeID(label)
    }

    /// "Phone charger" → `phone_charger`, "bow (weapon)" → `bow_weapon`, "café" → `cafe`
    /// (the same as translate_labels.py's `snake_id`).
    static func snakeID(_ label: String) -> String {
        let folded = label.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        var id = ""
        var pendingUnderscore = false
        for scalar in folded.lowercased().unicodeScalars {
            if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) {
                if pendingUnderscore, !id.isEmpty { id.append("_") }
                pendingUnderscore = false
                id.unicodeScalars.append(scalar)
            } else {
                pendingUnderscore = true
            }
        }
        return id
    }
}
