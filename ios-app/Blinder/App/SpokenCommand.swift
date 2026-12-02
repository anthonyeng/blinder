import Foundation

/// Matches a spoken command against fixed phrases, the way the SOS words are matched
/// (Safety/DangerPhrases): the WHOLE utterance must be one of the phrases, give or take polite
/// filler words ("please describe my last photo"). Anything longer — "describe my last photo of
/// the beach to me" — is a question for the server, not a command.
///
/// Words are normalised by `DangerPhrases.tokens`: lowercase, French accents folded
/// ("Décris" → "decris"), apostrophes split ("j'ai" → "j ai"), Arabic normalised
/// (أ/إ/آ → ا, ة → ه, ى → ي, no diacritics). The phrase lists are written in that form.
nonisolated struct SpokenCommandMatcher: Sendable {
    private let phrases: [[String]]
    private let fillers: Set<String>

    /// Polite words that may surround any command, in English, French and Arabic.
    static let politeFillers: Set<String> = [
        "please", "blinder", "hey", "ok", "okay", "now", "can", "could", "would", "you", "for", "me", "pls",
        "s", "il", "te", "vous", "plait", "svp", "maintenant", "peux", "tu", "pourrais", "pouvez",
        "من", "فضلك", "لو", "سمحت", "ممكن", "يا", "الان", "رجاء",
    ]

    init(phrases: [String], fillers: Set<String> = Self.politeFillers) {
        self.phrases = phrases.map(DangerPhrases.tokens).filter { !$0.isEmpty }
        self.fillers = fillers
    }

    /// Whether the whole utterance is exactly one of the phrases (fillers allowed anywhere).
    func matches(_ text: String) -> Bool {
        let words = DangerPhrases.tokens(text)
        guard !words.isEmpty else { return false }
        if phrases.contains(words) { return true } // a phrase that itself contains a filler word
        let kept = words.filter { !fillers.contains($0) }
        guard !kept.isEmpty else { return false }
        return phrases.contains { $0.filter { !fillers.contains($0) } == kept }
    }
}
