import Foundation

/// Every sentence "Describe a photo" says or shows, in English, French and Arabic (the same pattern
/// as NarrationText; BlinderTests/PhotoDescribeTests checks all three languages and the "safe" filter).
nonisolated enum PhotoText {
    enum Phrase: String, CaseIterable, Sendable {
        case askLibraryAccess, libraryDenied, noPhotos, noPhotosLimited, clipboardEmpty, notAnImage
        case describing, offlineNotReady, switchedOff
        case describePhoto, describeHint, lastPhotoAction, copiedAction, describingLabel
        case sectionTitle, sectionToggle, sectionFooter
    }

    // swiftlint:disable line_length
    private static let table: [Phrase: Trilingual] = [
        .askLibraryAccess: Trilingual("To describe your last photo, Blinder needs to read your photo library. Only the photo you ask about is sent to be described, and it is not kept. Your iPhone will now ask you.",
                                      "Pour décrire votre dernière photo, Blinder doit lire vos photos. Seule la photo demandée est envoyée pour être décrite, et elle n'est pas gardée. Votre iPhone va maintenant vous le demander.",
                                      "لوصف آخر صورة، يحتاج Blinder إلى قراءة مكتبة الصور. تُرسل الصورة التي تطلبها فقط لوصفها، ولا يتم الاحتفاظ بها. سيسألك هاتفك الآن."),
        .libraryDenied: Trilingual("Blinder can't read your photos. You can allow it in the Settings app, under Privacy, Photos. Or use the Describe a photo button to choose one.",
                                   "Blinder ne peut pas lire vos photos. Vous pouvez l'autoriser dans l'app Réglages, sous Confidentialité, Photos. Ou utilisez le bouton Décrire une photo pour en choisir une.",
                                   "لا يستطيع Blinder قراءة صورك. يمكنك السماح بذلك في تطبيق الإعدادات، ضمن الخصوصية، الصور. أو استخدم زر صف صورة لاختيار صورة."),
        .noPhotos: Trilingual("I can't find any photo to describe.", "Je ne trouve aucune photo à décrire.", "لا أجد أي صورة لوصفها."),
        .noPhotosLimited: Trilingual("I can't find a photo Blinder may read. You chose to share only some photos with Blinder; you can change that in the Settings app.",
                                     "Je ne trouve pas de photo que Blinder peut lire. Vous n'avez partagé que certaines photos avec Blinder ; vous pouvez changer cela dans l'app Réglages.",
                                     "لا أجد صورة يُسمح لـ Blinder بقراءتها. لقد شاركت بعض الصور فقط مع Blinder، ويمكنك تغيير ذلك في تطبيق الإعدادات."),
        .clipboardEmpty: Trilingual("There is no picture on the clipboard. In WhatsApp, touch and hold the photo, choose Copy, then ask again.",
                                    "Il n'y a pas d'image dans le presse-papiers. Dans WhatsApp, touchez longuement la photo, choisissez Copier, puis redemandez.",
                                    "لا توجد صورة في الحافظة. في واتساب، اضغط مطولًا على الصورة، واختر نسخ، ثم اسأل مرة أخرى."),
        .notAnImage: Trilingual("I couldn't open that picture.", "Je n'ai pas pu ouvrir cette image.", "لم أستطع فتح هذه الصورة."),
        .describing: Trilingual("Describing the photo.", "Je décris la photo.", "أصف الصورة."),
        .offlineNotReady: Trilingual("I can't reach the server, and the offline model is not downloaded, so I can't describe the photo.",
                                     "Je ne peux pas joindre le serveur et le modèle hors ligne n'est pas téléchargé, je ne peux donc pas décrire la photo.",
                                     "لا أستطيع الوصول إلى الخادم، والنموذج دون اتصال غير محمّل، لذلك لا أستطيع وصف الصورة."),
        .switchedOff: Trilingual("Photo descriptions are switched off in Settings.", "La description de photos est désactivée dans les réglages.",
                                 "وصف الصور متوقف في الإعدادات."),
        .describePhoto: Trilingual("Describe a photo", "Décrire une photo", "صف صورة"),
        .describeHint: Trilingual("Choose a photo to hear what is in it.", "Choisissez une photo pour entendre ce qu'elle montre.",
                                  "اختر صورة لتسمع ما فيها."),
        .lastPhotoAction: Trilingual("Describe my last photo", "Décrire ma dernière photo", "صف آخر صورة"),
        .copiedAction: Trilingual("Describe what I copied", "Décrire ce que j'ai copié", "صف ما نسخته"),
        .describingLabel: Trilingual("Describing…", "Description…", "جارٍ الوصف…"),
        .sectionTitle: Trilingual("Photo descriptions", "Description de photos", "وصف الصور"),
        .sectionToggle: Trilingual("Describe photos", "Décrire les photos", "وصف الصور"),
        .sectionFooter: Trilingual("Say \"Describe my last photo\" or \"Describe what I copied\", or use the Describe a photo button. The photo goes to the Blinder server for Claude to describe and is not kept; it never says who anyone is. Without a connection, the phone describes it by itself.",
                                   "Dites « Décris ma dernière photo » ou « Décris ce que j'ai copié », ou utilisez le bouton Décrire une photo. La photo est envoyée au serveur Blinder pour que Claude la décrive, sans être gardée ; il ne dit jamais qui est quelqu'un. Sans connexion, le téléphone la décrit lui-même.",
                                   "قل «صف آخر صورة» أو «صف ما نسخته»، أو استخدم زر صف صورة. تُرسل الصورة إلى خادم Blinder ليصفها Claude ولا يتم الاحتفاظ بها، ولا يقول أبدًا من هو أي شخص. بدون اتصال، يصفها الهاتف بنفسه."),
    ]
    // swiftlint:enable line_length

    static func text(_ phrase: Phrase, _ language: AppLanguage) -> String {
        guard let entry = table[phrase] else { return phrase.rawValue }
        return NarrationText.pick(entry, language)
    }
}
