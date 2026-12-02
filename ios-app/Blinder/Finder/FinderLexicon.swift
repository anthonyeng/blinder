import Foundation

/// The object words the finder understands, in English, French and Arabic: the names in
/// shared/vocabulary.json (the items the phone's detectors name) plus a small table of other words
/// people use, ported from the server's `ask/lexicon.py` (synonyms, informal words, Arabic broken
/// plurals). Only things a box detector can find are kept (YOLO11, Everyday, YOLOE-Blinder; a whole
/// scene like "pharmacy" has no box to follow).
///
/// Words are folded like the SOS phrases (`DangerPhrases.tokens`). Arabic also loses its article and
/// clitics (الكوب → كوب, بالمفاتيح → مفاتيح), a possessive ending (كوبي, مفاتيحي, نظارتي → نظاره) and
/// common plural endings; French and English lose a plural -s / -x.
nonisolated struct FinderLexicon: Sendable {
    /// Folded name (words joined by one space) → vocabulary id.
    private let names: [String: String]

    /// Other words for the same things (lexicon.py's EXTRA_WORDS, plus a few phone words).
    static let extraWords: [String: [String]] = [
        "door": ["doorway", "entrance", "entrée", "ابواب", "مدخل"],
        "person": ["someone", "somebody", "man", "woman", "child", "kid", "quelqu'un", "homme", "femme", "enfant",
                   "رجل", "امراه", "طفل", "احد"],
        "car": ["vehicle", "véhicule", "مركبه"],
        "bicycle": ["bike", "bicyclette", "بسكليت"],
        "motorcycle": ["motorbike", "موتوسيكل"],
        "bus": ["autobus", "باص"],
        "bench": ["مقاعد", "كنبه"],
        "chair": ["seat", "siège", "كراسي"],
        "toilet": ["restroom", "bathroom", "wc", "حمام", "تواليت"],
        "sink": ["lavabo", "مجلى"],
        "refrigerator": ["refrigerator", "frigo", "براد"],
        "cup": ["mug", "fanjan", "فنجان", "اكواب", "mugs"],
        "bottle": ["قنينه"],
        "laptop": ["computer", "ordinateur", "حاسوب", "لابتوب", "كمبيوتر"],
        "cell_phone": ["cell phone", "mobile", "portable", "iphone", "smartphone", "telephone", "تلفون", "موبايل",
                       "جوال", "تليفون"],
        "tv": ["tv", "screen", "télé", "écran", "تلفزيون", "شاشه"],
        "keys": ["key", "clé", "clef", "مفتاح"],
        "glasses": ["spectacles", "lunette", "نظاره"],
        "trash_can": ["bin", "trash", "garbage can", "دلو قمامه", "حاويه"],
        "stairs": ["staircase", "stairway", "steps", "escaliers", "marches", "سلم", "سلالم", "درجات"],
        "remote": ["remote", "ريموت"],
        "headphones": ["earphones", "earbuds", "airpods", "سماعه"],
        "book": ["كتب"],
        "dog": ["كلاب"],
        "wallet": ["purse", "porte monnaie"],
    ]

    init(vocabulary: Vocabulary, findable: Set<String>, extra: [String: [String]] = Self.extraWords) {
        var names: [String: String] = [:]
        // The vocabulary's own names first; another word never takes a name's place.
        for item in vocabulary.items where findable.contains(item.id) {
            for name in [item.en, item.fr, item.ar] {
                let key = Self.key(name)
                if !key.isEmpty, names[key] == nil { names[key] = item.id }
            }
        }
        for (id, words) in extra.sorted(by: { $0.key < $1.key }) where findable.contains(id) {
            for word in words {
                let key = Self.key(word)
                if !key.isEmpty, names[key] == nil { names[key] = id }
            }
        }
        self.names = names
    }

    /// The ids a box detector can report and the finder can follow: YOLO11's (the vocabulary items
    /// with a COCO label), Everyday's and YOLOE-Blinder's vocabulary ids.
    static func findableIDs(vocabulary: Vocabulary, everyday: EverydayLabels?, open: OpenVocabulary) -> Set<String> {
        var ids = vocabulary.yoloIDs
        if let everyday { ids.formUnion(everyday.ids) }
        ids.formUnion(open.vocabularyIDs.values)
        return ids.filter(vocabulary.contains)
    }

    /// The bundled vocabulary and detectors' labels.
    static let bundled: FinderLexicon = {
        let vocabulary = Vocabulary.bundled
        return FinderLexicon(vocabulary: vocabulary,
                             findable: findableIDs(vocabulary: vocabulary, everyday: .bundled(), open: vocabulary.open))
    }()

    var count: Int { names.count }

    /// The thing named by exactly these words (already folded by `DangerPhrases.tokens`), or nil.
    func object(named words: [String]) -> String? {
        guard !words.isEmpty else { return nil }
        let bare = words.map(Self.withoutArticle)
        for candidate in [words, bare] {
            if let id = names[candidate.joined(separator: " ")] { return id }
        }
        // The last word may carry a plural or (in Arabic) a possessive ending: "cups", "mes clés", "مفاتيحي".
        guard let last = bare.last else { return nil }
        let head = bare.dropLast()
        for form in Self.forms(of: last) {
            if let id = names[(head + [form]).joined(separator: " ")] { return id }
        }
        return nil
    }

    // MARK: - Folding

    /// A name in matching form: folded words without the Arabic article.
    static func key(_ text: String) -> String {
        DangerPhrases.tokens(text).map(withoutArticle).joined(separator: " ")
    }

    private static let arabicLetters = CharacterSet(charactersIn: "\u{0621}"..."\u{064A}")

    static func isArabic(_ word: String) -> Bool {
        word.unicodeScalars.contains { arabicLetters.contains($0) }
    }

    /// الكوب → كوب, والكوب → كوب, بالكوب → كوب, للكوب → كوب (normalised Arabic).
    static func withoutArticle(_ word: String) -> String {
        guard isArabic(word) else { return word }
        for prefix in ["وال", "فال", "بال", "كال", "لل", "ال"] where word.hasPrefix(prefix) && word.count - prefix.count >= 2 {
            return String(word.dropFirst(prefix.count))
        }
        return word
    }

    /// Other forms of a word to try: singular, without a clitic or a possessive ending.
    static func forms(of word: String) -> [String] {
        var forms: [String] = []
        if isArabic(word) {
            var bases = [word]
            // One clitic letter before the word: و ف ب ك ل.
            if let first = word.first, "وفبكل".contains(first), word.count >= 4 {
                bases.append(withoutArticle(String(word.dropFirst())))
            }
            for base in bases {
                forms.append(base)
                // Possessive endings: كوبي (my cup), كوبك, كوبه, كوبها, كوبنا; a ta marbuta shows as ت then.
                for suffix in ["ها", "نا", "كم", "ي", "ك", "ه"] where base.hasSuffix(suffix) && base.count - suffix.count >= 2 {
                    let stem = String(base.dropLast(suffix.count))
                    forms.append(stem)
                    if stem.hasSuffix("ت") { forms.append(String(stem.dropLast()) + "ه") }
                }
                if base.count >= 4, base.hasSuffix("ات") {
                    forms.append(String(base.dropLast(2)) + "ه")
                    forms.append(String(base.dropLast(2)))
                }
                for ending in ["ين", "ون", "ان"] where base.count >= 4 && base.hasSuffix(ending) {
                    forms.append(String(base.dropLast(2)))
                }
            }
        } else if word.count > 3 {
            if word.hasSuffix("ies") { forms.append(String(word.dropLast(3)) + "y") }
            if word.hasSuffix("aux") { forms.append(String(word.dropLast(3)) + "al") }
            if word.hasSuffix("es") { forms.append(String(word.dropLast(2))) }
            if word.hasSuffix("s") || word.hasSuffix("x"), !word.hasSuffix("ss") { forms.append(String(word.dropLast())) }
        }
        return forms.filter { $0 != word }
    }
}
