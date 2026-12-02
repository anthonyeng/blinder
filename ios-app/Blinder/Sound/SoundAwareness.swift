import AVFoundation
import Observation
import UIKit

/// Sound awareness: while Blinder's camera session runs, Apple's on-device sound classifier listens
/// (`SoundListener`) and Blinder names what matters: "Siren.", "Car horn.", "Someone knocking."
///
/// - **When**: `SoundAlertPolicy` (confidence, several windows in a row, a cooldown per sound).
/// - **Never over an answer**: an alert taps the phone and the wrist at once, but its words wait
///   until Blinder is not listening to a question, thinking, answering, in a danger check-in or
///   saying another warning (`mayTalk`); a warning-sound line waits up to 20 s, an everyday one
///   8 s, then it is dropped (the log still has it).
/// - **The microphone**: questions always win (`MicrophoneSharing`, `move`): listening stops before
///   a question's engine is made and stays off until its answer ends (an SOS or "Are you OK?" too);
///   Siri and route changes stop
///   the listening engine and the next check starts a fresh one. Windows heard while the phone
///   talks or beeps on its own speaker are thrown away, so its own voice never triggers anything.
/// - **"What did I just hear?"**: answered here from `SoundLog` (the last 10 minutes of labels).
@Observable
final class SoundAwareness {
    enum Status: Equatable {
        /// Switched off in Settings.
        case off
        /// On, waiting for the camera session (or the microphone permission, asked by the first question).
        case waiting
        case listening
        /// A question (or "I'm OK") is being recorded, or Siri has the audio.
        case paused
    }

    private(set) var status: Status = .off

    @ObservationIgnored let settings: SoundSettings
    @ObservationIgnored var language: () -> AppLanguage = { .english }
    /// The camera session runs (the feature listens only then).
    @ObservationIgnored var sessionIsRunning: () -> Bool = { false }
    /// A question (from pressing Ask to the end of its answer), an SOS or an "Are you OK?" is under
    /// way: the microphone is theirs, listening waits until it is over.
    @ObservationIgnored var questionFlowBusy: () -> Bool = { false }
    /// Blinder may speak now: no question, answer, danger check-in or other warning under way.
    @ObservationIgnored var mayTalk: () -> Bool = { true }
    /// The phone itself is making sound on its speaker (an answer, the phone's voice, the finder's tone).
    @ObservationIgnored var appIsMakingSound: () -> Bool = { false }
    /// Says a line in the phone's voice (which filters it again) and returns when it is said.
    @ObservationIgnored var speak: (String) async -> Void = { _ in }
    /// Every alert, as soon as it is decided: the watch taps, the finder's tone gives way.
    @ObservationIgnored var onAlert: (SoundKind, String) -> Void = { _, _ in }

    @ObservationIgnored private let listener = SoundListener()
    @ObservationIgnored private var policy = SoundAlertPolicy()
    @ObservationIgnored private(set) var log = SoundLog()
    @ObservationIgnored private var pending: [PendingLine] = []
    @ObservationIgnored private var speaking = false
    @ObservationIgnored private var lastAppSound = -Double.infinity
    @ObservationIgnored private var retryAt = -Double.infinity
    @ObservationIgnored private var interruptionObserver: (any NSObjectProtocol)?

    private struct PendingLine {
        let kind: SoundKind
        let text: String
        let expires: Double
    }

    init(settings: SoundSettings) {
        self.settings = settings
        listener.onWindow = { [weak self] window in self?.handle(window) }
        // Siri or a call takes the audio: let go of the microphone; `tick` starts again afterwards.
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.pause(retryIn: 2) }
        }
        // A question starts recording: stop at once, before its engine starts (MicrophoneSharing).
        MicrophoneSharing.questionWillRecord = { [weak self] in self?.pause(retryIn: 0.5) }
    }

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    // MARK: - The regular check (NativeAudio calls it 4 times a second)

    func tick() {
        MicrophoneSharing.forgetStale()
        if appIsMakingSound() { lastAppSound = now }
        let micAllowed = AVAudioApplication.shared.recordPermission == .granted
        let wanted = settings.enabled && sessionIsRunning() && micAllowed
        let questionHasMicrophone = MicrophoneSharing.questionIsRecording || questionFlowBusy()
        // Hot phone: windows stop overlapping (half the classifier work).
        let overlapping = ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
        let move = Self.move(running: listener.isRunning, wanted: wanted, questionHasMicrophone: questionHasMicrophone,
                             overlappingChanged: listener.overlapping != overlapping, retryDue: now >= retryAt)
        if move == .stop || move == .restart {
            stopListening()
        }
        if move == .start || move == .restart {
            do {
                try listener.start(overlapping: overlapping)
            } catch {
                Log.speech.error("Sound awareness could not start: \(error.localizedDescription, privacy: .public)")
                retryAt = now + 5
            }
        }
        let current: Status = !settings.enabled ? .off : !wanted ? .waiting : listener.isRunning ? .listening : .paused
        if status != current { status = current } // observed by Settings: only real changes
        speakWhenPossible()
    }

    /// What the listening engine does next.
    nonisolated enum ListenerMove: Equatable {
        case none, stop, start
        /// Stop and start again at once (the phone got hot or cooled down: new window overlap).
        case restart
    }

    /// The microphone handoff, decided 4 times a second: a question (or SOS, or "Are you OK?") has
    /// the microphone from the moment it starts until its answer ends, and listening stops for it
    /// (`MicrophoneSharing` already stopped it synchronously when the recording began); listening
    /// comes back once the microphone is free, the feature is wanted and `retryAt` has passed.
    /// `retryDue`: the pause asked for (a recording, Siri, a failed start) is over.
    nonisolated static func move(running: Bool, wanted: Bool, questionHasMicrophone: Bool,
                                 overlappingChanged: Bool, retryDue: Bool) -> ListenerMove {
        let mayListen = wanted && !questionHasMicrophone
        guard running else { return mayListen && retryDue ? .start : .none }
        guard mayListen else { return .stop }
        guard overlappingChanged else { return .none }
        return retryDue ? .restart : .stop
    }

    /// Stops listening now (a question, Siri); `tick` may start again after `retryIn` seconds.
    func pause(retryIn seconds: Double) {
        stopListening()
        retryAt = max(retryAt, now + seconds)
        if settings.enabled, status == .listening { status = .paused }
    }

    private func stopListening() {
        listener.stop()
        policy.reset()
    }

    // MARK: - Windows → alerts and the log

    func handle(_ window: SoundWindow) {
        let time = now
        // The window is 1.5 s long: anything the phone said in it could be in it.
        let ownSound = appIsMakingSound() || time - lastAppSound < SoundListener.windowSeconds + 0.3
        policy.disabled = settings.off
        let events = policy.update(window, at: time, overlapping: listener.overlapping, suppressed: ownSound)
        for event in events {
            log.record(event, at: Date())
            if event.alert { alert(event.kind) }
        }
    }

    private func alert(_ kind: SoundKind) {
        let text = SoundText.alert(kind, language())
        if kind.isDanger {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        } else {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
        onAlert(kind, text)
        pending.removeAll { $0.kind == kind }
        pending.append(PendingLine(kind: kind, text: text, expires: now + (kind.isDanger ? 20 : 8)))
        speakWhenPossible()
    }

    /// Says the waiting alerts (warning sounds first) when nothing else is being said.
    private func speakWhenPossible() {
        let time = now
        pending.removeAll { $0.expires < time }
        guard !speaking, !pending.isEmpty, mayTalk() else { return }
        let lines = pending.sorted { $0.kind.isDanger && !$1.kind.isDanger }.map(\.text)
        pending.removeAll()
        speaking = true
        Task {
            await speak(lines.joined(separator: " "))
            speaking = false
        }
    }

    // MARK: - "What did I just hear?"

    /// The answer from the log ("I didn't hear anything I recognise." when it is empty).
    func answerWhatDidIHear(now date: Date = Date()) -> String {
        let language = language()
        guard settings.enabled else { return SoundText.string(.featureOff, language) }
        log.prune(now: date)
        return SoundAnswer.text(log.recent(now: date), now: date, language: language)
    }

    #if DEBUG
    /// Tests: record an event as if the classifier had heard it.
    func record(_ event: SoundEvent, at date: Date) {
        log.record(event, at: date)
    }
    #endif
}
