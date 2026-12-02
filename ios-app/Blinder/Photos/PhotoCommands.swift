import Foundation

/// "Describe my last photo" / "Décris ma dernière photo" / "صف آخر صورة" and "Describe what I
/// copied": whole-utterance commands, intercepted before the question goes to the server.
nonisolated enum PhotoCommand: Equatable, Sendable {
    /// The most recent image in the photo library (WhatsApp saves received photos there).
    case lastPhoto
    /// An image on the clipboard (WhatsApp → touch and hold the photo → Copy).
    case copiedImage
}

nonisolated enum PhotoCommands {
    /// Written normalised (see `SpokenCommandMatcher`): no accents, Arabic آ → ا, ة → ه.
    static let lastPhotoPhrases: [String] = [
        // English
        "describe my last photo", "describe the last photo", "describe my latest photo", "describe the latest photo",
        "describe my last picture", "describe the last picture", "describe my last image", "describe the last image",
        "describe my last screenshot", "describe the photo i received", "describe the last photo i received",
        "describe the photo i just received", "what s in my last photo", "what is in my last photo",
        "what s in the last photo", "what is in the last photo", "what s on my last photo",
        // French
        "decris ma derniere photo", "decris la derniere photo", "decrire ma derniere photo", "decrivez ma derniere photo",
        "decris ma derniere image", "decris la derniere image", "decris la photo que j ai recue",
        "decris la derniere photo que j ai recue", "qu y a t il sur ma derniere photo",
        "qu est ce qu il y a sur ma derniere photo", "decris moi ma derniere photo",
        // Arabic
        "صف اخر صوره", "صف لي اخر صوره", "صف اخر صوره وصلتني", "صف الصوره الاخيره", "صف لي الصوره الاخيره",
        "ماذا في اخر صوره", "ما في اخر صوره", "صف اخر صوره عندي", "شو في اخر صوره",
    ]

    static let copiedImagePhrases: [String] = [
        // English
        "describe what i copied", "describe what i just copied", "describe the copied image", "describe the copied photo",
        "describe the copied picture", "describe the image i copied", "describe the photo i copied",
        "describe the picture i copied", "describe my clipboard", "describe the clipboard", "what did i copy",
        "what s on my clipboard", "what is on my clipboard",
        // French
        "decris ce que j ai copie", "decrire ce que j ai copie", "decrivez ce que j ai copie", "decris l image copiee",
        "decris la photo copiee", "decris l image que j ai copiee", "decris la photo que j ai copiee",
        "decris le presse papiers", "qu est ce que j ai copie",
        // Arabic
        "صف ما نسخته", "صف ما نسخت", "صف لي ما نسخته", "صف الصوره المنسوخه", "صف الصوره التي نسختها", "صف الحافظه",
        "ماذا نسخت",
    ]

    private static let lastPhoto = SpokenCommandMatcher(phrases: lastPhotoPhrases)
    private static let copiedImage = SpokenCommandMatcher(phrases: copiedImagePhrases)

    static func parse(_ text: String) -> PhotoCommand? {
        if lastPhoto.matches(text) { return .lastPhoto }
        if copiedImage.matches(text) { return .copiedImage }
        return nil
    }
}
