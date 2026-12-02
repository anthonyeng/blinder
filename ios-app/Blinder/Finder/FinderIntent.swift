import Foundation

/// "Find my cup", "Trouve ma tasse", "أين الكوب": a live search for a thing the phone can detect.
///
/// Like the SOS phrases, only a whole utterance counts: a request word ("find", "where is", "trouve",
/// "où est", "أين", "ابحث عن"), then only fillers and the name of a thing the detectors know. So the
/// present tense starts the finder, and a memory question ("where did I leave my keys?", "où ai-je
/// laissé mes clés ?", "أين تركت مفاتيحي؟", "have you seen my cup?") does not match and still goes to
/// the server, which searches the last 10 minutes of frames.
nonisolated enum FinderIntent {
    /// The request words (folded), longest first so "where is" wins over nothing and "find me" over "find".
    static let requests: [String] = [
        // English
        "find", "find me", "help me find", "help me to find", "where is", "where's", "wheres", "where are",
        "look for", "search for", "locate", "guide me to", "lead me to", "take me to", "i'm looking for",
        "im looking for", "i am looking for", "start finding", "find where", "can you find", "could you find",
        "please find", "help me locate", "point me to",
        // French
        "trouve", "trouve-moi", "trouver", "aide-moi à trouver", "aidez-moi à trouver", "cherche", "cherche-moi",
        "recherche", "où est", "où sont", "où se trouve", "où se trouvent", "localise", "guide-moi vers",
        "guide-moi jusqu'à", "emmène-moi à", "je cherche", "peux-tu trouver", "pouvez-vous trouver", "trouvez",
        // Arabic (normalised)
        "اين", "وين", "فين", "ابحث عن", "ابحثي عن", "دور على", "دورلي على", "جد", "اوجد", "اعثر على",
        "ساعدني في ايجاد", "ساعدني اجد", "ساعدني الاقي", "خذني الى", "دلني على", "اين يوجد", "اين توجد", "اين هو",
        "اين هي", "لاقيلي", "انا ابحث عن", "بدي لاقي", "وين في",
    ]

    /// Before the request ("hey Blinder, find…") or after the thing ("…please").
    static let fillers: Set<String> = [
        "hey", "blinder", "please", "ok", "okay", "now", "for", "me", "right", "quickly", "again",
        "s", "il", "te", "plait", "vous", "stp", "svp", "maintenant", "vite",
        "يا", "بليندر", "من", "فضلك", "لو", "سمحت", "الان", "بسرعه", "ممكن",
    ]

    /// Between the request and the thing: "my", "the", "a", "ma", "mon", "mes", "la", "une"…
    static let determiners: Set<String> = [
        "my", "the", "a", "an", "some", "our", "his", "her", "your", "this", "that",
        "ma", "mon", "mes", "la", "le", "les", "l", "un", "une", "des", "du", "de", "d", "notre", "nos", "ton", "ta",
        "tes", "votre", "vos", "moi",
    ]

    /// "Stop", "arrête", "توقف" and friends: the whole utterance, while a finder runs.
    static let stopPhrases: [String] = [
        "stop", "stop it", "stop finding", "stop looking", "stop searching", "stop the finder", "cancel", "enough",
        "that's enough", "found it", "i found it", "got it", "i've got it", "i have it", "never mind",
        "arrête", "arrête-toi", "arrêter", "arrête de chercher", "annule", "ça suffit", "c'est bon", "je l'ai",
        "je l'ai trouvé", "je l'ai trouvée", "trouvé", "laisse tomber",
        "توقف", "اوقف", "وقف", "قف", "خلاص", "كفى", "بس", "الغاء", "وجدته", "لقيته", "وجدتها", "لقيتها",
    ]

    private static let requestTokens: [[String]] = requests.map(DangerPhrases.tokens).sorted { $0.count > $1.count }
    private static let stopMatcher = UtteranceMatcher(phrases: stopPhrases,
                                                      fillers: ["please", "blinder", "now", "s", "il", "te", "plait",
                                                                "يا", "بليندر", "الان", "ok", "okay"])

    /// The vocabulary id to find, or nil when the utterance is not a live "find" request for a
    /// thing the phone can detect.
    static func target(in text: String, lexicon: FinderLexicon = .bundled) -> String? {
        var words = DangerPhrases.tokens(text)
        while let first = words.first, fillers.contains(first) { words.removeFirst() }
        while let last = words.last, fillers.contains(last) || last == "it" { words.removeLast() }
        guard let request = requestTokens.first(where: { words.starts(with: $0) }) else { return nil }
        var rest = Array(words.dropFirst(request.count))
        while let first = rest.first, determiners.contains(first) { rest.removeFirst() }
        return lexicon.object(named: rest)
    }

    static func isStop(_ text: String) -> Bool {
        stopMatcher.matches(text)
    }
}
