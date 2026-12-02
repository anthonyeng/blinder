import Foundation

// What the iPhone and the Apple Watch say to each other over WatchConnectivity.
// This file is compiled into both apps, so the two sides can't drift apart.
//
// The watch never talks to the server: the phone holds the account token, streams the
// camera and asks the questions. The watch is a remote for the phone (ask, cancel) and a
// second place for alerts (door ahead) and status (is the camera live?).

/// The latest state of the phone, sent to the watch as WatchConnectivity's
/// "application context" (only the newest one is kept, delivered even in the background).
nonisolated struct WatchStatus: Codable, Equatable, Sendable {
    enum Camera: String, Codable, Sendable {
        /// Streaming to the server.
        case live
        case starting
        case off
        /// Stopped by a problem the phone shows on its screen (server unreachable, camera
        /// permission off...).
        case problem
    }

    enum Phase: String, Codable, Sendable {
        case idle, listening, thinking, speaking, failed
    }

    var signedIn: Bool
    var camera: Camera
    var phase: Phase
    /// The phone's language ("en", "fr", "ar"): the watch shows its text in it.
    var language: String
    var doorWarnings: Bool
    var updatedAt: Date
    /// The phone's battery in percent (nil: unknown, e.g. the simulator).
    var battery: Int?
    var charging: Bool?
    /// The phone shows its start screen and waits for Continue: the watch can press it (`WatchMessage.start`).
    var waitingToStart: Bool?

    static let signedOut = WatchStatus(signedIn: false, camera: .off, phase: .idle, language: "en",
                                       doorWarnings: false, updatedAt: .distantPast)

    /// Equal apart from the time stamp: no need to send the same status again.
    func sameState(as other: WatchStatus) -> Bool {
        var copy = other
        copy.updatedAt = updatedAt
        return copy == self
    }
}

/// One message, either way.
nonisolated enum WatchMessage: Codable, Equatable, Sendable {
    // watch → phone
    /// A question typed by Siri on the watch ("Hey Siri, ask Blinder").
    case askText(id: UUID, question: String)
    /// A ready-made question from a button on the watch ("What's in front of me?"): asked
    /// like a spoken one, and the phone speaks the answer.
    case askQuick(id: UUID, question: String)
    /// Say the last answer again (on the phone).
    case repeatLast
    /// Settings changed on the watch.
    case setLanguage(String)
    case setDoorWarnings(Bool)
    /// Stop listening, thinking or speaking.
    case cancel
    /// "Send me your status now" (the watch app just opened).
    case statusRequest
    /// Watch → phone: press Continue on the phone's start screen (starts the camera and Ask).
    case start

    // phone → watch
    /// The phone's status, sent right away while the watch app is open (the application
    /// context carries the same thing when it is not).
    case status(WatchStatus)
    /// The answer to question `id`, already through the "safe" filter. `question` is what the
    /// phone heard (empty for Siri questions, which the watch typed itself).
    case answer(id: UUID, question: String, text: String)
    /// Door warning: tap the wrist.
    case doorAhead
    /// What the camera sees right now, for the Digital Crown list (names in the phone's language,
    /// already through the "safe" filter).
    case around([WatchItem])
    /// Something close and straight ahead: a pattern of taps of its own.
    case objectAhead(WatchObject)
    /// A sound the phone heard ("Siren."; Blinder/Sound/): taps of its own, stronger for warning sounds.
    case soundHeard(WatchSoundAlert)

    /// The WatchConnectivity dictionary for this message.
    var dictionary: [String: Any] {
        // Encoding these plain values can't fail.
        let data = (try? JSONEncoder().encode(self)) ?? Data()
        return [Self.key: data]
    }

    init?(dictionary: [String: Any]) {
        guard let data = dictionary[Self.key] as? Data,
              let message = try? JSONDecoder().decode(WatchMessage.self, from: data) else { return nil }
        self = message
    }

    private static let key = "blinder"
}

/// A sound the phone's microphone recognised, as the wrist shows it. `text` is already in the
/// phone's language ("Sirène.") and checked against the "safe" word lists (Blinder/Sound/SoundText).
nonisolated struct WatchSoundAlert: Codable, Equatable, Sendable {
    /// Blinder's sound kind ("siren", "knocking"), stable across languages.
    let kind: String
    let text: String
    /// A warning sound (siren, horn, alarm…) rather than an everyday one (doorbell, dog…).
    let warning: Bool
}

/// One thing the camera sees, as the watch reads it out: "person, ahead, close".
nonisolated struct WatchItem: Codable, Equatable, Sendable, Identifiable {
    enum Position: String, Codable, Sendable {
        case left, ahead, right
        /// The whole view ("supermarket"): no box, no direction.
        case around
    }

    /// The vocabulary id ("person"), stable across languages.
    let id: String
    /// The name in the phone's language ("personne").
    let name: String
    let position: Position
    let close: Bool
}

/// The things that tap the wrist when they are close and straight ahead (besides doors).
nonisolated enum WatchObject: String, Codable, CaseIterable, Sendable {
    case person, car, bicycle, stairs, pole, obstacle, furniture

    /// The vocabulary ids each one covers.
    var vocabularyIDs: Set<String> {
        switch self {
        case .person: ["person"]
        case .car: ["car", "bus", "truck", "taxi", "motorcycle"]
        case .bicycle: ["bicycle", "scooter", "motor_scooter"]
        case .stairs: ["stairs", "step", "escalator", "curb"]
        case .pole: ["pole", "pillar", "traffic_light", "street_sign", "parking_meter", "fire_hydrant", "streetlight",
                     "stop_sign"]
        case .obstacle: ["barrier", "cone", "construction", "hole", "puddle", "trash_can", "bench", "box", "suitcase",
                         "stroller", "shopping_cart", "wheelchair", "fence", "wall", "sculpture"]
        // Things indoors that a cane finds late (12-01: "vibrate when I am close to an object").
        case .furniture: ["chair", "couch", "bed", "dining_table", "desk", "cabinet", "shelf", "bookcase",
                          "toilet", "bathtub", "sink", "refrigerator", "washing_machine", "oven", "stove", "tv",
                          "computer_monitor", "lamp", "potted_plant", "mirror"]
        }
    }

    static func matching(_ vocabularyID: String) -> WatchObject? {
        allCases.first { $0.vocabularyIDs.contains(vocabularyID) }
    }
}

/// A spoken question recorded on the watch: the question's id followed by AAC audio, sent as
/// raw message data (smaller than a dictionary) when the phone is reachable.
nonisolated enum WatchAudioPacket {
    /// WatchConnectivity message data is limited (about 64 KB); larger recordings go as a file.
    static let maxMessageBytes = 60_000
    /// The file name extension the phone expects (AAC in an MPEG-4 container).
    static let fileExtension = "m4a"
    /// The metadata key that carries the question id on a file transfer.
    static let idKey = "questionID"

    static func encode(id: UUID, audio: Data) -> Data {
        var bytes = withUnsafeBytes(of: id.uuid) { Data($0) }
        bytes.append(audio)
        return bytes
    }

    static func decode(_ data: Data) -> (id: UUID, audio: Data)? {
        guard data.count > 16 else { return nil }
        let head = [UInt8](data.prefix(16))
        let id = UUID(uuid: (head[0], head[1], head[2], head[3], head[4], head[5], head[6], head[7],
                             head[8], head[9], head[10], head[11], head[12], head[13], head[14], head[15]))
        return (id, Data(data.dropFirst(16)))
    }
}

/// Where the watch app leaves the phone's status for its complication (App Group defaults).
nonisolated enum WatchStatusStore {
    static let key = "watchStatus"
    /// After this long without news from the phone the complication stops claiming anything.
    static let staleAfter: TimeInterval = 120

    static var groupID: String? {
        Bundle.main.object(forInfoDictionaryKey: "BlinderAppGroup") as? String
    }

    static var defaults: UserDefaults? {
        groupID.flatMap { UserDefaults(suiteName: $0) }
    }

    static func save(_ status: WatchStatus) {
        guard let data = try? JSONEncoder().encode(status) else { return }
        defaults?.set(data, forKey: key)
    }

    static func load() -> WatchStatus? {
        guard let data = defaults?.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(WatchStatus.self, from: data)
    }
}
