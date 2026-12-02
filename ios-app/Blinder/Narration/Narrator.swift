import Foundation
import Observation
import UIKit

/// Live narration (walking mode): every few seconds, says only what CHANGED in front of the camera,
/// from the detections the phone already makes — no new model runs (`NarrationTracker`).
///
/// Started by "Start narrating" / "Commence à décrire" / "ابدأ الوصف" (AppModel intercepts it) or
/// the Narrate button; ended by "stop" / "arrête" / "توقف", the button, or the magic tap.
///
/// It is the lowest voice in the app (`SpeechPriority.narration`): it speaks only while nothing else
/// does — no question being listened to or answered, no danger flow, no photo being described —
/// and a warning, an answer or an SOS cuts its sentence off. After a warning it stays quiet for a
/// few seconds and counts what is in view as said.
@Observable
final class Narrator {
    private(set) var isOn = false
    /// The last thing narration said (shown under the button for sighted helpers).
    private(set) var lastLine = ""

    @ObservationIgnored let settings: NarrationSettings
    @ObservationIgnored private let voice: LocalVoice
    @ObservationIgnored private let language: () -> AppLanguage
    /// The camera is streaming (detections arrive only then).
    @ObservationIgnored var isCameraRunning: () -> Bool = { false }
    /// Something else has the person's attention: listening, an answer, a danger flow, a photo.
    @ObservationIgnored var othersBusy: () -> Bool = { false }

    @ObservationIgnored private var tracker = NarrationTracker()
    @ObservationIgnored private var gate = NarrationGate()
    @ObservationIgnored private var lastAlertSeen: ContinuousClock.Instant?

    init(settings: NarrationSettings, voice: LocalVoice, language: @escaping () -> AppLanguage) {
        self.settings = settings
        self.voice = voice
        self.language = language
    }

    // MARK: - On and off

    func toggle() {
        if isOn {
            stop()
        } else {
            start()
        }
    }

    func start() {
        let language = language()
        guard settings.enabled else {
            say(NarrationText.text(.switchedOff, language), priority: .normal)
            return
        }
        guard isCameraRunning() else {
            say(NarrationText.text(.cameraOff, language), priority: .normal)
            return
        }
        tracker = NarrationTracker(config: .for(settings.verbosity))
        tracker.optics = CameraOptics.current
        gate = NarrationGate()
        isOn = true
        lastLine = ""
        say(NarrationText.text(.started, language), priority: .normal)
        // The first things are said after the sentence above and a breath (the gate waits).
        gate.holdOff(until: .now + .seconds(2))
    }

    /// `remotely`: the feature switch was turned off (Settings, or the family's remote switch).
    func stop(remotely: Bool = false) {
        guard isOn else { return }
        isOn = false
        voice.stopNarration()
        let language = language()
        say(NarrationText.text(remotely ? .switchedOffRemotely : .stopped, language), priority: .normal)
    }

    // MARK: - Every detection packet (about 5 a second)

    func handle(_ result: DetectionResult) {
        guard isOn else { return }
        guard settings.enabled else { // switched off while running, maybe remotely
            stop(remotely: true)
            return
        }
        let config = NarrationTracker.Config.for(settings.verbosity)
        if tracker.config != config { tracker.config = config }
        let t = Double(result.packet.t) / 1000
        tracker.update(result.packet.items, at: t)

        let now = ContinuousClock.now
        if let alert = voice.lastAlertAt, alert != lastAlertSeen {
            lastAlertSeen = alert
            tracker.markAllSaid(at: t) // the warning said it: do not repeat it right after
            gate.holdOff(until: alert + .seconds(NarrationGate.afterAlert))
        }
        let busy = othersBusy() || voice.isSpeaking
        guard gate.mayNarrate(at: now, othersBusy: busy, interval: config.interval) else { return }
        let events = tracker.take(at: t)
        guard !events.isEmpty else { return }
        let line = NarrationText.utterance(events, language: language(), clock: settings.clockPositions)
        lastLine = line
        say(line, priority: .narration)
    }

    private func say(_ text: String, priority: SpeechPriority) {
        let language = language()
        Task { await voice.speak(text, language: language, priority: priority) }
    }
}

/// When narration may speak: at most once per `interval`, never while something else is going on,
/// and only after a short quiet moment once it is over (`afterOthers`), longer after a warning.
nonisolated struct NarrationGate: Sendable {
    static let afterOthers = 1.5
    static let afterAlert = 4.0

    private var nextAllowed: ContinuousClock.Instant?
    private var quietUntil: ContinuousClock.Instant?

    mutating func holdOff(until instant: ContinuousClock.Instant) {
        quietUntil = max(quietUntil ?? instant, instant)
    }

    /// Asked at every packet. While others are busy, the quiet moment keeps moving forward.
    mutating func mayNarrate(at now: ContinuousClock.Instant, othersBusy: Bool, interval: Double) -> Bool {
        if othersBusy {
            holdOff(until: now + .seconds(Self.afterOthers))
            return false
        }
        if let quietUntil, now < quietUntil { return false }
        if let nextAllowed, now < nextAllowed { return false }
        nextAllowed = now + .seconds(interval) // what changed is looked at once per interval
        return true
    }
}
