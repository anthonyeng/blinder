import Foundation

/// Every sentence the Apple Watch app and its complication show, in English, French and Arabic.
///
/// The watch follows the iPhone's language (sent in `WatchStatus.language`), not the watch's
/// own, so the text is picked here rather than by the system. None of these may contain a
/// word from shared/safety_terms.json (BlinderTests/WatchTests checks it).
nonisolated enum WatchPhrase: String, CaseIterable, Sendable {
    case askBlinder
    case askHint
    case listening
    case thinking
    case answering
    case cameraLive
    case cameraStarting
    case cameraOff
    case cameraProblem
    case openPhone
    case signIn
    case microphoneOff
    case error
    case doorAhead
    case youAsked
    case answer
    case noNews
    case complicationName
    case complicationDescription
}

nonisolated enum WatchText {
    static let languages = ["en", "fr", "ar"]

    /// One of "en", "fr", "ar" (English for anything else).
    static func language(_ code: String?) -> String {
        guard let code, languages.contains(code) else { return "en" }
        return code
    }

    static func isRightToLeft(_ code: String?) -> Bool {
        language(code) == "ar"
    }

    static func string(_ phrase: WatchPhrase, _ code: String?) -> String {
        let row = table[phrase] ?? Row("", "", "")
        return switch language(code) {
        case "fr": row.fr
        case "ar": row.ar
        default: row.en
        }
    }

    /// The status line: what the camera is doing, or why it can't be known.
    static func status(_ status: WatchStatus?, now: Date = Date()) -> (phrase: WatchPhrase, symbol: String) {
        guard let status, now.timeIntervalSince(status.updatedAt) < WatchStatusStore.staleAfter else {
            return (.noNews, "iphone.slash")
        }
        guard status.signedIn else { return (.signIn, "person.crop.circle.badge.exclamationmark") }
        return switch status.camera {
        case .live: (.cameraLive, "eye.fill")
        case .starting: (.cameraStarting, "eye")
        case .off: (.cameraOff, "eye.slash")
        case .problem: (.cameraProblem, "exclamationmark.triangle.fill")
        }
    }

    private struct Row {
        let en: String
        let fr: String
        let ar: String

        init(_ en: String, _ fr: String, _ ar: String) {
            self.en = en
            self.fr = fr
            self.ar = ar
        }
    }

    // swiftlint:disable line_length
    private static let table: [WatchPhrase: Row] = [
        .askBlinder: Row("Ask Blinder", "Demander à Blinder", "اسأل بليندر"),
        .askHint: Row("Tap, say your question, then tap again.", "Touchez, posez votre question, puis touchez à nouveau.", "اضغط، واطرح سؤالك، ثم اضغط مرة أخرى."),
        .listening: Row("Listening. Tap to send.", "Je vous écoute. Touchez pour envoyer.", "أنا أستمع. اضغط للإرسال."),
        .thinking: Row("Thinking…", "Je réfléchis…", "أفكّر…"),
        .answering: Row("Answering on your iPhone", "Réponse sur votre iPhone", "الإجابة على هاتف iPhone"),
        .cameraLive: Row("Camera live", "Caméra en direct", "الكاميرا تعمل"),
        .cameraStarting: Row("Camera starting", "Démarrage de la caméra", "جارٍ تشغيل الكاميرا"),
        .cameraOff: Row("Camera off", "Caméra éteinte", "الكاميرا متوقفة"),
        .cameraProblem: Row("Camera stopped. Check your iPhone.", "Caméra arrêtée. Vérifiez votre iPhone.", "توقفت الكاميرا. تحقّق من هاتف iPhone."),
        .openPhone: Row("Open Blinder on your iPhone.", "Ouvrez Blinder sur votre iPhone.", "افتح بليندر على هاتف iPhone."),
        .signIn: Row("Sign in to Blinder on your iPhone.", "Connectez-vous à Blinder sur votre iPhone.", "سجّل الدخول إلى بليندر على هاتف iPhone."),
        .microphoneOff: Row("Microphone access is off. Turn it on in Settings.", "L'accès au micro est désactivé. Activez-le dans Réglages.", "الوصول إلى الميكروفون متوقف. فعّله من الإعدادات."),
        .error: Row("Sorry, I can't answer right now. Please try again.", "Désolé, je ne peux pas répondre pour le moment. Veuillez réessayer.", "عذرًا، لا أستطيع الإجابة الآن. حاول مرة أخرى."),
        .doorAhead: Row("Door ahead.", "Porte devant vous.", "باب أمامك."),
        .youAsked: Row("You asked", "Votre question", "سؤالك"),
        .answer: Row("Answer", "Réponse", "الإجابة"),
        .noNews: Row("No news from your iPhone", "Aucune nouvelle de votre iPhone", "لا توجد أخبار من هاتف iPhone"),
        .complicationName: Row("Blinder status", "État de Blinder", "حالة بليندر"),
        .complicationDescription: Row("Shows whether Blinder's camera is live.", "Indique si la caméra de Blinder est en direct.", "يوضّح ما إذا كانت كاميرا بليندر تعمل."),
    ]
    // swiftlint:enable line_length
}
