import Foundation

/// "Start narrating" / "Commence à décrire" / "ابدأ الوصف" and "stop" / "arrête" / "توقف":
/// whole-utterance commands, intercepted before the question goes to the server (AppModel).
nonisolated enum NarrationCommand: Equatable, Sendable {
    case start
    case stop
}

nonisolated enum NarrationCommands {
    /// Written normalised (see `SpokenCommandMatcher`): no accents, Arabic أ → ا, ة → ه, ى → ي.
    static let startPhrases: [String] = [
        // English
        "start narrating", "start narration", "start the narration", "narrate", "start describing",
        "keep describing", "describe as i walk", "describe while i walk", "narration on", "turn on narration",
        "turn narration on", "start live narration", "live narration", "walking mode", "start walking mode",
        "walking mode on", "tell me what changes",
        // French
        "commence a decrire", "commencer a decrire", "commencez a decrire", "commence la narration",
        "commencer la narration", "active la narration", "activer la narration", "lance la narration",
        "mode marche", "active le mode marche", "decris en marchant", "decris pendant que je marche",
        "decris en continu", "narration", "commence a narrer",
        // Arabic
        "ابدا الوصف", "ابدا بالوصف", "ابدا الوصف المباشر", "شغل الوصف", "شغل الوصف المباشر", "ابدا السرد",
        "شغل السرد", "وضع المشي", "شغل وضع المشي", "صف وانا امشي", "صف لي وانا امشي", "الوصف المباشر",
    ]

    static let stopPhrases: [String] = [
        // English
        "stop", "stop narrating", "stop narration", "stop the narration", "stop describing", "narration off",
        "turn off narration", "turn narration off", "end narration", "stop walking mode", "be quiet", "quiet",
        "silence", "enough", "that s enough",
        // French
        "arrete", "arreter", "arretez", "arrete de decrire", "arretez de decrire", "arrete la narration",
        "arreter la narration", "desactive la narration", "desactiver la narration", "fin de la narration",
        "tais toi", "ca suffit", "silence",
        // Arabic
        "توقف", "توقفي", "قف", "اوقف الوصف", "توقف عن الوصف", "اوقف السرد", "انهاء الوصف", "اسكت", "كفي", "كفايه",
    ]

    private static let start = SpokenCommandMatcher(phrases: startPhrases)
    private static let stop = SpokenCommandMatcher(phrases: stopPhrases)

    static func parse(_ text: String) -> NarrationCommand? {
        if start.matches(text) { return .start }
        if stop.matches(text) { return .stop }
        return nil
    }
}
