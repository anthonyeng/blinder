import AVFoundation
import Observation
import UIKit

/// The 3D-audio object finder: "Find my cup" → a tone where the camera sees the cup, faster as it
/// gets closer, a haptic tick when it is straight ahead, "Cup, in front of you, close." when it is
/// there. The rules are `FinderStateMachine`; this class plays them out on the phone:
///
/// - each detection packet (the item detectors' boxes, `FinderSighting`) → the state machine;
/// - the tone (`SpatialTone`) is quiet while anything else is said or asked (`mustBeQuiet`: a door,
///   a car, stairs, a sound alert, a question, an answer), and for a moment after any warning;
/// - with head-tracking AirPods (`HeadTracker`) the tone stays put when the head turns;
/// - AirPods in hands-free (HFP) mode can only play mono, so while the finder runs the audio session
///   asks for stereo Bluetooth (A2DP; the question microphone is then the phone's) and gives the old
///   options back once Blinder is quiet again;
/// - not seen for 10 s → the server's memory search answers instead ("Have you seen the cup earlier?").
@Observable
final class ObjectFinder {
    /// The vocabulary id being looked for; nil when the finder is off.
    private(set) var target: String?
    var isRunning: Bool { target != nil }

    @ObservationIgnored var language: () -> AppLanguage = { .english }
    /// Says a line in the phone's voice and returns when it is said.
    @ObservationIgnored var speak: (String) async -> Void = { _ in }
    /// Asks the server a question and speaks its answer (AskCoordinator.ask).
    @ObservationIgnored var askServer: (String) async -> Void = { _ in }
    /// Something else is being said or asked: the tone waits.
    @ObservationIgnored var mustBeQuiet: () -> Bool = { false }
    /// The feature switch (`feature.objectFinder`), read at every step.
    @ObservationIgnored var isEnabled: () -> Bool = { FinderSettings.isEnabled() }

    @ObservationIgnored private var machine: FinderStateMachine?
    @ObservationIgnored private var matchingIDs: Set<String> = []
    /// Made at the first search, not at launch (before the app's audio session is set up).
    @ObservationIgnored private var tone: SpatialTone?
    @ObservationIgnored private let headTracker = HeadTracker()
    @ObservationIgnored private var quietUntil = -Double.infinity
    @ObservationIgnored private var savedOptions: AVAudioSession.CategoryOptions?
    @ObservationIgnored private var restorePending = false

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    /// The tone beeped a moment ago (sound awareness ignores the phone's own beeps).
    var justBeeped: Bool { tone.map { now - $0.lastBeepAt < 0.3 } ?? false }

    // MARK: - Start and stop

    func start(_ id: String) {
        finish(silently: true)
        target = id
        matchingIDs = Self.ids(standingFor: id)
        var machine = FinderStateMachine(at: now)
        let actions = machine.start()
        self.machine = machine
        preferStereoBluetooth()
        let tone = self.tone ?? SpatialTone()
        self.tone = tone
        do {
            try tone.start()
        } catch {
            Log.speech.error("Finder tone could not start: \(error.localizedDescription, privacy: .public)")
        }
        headTracker.start()
        perform(actions)
    }

    /// "Stop", the magic tap, or the Stop button: "Finder stopped."
    func stop() {
        guard var machine else { return }
        let actions = machine.stop()
        self.machine = machine
        perform(actions)
    }

    /// Ends the finder without a word (a new question, a danger check-in, the camera stopped).
    func finish(silently: Bool) {
        guard target != nil else { return }
        tone?.stop()
        headTracker.stop()
        machine = nil
        target = nil
        restorePending = savedOptions != nil
    }

    /// A warning was decided (a door, a sound): the tone gives way for a moment, even before the
    /// warning's words start.
    func giveWay(for seconds: Double = 2.5) {
        quietUntil = max(quietUntil, now + seconds)
    }

    // MARK: - Inputs

    func handle(_ result: DetectionResult) {
        guard var machine, let target else { return }
        let sighting = FinderSighting.best(in: result.packet.items, matching: matchingIDs, target: target,
                                           optics: CameraOptics.current)
        let actions = machine.observe(sighting, at: now)
        self.machine = machine
        perform(actions)
    }

    /// Four times a second (NativeAudio): the clock, the pause, the head, the switch.
    func tick(sessionRunning: Bool) {
        if machine != nil, !isEnabled() || !sessionRunning {
            stop()
        }
        if var machine {
            let actions = machine.tick(at: now)
            self.machine = machine
            perform(actions)
        }
        tone?.isPaused = mustBeQuiet() || now < quietUntil
        if headTracker.isRunning { tone?.headTurn = headTracker.headTurn }
        if restorePending, !isRunning, !mustBeQuiet() {
            restoreAudioOptions()
        }
    }

    // MARK: - Actions

    private func perform(_ actions: [FinderStateMachine.Action]) {
        guard let target else { return }
        let language = language()
        for action in actions {
            switch action {
            case let .say(line):
                let text = FinderText.line(line, id: target, language)
                Task { await speak(text) }
            case let .tone(sighting):
                tone?.show(sighting)
            case .hapticTick:
                UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 1)
            case .askServer:
                let first = FinderText.checkingEarlier(language)
                let question = FinderText.memoryQuestion(id: target, language)
                Task {
                    await speak(first)
                    await askServer(question)
                }
            case .finish:
                finish(silently: true)
            }
        }
    }

    /// The id and the other ids the detectors use for the same thing (detector_routing.json's
    /// aliases: YOLOE's `mug` and `coffee_cup` are a `cup`).
    static func ids(standingFor id: String, routing: DetectorRouting? = .bundled()) -> Set<String> {
        var ids: Set<String> = [id]
        for (alias, routed) in routing?.aliases ?? [:] where routed == id {
            ids.insert(alias)
        }
        return ids
    }

    // MARK: - Stereo for the finder

    private func preferStereoBluetooth() {
        let session = AVAudioSession.sharedInstance()
        guard savedOptions == nil,
              session.currentRoute.outputs.contains(where: { $0.portType == .bluetoothHFP }) else {
            restorePending = false
            return
        }
        let old = session.categoryOptions
        var options = old
        options.remove(.allowBluetoothHFP)
        options.insert(.allowBluetoothA2DP)
        do {
            try session.setCategory(session.category, mode: session.mode, options: options)
            savedOptions = old
            restorePending = false
        } catch {
            Log.speech.error("Finder could not switch to stereo Bluetooth: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func restoreAudioOptions() {
        restorePending = false
        guard let savedOptions else { return }
        self.savedOptions = nil
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(session.category, mode: session.mode, options: savedOptions)
    }
}
