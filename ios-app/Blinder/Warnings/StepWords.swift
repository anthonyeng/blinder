import Foundation

/// Distances are spoken in steps, not metres (12-02, the user's test on an iPhone 15: "say it in
/// steps, not in meters"). One walking step is about 0.7 m; the estimates behind them (box sizes,
/// depth) are ±30 %, so whole steps only, and "a few steps" beyond four.
///
/// "Take care, door about two steps ahead." · « Attention, porte à environ deux pas. » ·
/// "انتبه، باب على بعد خطوتين تقريبًا."
nonisolated enum Steps {
    static let metresPerStep = 0.7
    /// More steps than this are "a few steps".
    static let mostCounted = 4

    /// Whole steps, at least one.
    static func count(metres: Double) -> Int {
        guard metres.isFinite, metres > 0 else { return 1 }
        return max(1, Int((metres / metresPerStep).rounded()))
    }

    /// "one step", "two steps", "three steps", "four steps", "a few steps" (and the French and
    /// Arabic forms, Arabic counted as after "على بعد": خطوة واحدة، خطوتين، ثلاث خطوات، بضع خطوات).
    static func words(metres: Double, _ language: AppLanguage) -> String {
        words(steps: count(metres: metres), language)
    }

    static func words(steps: Int, _ language: AppLanguage) -> String {
        let table = switch language {
        case .english: ["one step", "two steps", "three steps", "four steps", "a few steps"]
        case .french: ["un pas", "deux pas", "trois pas", "quatre pas", "quelques pas"]
        case .arabic: ["خطوة واحدة", "خطوتين", "ثلاث خطوات", "أربع خطوات", "بضع خطوات"]
        }
        return table[min(max(1, steps), mostCounted + 1) - 1]
    }

    /// The distance as said in a warning: "about two steps" / "a few steps", « à environ deux pas » /
    /// « à quelques pas », "على بعد خطوتين تقريبًا" / "على بعد بضع خطوات" (no "about" on "a few").
    static func about(metres: Double, _ language: AppLanguage) -> String {
        let steps = count(metres: metres)
        let said = words(steps: steps, language)
        let counted = steps <= mostCounted
        switch language {
        case .english: return counted ? "about \(said)" : said
        case .french: return counted ? "à environ \(said)" : "à \(said)"
        case .arabic: return counted ? "على بعد \(said) تقريبًا" : "على بعد \(said)"
        }
    }
}

/// The spoken door warning (DoorAlertPolicy's `.close` step) with its distance in steps.
/// shared/phrases.json `door_close` holds the usual one ("about two steps") for the server and as
/// the fallback when the distance is not known.
nonisolated enum DoorWarningText {
    static func close(metres: Double?, _ language: AppLanguage, phrases: Phrases = .bundled) -> String {
        guard let metres else { return phrases.text(.doorClose, language) }
        let distance = Steps.about(metres: metres, language)
        switch language {
        case .english: return "Take care, door \(distance) ahead."
        case .french: return "Attention, porte \(distance)."
        case .arabic: return "انتبه، باب \(distance)."
        }
    }

    /// The door with no distance (Apple Vision's scene label, SceneDoorPolicy): "Take care, door ahead."
    static func ahead(_ language: AppLanguage, phrases: Phrases = .bundled) -> String {
        phrases.text(.doorTakeCare, language)
    }
}
