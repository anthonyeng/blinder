import AVFoundation
import UIKit

/// Every line the phone says by itself: warnings, "Listening.", colours, reading, messages, narration.
/// Since 12-02 each line goes through `ServerVoice` first, so it is heard in the server's ElevenLabs
/// voice (cached clips, or POST /api/tts/say); the on-phone voice (AVSpeechSynthesizer, the best
/// voice installed: `VoicePicker`, or the person's VoiceOver voice) is only the emergency backup
/// when ElevenLabs is unavailable (offline, server voice paused or off, Settings switch off).
///
/// Lines are said one after another, in order (one queue for clips and the phone's voice), with
/// the `SpeechPriority` rules: narration is dropped when busy and cut off by anything else.
/// Every sentence passes through the `SafetyFilter` before it is spoken (hard rule 1).
@MainActor
final class LocalVoice: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private let safety: SafetyFilter?
    private let server: ServerVoice?
    private let clips: any ClipOutput
    private var finishWaiters: [ObjectIdentifier: CheckedContinuation<Void, Never>] = [:]
    // feat/native-narration: speech priority (Speech/SpeechPriority.swift).
    /// The priority of every line being said or waiting, so live narration can be cut off.
    private var priorities: [Int: SpeechPriority] = [:]
    /// Lines in the order they are said; the first one is being said.
    private var line: [Int] = []
    private var turnWaiters: [Int: CheckedContinuation<Void, Never>] = [:]
    private var nextID = 0
    /// Moves on with `stop()`: lines that were waiting say nothing.
    private var epoch = 0
    /// Moves on with `stop()` and with a narration cut-off: the line being said ends there.
    private var output = 0
    /// When an `.alert` (door, car, stairs, danger) was last spoken: narration stays quiet after it.
    private(set) var lastAlertAt: ContinuousClock.Instant?

    /// Multiplier on the default speaking rate (Settings → Speech rate).
    var rateMultiplier: Double = 1.0

    init(safety: SafetyFilter? = .bundled, server: ServerVoice? = .shared, clips: (any ClipOutput)? = nil) {
        self.safety = safety
        self.server = server
        self.clips = clips ?? ClipPlayer()
        super.init()
        synthesizer.delegate = self
        // A Premium voice downloaded in Settings is picked up when the app comes back.
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { VoicePicker.reset() }
        }
    }

    /// Something is being said, or waiting to be said (a clip on its way counts).
    var isSpeaking: Bool { synthesizer.isSpeaking || !line.isEmpty }

    /// Something is being said or queued that is not live narration (feat/native-narration).
    var isSpeakingAboveNarration: Bool { priorities.values.contains { $0 > .narration } }

    /// Speaks text and returns when it has been spoken (or interrupted).
    /// Returns the number of sentences the safety filter removed.
    @discardableResult
    func speak(_ text: String, language: AppLanguage, notSureFallback: String? = nil,
               priority: SpeechPriority = .normal) async -> Int {
        // feat/native-narration: narration gives way to everything else (SpeechPriority).
        if SpeechPriority.drops(priority, voiceBusy: isSpeaking || !priorities.isEmpty) { return 0 }
        if SpeechPriority.interrupts(priority, queued: Array(priorities.values)) {
            cutCurrentLine()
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
        nextID += 1
        let id = nextID
        let myEpoch = epoch
        priorities[id] = priority
        await waitForTurn(id)
        defer {
            priorities.removeValue(forKey: id)
            endTurn(id)
        }
        guard myEpoch == epoch else { return hits } // stopped while it waited
        let myOutput = output
        if let server {
            await server.say(spoken, language: language, urgent: priority == .alert, clips: clips,
                             device: { [weak self] part in await self?.speakOnDevice(part, language: language) },
                             stillWanted: { [weak self] in self?.output == myOutput && self?.epoch == myEpoch })
        } else {
            await speakOnDevice(spoken, language: language)
        }
        return hits
    }

    /// The emergency backup: the phone's own voice says one part of a line.
    private func speakOnDevice(_ text: String, language: AppLanguage) async {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = VoicePicker.voice(for: language.voiceLanguage)
        // With VoiceOver on, speak in the voice and speed the person chose there.
        utterance.prefersAssistiveTechnologySettings = true
        // A short breath between sentences; commas get the voice's own natural pause.
        utterance.postUtteranceDelay = 0.06
        utterance.rate = Float(Double(AVSpeechUtteranceDefaultSpeechRate) * rateMultiplier)
            .clamped(to: AVSpeechUtteranceMinimumSpeechRate...AVSpeechUtteranceMaximumSpeechRate)
        await withCheckedContinuation { continuation in
            finishWaiters[ObjectIdentifier(utterance)] = continuation
            synthesizer.speak(utterance)
        }
    }

    /// Stops everything: the line being said (clip or phone voice) and every line waiting.
    func stop() {
        epoch += 1
        cutCurrentLine()
    }

    /// Stops live narration only; anything else being said goes on (feat/native-narration).
    func stopNarration() {
        if SpeechPriority.interrupts(.normal, queued: Array(priorities.values)) {
            cutCurrentLine()
        }
    }

    private func cutCurrentLine() {
        output += 1
        synthesizer.stopSpeaking(at: .immediate)
        clips.stop()
        server?.endWaits()
    }

    // MARK: One line at a time

    private func waitForTurn(_ id: Int) async {
        line.append(id)
        guard line.first != id else { return }
        await withCheckedContinuation { turnWaiters[id] = $0 }
    }

    private func endTurn(_ id: Int) {
        let wasFirst = line.first == id
        line.removeAll { $0 == id }
        if wasFirst, let next = line.first {
            turnWaiters.removeValue(forKey: next)?.resume()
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
        finishWaiters.removeValue(forKey: id)?.resume()
    }
}

nonisolated extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
