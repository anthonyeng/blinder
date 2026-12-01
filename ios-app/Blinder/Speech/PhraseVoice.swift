import AVFoundation

/// Plays a short clip from the server (a WAV file) and waits until it has been heard.
protocol ClipOutput: AnyObject {
    /// True when the clip was played (or stopped on purpose), false when it could not be played.
    func play(_ clip: Data) async -> Bool
    func stop()
}

/// Says a fixed phrase ("Blinder is ready.") in the server's voice: the ElevenLabs voice and style
/// the answers are spoken in (GET /api/tts/phrase). The phone's own voice says it instead when the
/// server has no voice (204), can't be reached, or the clip won't play.
final class PhraseVoice {
    enum Outcome: Equatable {
        case server
        case phone
        /// `stop()` came first: nothing more was said.
        case stopped
    }

    private let phrases: Phrases
    private let clips: any ClipOutput
    private let voice: any AnswerVoiceOutput
    /// Moves on with every `say` and `stop`: an older phrase says nothing more.
    private var generation = 0

    init(phrases: Phrases, clips: any ClipOutput, voice: any AnswerVoiceOutput) {
        self.phrases = phrases
        self.clips = clips
        self.voice = voice
    }

    /// `api` is nil when the phone is signed out: then the phone's voice says it.
    @discardableResult
    func say(_ key: Phrases.Key, language: AppLanguage, api: APIClient?) async -> Outcome {
        generation += 1
        let mine = generation
        var clip: Data?
        if let api {
            do {
                clip = try await api.phraseAudio(key.rawValue, language: language.rawValue) // nil: 204
            } catch {
                Log.speech.notice("No server voice for \(key.rawValue, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        guard generation == mine else { return .stopped }
        if let clip, await clips.play(clip) {
            return generation == mine ? .server : .stopped
        }
        guard generation == mine else { return .stopped }
        await voice.speakSentence(phrases.text(key, language), language: language)
        return .phone
    }

    /// Silences the phrase: the clip stops, and a phrase still on its way is not said.
    func stop() {
        generation += 1
        clips.stop()
    }
}

/// The real `ClipOutput`: AVAudioPlayer on the app's audio session (the same route as the answers).
final class ClipPlayer: NSObject, ClipOutput, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    private var waiter: CheckedContinuation<Bool, Never>?
    private var deadline: Task<Void, Never>?

    func play(_ clip: Data) async -> Bool {
        stop()
        let player: AVAudioPlayer
        do {
            player = try AVAudioPlayer(data: clip, fileTypeHint: AVFileType.wav.rawValue)
        } catch {
            Log.speech.error("Server clip unreadable: \(error.localizedDescription, privacy: .public)")
            return false
        }
        player.delegate = self
        // Siri may have had the audio a moment ago: make sure the app's session is active again.
        try? AVAudioSession.sharedInstance().setActive(true)
        guard player.play() else { return false }
        self.player = player
        let limit = player.duration + 2
        return await withCheckedContinuation { continuation in
            waiter = continuation
            // The player reports the end itself; this only makes sure nobody waits forever.
            deadline = Task { [weak self] in
                try? await Task.sleep(for: .seconds(limit))
                guard !Task.isCancelled else { return }
                self?.end(played: true)
            }
        }
    }

    func stop() {
        player?.stop()
        end(played: true) // stopped on purpose: nothing to make up for
    }

    private func end(played: Bool) {
        deadline?.cancel()
        deadline = nil
        player = nil
        waiter?.resume(returning: played)
        waiter = nil
    }

    /// Only the current clip may end the wait: a stopped player can still report late.
    private func finished(_ id: ObjectIdentifier, played: Bool) {
        guard let player, ObjectIdentifier(player) == id else { return }
        end(played: played)
    }

    // MARK: AVAudioPlayerDelegate (the thread is not documented, so hop to the main actor)

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor in self.finished(id, played: flag) }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        let id = ObjectIdentifier(player)
        Task { @MainActor in self.finished(id, played: false) }
    }
}
