import Foundation

/// Everything the on-phone colour, light and traffic-light answers say, and their Settings labels,
/// in English, French and Arabic. Kept here rather than in Localizable.xcstrings so the sentences
/// can be built and tested as plain values (BlinderTests/NativeVisionTests checks that every one
/// exists in all three languages and that none of them is caught by the "safe" filter).
///
/// Wording rules: never "safe" (rule 1), "I'm not sure" when the evidence is weak, and a traffic
/// light answer never tells the person to go: it says what the light shows and reminds them to
/// listen to the traffic.
nonisolated enum NativeVisionText {
    enum Key: CaseIterable, Sendable {
        // Light
        case roomBright, roomDim, roomDark, veryDark, lightLeft, lightAhead, lightRight, lightUnknown
        case detectorOn, detectorOff
        // Colours
        case colorTooDark
        // Traffic lights
        case pedestrianRed, pedestrianGreen, trafficRed, trafficGreen, trafficAmber
        case trafficUnsure, trafficNotSeen, changedToGreen, changedToRed
        case cameraOff
        // Settings and the main-screen button
        case settingsHeader, settingsFooter, colorsSwitch, lightSwitch, trafficSwitch, changeAlertSwitch, lightNow
        case detectorButton, detectorButtonHint, on, off
    }

    static func text(_ key: Key, _ language: AppLanguage) -> String {
        switch language {
        case .english: english(key)
        case .french: french(key)
        case .arabic: arabic(key)
        }
    }

    // The three sentence tables: one case per sentence.
    // swiftlint:disable line_length cyclomatic_complexity
    private static func english(_ key: Key) -> String {
        switch key {
        case .roomBright: "The room is bright. The lights seem to be on."
        case .roomDim: "The room is dim. There is some light, but not much."
        case .roomDark: "The room is dark. The lights seem to be off."
        case .veryDark: "It is very dark, or the camera is covered."
        case .lightLeft: "There is a bright light on your left."
        case .lightAhead: "There is a bright light ahead of you."
        case .lightRight: "There is a bright light on your right."
        case .lightUnknown: "I'm not sure how bright it is. Point the camera ahead and ask again."
        case .detectorOn: "Light detector on. The tone gets higher as the light gets brighter. Say stop to end."
        case .detectorOff: "Light detector off."
        case .colorTooDark: "I'm not sure, the light is too dim to tell colours."
        case .pedestrianRed: "The pedestrian light shows the red standing figure."
        case .pedestrianGreen: "The pedestrian light shows the green walking figure. Listen to the traffic before you cross."
        case .trafficRed: "The traffic light shows red."
        case .trafficGreen: "The traffic light shows green. Listen to the traffic before you cross."
        case .trafficAmber: "The traffic light shows amber."
        case .trafficUnsure: "I'm not sure what the traffic light shows. Listen to the traffic."
        case .trafficNotSeen: "I'm not sure. I can't see a traffic light right now. Point the camera across the street, a little higher."
        case .changedToGreen: "The light changed to green. Listen to the traffic before you cross."
        case .changedToRed: "The light changed to red."
        case .cameraOff: "The camera is off."
        case .settingsHeader: "Answers on the phone"
        case .settingsFooter: "Answered from the camera on this phone, without the server: \"What colour is this?\", \"Are the lights on?\", \"Light detector\" and \"What does the light show?\". A traffic light answer never replaces listening to the traffic."
        case .colorsSwitch: "Colours"
        case .lightSwitch: "Light and light detector"
        case .trafficSwitch: "Traffic lights"
        case .changeAlertSwitch: "Say when the traffic light changes"
        case .lightNow: "Light now"
        case .detectorButton: "Light detector"
        case .detectorButtonHint: "Plays a tone that gets higher as the light gets brighter."
        case .on: "On"
        case .off: "Off"
        }
    }

    private static func french(_ key: Key) -> String {
        switch key {
        case .roomBright: "La pièce est bien éclairée. La lumière semble allumée."
        case .roomDim: "La pièce est faiblement éclairée. Il y a un peu de lumière, mais pas beaucoup."
        case .roomDark: "La pièce est sombre. La lumière semble éteinte."
        case .veryDark: "Il fait très sombre, ou la caméra est couverte."
        case .lightLeft: "Il y a une lumière vive à votre gauche."
        case .lightAhead: "Il y a une lumière vive devant vous."
        case .lightRight: "Il y a une lumière vive à votre droite."
        case .lightUnknown: "Je ne suis pas certain de la luminosité. Orientez la caméra devant vous et posez à nouveau la question."
        case .detectorOn: "Détecteur de lumière activé. Le son devient plus aigu quand la lumière est plus forte. Dites stop pour arrêter."
        case .detectorOff: "Détecteur de lumière arrêté."
        case .colorTooDark: "Je ne suis pas certain, la lumière est trop faible pour voir les couleurs."
        case .pedestrianRed: "Le feu piéton montre le bonhomme rouge, à l'arrêt."
        case .pedestrianGreen: "Le feu piéton montre le bonhomme vert qui marche. Écoutez la circulation avant de traverser."
        case .trafficRed: "Le feu est rouge."
        case .trafficGreen: "Le feu est vert. Écoutez la circulation avant de traverser."
        case .trafficAmber: "Le feu est orange."
        case .trafficUnsure: "Je ne suis pas certain de ce que montre le feu. Écoutez la circulation."
        case .trafficNotSeen: "Je ne suis pas certain. Je ne vois pas de feu en ce moment. Orientez la caméra vers l'autre côté de la rue, un peu plus haut."
        case .changedToGreen: "Le feu est passé au vert. Écoutez la circulation avant de traverser."
        case .changedToRed: "Le feu est passé au rouge."
        case .cameraOff: "La caméra est éteinte."
        case .settingsHeader: "Réponses sur le téléphone"
        case .settingsFooter: "Répondu par la caméra de ce téléphone, sans le serveur : « C'est de quelle couleur ? », « Est-ce que la lumière est allumée ? », « Détecteur de lumière » et « Le feu est de quelle couleur ? ». Une réponse sur un feu ne remplace jamais l'écoute de la circulation."
        case .colorsSwitch: "Couleurs"
        case .lightSwitch: "Lumière et détecteur de lumière"
        case .trafficSwitch: "Feux de circulation"
        case .changeAlertSwitch: "Annoncer quand le feu change"
        case .lightNow: "Lumière en ce moment"
        case .detectorButton: "Détecteur de lumière"
        case .detectorButtonHint: "Joue un son qui devient plus aigu quand la lumière est plus forte."
        case .on: "Activé"
        case .off: "Désactivé"
        }
    }

    private static func arabic(_ key: Key) -> String {
        switch key {
        case .roomBright: "الغرفة مضاءة جيدًا. يبدو أن الضوء مضاء."
        case .roomDim: "الإضاءة في الغرفة خافتة. يوجد بعض الضوء، لكنه قليل."
        case .roomDark: "الغرفة مظلمة. يبدو أن الضوء مطفأ."
        case .veryDark: "المكان مظلم جدًا، أو أن الكاميرا مغطاة."
        case .lightLeft: "يوجد ضوء قوي على يسارك."
        case .lightAhead: "يوجد ضوء قوي أمامك."
        case .lightRight: "يوجد ضوء قوي على يمينك."
        case .lightUnknown: "لست متأكدًا من شدة الضوء. وجّه الكاميرا إلى الأمام واسأل مرة أخرى."
        case .detectorOn: "كاشف الضوء يعمل. تصبح النغمة أعلى كلما زاد الضوء. قل توقف للإيقاف."
        case .detectorOff: "تم إيقاف كاشف الضوء."
        case .colorTooDark: "لست متأكدًا، الضوء خافت جدًا لتمييز الألوان."
        case .pedestrianRed: "إشارة المشاة تُظهر الرجل الأحمر الواقف."
        case .pedestrianGreen: "إشارة المشاة تُظهر الرجل الأخضر الماشي. استمع إلى حركة السير قبل أن تعبر."
        case .trafficRed: "إشارة المرور حمراء."
        case .trafficGreen: "إشارة المرور خضراء. استمع إلى حركة السير قبل أن تعبر."
        case .trafficAmber: "إشارة المرور صفراء."
        case .trafficUnsure: "لست متأكدًا مما تُظهره إشارة المرور. استمع إلى حركة السير."
        case .trafficNotSeen: "لست متأكدًا. لا أرى إشارة مرور الآن. وجّه الكاميرا نحو الجهة الأخرى من الشارع، أعلى قليلًا."
        case .changedToGreen: "تغيّرت الإشارة إلى الأخضر. استمع إلى حركة السير قبل أن تعبر."
        case .changedToRed: "تغيّرت الإشارة إلى الأحمر."
        case .cameraOff: "الكاميرا متوقفة."
        case .settingsHeader: "إجابات على الهاتف"
        case .settingsFooter: "يجيب عنها الهاتف من الكاميرا، بدون الخادم: «ما لون هذا؟» و«هل الضوء مضاء؟» و«كاشف الضوء» و«ما لون الإشارة؟». الإجابة عن إشارة المرور لا تغني أبدًا عن الاستماع إلى حركة السير."
        case .colorsSwitch: "الألوان"
        case .lightSwitch: "الضوء وكاشف الضوء"
        case .trafficSwitch: "إشارات المرور"
        case .changeAlertSwitch: "أخبرني عندما تتغيّر الإشارة"
        case .lightNow: "الضوء الآن"
        case .detectorButton: "كاشف الضوء"
        case .detectorButtonHint: "يشغّل نغمة تصبح أعلى كلما زاد الضوء."
        case .on: "يعمل"
        case .off: "متوقف"
        }
    }
    // swiftlint:enable line_length cyclomatic_complexity

    // MARK: - Colours

    /// "Dark blue, with some white." / "Bleu foncé, avec un peu de blanc." / "اللون أزرق داكن، مع قليل من الأبيض."
    /// Two colours of about the same size: "Dark blue and white." In poor light the colour is only a
    /// guess: "I'm not sure, the light is too dim to tell colours. It may be dark blue."
    static func colors(_ reading: ColorAnalyzer.Reading, language: AppLanguage, notSure: String) -> String {
        guard let primary = reading.primary else { return notSure }
        let first = primary.color
        if reading.poorLight {
            let guess: String = switch language {
            case .english: "It may be \(first.text(.english))."
            case .french: "C'est peut-être \(first.text(.french))."
            case .arabic: "قد يكون اللون \(first.text(.arabic))."
            }
            return text(.colorTooDark, language) + " " + guess
        }
        guard let second = reading.secondary?.color else {
            return switch language {
            case .english, .french: capitalized(first.text(language)) + "."
            case .arabic: "اللون \(first.text(.arabic))."
            }
        }
        let even = (reading.secondary?.share ?? 0) >= 0.4
        switch language {
        case .english:
            return capitalized(first.text(.english)) + (even ? " and " : ", with some ") + second.text(.english) + "."
        case .french:
            let secondText = second.text(.french)
            if even { return capitalized(first.text(.french)) + " et " + secondText + "." }
            let article = secondText.first.map { "aeiouyéèh".contains($0) } == true ? "d'" : "de "
            return capitalized(first.text(.french)) + ", avec un peu " + article + secondText + "."
        case .arabic:
            if even { return "اللون \(first.text(.arabic)) و\(second.text(.arabic))." }
            return "اللون \(first.text(.arabic))، مع قليل من \(second.text(.arabic, definite: true))."
        }
    }

    private static func capitalized(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }
}
