import Foundation

/// The fixed sentences Blinder speaks ("I'm not sure", "Door ahead", the disclaimer, ...).
///
/// They come from `shared/phrases.json`, the same file the server reads, so the phone and the
/// server can never disagree about what "not sure" sounds like in French or Arabic.
nonisolated struct Phrases: Sendable {
    enum Key: String, CaseIterable, Sendable {
        case notSure = "not_sure"
        case nothingSeenYet = "nothing_seen_yet"
        case error
        case doorAhead = "door_ahead"
        /// "Door, about one step ahead." / "Door, about three steps ahead.": the door warning with its
        /// distance (about 1 m / 2 m; distances are said in steps, Warnings/StepWords.swift).
        case doorOneMetre = "door_1m"
        case doorTwoMetres = "door_2m"
        /// "Take care, door about two steps ahead.": the spoken door warning (DoorAlertPolicy's
        /// `.close` step, within about 1.3 m); the phone says its own step count
        /// (`DoorWarningText.close`), this one when the distance is not known.
        case doorClose = "door_close"
        /// "Take care, door ahead.": the door from Apple Vision's scene label alone (SceneDoorPolicy),
        /// no box so no distance (12-02: an open doorway got no box from either door model).
        case doorTakeCare = "door_take_care"
        case listening
        case disclaimer
        /// "Blinder is ready." after "Hey Siri, open Blinder", in the server's voice when it has one.
        case ready

        /// The door warning for an estimated distance (about 1 m → one step, about 2 m → three
        /// steps; doors warn from 2 m); plain "Door ahead." without one.
        static func door(metres: Double?) -> Key {
            guard let metres else { return .doorAhead }
            if metres < 1.5 { return .doorOneMetre }
            return metres < 2.5 ? .doorTwoMetres : .doorAhead
        }
    }

    /// key -> language code -> sentence
    private let table: [String: [String: String]]

    init(table: [String: [String: String]]) {
        self.table = table
    }

    /// Decodes the JSON, ignoring keys that start with "_" (comments).
    init(jsonData: Data) throws {
        let raw = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any] ?? [:]
        var table: [String: [String: String]] = [:]
        for (key, value) in raw where !key.hasPrefix("_") {
            if let byLanguage = value as? [String: String] {
                table[key] = byLanguage
            }
        }
        self.table = table
    }

    /// The bundled copy of shared/phrases.json.
    static let bundled: Phrases = {
        guard let url = Bundle.main.url(forResource: "phrases", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let phrases = try? Phrases(jsonData: data)
        else {
            // The file is part of the app target; reaching this means a broken build.
            assertionFailure("phrases.json missing from the app bundle")
            return Phrases(table: [:])
        }
        return phrases
    }()

    func text(_ key: Key, _ language: AppLanguage) -> String {
        table[key.rawValue]?[language.rawValue]
            ?? table[key.rawValue]?[AppLanguage.english.rawValue]
            ?? ""
    }

    /// Every (key, language) pair that is missing — used by the localization test.
    func missingEntries() -> [String] {
        Key.allCases.flatMap { key in
            AppLanguage.allCases.compactMap { language in
                (table[key.rawValue]?[language.rawValue] ?? "").isEmpty ? "\(key.rawValue).\(language.rawValue)" : nil
            }
        }
    }
}
