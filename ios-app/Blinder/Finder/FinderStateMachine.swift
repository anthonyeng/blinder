import Foundation

/// The finder's rules, as a pure state machine (fed with sightings and a clock, fully unit-tested):
///
/// 1. **Start**: "Looking for the cup. Follow the sound."
/// 2. **Not seen**: after `notSeenPrompt` seconds, "I don't see a cup yet. Turn slowly." (once); after
///    `giveUpAfter` seconds without a sighting, **fall back** to the server: the same thing as a
///    memory question ("Have you seen the cup earlier?"), whose answer is spoken.
/// 3. **Seen**: the tone plays at its bearing, faster as it gets closer; a haptic tick each time it
///    comes to the centre. Lost for `lostAfter` seconds: the tone stops, "I don't see the cup now.
///    Turn slowly.", and after `giveUpAfter` more seconds the server fallback.
/// 4. **Found**: close and centred in `foundSightings` sightings in a row → "Cup, in front of you,
///    close." and the finder stops.
/// 5. **Stop**: "stop" / the magic tap (`stop()`), or `maxDuration` seconds in all.
nonisolated struct FinderStateMachine: Sendable {
    nonisolated struct Configuration: Sendable, Equatable {
        var notSeenPrompt = 3.0
        var giveUpAfter = 10.0
        var lostAfter = 1.5
        var foundSightings = 3
        var maxDuration = 120.0
        /// At most one centring tick this often.
        var tickEvery = 0.5
    }

    enum Phase: Equatable, Sendable {
        case searching
        case tracking
        case lost
        case finished
    }

    enum Action: Equatable, Sendable {
        case say(Line)
        /// Where the tone plays now; nil = silent.
        case tone(FinderSighting?)
        case hapticTick
        /// Ask the server the memory question and speak its answer.
        case askServer
        /// The finder is over (found, stopped, timed out or fell back to the server).
        case finish
    }

    enum Line: Equatable, Sendable {
        case start, notSeenYet, lostIt, found, stopped, timedOut
    }

    let configuration: Configuration
    private(set) var phase = Phase.searching
    private(set) var startedAt: Double
    private var lastSeenAt: Double?
    private var searchingSince: Double
    private var promptedNotSeen = false
    private var closeCentredStreak = 0
    private var wasCentred = false
    private var lastTickAt = -Double.infinity

    init(at time: Double, configuration: Configuration = Configuration()) {
        self.configuration = configuration
        startedAt = time
        searchingSince = time
    }

    var isRunning: Bool { phase != .finished }

    /// The first actions: say what is being looked for.
    func start() -> [Action] {
        [.say(.start), .tone(nil)]
    }

    /// One detection packet: the thing's sighting, or nil when it is not in the picture.
    mutating func observe(_ sighting: FinderSighting?, at time: Double) -> [Action] {
        guard isRunning else { return [] }
        guard let sighting else { return tick(at: time) }
        var actions: [Action] = []
        lastSeenAt = time
        phase = .tracking
        actions.append(.tone(sighting))
        if sighting.centred, !wasCentred || time - lastTickAt >= 1.0, time - lastTickAt >= configuration.tickEvery {
            actions.append(.hapticTick)
            lastTickAt = time
        }
        wasCentred = sighting.centred
        closeCentredStreak = sighting.close && sighting.centred ? closeCentredStreak + 1 : 0
        if closeCentredStreak >= configuration.foundSightings {
            phase = .finished
            actions += [.tone(nil), .say(.found), .finish]
        }
        return actions + tick(at: time)
    }

    /// The clock moved on (called several times a second).
    mutating func tick(at time: Double) -> [Action] {
        guard isRunning else { return [] }
        if time - startedAt >= configuration.maxDuration {
            phase = .finished
            return [.tone(nil), .say(.timedOut), .finish]
        }
        var actions: [Action] = []
        if phase == .tracking, let lastSeenAt, time - lastSeenAt >= configuration.lostAfter {
            phase = .lost
            searchingSince = time
            closeCentredStreak = 0
            wasCentred = false
            actions += [.tone(nil), .say(.lostIt)]
        }
        if phase == .searching, !promptedNotSeen, time - searchingSince >= configuration.notSeenPrompt {
            promptedNotSeen = true
            actions.append(.say(.notSeenYet))
        }
        if phase == .searching || phase == .lost, time - searchingSince >= configuration.giveUpAfter {
            phase = .finished
            actions += [.tone(nil), .askServer, .finish]
        }
        return actions
    }

    /// "Stop", the magic tap, or the feature switched off.
    mutating func stop() -> [Action] {
        guard isRunning else { return [] }
        phase = .finished
        return [.tone(nil), .say(.stopped), .finish]
    }
}
