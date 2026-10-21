import AVFoundation

/// The on-phone voice (AVSpeechSynthesizer). Used for:
/// - the disclaimer at start, "Listening.", "Door ahead." — instant and offline;
/// - the offline backup when the server's ElevenLabs audio is unavailable.
///
/// Every sentence passes through the `SafetyFilter` before it is spoken (hard rule 1).
@MainActor
final class LocalVoice: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private let safety: SafetyFilter?
    private var finishWaiters: [ObjectIdentifier: CheckedContinuation<Void, Never>] = [:]

    /// Multiplier on the default speaking rate (Settings → Speech rate).
    var rateMultiplier: Double = 1.0

    init(safety: SafetyFilter? = .bundled) {
        self.safety = safety
        super.init()
        synthesizer.delegate = self
    }

    var isSpeaking: Bool { synthesizer.isSpeaking }

    /// Speaks text and returns when it has been spoken (or interrupted).
    /// Returns the number of sentences the safety filter removed.
    @discardableResult
    func speak(_ text: String, language: AppLanguage, notSureFallback: String? = nil) async -> Int {
        var spoken = text
        var hits = 0
        if let safety {
            let result = safety.filter(text)
            hits = result.hits
            guard let kept = result.text ?? notSureFallback else { return hits }
            spoken = kept
        }
        let utterance = AVSpeechUtterance(string: spoken)
        utterance.voice = AVSpeechSynthesisVoice(language: language.voiceLanguage)
        utterance.rate = Float(Double(AVSpeechUtteranceDefaultSpeechRate) * rateMultiplier)
            .clamped(to: AVSpeechUtteranceMinimumSpeechRate...AVSpeechUtteranceMaximumSpeechRate)
        await withCheckedContinuation { continuation in
            finishWaiters[ObjectIdentifier(utterance)] = continuation
            synthesizer.speak(utterance)
        }
        return hits
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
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
        finishWaiters.removeValue(forKey: id)?.resume()
    }
}

nonisolated extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
