import AVFoundation
import UIKit

/// The on-phone voice (AVSpeechSynthesizer), in the best voice installed (`VoicePicker`: Premium,
/// then Enhanced), or the person's own VoiceOver voice while VoiceOver runs. Used for:
/// - the disclaimer at start, "Listening.", "Door ahead." — instant and offline;
/// - the offline backup when the server's ElevenLabs audio is unavailable.
///
/// Every sentence passes through the `SafetyFilter` before it is spoken (hard rule 1).
@MainActor
final class LocalVoice: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private let safety: SafetyFilter?
    private var finishWaiters: [ObjectIdentifier: CheckedContinuation<Void, Never>] = [:]
    // feat/native-narration: speech priority (Speech/SpeechPriority.swift).
    /// The priority of every utterance spoken or queued, so live narration can be cut off.
    private var priorities: [ObjectIdentifier: SpeechPriority] = [:]
    /// When an `.alert` (door, car, stairs, danger) was last spoken: narration stays quiet after it.
    private(set) var lastAlertAt: ContinuousClock.Instant?

    /// Multiplier on the default speaking rate (Settings → Speech rate).
    var rateMultiplier: Double = 1.0

    init(safety: SafetyFilter? = .bundled) {
        self.safety = safety
        super.init()
        synthesizer.delegate = self
        // A Premium voice downloaded in Settings is picked up when the app comes back.
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { VoicePicker.reset() }
        }
    }

    var isSpeaking: Bool { synthesizer.isSpeaking }

    /// Something is being said or queued that is not live narration (feat/native-narration).
    var isSpeakingAboveNarration: Bool { priorities.values.contains { $0 > .narration } }

    /// Speaks text and returns when it has been spoken (or interrupted).
    /// Returns the number of sentences the safety filter removed.
    @discardableResult
    func speak(_ text: String, language: AppLanguage, notSureFallback: String? = nil,
               priority: SpeechPriority = .normal) async -> Int {
        // feat/native-narration: narration gives way to everything else (SpeechPriority).
        if SpeechPriority.drops(priority, voiceBusy: synthesizer.isSpeaking || !priorities.isEmpty) { return 0 }
        if SpeechPriority.interrupts(priority, queued: Array(priorities.values)) {
            synthesizer.stopSpeaking(at: .immediate)
        }
        if priority == .alert { lastAlertAt = .now }
        var spoken = text
        var hits = 0
        if let safety {
            let result = safety.filter(text)
            hits = result.hits
            guard let kept = result.text ?? notSureFallback else { return hits }
            spoken = kept
        }
        let utterance = AVSpeechUtterance(string: spoken)
        utterance.voice = VoicePicker.voice(for: language.voiceLanguage)
        // With VoiceOver on, speak in the voice and speed the person chose there.
        utterance.prefersAssistiveTechnologySettings = true
        // A short breath between sentences; commas get the voice's own natural pause.
        utterance.postUtteranceDelay = 0.06
        utterance.rate = Float(Double(AVSpeechUtteranceDefaultSpeechRate) * rateMultiplier)
            .clamped(to: AVSpeechUtteranceMinimumSpeechRate...AVSpeechUtteranceMaximumSpeechRate)
        await withCheckedContinuation { continuation in
            finishWaiters[ObjectIdentifier(utterance)] = continuation
            priorities[ObjectIdentifier(utterance)] = priority
            synthesizer.speak(utterance)
        }
        return hits
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
    }

    /// Stops live narration only; anything else being said goes on (feat/native-narration).
    func stopNarration() {
        if SpeechPriority.interrupts(.normal, queued: Array(priorities.values)) {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }

    // MARK: AVSpeechSynthesizerDelegate (the thread is not documented, so hop to the main actor)

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.finish(id) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.finish(id) }
    }

    private func finish(_ id: ObjectIdentifier) {
        priorities.removeValue(forKey: id)
        finishWaiters.removeValue(forKey: id)?.resume()
    }
}

nonisolated extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
