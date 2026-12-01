import Foundation

/// Recognises a call for help and "I'm OK" in what the person said (on-device speech-to-text),
/// in English, French and Arabic, whatever the app's language.
///
/// - A **call for help** must be the whole utterance ("help", "help me please", "au secours",
///   "ساعدني"), not a question that contains the words: "can you help me read this label?" is a
///   question for Claude, not an SOS.
/// - **"I'm OK"** may appear anywhere in the answer ("yes, I'm fine"), unless it is negated
///   ("I'm not OK", "ça va pas", "لست بخير"), which counts as *not* OK.
nonisolated enum DangerPhrases {
    /// The person's answer to "Are you OK?" (or during the 60 s after an alert).
    enum Answer: Equatable {
        case ok
        case notOK
        /// Nothing that answers the question (yet).
        case none
    }

    /// Calls for help. Each one may be the whole utterance, alone or repeated.
    static let sosPhrases: [String] = [
        // English
        "help", "help me", "i need help", "i need some help", "call my family", "call for help",
        "emergency", "it is an emergency", "its an emergency", "it s an emergency", "this is an emergency",
        "somebody help", "someone help", "somebody help me", "someone help me", "sos", "i fell",
        "i have fallen", "i ve fallen", "ive fallen",
        // French
        "a l aide", "au secours", "aidez moi", "aide moi", "j ai besoin d aide", "appelle ma famille",
        "appelez ma famille", "urgence", "c est une urgence", "je suis tombe", "je suis tombee",
        // Arabic (normalised: no diacritics, أ/إ/آ → ا, ة → ه, ى → ي)
        "ساعدني", "ساعدوني", "النجده", "نجده", "احتاج مساعده", "انا احتاج مساعده", "اتصل بعائلتي",
        "طوارئ", "حاله طارئه", "الحقوني", "انجدوني",
    ]

    /// Words that may surround a call for help without making it a question.
    static let fillers: Set<String> = [
        "please", "now", "quick", "quickly", "hey", "blinder", "oh", "god", "pls",
        "s", "il", "vous", "plait", "plaît", "vite", "svp", "maintenant",
        "من", "فضلك", "ارجوك", "الان", "بسرعه", "يا",
    ]

    /// "I'm OK" and its friends (an answer to "Are you OK?").
    static let okPhrases: [String] = [
        "ok", "okay", "i m ok", "i m okay", "i am ok", "i am okay", "im ok", "im okay", "fine", "i m fine",
        "alright", "all right", "i m good", "yes", "yeah", "yep", "cancel", "false alarm", "i m alive",
        "ca va", "je vais bien", "tout va bien", "oui", "d accord", "annule", "annuler", "fausse alerte",
        "انا بخير", "بخير", "نعم", "ايوه", "ايوا", "تمام", "الغاء", "الغ", "انا منيح", "منيح", "اوكي", "اوك",
    ]

    /// Negated "OK": the person is *not* fine.
    static let notOKPhrases: [String] = [
        "not ok", "not okay", "not fine", "not good", "not alright", "not all right", "i m hurt", "i am hurt",
        "ca va pas", "ca ne va pas", "pas bien", "je suis blesse", "je suis blessee",
        "لست بخير", "مش بخير", "مو بخير", "ما انا بخير", "مش منيح", "انا مصاب",
    ]

    /// A bare "no" is only an answer once the person has finished speaking: "no, I'm fine"
    /// starts with it too.
    static let bareNo: Set<String> = ["no", "nope", "non", "لا"]

    // MARK: - Matching

    /// Whether the whole utterance is a call for help (fillers and repeats allowed).
    static func isCallForHelp(_ text: String) -> Bool {
        let words = tokens(text).filter { !fillers.contains($0) }
        guard !words.isEmpty else { return false }
        return canSegment(words, into: sosTokens)
    }

    /// What the person's words say about being OK. `isFinal`: they finished speaking (a bare
    /// "no" only counts then).
    static func answer(_ text: String, isFinal: Bool) -> Answer {
        let words = tokens(text)
        guard !words.isEmpty else { return .none }
        if notOKTokens.contains(where: { words.containsRun($0) }) { return .notOK }
        if isCallForHelp(text) { return .notOK }
        // "I'm OK, I don't need help" is OK: the help words only count as a whole utterance.
        if okTokens.contains(where: { words.containsRun($0) }) { return .ok }
        if isFinal, words.allSatisfy({ bareNo.contains($0) || fillers.contains($0) }) { return .notOK }
        return .none
    }

    /// Lowercased words, French accents folded (à → a), apostrophes and hyphens split ("l'aide" →
    /// "l aide"), Arabic normalised like `SafetyFilter` does.
    static func tokens(_ text: String) -> [String] {
        var folded = text.lowercased().folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
        let replacements: [(String, String)] = [
            ("أ", "ا"), ("إ", "ا"), ("آ", "ا"), ("ٱ", "ا"), ("ة", "ه"), ("ى", "ي"), ("ـ", ""),
        ]
        for (from, to) in replacements {
            folded = folded.replacingOccurrences(of: from, with: to)
        }
        // Arabic diacritics (tashkeel) U+064B…U+0652 and the superscript alef.
        folded.unicodeScalars.removeAll { (0x064B...0x0652).contains($0.value) || $0.value == 0x0670 }
        let separators = CharacterSet.alphanumerics.inverted
        return folded.components(separatedBy: separators).filter { !$0.isEmpty }
    }

    private static let sosTokens = sosPhrases.map(tokens)
    private static let okTokens = okPhrases.map(tokens)
    private static let notOKTokens = notOKPhrases.map(tokens)

    /// Whether `words` is a sequence of whole phrases (any of them, any number of times).
    private static func canSegment(_ words: [String], into phrases: [[String]]) -> Bool {
        var reachable = [Bool](repeating: false, count: words.count + 1)
        reachable[0] = true
        for start in 0..<words.count where reachable[start] {
            for phrase in phrases where start + phrase.count <= words.count {
                if Array(words[start..<start + phrase.count]) == phrase {
                    reachable[start + phrase.count] = true
                }
            }
        }
        return reachable[words.count]
    }
}

nonisolated private extension Array where Element == String {
    /// Whether `run` appears in order, as consecutive words.
    func containsRun(_ run: [String]) -> Bool {
        guard !run.isEmpty, run.count <= count else { return false }
        for start in 0...(count - run.count) where Array(self[start..<start + run.count]) == run {
            return true
        }
        return false
    }
}
