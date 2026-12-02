import CoreGraphics
import Foundation

/// Something worth saying during live narration (language-free: NarrationText words it).
nonisolated enum NarrationEvent: Sendable, Equatable {
    /// A new thing (not a person) around: "Chair on your left, close."
    case object(id: String, bearing: NarrationBearing, distance: NarrationDistance)
    /// People as counts and motion only, never who: "Two people ahead, one coming towards you."
    /// `sector` is nil when they are on different sides.
    case people(count: Int, sector: NarrationSector?, approaching: Int, leaving: Int)
    /// A new place from Apple Vision's scene labels: "You're entering a supermarket."
    case scene(id: String)
    /// A sign Apple Vision read (detailed only): "Sign ahead: EXIT."
    case sign(text: String, bearing: NarrationBearing)
}

/// What changed since narration last spoke, from the detections the phone already makes (no new
/// model runs). Fed every detection packet (about 5 a second); `take` is asked every few seconds.
///
/// - **Tracks**: boxes of the same id are joined from packet to packet (overlap or a nearby centre),
///   and a thing counts only once it was seen in `confirmHits` packets (one stray box says nothing).
/// - **Per-object memory**: what was said, per id and side ("chair|left"), with the time and how
///   near it was. The same thing on the same side is not repeated within `objectCooldown`, even if
///   the detector lost it for a moment — unless it got much nearer (two distance steps).
/// - **People**: counted, with motion from box growth (`NarrationMotion`). Said when someone starts
///   coming towards you (`approachCooldown`) or, outside calm, when the count changes.
/// - **Places**: an Apple Vision place label seen on two packets in a row that differs from the last
///   one said; each place at most once a minute.
nonisolated struct NarrationTracker: Sendable {
    nonisolated struct Config: Sendable, Equatable {
        var minConfidence = 0.5
        /// Boxes smaller than this share of the frame are table-top clutter while walking.
        var minArea = 0.004
        var confirmHits = 2
        var objectCooldown = 25.0
        var approachCooldown = 8.0
        var peopleCooldown = 10.0
        var sceneCooldown = 60.0
        var sceneConfidence = 0.35
        var maxEvents = 2
        /// Calm: only things within about 3 m (`NarrationDistance.isNear`).
        var onlyNear = false
        var peopleCounts = true
        var sayLeaving = false
        var signs = false
        /// How often narration may speak (the Narrator's cadence).
        var interval = 3.0

        static func `for`(_ verbosity: NarrationVerbosity) -> Config {
            var config = Config()
            switch verbosity {
            case .calm:
                config.minConfidence = 0.6
                config.objectCooldown = 45
                config.maxEvents = 1
                config.onlyNear = true
                config.peopleCounts = false
                config.sceneConfidence = 0.5
                config.interval = 5
            case .normal:
                break
            case .detailed:
                config.minConfidence = 0.45
                config.minArea = 0.002
                config.objectCooldown = 15
                config.maxEvents = 3
                config.sayLeaving = true
                config.signs = true
                config.interval = 2
            }
            return config
        }
    }

    /// Ids that are the ground or the room itself, or too vague to say while walking.
    static let ignored: Set<String> = [
        "wall", "road", "sidewalk", "carpet", "window", "food", "paper", "money", "coin", "medicine",
    ]

    /// Apple Vision labels that name a place (the vocabulary ids of shared/vocabulary.json).
    static let places: Set<String> = [
        "supermarket", "crosswalk", "sidewalk", "parking", "escalator", "elevator", "restaurant", "cafe", "hospital",
        "bank", "mosque", "church", "school", "bridge", "construction", "pharmacy", "bus_stop",
    ]

    nonisolated struct Track: Sendable {
        let id: String
        var box: CGRect
        var hits: Int
        var lastSeen: Double
        var history: [(t: Double, area: Double)]
        /// Said (or deliberately not said: a repeat) — with how near it was then.
        var announcedBucket: Int?
        var announcedAt: Double?
        var text: String?
    }

    var config: Config
    var optics = CameraOptics.typical

    private(set) var tracks: [Track] = []
    /// "id|sector" → when it was last said and how near it was.
    private var memory: [String: (t: Double, bucket: Int)] = [:]
    /// How many people were last said, and when.
    private var lastPeople: (people: Int, t: Double)?
    private var lastApproachAt: Double?
    private var sceneCandidate: (id: String, count: Int)?
    private var lastScene: String?
    private var sceneSaidAt: [String: Double] = [:]

    static let trackTimeout = 1.5
    static let historySpan = 2.0

    init(config: Config = Config()) {
        self.config = config
    }

    mutating func reset() {
        self = NarrationTracker(config: config)
    }

    // MARK: - Every packet

    mutating func update(_ items: [DetectionPacket.Item], at t: Double) {
        var places: [DetectionPacket.Item] = []
        var boxes: [(item: DetectionPacket.Item, box: CGRect)] = []
        for item in items {
            if let box = item.box {
                let isSign = item.src == .vision && item.text != nil
                guard item.conf >= config.minConfidence, isSign || item.src == .yolo || item.src == .open,
                      !Self.ignored.contains(item.id),
                      isSign || CameraDangerPolicy.area(box) >= config.minArea else { continue }
                if isSign, !config.signs { continue }
                boxes.append((item, box))
            } else if item.src == .vision, Self.places.contains(item.id), item.conf >= config.sceneConfidence {
                places.append(item)
            }
        }
        match(boxes.sorted { CameraDangerPolicy.area($0.box) > CameraDangerPolicy.area($1.box) }, at: t)
        tracks.removeAll { t - $0.lastSeen > Self.trackTimeout }

        let place = places.max { $0.conf < $1.conf }?.id
        if let place {
            sceneCandidate = sceneCandidate?.id == place ? (place, (sceneCandidate?.count ?? 0) + 1) : (place, 1)
        } else {
            sceneCandidate = nil
        }
    }

    private mutating func match(_ boxes: [(item: DetectionPacket.Item, box: CGRect)], at t: Double) {
        var used = Set<Int>()
        for (item, box) in boxes {
            let candidates = tracks.indices.filter { index in
                !used.contains(index) && tracks[index].id == item.id && Self.sameThing(tracks[index].box, box)
            }
            let best = candidates.max { Self.overlap(tracks[$0].box, box) < Self.overlap(tracks[$1].box, box) }
            if let index = best {
                used.insert(index)
                tracks[index].box = box
                tracks[index].hits += 1
                tracks[index].lastSeen = t
                tracks[index].text = item.text
                tracks[index].history.append((t, CameraDangerPolicy.area(box)))
                tracks[index].history.removeAll { t - $0.t > Self.historySpan }
            } else {
                tracks.append(Track(id: item.id, box: box, hits: 1, lastSeen: t,
                                    history: [(t, CameraDangerPolicy.area(box))], text: item.text))
                used.insert(tracks.count - 1)
            }
        }
    }

    /// The same thing in the next packet: its box overlaps the old one, or its centre moved little.
    static func sameThing(_ old: CGRect, _ new: CGRect) -> Bool {
        if overlap(old, new) >= 0.2 { return true }
        return hypot(Double(old.midX - new.midX), Double(old.midY - new.midY)) <= 0.15
    }

    /// Intersection over union of two boxes.
    static func overlap(_ lhs: CGRect, _ rhs: CGRect) -> Double {
        let inter = lhs.intersection(rhs)
        guard !inter.isNull else { return 0 }
        let common = Double(inter.width * inter.height)
        let union = Double(lhs.width * lhs.height + rhs.width * rhs.height) - common
        return union > 0 ? common / union : 0
    }

    // MARK: - When narration may speak

    /// What to say now, most important first (at most `maxEvents`); marks it as said.
    mutating func take(at t: Double) -> [NarrationEvent] {
        var urgent: [NarrationEvent] = []
        var later: [NarrationEvent] = []
        if let people = peopleEvent(at: t) {
            if case let .people(_, _, approaching, _) = people, approaching > 0 {
                urgent.append(people)
            } else {
                later.append(people)
            }
        }
        let objects = objectEvents(at: t)
        let scene = sceneEvent(at: t)
        let events = urgent + objects.map(\.event) + (scene.map { [$0] } ?? []) + later
        let spoken = Array(events.prefix(config.maxEvents))
        commit(spoken, objects: objects, at: t)
        return spoken
    }

    /// A warning was just spoken (door, car, stairs): everything in view now counts as said, so
    /// narration does not repeat it right after.
    mutating func markAllSaid(at t: Double) {
        for index in tracks.indices where tracks[index].hits >= config.confirmHits {
            remember(index, at: t)
        }
    }

    private struct ObjectCandidate {
        let index: Int
        let event: NarrationEvent
    }

    private mutating func objectEvents(at t: Double) -> [ObjectCandidate] {
        var candidates: [(rank: Rank, event: ObjectCandidate)] = []
        for index in tracks.indices {
            let track = tracks[index]
            guard track.id != "person", track.hits >= config.confirmHits, track.lastSeen == latest else { continue }
            let bearing = NarrationBearing(box: track.box, optics: optics)
            let distance = NarrationDistance.estimate(id: track.id, box: track.box, optics: optics)
            if let said = track.announcedBucket {
                // Already said: again only when it came two steps nearer, after a few seconds.
                guard distance.bucket <= said - 2, t - (track.announcedAt ?? t) >= 4 else { continue }
            } else if let memo = memory[Self.key(track.id, bearing.sector)], t - memo.t < config.objectCooldown,
                      distance.bucket > memo.bucket - 2 {
                // Said a moment ago (the detector lost it and found it again): a repeat.
                tracks[index].announcedBucket = distance.bucket
                tracks[index].announcedAt = t
                continue
            }
            if config.onlyNear, !distance.isNear { continue }
            let event: NarrationEvent = if let text = track.text {
                .sign(text: text, bearing: bearing)
            } else {
                .object(id: track.id, bearing: bearing, distance: distance)
            }
            let rank = Rank(bucket: distance.bucket, area: CameraDangerPolicy.area(track.box))
            candidates.append((rank, ObjectCandidate(index: index, event: event)))
        }
        // Nearest first, then the biggest.
        return candidates.sorted { ($0.rank.bucket, -$0.rank.area) < ($1.rank.bucket, -$1.rank.area) }.map(\.event)
    }

    private struct Rank {
        let bucket: Int
        let area: Double
    }

    /// The newest packet time any track was seen at (tracks not in it are fading out).
    private var latest: Double { tracks.map(\.lastSeen).max() ?? 0 }

    private func peopleEvent(at t: Double) -> NarrationEvent? {
        let people = tracks.filter { $0.id == "person" && $0.hits >= config.confirmHits && $0.lastSeen == latest }
        let count = people.count
        let motions = people.map { NarrationMotion.from(history: $0.history) }
        let approaching = motions.filter { $0 == .approaching }.count
        let leaving = config.sayLeaving ? motions.filter { $0 == .leaving }.count : 0
        let sectors = Set(people.map { NarrationSector(midX: Double($0.box.midX)) })
        let sector = sectors.count == 1 ? sectors.first : nil

        let approachDue = approaching > 0 && (lastApproachAt.map { t - $0 >= config.approachCooldown } ?? true)
        let previous = lastPeople?.people ?? 0
        let countDue = config.peopleCounts && count > 0 && count != previous
            && (lastPeople.map { t - $0.t >= config.peopleCooldown || $0.people < 1 } ?? true)
        guard approachDue || countDue else { return nil }
        return .people(count: count, sector: sector, approaching: approaching, leaving: leaving)
    }

    private func sceneEvent(at t: Double) -> NarrationEvent? {
        guard let candidate = sceneCandidate, candidate.count >= 2, candidate.id != lastScene,
              sceneSaidAt[candidate.id].map({ t - $0 >= config.sceneCooldown }) ?? true
        else { return nil }
        return .scene(id: candidate.id)
    }

    private mutating func commit(_ spoken: [NarrationEvent], objects: [ObjectCandidate], at t: Double) {
        for event in spoken {
            switch event {
            case let .people(count, _, approaching, _):
                lastPeople = (count, t)
                if approaching > 0 { lastApproachAt = t }
            case let .scene(id):
                lastScene = id
                sceneSaidAt[id] = t
            case .object, .sign:
                if let candidate = objects.first(where: { $0.event == event }) {
                    remember(candidate.index, at: t)
                }
            }
        }
        // The count went back to zero: the next person seen is news again.
        let present = tracks.contains { $0.id == "person" && $0.hits >= config.confirmHits && $0.lastSeen == latest }
        if !present, let said = lastPeople, said.people > 0 {
            lastPeople = (0, t)
        }
    }

    private mutating func remember(_ index: Int, at t: Double) {
        let track = tracks[index]
        let bearing = NarrationBearing(box: track.box, optics: optics)
        let bucket = NarrationDistance.estimate(id: track.id, box: track.box, optics: optics).bucket
        tracks[index].announcedBucket = bucket
        tracks[index].announcedAt = t
        memory[Self.key(track.id, bearing.sector)] = (t, bucket)
        memory = memory.filter { t - $0.value.t < 120 }
    }

    static func key(_ id: String, _ sector: NarrationSector) -> String {
        "\(id)|\(sector.rawValue)"
    }
}
