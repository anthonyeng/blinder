import Foundation

/// The sounds Blinder tells the person about. Apple's built-in sound classifier (SoundAnalysis,
/// `SNClassifySoundRequest(classifierIdentifier: .version1)`, 303 classes, on the phone, nothing to
/// download) names what the microphone hears; each kind below covers one or more of its classes.
///
/// Everything else the classifier knows is ignored: speech, singing, music and instruments are never
/// told or logged (the app's own voice is speech too), and so are the hundreds of classes that do not
/// matter to someone walking (wind, typing, a cough...).
///
/// - **Danger** kinds are on by default: a siren, a car horn, a smoke alarm, a vehicle reversing,
///   glass breaking, a bicycle bell.
/// - **Everyday** kinds are on by default too, each one can be switched off: someone knocking, the
///   doorbell, a dog barking, a baby crying.
nonisolated enum SoundKind: String, CaseIterable, Codable, Sendable {
    case siren, carHorn, smokeAlarm, reversing, glassBreaking, bicycleBell
    case knocking, doorbell, dogBarking, babyCrying

    /// When it counts as heard: the classifier's confidence must reach `threshold` in `windows`
    /// analysis windows in a row (at 50 % overlap), and after an alert the same kind stays quiet
    /// for `cooldown` seconds.
    nonisolated struct Rule: Sendable, Equatable {
        let threshold: Double
        let windows: Int
        let cooldown: Double
    }

    var isDanger: Bool {
        switch self {
        case .siren, .carHorn, .smokeAlarm, .reversing, .glassBreaking, .bicycleBell: true
        case .knocking, .doorbell, .dogBarking, .babyCrying: false
        }
    }

    /// The classifier's identifiers this kind stands for (`knownClassifications` of `.version1`;
    /// BlinderTests/SoundAwarenessTests checks each one exists).
    var classifierIDs: Set<String> {
        switch self {
        case .siren: ["siren", "police_siren", "ambulance_siren", "fire_engine_siren", "civil_defense_siren",
                      "emergency_vehicle"]
        case .carHorn: ["car_horn", "air_horn"]
        case .smokeAlarm: ["smoke_detector"]
        case .reversing: ["reverse_beeps"]
        case .glassBreaking: ["glass_breaking"]
        case .bicycleBell: ["bicycle_bell"]
        case .knocking: ["knock"]
        case .doorbell: ["door_bell"]
        case .dogBarking: ["dog_bark", "dog_bow_wow", "dog_growl"]
        case .babyCrying: ["baby_crying"]
        }
    }

    /// Long sounds (sirens, alarms, beeping) must last; short ones (a horn, glass, a knock) are in two
    /// overlapping windows at most, so two is the most they can be asked for. A baby cries in bursts with
    /// breaths between them: two windows, not three (measured on 20 real recordings, tools/native-eval:
    /// 15/20 heard with three, 18/20 with two, and no other recording alerted either way).
    var rule: Rule {
        switch self {
        case .siren: Rule(threshold: 0.5, windows: 3, cooldown: 30)
        case .carHorn: Rule(threshold: 0.5, windows: 2, cooldown: 15)
        case .smokeAlarm: Rule(threshold: 0.5, windows: 3, cooldown: 30)
        case .reversing: Rule(threshold: 0.5, windows: 3, cooldown: 20)
        case .glassBreaking: Rule(threshold: 0.6, windows: 2, cooldown: 30)
        case .bicycleBell: Rule(threshold: 0.6, windows: 2, cooldown: 15)
        case .knocking: Rule(threshold: 0.6, windows: 2, cooldown: 20)
        case .doorbell: Rule(threshold: 0.55, windows: 2, cooldown: 20)
        case .dogBarking: Rule(threshold: 0.6, windows: 2, cooldown: 60)
        case .babyCrying: Rule(threshold: 0.6, windows: 2, cooldown: 60)
        }
    }

    /// The kind a classifier identifier belongs to, if any.
    static func kind(of identifier: String) -> SoundKind? {
        allCases.first { $0.classifierIDs.contains(identifier) }
    }

    /// Classes that are people talking, singing or music (the app's own voice included): never told.
    static func isSpeechOrMusic(_ identifier: String) -> Bool {
        ignoredIdentifiers.contains(identifier)
    }

    static let ignoredIdentifiers: Set<String> = [
        "speech", "shout", "yell", "whispering", "singing", "choir_singing", "yodeling", "rapping", "humming",
        "whistling", "laughter", "giggling", "chatter", "crowd", "babble", "music", "silence",
    ]
}
