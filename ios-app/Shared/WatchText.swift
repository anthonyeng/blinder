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
    case quickAhead
    case quickSign
    case quickPassed
    case quickTitle
    case aroundTitle
    case aroundHint
    case aroundEmpty
    case onLeft
    case inFront
    case onRight
    case aroundYou
    case close
    case personAhead
    case carAhead
    case bicycleAhead
    case stairsAhead
    case poleAhead
    case obstacleAhead
    case furnitureAhead
    case people
    case vehicles
    case bikes
    case steps
    case poles
    case obstacles
    case furnitureSetting
    case settings
    case start
    case startHint
    case repeatLast
    case language
    case doorWarnings
    case wristAlerts
    case iPhoneBattery
    case charging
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

    /// Each language's name in itself, for the watch's language picker.
    static func languageName(_ code: String) -> String {
        switch code {
        case "fr": "Français"
        case "ar": "العربية"
        default: "English"
        }
    }

    /// "personne, devant vous, proche": one item as the Digital Crown reads it.
    static func describe(_ item: WatchItem, _ code: String?) -> String {
        let place: WatchPhrase = switch item.position {
        case .left: .onLeft
        case .ahead: .inFront
        case .right: .onRight
        case .around: .aroundYou
        }
        var parts = [item.name, string(place, code)]
        if item.close { parts.append(string(.close, code)) }
        return parts.joined(separator: language(code) == "ar" ? "، " : ", ")
    }

    /// The wrist alert's sentence ("Person ahead.").
    static func alert(_ object: WatchObject) -> WatchPhrase {
        switch object {
        case .person: .personAhead
        case .car: .carAhead
        case .bicycle: .bicycleAhead
        case .stairs: .stairsAhead
        case .pole: .poleAhead
        case .obstacle: .obstacleAhead
        case .furniture: .furnitureAhead
        }
    }

    /// The setting's name ("People").
    static func setting(_ object: WatchObject) -> WatchPhrase {
        switch object {
        case .person: .people
        case .car: .vehicles
        case .bicycle: .bikes
        case .stairs: .steps
        case .pole: .poles
        case .obstacle: .obstacles
        case .furniture: .furnitureSetting
        }
    }

    /// The quick questions, in the order of their buttons.
    static let quickQuestions: [WatchPhrase] = [.quickAhead, .quickSign, .quickPassed]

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
        .quickAhead: Row("What's in front of me?", "Qu'est-ce qu'il y a devant moi ?", "ماذا يوجد أمامي؟"),
        .quickSign: Row("What does the sign say?", "Que dit le panneau ?", "ماذا تقول اللافتة؟"),
        .quickPassed: Row("What have I just passed?", "Qu'est-ce que je viens de passer ?", "ما الذي مررت به للتو؟"),
        .quickTitle: Row("Quick questions", "Questions rapides", "أسئلة سريعة"),
        .aroundTitle: Row("What's around", "Autour de vous", "ما حولك"),
        .aroundHint: Row("Turn the Digital Crown to go through them.", "Tournez la Digital Crown pour les parcourir.", "أدِر التاج الرقمي للتنقل بينها."),
        .aroundEmpty: Row("Nothing detected right now.", "Rien de détecté pour le moment.", "لا شيء مكتشف الآن."),
        .onLeft: Row("on your left", "à votre gauche", "على يسارك"),
        .inFront: Row("ahead", "devant vous", "أمامك"),
        .onRight: Row("on your right", "à votre droite", "على يمينك"),
        .aroundYou: Row("around you", "autour de vous", "حولك"),
        .close: Row("close", "proche", "قريب"),
        .personAhead: Row("Person ahead.", "Personne devant vous.", "شخص أمامك."),
        .carAhead: Row("Vehicle ahead.", "Véhicule devant vous.", "مركبة أمامك."),
        .bicycleAhead: Row("Bike or scooter ahead.", "Vélo ou trottinette devant vous.", "دراجة أو سكوتر أمامك."),
        .stairsAhead: Row("Step or stairs ahead.", "Marche ou escalier devant vous.", "درجة أو سلالم أمامك."),
        .poleAhead: Row("Pole ahead.", "Poteau devant vous.", "عمود أمامك."),
        .obstacleAhead: Row("Obstacle ahead.", "Obstacle devant vous.", "عائق أمامك."),
        .furnitureAhead: Row("Furniture ahead, close.", "Meuble juste devant vous.", "أثاث قريب أمامك."),
        .people: Row("People", "Personnes", "الأشخاص"),
        .vehicles: Row("Vehicles", "Véhicules", "المركبات"),
        .bikes: Row("Bikes and scooters", "Vélos et trottinettes", "الدراجات والسكوترات"),
        .steps: Row("Steps and stairs", "Marches et escaliers", "الدرجات والسلالم"),
        .poles: Row("Poles", "Poteaux", "الأعمدة"),
        .obstacles: Row("Obstacles", "Obstacles", "العوائق"),
        .furnitureSetting: Row("Furniture and things", "Meubles et objets", "الأثاث والأغراض"),
        .settings: Row("Settings", "Réglages", "الإعدادات"),
        .start: Row("Start", "Démarrer", "ابدأ"),
        .startHint: Row("Presses Continue on the iPhone: the camera and Ask start.", "Appuie sur Continuer sur l’iPhone : la caméra et Demander démarrent.", "يضغط متابعة على الآيفون: تبدأ الكاميرا والسؤال."),
        .repeatLast: Row("Repeat the last answer", "Répéter la dernière réponse", "أعد الإجابة الأخيرة"),
        .language: Row("Language", "Langue", "اللغة"),
        .doorWarnings: Row("Door warnings", "Alertes de porte", "تنبيهات الأبواب"),
        .wristAlerts: Row("Wrist alerts", "Alertes au poignet", "تنبيهات على المعصم"),
        .iPhoneBattery: Row("iPhone battery", "Batterie de l'iPhone", "بطارية iPhone"),
        .charging: Row("charging", "en charge", "قيد الشحن"),
    ]
    // swiftlint:enable line_length
}
