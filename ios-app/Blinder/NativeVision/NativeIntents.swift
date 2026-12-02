import Foundation

/// The questions the phone answers itself from the camera (NativeVision), recognised like the SOS
/// phrases (Safety/DangerPhrases): the **whole utterance** must be one of them, in English, French or
/// Arabic, whatever the app's language. "What colour was the car I just passed?" still goes to the
/// server, which has the earlier frames; so does every other question.
nonisolated enum NativeIntent: Sendable, Equatable {
    case color
    case light
    case lightDetectorOn
    case lightDetectorOff
    case trafficLight

    /// The Settings switch that turns this question on or off.
    var feature: NativeFeature {
        switch self {
        case .color: .colors
        case .light, .lightDetectorOn, .lightDetectorOff: .light
        case .trafficLight: .pedestrianLight
        }
    }
}

nonisolated enum NativeIntents {
    /// What the person said → the question, or nil (then it goes to the server as usual).
    /// `detectorRunning`: a bare "stop" only means "stop the light detector" while it plays.
    static func parse(_ text: String, detectorRunning: Bool = false) -> NativeIntent? {
        let words = trimmed(DangerPhrases.tokens(text))
        guard !words.isEmpty else { return nil }
        let key = words.joined(separator: " ")
        if detectorRunning, stopWords.contains(key) { return .lightDetectorOff }
        if trafficPhrases.contains(key) { return .trafficLight }
        if detectorOffPhrases.contains(key) { return .lightDetectorOff }
        if detectorOnPhrases.contains(key) { return .lightDetectorOn }
        if lightPhrases.contains(key) { return .light }
        if colorPhrases.contains(key) || isColorQuestionAboutThing(words) { return .color }
        return nil
    }

    // MARK: - Phrases (written naturally; normalised like the speech is)

    static let colorPhrases = normalised([
        // English
        "what colour is this", "what color is this", "what colour is that", "what color is that",
        "what colour is it", "what color is it", "which colour is this", "which color is this",
        "what colour", "what color", "colour", "color", "what's the colour", "what's the color",
        "what is the colour", "what is the color", "what colour this is", "what color this is",
        "what colour are these", "what color are these", "what colour is this one", "what color is this one",
        "what's this colour", "what's this color", "what is this colour", "what is this color",
        "tell me the colour", "tell me the color", "what colours are these", "what colors are these",
        // French
        "c'est de quelle couleur", "c'est quelle couleur", "de quelle couleur c'est", "de quelle couleur est-ce",
        "c'est quoi la couleur", "c'est quoi comme couleur", "quelle couleur", "quelle est la couleur",
        "quelle est cette couleur", "quelle couleur c'est", "couleur", "ça c'est de quelle couleur",
        "c'est de quelle couleur ça", "de quelle couleur est-ce que c'est", "dis-moi la couleur",
        // Arabic (MSA and Levantine)
        "ما لون هذا", "ما لون هذه", "ما هو لون هذا", "ما هو لون هذه", "ما لونه", "ما لونها", "ما اللون",
        "ما هو اللون", "اي لون هذا", "اي لون هذه", "شو لون هذا", "شو لون هيدا", "شو لون هيدي", "شو لونو",
        "شو لونه", "شو لونها", "شو اللون", "اللون", "ماذا لون هذا",
    ])

    /// "What colour is this shirt?": these openings may be followed by one or two more words.
    static let colorOpenings = normalised([
        "what colour is this", "what color is this", "what colour is that", "what color is that",
        "what colour is my", "what color is my", "what colour are these", "what color are these",
        "what colour are my", "what color are my",
        "de quelle couleur est ce", "de quelle couleur est cette", "de quelle couleur est cet",
        "de quelle couleur est mon", "de quelle couleur est ma", "de quelle couleur sont mes",
        "de quelle couleur sont ces", "quelle est la couleur de ce", "quelle est la couleur de cette",
        "quelle est la couleur de mon", "quelle est la couleur de ma", "c'est de quelle couleur ce",
        "c'est de quelle couleur cette",
        "ما لون هذا", "ما لون هذه", "ما هو لون هذا", "ما هو لون هذه", "شو لون هيدا", "شو لون هيدي",
        "شو لون هذا", "شو لون هذه",
    ]).map { $0.split(separator: " ").map(String.init) }

    /// Words that make it a question about the past or about a sign: the server answers those.
    static let pastOrServerWords: Set<String> = Set(normalised([
        "passed", "earlier", "before", "ago", "just", "was", "were", "sign", "light", "traffic", "signal",
        "passe", "avant", "tout", "a", "l", "heure", "panneau", "feu",
        "مررت", "سابقا", "قبل", "كان", "كانت", "لافته", "اشاره", "الاشاره", "الضوء",
    ]))

    static let lightPhrases = normalised([
        // English
        "are the lights on", "is the light on", "are the lights off", "is the light off", "are the lights on or off",
        "is the light on or off", "is it dark", "is it dark here", "is it dark in here", "is it bright",
        "is it bright here", "how bright is it", "how dark is it", "is there light", "is there any light",
        "is there a light", "is there a light on", "is the room dark", "is the room bright", "is the room lit",
        "how much light is there", "where is the light", "where's the light", "where is the light coming from",
        "is the lamp on", "are the lamps on", "light level", "is it light", "is it light here",
        // French
        "est-ce que la lumière est allumée", "la lumière est allumée", "la lumière est-elle allumée",
        "est-ce que les lumières sont allumées", "les lumières sont allumées", "les lumières sont-elles allumées",
        "est-ce que la lumière est éteinte", "la lumière est éteinte", "est-ce que c'est allumé", "c'est allumé",
        "il fait sombre", "est-ce qu'il fait sombre", "il fait noir", "est-ce qu'il fait noir", "il fait clair",
        "est-ce qu'il fait clair", "y a-t-il de la lumière", "il y a de la lumière", "est-ce qu'il y a de la lumière",
        "où est la lumière", "d'où vient la lumière", "la pièce est-elle éclairée", "est-ce que la pièce est éclairée",
        "la lampe est allumée", "est-ce que la lampe est allumée", "la lumière est allumée ou éteinte",
        // Arabic (MSA and Levantine)
        "هل الضوء مضاء", "هل الضوء مضيء", "هل الضوء شغال", "هل الضوء مطفأ", "هل الضوء مطفي", "هل الأضواء مضاءة",
        "هل الأنوار مضاءة", "هل النور مضاء", "هل النور شغال", "هل النور مطفي", "هل الضو مولع", "الضو مولع",
        "الضو شغال", "الضوء مضاء", "هل الغرفة مظلمة", "هل المكان مظلم", "هل الغرفة مضاءة", "هل يوجد ضوء",
        "هل هناك ضوء", "في ضو", "هل في ضو", "أين الضوء", "وين الضو", "وين الضوء", "من أين يأتي الضوء",
        "هل الدنيا عتمة", "هل الضوء مضاء أم مطفأ", "هل الضو مضوي", "الضو مضوي",
    ])

    static let detectorOnPhrases = normalised([
        "light detector", "start the light detector", "start light detector", "turn on the light detector",
        "light detector on", "open the light detector", "find the light", "light finder", "light tone",
        "start the light tone", "turn the light detector on",
        "détecteur de lumière", "active le détecteur de lumière", "lance le détecteur de lumière",
        "allume le détecteur de lumière", "activer le détecteur de lumière", "démarre le détecteur de lumière",
        "كاشف الضوء", "شغل كاشف الضوء", "تشغيل كاشف الضوء", "افتح كاشف الضوء", "كاشف الضو", "شغل كاشف الضو",
    ])

    static let detectorOffPhrases = normalised([
        "stop the light detector", "turn off the light detector", "light detector off", "stop light detector",
        "close the light detector", "turn the light detector off",
        "arrête le détecteur de lumière", "désactive le détecteur de lumière", "éteins le détecteur de lumière",
        "arrêter le détecteur de lumière", "stop détecteur de lumière",
        "أوقف كاشف الضوء", "اطفئ كاشف الضوء", "سكر كاشف الضو", "وقف كاشف الضوء", "إيقاف كاشف الضوء",
        "طفي كاشف الضو",
    ])

    /// A bare "stop" while the tone plays.
    static let stopWords = normalised([
        "stop", "stop it", "stop the tone", "stop the sound", "enough", "arrête", "arrête-toi", "stop stop",
        "arrêter", "ça suffit", "توقف", "أوقف", "وقف", "خلص", "بس", "قف", "كفى",
    ])

    static let trafficPhrases = normalised([
        // English
        "what does the light show", "what does the traffic light show", "what does the pedestrian light show",
        "what does the signal show", "what colour is the light", "what color is the light",
        "what colour is the traffic light", "what color is the traffic light", "what colour is the pedestrian light",
        "what color is the pedestrian light", "what colour is the signal", "what color is the signal",
        "is the light green", "is the light red", "is the traffic light green", "is the traffic light red",
        "is the light green or red", "is the light red or green", "is the pedestrian light green",
        "is the pedestrian light red", "what is the light showing", "what's the light showing",
        "what is the traffic light showing", "is the green man on", "is the red man on", "is it the green man",
        "is it the red man", "is the walking man on", "traffic light", "pedestrian light",
        "what does the crossing light show", "what's the traffic light", "what's the light",
        // French
        "le feu est de quelle couleur", "de quelle couleur est le feu", "quelle est la couleur du feu",
        "le feu est rouge", "le feu est vert", "le feu est-il vert", "le feu est-il rouge",
        "est-ce que le feu est vert", "est-ce que le feu est rouge", "est-ce que le feu est rouge ou vert",
        "est-ce que le feu est vert ou rouge", "que montre le feu", "qu'est-ce que le feu montre",
        "qu'est-ce que montre le feu", "c'est quoi le feu", "le feu piéton est de quelle couleur",
        "de quelle couleur est le feu piéton", "le feu pour piétons est de quelle couleur", "feu piéton",
        "feu de circulation", "le bonhomme est vert", "le bonhomme est rouge", "est-ce que le bonhomme est vert",
        "est-ce que le bonhomme est rouge", "il est de quelle couleur le feu", "le feu est rouge ou vert",
        // Arabic (MSA and Levantine)
        "ما لون الإشارة", "ما لون إشارة المرور", "ما لون إشارة المشاة", "شو لون الإشارة", "ما لون الإشارة الضوئية",
        "شو لون الإشارة الضوئية", "هل الإشارة خضراء", "هل الإشارة حمراء", "هل الإشارة خضرا", "هل الإشارة حمرا",
        "ماذا تظهر الإشارة", "ماذا تعرض الإشارة", "شو عم تبين الإشارة", "شو بتبين الإشارة", "شو الإشارة",
        "ما لون الضوء", "إشارة المرور", "إشارة المشاة", "هل إشارة المشاة خضراء", "هل إشارة المشاة حمراء",
        "هل الإشارة خضراء أم حمراء", "هل الإشارة حمراء أم خضراء", "شو لون الضو", "ما هو لون الإشارة",
    ])

    /// Courtesy words around the question ("please", "Blinder", "s'il te plaît", "من فضلك").
    static let leadingFillers = normalised([
        "hey blinder", "blinder", "please", "can you tell me", "tell me", "ok blinder", "okay blinder",
        "dis-moi", "dites-moi", "s'il te plaît", "s'il vous plaît", "est-ce que tu peux me dire",
        "من فضلك", "لو سمحت", "قل لي", "قلي", "خبرني", "يا بلايندر",
    ]).map { $0.split(separator: " ").map(String.init) }.sorted { $0.count > $1.count }

    static let trailingFillers = normalised([
        "please", "blinder", "now", "s'il te plaît", "s'il vous plaît", "svp", "maintenant", "من فضلك",
        "لو سمحت", "هلق", "الآن",
    ]).map { $0.split(separator: " ").map(String.init) }.sorted { $0.count > $1.count }

    // MARK: - Helpers

    private static func normalised(_ phrases: [String]) -> Set<String> {
        Set(phrases.map { DangerPhrases.tokens($0).joined(separator: " ") })
    }

    /// Removes courtesy words at the start and end.
    static func trimmed(_ words: [String]) -> [String] {
        var words = words
        var changed = true
        while changed, !words.isEmpty {
            changed = false
            for filler in leadingFillers where words.starts(with: filler) && filler.count < words.count {
                words.removeFirst(filler.count)
                changed = true
                break
            }
            for filler in trailingFillers where words.count > filler.count && Array(words.suffix(filler.count)) == filler {
                words.removeLast(filler.count)
                changed = true
                break
            }
        }
        return words
    }

    /// "What colour is this shirt?": an opening + one or two words, none of them about the past or a sign.
    private static func isColorQuestionAboutThing(_ words: [String]) -> Bool {
        for opening in colorOpenings where words.count > opening.count && words.count <= opening.count + 2 {
            guard words.starts(with: opening) else { continue }
            let rest = words.dropFirst(opening.count)
            if rest.allSatisfy({ !pastOrServerWords.contains($0) }) { return true }
        }
        return false
    }
}

/// The on/off switches of the on-phone answers. Each is a UserDefaults Bool named `feature.<key>` (the
/// remote-switch contract: the family's server may force one off) and is read at the moment it is
/// used, so a change takes effect at once. Missing means on, except the light-change alert.
nonisolated enum NativeFeature: String, CaseIterable, Sendable {
    case colors
    case light
    case pedestrianLight

    var key: String { "feature." + rawValue }

    /// Speak when a traffic light turns red or green (off unless the person turns it on).
    static let changeAlertKey = "nativeVision.lightChangeAlert"

    func isOn(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }

    static func changeAlertIsOn(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: changeAlertKey)
    }
}
