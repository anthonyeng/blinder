import Foundation

/// Every sentence live narration says or shows, in English, French and Arabic.
///
/// Kept here rather than in Localizable.xcstrings (like Shared/WatchText.swift) because the spoken
/// sentences are built from parts with numbers, Arabic dual and plural forms, and per-place wording;
/// BlinderTests/NarrationTests checks every entry has all three languages and passes the "safe" filter.
nonisolated enum NarrationText {
    enum Phrase: String, CaseIterable, Sendable {
        case started, stopped, cameraOff, switchedOff, switchedOffRemotely
        case narrate, stopNarrating, narrateHint, stopHint
        case sectionTitle, sectionToggle, verbosity, calm, normal, detailed, clockPositions, sectionFooter
    }

    // swiftlint:disable line_length
    private static let table: [Phrase: Trilingual] = [
        .started: Trilingual("Narration on. I'll tell you what changes. Say stop, or double tap with two fingers, to end it.",
                             "Description en continu activée. Je vous dis ce qui change. Dites arrête, ou touchez deux fois avec deux doigts, pour l'arrêter.",
                             "الوصف المباشر يعمل. سأخبرك بما يتغير. قل توقف، أو انقر مرتين بإصبعين، لإيقافه."),
        .stopped: Trilingual("Narration off.", "Description en continu arrêtée.", "توقف الوصف المباشر."),
        .cameraOff: Trilingual("The camera is off, so I can't narrate.", "La caméra est éteinte, je ne peux pas décrire.",
                               "الكاميرا مطفأة، لا أستطيع الوصف."),
        .switchedOff: Trilingual("Live narration is switched off in Settings.", "La description en continu est désactivée dans les réglages.",
                                 "الوصف المباشر متوقف في الإعدادات."),
        .switchedOffRemotely: Trilingual("Narration was switched off.", "La description en continu a été désactivée.",
                                         "تم إيقاف الوصف المباشر."),
        .narrate: Trilingual("Narrate", "Décrire", "صف"),
        .stopNarrating: Trilingual("Stop narrating", "Arrêter", "أوقف الوصف"),
        .narrateHint: Trilingual("Tells you what changes around you as you walk.", "Vous dit ce qui change autour de vous pendant que vous marchez.",
                                 "يخبرك بما يتغير حولك أثناء المشي."),
        .stopHint: Trilingual("Ends live narration.", "Arrête la description en continu.", "ينهي الوصف المباشر."),
        .sectionTitle: Trilingual("Live narration", "Description en continu", "الوصف المباشر"),
        .sectionToggle: Trilingual("Live narration", "Description en continu", "الوصف المباشر"),
        .verbosity: Trilingual("How much to say", "Quantité de détails", "كمية التفاصيل"),
        .calm: Trilingual("Calm", "Calme", "هادئ"),
        .normal: Trilingual("Normal", "Normal", "عادي"),
        .detailed: Trilingual("Detailed", "Détaillé", "مفصل"),
        .clockPositions: Trilingual("Clock positions (at 11 o'clock)", "Positions horaires (à 11 heures)", "الاتجاه بالساعة (عند الساعة 11)"),
        .sectionFooter: Trilingual("While you walk, Blinder says only what changed: new things with their side and rough distance, how many people and whether they are coming towards you, and new places. It never says who anyone is. Warnings and answers always come first.",
                                   "Pendant que vous marchez, Blinder ne dit que ce qui change : les nouveaux objets avec leur côté et leur distance approximative, combien de personnes et si elles s'approchent, et les nouveaux lieux. Il ne dit jamais qui est quelqu'un. Les alertes et les réponses passent toujours en premier.",
                                   "أثناء المشي، يقول Blinder ما تغير فقط: الأشياء الجديدة مع جهتها والمسافة التقريبية، وعدد الأشخاص وهل يقتربون منك، والأماكن الجديدة. لا يقول أبدًا من هو أي شخص. التنبيهات والإجابات تأتي أولًا دائمًا."),
    ]

    /// The place sentences: (English, French, Arabic) per vocabulary id.
    static let places: [String: Trilingual] = [
        "supermarket": Trilingual("You're entering a shop.", "Vous entrez dans un magasin.", "أنت تدخل متجرًا."),
        "crosswalk": Trilingual("Crosswalk nearby.", "Passage piéton à proximité.", "ممر مشاة قريب."),
        "sidewalk": Trilingual("You're on a sidewalk.", "Vous êtes sur un trottoir.", "أنت على رصيف."),
        "parking": Trilingual("You're entering a parking lot.", "Vous entrez dans un parking.", "أنت تدخل موقف سيارات."),
        "escalator": Trilingual("Escalator nearby.", "Escalator à proximité.", "سلم كهربائي قريب."),
        "elevator": Trilingual("Elevator nearby.", "Ascenseur à proximité.", "مصعد قريب."),
        "restaurant": Trilingual("You're entering a restaurant.", "Vous entrez dans un restaurant.", "أنت تدخل مطعمًا."),
        "cafe": Trilingual("You're entering a café.", "Vous entrez dans un café.", "أنت تدخل مقهى."),
        "hospital": Trilingual("This looks like a hospital.", "On dirait un hôpital.", "يبدو أن هذا مستشفى."),
        "bank": Trilingual("This looks like a bank.", "On dirait une banque.", "يبدو أن هذا بنك."),
        "mosque": Trilingual("This looks like a mosque.", "On dirait une mosquée.", "يبدو أن هذا مسجد."),
        "church": Trilingual("This looks like a church.", "On dirait une église.", "يبدو أن هذه كنيسة."),
        "school": Trilingual("This looks like a school.", "On dirait une école.", "يبدو أن هذه مدرسة."),
        "bridge": Trilingual("You're on or near a bridge.", "Vous êtes sur un pont ou à côté.", "أنت على جسر أو بقربه."),
        "construction": Trilingual("Construction work nearby.", "Travaux à proximité.", "أعمال بناء قريبة."),
        "pharmacy": Trilingual("This looks like a pharmacy.", "On dirait une pharmacie.", "يبدو أن هذه صيدلية."),
        "bus_stop": Trilingual("Bus stop nearby.", "Arrêt de bus à proximité.", "موقف حافلات قريب."),
    ]
    // swiftlint:enable line_length

    static func text(_ phrase: Phrase, _ language: AppLanguage) -> String {
        guard let entry = table[phrase] else { return phrase.rawValue }
        return pick(entry, language)
    }

    static func verbosityName(_ verbosity: NarrationVerbosity, _ language: AppLanguage) -> String {
        switch verbosity {
        case .calm: text(.calm, language)
        case .normal: text(.normal, language)
        case .detailed: text(.detailed, language)
        }
    }

    // MARK: - Spoken sentences

    /// One utterance for what changed: the events' sentences, in order.
    static func utterance(_ events: [NarrationEvent], language: AppLanguage, clock: Bool,
                          vocabulary: Vocabulary = .bundled) -> String {
        events.map { sentence($0, language: language, clock: clock, vocabulary: vocabulary) }.joined(separator: " ")
    }

    static func sentence(_ event: NarrationEvent, language: AppLanguage, clock: Bool,
                         vocabulary: Vocabulary = .bundled) -> String {
        switch event {
        case let .object(id, bearing, distance):
            let name = capitalised(vocabulary.name(id, language))
            return "\(name) \(direction(bearing, language, clock: clock))\(distanceSuffix(distance, language))."
        case let .people(count, sector, approaching, leaving):
            return people(count: count, sector: sector, approaching: approaching, leaving: leaving, language)
        case let .scene(id):
            if let place = places[id] { return pick(place, language) }
            let name = vocabulary.name(id, language)
            return pick(Trilingual("Around you: \(name).", "Autour de vous : \(name).", "حولك: \(name)."), language)
        case let .sign(text, bearing):
            let side = direction(bearing, language, clock: clock)
            return pick(Trilingual("Sign \(side): \(text).", "Panneau \(side) : \(text).", "لافتة \(side): \(text)."), language)
        }
    }

    static func direction(_ bearing: NarrationBearing, _ language: AppLanguage, clock: Bool) -> String {
        if clock {
            let hour = bearing.clock
            return pick(Trilingual("at \(hour) o'clock", "à \(hour) heures", "عند الساعة \(hour)"), language)
        }
        return sectorWords(bearing.sector, language)
    }

    static func sectorWords(_ sector: NarrationSector, _ language: AppLanguage) -> String {
        switch sector {
        case .left: pick(Trilingual("on your left", "à gauche", "على يسارك"), language)
        case .ahead: pick(Trilingual("ahead", "devant", "أمامك"), language)
        case .right: pick(Trilingual("on your right", "à droite", "على يمينك"), language)
        }
    }

    static func distanceSuffix(_ distance: NarrationDistance, _ language: AppLanguage) -> String {
        switch distance {
        case .unknown:
            return ""
        case .close:
            return pick(Trilingual(", close", ", tout près", "، قريب"), language)
        case .far:
            return pick(Trilingual(", far away", ", loin", "، بعيد"), language)
        case let .metres(metres) where metres <= 1:
            return pick(Trilingual(", very close", ", très près", "، قريب جدًا"), language)
        case let .metres(metres):
            // In steps, not metres (12-02): "Car ahead, about three steps." (Warnings/StepWords.swift)
            return (language == .arabic ? "، " : ", ") + Steps.about(metres: Double(metres), language)
        }
    }

    /// "Two people ahead, one coming towards you." Counts and motion only — never who.
    static func people(count: Int, sector: NarrationSector?, approaching: Int, leaving: Int,
                       _ language: AppLanguage) -> String {
        let place = sector.map { sectorWords($0, language) } ?? pick(Trilingual("around you", "autour de vous", "حولك"), language)
        var sentence = "\(capitalised(peopleCount(count, language))) \(place)"
        if approaching > 0 {
            sentence += approachingWords(approaching, of: count, language)
        }
        if leaving > 0 {
            sentence += pick(Trilingual(", \(numberWord(leaving, .english)) moving away",
                                        leaving == 1 ? ", une qui s'éloigne" : ", \(leaving) qui s'éloignent",
                                        leaving == 1 ? "، واحد يبتعد" : "، \(leaving) يبتعدون"), language)
        }
        return sentence + "."
    }

    private static func approachingWords(_ approaching: Int, of count: Int, _ language: AppLanguage) -> String {
        if approaching == count, count == 1 {
            return pick(Trilingual(", coming towards you", ", qui s'approche de vous", "، يقترب منك"), language)
        }
        let arabic = switch approaching {
        case 1: "، واحد منهم يقترب منك"
        case 2: "، اثنان منهم يقتربان منك"
        default: "، \(approaching) منهم يقتربون منك"
        }
        return pick(Trilingual(", \(numberWord(approaching, .english)) coming towards you",
                               approaching == 1 ? ", dont une qui s'approche" : ", dont \(numberWord(approaching, .french)) qui s'approchent",
                               arabic), language)
    }

    static func peopleCount(_ count: Int, _ language: AppLanguage) -> String {
        switch language {
        case .english: count == 1 ? "one person" : "\(numberWord(count, .english)) people"
        case .french: count == 1 ? "une personne" : "\(numberWord(count, .french)) personnes"
        case .arabic:
            switch count {
            case 1: "شخص واحد"
            case 2: "شخصان"
            case 3...10: "\(count) أشخاص"
            default: "\(count) شخصًا"
            }
        }
    }

    /// Arabic counted metres: 2 → مترين, 3–10 → أمتار, 11 and more → مترًا.
    static func arabicMetres(_ metres: Int) -> String {
        switch metres {
        case ...1: "متر واحد"
        case 2: "مترين"
        case 3...10: "\(metres) أمتار"
        default: "\(metres) مترًا"
        }
    }

    static func numberWord(_ number: Int, _ language: AppLanguage) -> String {
        let english = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"]
        let french = ["zéro", "une", "deux", "trois", "quatre", "cinq", "six", "sept", "huit", "neuf", "dix"]
        guard (0...10).contains(number) else { return "\(number)" }
        return language == .french ? french[number] : english[number]
    }

    static func capitalised(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }

    static func pick(_ entry: Trilingual, _ language: AppLanguage) -> String {
        switch language {
        case .english: entry.en
        case .french: entry.fr
        case .arabic: entry.ar
        }
    }
}

/// One sentence in English, French and Arabic.
nonisolated struct Trilingual: Sendable, Equatable {
    let en: String
    let fr: String
    let ar: String

    init(_ en: String, _ fr: String, _ ar: String) {
        self.en = en
        self.fr = fr
        self.ar = ar
    }
}
