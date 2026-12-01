import Foundation

/// The Everyday detector's 80 labels (models/everyday) as the ids the phone sends:
/// `everyday_labels.json` (written by export_coreml.py next to Everyday.mlpackage, bundled as-is)
/// gives each label its `shared/vocabulary.json` id ("mobile phone" → `cell_phone`, "key" → `keys`,
/// "tap" → `faucet`); a label without one would go out as its snake_case id, like YOLOE's.
nonisolated struct EverydayLabels: Sendable {
    static let resourceName = "everyday_labels"

    /// The labels in model order.
    let labels: [String]
    private let vocabularyIDs: [String: String]

    init(labels: [String], vocabularyIDs: [String: String]) {
        self.labels = labels
        self.vocabularyIDs = vocabularyIDs
    }

    init(jsonData: Data) throws {
        struct File: Decodable {
            let labels: [String]
            // swiftlint:disable:next identifier_name
            let vocab_id: [String: String?]
        }
        let file = try JSONDecoder().decode(File.self, from: jsonData)
        self.init(labels: file.labels, vocabularyIDs: file.vocab_id.compactMapValues { $0 })
    }

    /// everyday_labels.json from `bundle`; nil when it is not bundled (the phone then runs YOLO11
    /// and YOLOE only).
    static func bundled(in bundle: Bundle = .main) -> EverydayLabels? {
        guard let url = bundle.url(forResource: resourceName, withExtension: "json") else { return nil }
        do {
            return try EverydayLabels(jsonData: Data(contentsOf: url))
        } catch {
            Log.pipeline.error("everyday_labels.json is unreadable: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// The id the phone sends for an Everyday label.
    func id(forLabel label: String) -> String {
        vocabularyIDs[label] ?? OpenVocabulary.snakeID(label)
    }

    /// The ids Everyday reports (detector_routing.json says which model owns each).
    var ids: Set<String> { Set(labels.map(id(forLabel:))) }
}
