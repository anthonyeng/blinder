import Foundation

/// Hard rule 1: Blinder never says that something is safe or that the way is clear.
///
/// The server already filters every answer before it is spoken. The phone filters again
/// whenever *it* speaks server text with the offline voice (AVSpeechSynthesizer), so the rule
/// holds even if the server's audio is unavailable. Both sides read the same word lists from
/// `shared/safety_terms.json` and are tested against the same `shared/safety_cases.json`.
///
/// How a sentence is checked:
/// - English and French: case-insensitive whole-word / whole-phrase match. A word boundary is
///   anything that is not a letter, digit or underscore — the same as `\w` on the server — so
///   a hyphen is a boundary ("safe-ish" is blocked) while an underscore is not. Accents
///   matter, so French "sur" (on) is allowed while "sûr" (safe, sure) is not.
/// - Arabic: the text is normalized (diacritics and tatweel removed, أ/إ/آ/ٱ → ا, ة → ه,
///   ى → ي), every word has common prefixes stripped (و، ف، ب، ك، ل، ال …), and the result is
///   compared with a list of stems (آمن، أمان …). Arabic phrases are matched after the same
///   normalization.
/// - All three languages are always checked, whatever language the answer is in.
nonisolated struct SafetyFilter: Sendable {
    /// One regex for every English and French word and phrase.
    private let latinPattern: NSRegularExpression?
    private let arabicStems: Set<String>
    /// Longest first, so "وال" is tried before "و".
    private let arabicPrefixes: [String]
    private let arabicPhrases: [String]

    init(termsJSON: Data) throws {
        let terms = try JSONDecoder().decode(Terms.self, from: termsJSON)
        let latinTerms = terms.en.words + terms.en.phrases + terms.fr.words + terms.fr.phrases
        latinPattern = try Self.makeLatinPattern(latinTerms)
        arabicStems = Set(terms.ar.stems.map(Self.normalizeArabic))
        arabicPrefixes = terms.ar.prefixes.map(Self.normalizeArabic).sorted { $0.count > $1.count }
        arabicPhrases = terms.ar.phrases.map(Self.normalizeArabic)
    }

    /// The bundled copy of shared/safety_terms.json.
    static let bundled: SafetyFilter? = {
        guard let url = Bundle.main.url(forResource: "safety_terms", withExtension: "json"),
              let data = try? Data(contentsOf: url)
        else { return nil }
        return try? SafetyFilter(termsJSON: data)
    }()

    // MARK: - Checking

    /// True when the sentence must never be spoken.
    func isBlocked(_ sentence: String) -> Bool {
        let text = Self.normalizeLatin(sentence)
        if let latinPattern,
           latinPattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
            return true
        }
        return containsArabicTerm(sentence)
    }

    /// Removes every blocked sentence. Returns nil when nothing is left, so the caller can
    /// speak the "not sure" phrase instead.
    func filter(_ answer: String) -> (text: String?, hits: Int) {
        let sentences = Self.splitSentences(answer)
        let kept = sentences.filter { !isBlocked($0) }
        let text = kept.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return (text.isEmpty ? nil : text, sentences.count - kept.count)
    }

    // MARK: - Sentence splitting

    /// Splits after . ! ? … and the Arabic question mark ؟, keeping the punctuation.
    static func splitSentences(_ text: String) -> [String] {
        var sentences: [String] = []
        var current = ""
        for character in text {
            current.append(character)
            if ".!?…؟\n".contains(character) {
                appendTrimmed(current, to: &sentences)
                current = ""
            }
        }
        appendTrimmed(current, to: &sentences)
        return sentences
    }

    private static func appendTrimmed(_ piece: String, to sentences: inout [String]) {
        let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, trimmed.contains(where: \.isLetter) {
            sentences.append(trimmed)
        }
    }

    // MARK: - English / French

    private static func makeLatinPattern(_ terms: [String]) throws -> NSRegularExpression? {
        let alternatives = terms
            .map { normalizeLatin($0) }
            .filter { !$0.isEmpty }
            .sorted { $0.count > $1.count }
            .map { term in
                // Escape regex characters, then let any run of whitespace separate words.
                NSRegularExpression.escapedPattern(for: term)
                    .replacingOccurrences(of: " ", with: "\\s+")
            }
        guard !alternatives.isEmpty else { return nil }
        // Whole words only: not preceded or followed by a word character. `[\p{L}\p{N}_]` is
        // what Python's `\w` matches on the server (letters, digits, underscore — not "-").
        let word = "[\\p{L}\\p{N}_]"
        let pattern = "(?<!" + word + ")(?:" + alternatives.joined(separator: "|") + ")(?!" + word + ")"
        return try NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    /// Unicode-normalizes, unifies apostrophes and collapses whitespace.
    static func normalizeLatin(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .lowercased()
    }

    // MARK: - Arabic

    private func containsArabicTerm(_ sentence: String) -> Bool {
        let normalized = Self.normalizeArabic(sentence)
        let words = normalized.split { !$0.isLetter }.map(String.init)
        guard !words.isEmpty else { return false }

        for word in words where candidates(for: word).contains(where: arabicStems.contains) {
            return true
        }
        // Phrases: compare on word boundaries by padding both sides with spaces.
        let padded = " " + words.joined(separator: " ") + " "
        return arabicPhrases.contains { phrase in
            let phraseWords = phrase.split { !$0.isLetter }.joined(separator: " ")
            return !phraseWords.isEmpty && padded.contains(" " + phraseWords + " ")
        }
    }

    /// The word itself plus the word with up to two prefixes removed ("وبالأمان" → "امان").
    private func candidates(for word: String) -> [String] {
        var result = [word]
        var frontier = [word]
        for _ in 0..<2 {
            var next: [String] = []
            for candidate in frontier {
                for prefix in arabicPrefixes where candidate.hasPrefix(prefix) && candidate.count - prefix.count >= 2 {
                    next.append(String(candidate.dropFirst(prefix.count)))
                }
            }
            result += next
            frontier = next
        }
        return result
    }

    static func normalizeArabic(_ text: String) -> String {
        var output = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x064B...0x065F, 0x0670, 0x0640:
                continue // harakat (vowel marks), superscript alef, tatweel
            case 0x0623, 0x0625, 0x0622, 0x0671:
                output.append("\u{0627}") // أ إ آ ٱ → ا
            case 0x0629:
                output.append("\u{0647}") // ة → ه
            case 0x0649:
                output.append("\u{064A}") // ى → ي
            default:
                output.append(scalar)
            }
        }
        return String(output)
    }

    // MARK: - JSON shape

    private struct Terms: Decodable {
        struct Latin: Decodable {
            let words: [String]
            let phrases: [String]
        }

        struct Arabic: Decodable {
            let stems: [String]
            let prefixes: [String]
            let phrases: [String]
        }

        let en: Latin
        let fr: Latin
        let ar: Arabic
    }
}
