import Foundation

/// The spoken questions the phone answers by itself with its own camera (no server):
///
/// - **pointing** — "What am I pointing at?", "What is this?", "Qu'est-ce que je montre ?", "ما هذا الذي أشير إليه؟"
///   (Pointing/: the word or the object under the index finger; no hand in view → the server, as before);
/// - **read** — "Read this", "Read the letter / menu / label", "Lis-moi ça", "اقرأ هذا" (Documents/);
/// - **product** — "What product is this?", "Scan the barcode", "Quel est ce produit ?", "ما هذا المنتج؟"
///   (Documents/: the barcode looked up on Open Food Facts);
/// - **continue** — "Continue", "La suite", "تابع": the next part of a long text (only while one is waiting).
///
/// Like the SOS check (Safety/DangerPhrases), the WHOLE utterance must be one of these, with only polite
/// fillers around it, in any of the three languages whatever the app's language: "read this sign from
/// earlier" or "what is this street called" stay questions for the server.
nonisolated enum VisionQuestion: Equatable, Sendable {
    case pointing
    /// `thing`: the noun the person said ("menu", "lettre", "الملصق"), nil for "read this".
    case read(thing: String?)
    case product
    case continueReading

    /// Parses one utterance (on-device speech-to-text). nil: not one of ours, ask the server.
    static func parse(_ text: String) -> VisionQuestion? {
        var words = DangerPhrases.tokens(text)
        words = Self.trimmed(words)
        guard !words.isEmpty else { return nil }
        if matchesAny(words, continuePhrases) { return .continueReading }
        if matchesAny(words, pointingPhrases) { return .pointing }
        if matchesAny(words, productPhrases) { return .product }
        if let thing = readRequest(words) { return .read(thing: thing.isEmpty ? nil : thing) }
        return nil
    }

    // MARK: - Phrases (normalised like DangerPhrases.tokens: lowercase, accents folded, Arabic أ→ا ة→ه ى→ي)

    static let pointingPhrases: [[String]] = [
        // English
        "what am i pointing at", "what am i pointing to", "what am i pointing at now", "what i am pointing at",
        "what is this", "what s this", "whats this", "what is that", "what s that", "whats that",
        "what is this thing", "what is that thing", "what is my finger on", "what is my finger pointing at",
        "what am i touching", "what does my finger point at",
        // French
        "qu est ce que je montre", "qu est ce que je montre du doigt", "qu est ce que je pointe",
        "qu est ce que je pointe du doigt", "je montre quoi", "je pointe quoi", "qu est ce que c est",
        "qu est ce que c est que ca", "c est quoi", "c est quoi ca", "c est quoi ce truc", "qu est ce que je touche",
        "que montre mon doigt",
        // Arabic (normalised)
        "ما هذا الذي اشير اليه", "ما هذا الذي اشير له", "ما الذي اشير اليه", "الى ماذا اشير", "الى ما اشير",
        "على ماذا اشير", "ماذا اشير", "ما هذا", "ما هذه", "ما هذا الشيء", "شو هذا", "شو هيدا", "شو هيدي", "شو هاد",
        "شو هاي", "ايش هذا", "ايش هذه", "شو عم اشر عليه", "على شو عم اشر", "شو هيدا يلي عم اشر عليه",
    ].map(DangerPhrases.tokens)

    static let productPhrases: [[String]] = [
        "what product is this", "what is this product", "what s this product", "which product is this",
        "scan this", "scan the barcode", "scan this barcode", "read the barcode", "read this barcode", "scan it",
        "quel est ce produit", "c est quel produit", "c est quoi ce produit", "scanne ca", "scanne le code barre",
        "scanne le code barres", "lis le code barre", "lis le code barres", "scanner le code barre",
        "ما هذا المنتج", "ما هو هذا المنتج", "شو هيدا المنتج", "شو هالمنتج", "امسح الباركود", "اقرا الباركود",
        "امسح هذا", "اقرا الرمز الشريطي", "امسح الرمز الشريطي",
    ].map(DangerPhrases.tokens)

    static let continuePhrases: [[String]] = [
        "continue", "continue reading", "keep reading", "go on", "more", "read more", "next", "next part",
        "continuer", "continue de lire", "continue a lire", "la suite", "suite", "lis la suite", "encore",
        "تابع", "تابع القراءه", "كمل", "كملي", "اكمل", "استمر", "المزيد", "بعد", "الباقي", "كمل القراءه",
    ].map(DangerPhrases.tokens)

    /// Verbs that ask to read ("read", "lis", "اقرأ"), with their "me" ("read me", "lis-moi", "اقرأ لي").
    static let readVerbs: Set<String> = [
        "read", "lis", "lisez", "lire", "relis", "اقرا", "اقري", "اقرئي", "اقرالي", "اقريلي", "اقرئيلي", "قرا",
    ]
    static let mePronouns: Set<String> = ["me", "moi", "لي", "الي"]
    /// "this", "the", "my"… and the bare object pronouns ("read it", "lis-le", "اقرأها").
    static let determiners: Set<String> = [
        "this", "that", "the", "my", "it", "these", "those", "out", "aloud",
        "ceci", "cela", "ca", "ce", "cet", "cette", "le", "la", "l", "les", "mon", "ma", "mes", "ces",
        "هذا", "هذه", "هيدا", "هيدي", "هاد", "هاي", "ها", "هذي",
    ]
    /// What may be read: papers and packages, in the three languages (Arabic with and without "ال").
    static let readables: Set<String> = [
        "letter", "menu", "label", "page", "document", "text", "receipt", "package", "packet", "box", "paper",
        "bill", "card", "note", "leaflet", "instructions", "ingredients", "bottle", "prescription", "envelope",
        "form", "ticket", "book", "writing", "list", "notice", "sheet",
        "lettre", "etiquette", "texte", "recu", "emballage", "boite", "papier", "facture", "carte", "notice",
        "ingredients", "bouteille", "ordonnance", "enveloppe", "formulaire", "livre", "ecriture", "liste", "feuille",
        "courrier", "ticket", "paquet",
        "رساله", "الرساله", "قائمه", "القائمه", "منيو", "المنيو", "ملصق", "الملصق", "ورقه", "الورقه", "نص", "النص",
        "وصفه", "الوصفه", "فاتوره", "الفاتوره", "علبه", "العلبه", "كتابه", "الكتابه", "المكتوب", "ليبل", "الليبل",
        "صفحه", "الصفحه", "مستند", "المستند", "مكونات", "المكونات", "الكتاب", "كتاب", "الظرف", "الايصال", "الوصل",
        "الكرتونه", "القنينه", "الزجاجه", "الدواء",
    ]
    /// Polite words around a request ("please", "can you", "s'il te plaît", "من فضلك", "Blinder").
    static let fillers: Set<String> = [
        "please", "can", "could", "would", "you", "will", "for", "me", "hey", "blinder", "now", "just", "out", "loud",
        "aloud", "ok", "okay", "to",
        "s", "il", "te", "vous", "plait", "svp", "peux", "pouvez", "tu", "est", "ce", "que", "moi", "pour",
        "maintenant", "merci",
        "من", "فضلك", "لو", "سمحت", "ارجوك", "ممكن", "بليز", "يا", "الان", "هلق",
    ]

    // MARK: - Matching

    /// "read" + optional "me" + optional "this/the/my" + optional thing ("menu"), nothing else but fillers.
    /// Returns the thing ("" for none), nil when it is not a request to read.
    static func readRequest(_ words: [String]) -> String? {
        guard let verbIndex = words.firstIndex(where: readVerbs.contains) else {
            // "what's written here?" / "qu'est-ce qui est écrit ?" / "شو مكتوب هون؟"
            return matchesAny(words, writtenPhrases) ? "" : nil
        }
        guard words[..<verbIndex].allSatisfy(fillers.contains) else { return nil }
        var thing = ""
        for word in words[(verbIndex + 1)...] {
            if readables.contains(word), thing.isEmpty {
                thing = word
            } else if !(mePronouns.contains(word) || determiners.contains(word) || fillers.contains(word)) {
                return nil // "read the sign we passed", "lis le panneau"…: for the server
            }
        }
        return thing
    }

    static let writtenPhrases: [[String]] = [
        "what is written here", "what s written here", "what does it say here", "what is written on this",
        "what s written on this", "what does this say", "qu est ce qui est ecrit", "qu est ce qui est ecrit ici",
        "qu est ce qui est ecrit la", "c est ecrit quoi", "que dit ce papier", "ماذا مكتوب هنا", "ما المكتوب هنا",
        "شو مكتوب", "شو مكتوب هون", "شو مكتوب هنا", "ايش مكتوب", "ايش مكتوب هنا", "ماذا كتب هنا",
    ].map(DangerPhrases.tokens)

    /// Whether `words` (fillers already trimmed off both ends) is exactly one of `phrases`.
    static func matchesAny(_ words: [String], _ phrases: [[String]]) -> Bool {
        phrases.contains { $0 == words }
    }

    /// Leading and trailing fillers off ("blinder what is this please" → "what is this"); inner ones stay.
    static func trimmed(_ words: [String]) -> [String] {
        let edgeFillers: Set<String> = ["please", "hey", "blinder", "ok", "okay", "now", "svp", "merci", "maintenant",
                                        "من", "فضلك", "لو", "سمحت", "ارجوك", "يا", "الان", "بليز"]
        var slice = words[...]
        // "s il te plait" / "s il vous plait" at the end.
        for tail in [["s", "il", "te", "plait"], ["s", "il", "vous", "plait"]] where slice.count > tail.count {
            if Array(slice.suffix(tail.count)) == tail { slice = slice.dropLast(tail.count) }
        }
        while let first = slice.first, edgeFillers.contains(first), slice.count > 1 { slice = slice.dropFirst() }
        while let last = slice.last, edgeFillers.contains(last), slice.count > 1 { slice = slice.dropLast() }
        return Array(slice)
    }
}
