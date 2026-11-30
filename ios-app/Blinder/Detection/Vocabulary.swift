import Foundation

/// The items Blinder can name: `shared/vocabulary.json`, bundled as-is (the server reads the
/// same file). Each item has an id, its name in English, French and Arabic, and — for the
/// 48 YOLO can find — its COCO label.
nonisolated struct Vocabulary: Sendable {
    struct Item: Codable, Sendable, Equatable {
        let id: String
        let en: String
        let fr: String
        let ar: String
        let coco: String?
    }

    let items: [Item]
    /// What the phone scores when the server has no focus list for it.
    let defaultFocus: [String]
    private let byID: [String: Item]
    private let byCOCO: [String: String]

    /// Apple's YOLOv3 kept darknet's names for six COCO classes (YOLO11 uses COCO's own); kept so
    /// an older model still maps.
    static let yoloAliases = [
        "aeroplane": "airplane",
        "motorbike": "motorcycle",
        "sofa": "couch",
        "tvmonitor": "tv",
        "diningtable": "dining table",
        "pottedplant": "potted plant",
    ]

    init(items: [Item], defaultFocus: [String]) {
        self.items = items
        self.defaultFocus = defaultFocus
        byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        byCOCO = Dictionary(items.compactMap { item in item.coco.map { ($0, item.id) } },
                            uniquingKeysWith: { first, _ in first })
    }

    init(jsonData: Data) throws {
        struct File: Decodable {
            let items: [Item]
            let defaultFocus: [String]
        }
        let file = try JSONDecoder.api.decode(File.self, from: jsonData)
        self.init(items: file.items, defaultFocus: file.defaultFocus)
    }

    /// The bundled copy of shared/vocabulary.json.
    static let bundled: Vocabulary = {
        guard let url = Bundle.main.url(forResource: "vocabulary", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let vocabulary = try? Vocabulary(jsonData: data)
        else {
            assertionFailure("vocabulary.json missing from the app bundle")
            return Vocabulary(items: [], defaultFocus: [])
        }
        return vocabulary
    }()

    func contains(_ id: String) -> Bool { byID[id] != nil }

    /// The item's name in the app's language (the id itself if it is unknown).
    func name(_ id: String, _ language: AppLanguage) -> String {
        guard let item = byID[id] else { return id }
        return switch language {
        case .english: item.en
        case .french: item.fr
        case .arabic: item.ar
        }
    }

    /// A YOLO class label → vocabulary id, or nil when the vocabulary does not have it.
    func id(forYOLOLabel label: String) -> String? {
        let coco = Self.yoloAliases[label] ?? label
        return byCOCO[coco]
    }

    /// The server's focus list, keeping only ids we know; the default focus when the server
    /// could not be reached or sent nothing usable.
    func focus(fromServer ids: [String]?) -> [String] {
        let known = (ids ?? []).filter(contains)
        return known.isEmpty ? defaultFocus : known
    }
}
