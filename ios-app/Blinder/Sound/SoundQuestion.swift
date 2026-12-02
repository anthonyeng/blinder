import Foundation

/// A whole-utterance phrase list, like the SOS phrases (`DangerPhrases`): the person's words, with
/// the fillers removed, must be exactly one of the phrases (also with the fillers removed). Words
/// are folded the same way (`DangerPhrases.tokens`: case, French accents, apostrophes, Arabic
/// letter forms and diacritics), so "Qu'est-ce que je viens d'entendre ?" and "qu est ce que je
/// viens d entendre" are the same.
nonisolated struct UtteranceMatcher: Sendable {
    let fillers: Set<String>
    private let phrases: Set<[String]>

    init(phrases: [String], fillers: Set<String>) {
        self.fillers = fillers
        self.phrases = Set(phrases.map { DangerPhrases.tokens($0).filter { !fillers.contains($0) } }.filter { !$0.isEmpty })
    }

    func matches(_ text: String) -> Bool {
        let words = DangerPhrases.tokens(text).filter { !fillers.contains($0) }
        return !words.isEmpty && phrases.contains(words)
    }
}

/// "What did I just hear?" in English, French and Arabic, whatever the app's language. Answered on
/// the phone from the sound log (`SoundAnswer`); only the whole utterance counts, so "what did I
/// just pass?" or "did you hear what the sign says?" still go to the server.
nonisolated enum SoundQuestion {
    static let phrases: [String] = [
        // English
        "what did i hear", "what have i heard", "what was that sound", "what was that noise", "what is that sound",
        "what is that noise", "what's that sound", "what's that noise", "whats that sound", "whats that noise",
        "what sound was that", "what noise was that", "what sound is that", "what noise is that", "what did you hear",
        "what have you heard", "what sounds did you hear", "what sounds did i hear", "what was the sound",
        "what was the noise", "did you hear that", "what can you hear", "what do you hear", "what was that i heard",
        "tell me what i heard", "tell me what you heard", "what sounds were there", "what did that sound like",
        // French
        "qu'est-ce que je viens d'entendre", "qu'est-ce que j'ai entendu", "qu'est-ce que tu as entendu",
        "qu'est-ce que vous avez entendu", "qu'ai-je entendu", "qu'as-tu entendu", "qu'avez-vous entendu",
        "c'était quoi ce bruit", "c'était quoi ce son", "c'est quoi ce bruit", "c'est quoi ce son", "quel est ce bruit",
        "quel est ce son", "quel était ce bruit", "quel était ce son", "qu'est-ce que c'était que ce bruit",
        "qu'est-ce que c'était ce bruit", "qu'est-ce que c'est que ce bruit", "qu'est-ce que c'était", "tu as entendu",
        "as-tu entendu", "avez-vous entendu", "quel bruit", "quel son", "qu'est-ce que tu entends",
        "qu'entends-tu", "quels sons as-tu entendus", "ce que j'ai entendu", "ce que je viens d'entendre",
        // Arabic (normalised like the SOS phrases)
        "ماذا سمعت", "ما الذي سمعته", "ما الذي سمعت", "ماذا سمعنا", "ما هذا الصوت", "ما ذلك الصوت", "ما كان ذلك الصوت",
        "ما كان هذا الصوت", "ماذا كان ذلك الصوت", "ماذا كان هذا الصوت", "ما هو هذا الصوت", "ما الصوت الذي سمعته",
        "شو هالصوت", "شو هذا الصوت", "شو هيدا الصوت", "شو كان هالصوت", "شو سمعت", "ايش هالصوت", "ايش هذا الصوت",
        "هل سمعت ذلك", "هل سمعت هذا", "ماذا تسمع", "شو عم تسمع", "ما هي الاصوات التي سمعتها",
    ]

    /// Words that may surround the question: "just", "right now", "Blinder", "please", "à l'instant",
    /// "للتو", "قبل قليل"…
    static let fillers: Set<String> = [
        "just", "now", "right", "blinder", "hey", "please", "ok", "okay", "so", "there", "recently", "again",
        "s", "il", "te", "plait", "vous", "stp", "svp", "maintenant", "a", "l", "instant", "donc", "dis", "moi",
        "juste", "alors", "tout", "heure",
        "للتو", "الان", "يا", "بليندر", "من", "فضلك", "لو", "سمحت", "قبل", "قليل", "توا", "هلق", "هلا",
    ]

    private static let matcher = UtteranceMatcher(phrases: phrases, fillers: fillers)

    static func isAsking(_ text: String) -> Bool {
        matcher.matches(text)
    }
}
