import AVFoundation
import Observation
import UIKit

/// The two on-device audio features, wired to the rest of the app in one place so AppModel only
/// owns this object and calls `attach` (branch feat/native-audio):
///
/// - **Sound awareness** (Sound/): Apple's sound classifier names sirens, horns, alarms, knocks…
///   and answers "What did I just hear?" from the last 10 minutes of labels.
/// - **The object finder** (Finder/): "Find my cup" → a 3D tone where the camera sees it.
///
/// Spoken questions reach `intercept` after the danger monitor's (an SOS always wins), the way
/// "help me" does: only whole utterances it recognises are kept on the phone; everything else still
/// goes to the server. Each feature has its own switch (`feature.soundAlerts`,
/// `feature.objectFinder`), read at every use so it can be turned off live.
@Observable
final class NativeAudio {
    let soundSettings = SoundSettings()
    let sound: SoundAwareness
    let finder = ObjectFinder()
    /// Sound alerts for the Apple Watch (Watch/WatchLink.swift sets it).
    @ObservationIgnored var onWatchSoundAlert: ((WatchSoundAlert) -> Void)?

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var loop: Task<Void, Never>?
    /// A local answer ("I heard a siren…") is being said.
    @ObservationIgnored private var answering = false

    init() {
        sound = SoundAwareness(settings: soundSettings)
    }

    // MARK: - Wiring

    func attach(to model: AppModel) {
        self.model = model
        let voice = model.voice
        let language = { [weak model] in model?.settings.language ?? .english }

        sound.language = language
        // A danger check-in listens for "I'm OK" in 8 s chunks: the microphone stays its own in between.
        // Launch: not in the same instant as the camera (App/LaunchTimeline.swift).
        sound.sessionIsRunning = { [weak model] in
            (model?.stream.isRunning ?? false) && model?.danger.phase == .idle && LaunchTimeline.cameraSettled()
        }
        // A question owns the microphone from Ask to the end of its answer (an SOS or "help" too):
        // listening pauses for all of it, so its engine never starts under the answer or a recording.
        sound.questionFlowBusy = { [weak model] in
            guard let model else { return false }
            let asking = switch model.ask.phase {
            case .idle, .failed: false
            case .preparing, .listening, .thinking, .speaking: true
            }
            return asking || model.danger.phase != .idle
        }
        sound.mayTalk = { [weak self] in self?.blinderIsQuiet ?? false }
        sound.appIsMakingSound = { [weak self] in self?.phoneSpeakerIsBusy ?? false }
        sound.speak = { text in await voice.speak(text, language: language()) }
        sound.onAlert = { [weak self] kind, text in
            self?.finder.giveWay()
            self?.onWatchSoundAlert?(WatchSoundAlert(kind: kind.rawValue, text: text, warning: kind.isDanger))
        }

        finder.language = language
        finder.speak = { text in await voice.speak(text, language: language()) }
        finder.askServer = { [weak model] question in _ = await model?.ask.ask(question, speakAloud: true) }
        finder.mustBeQuiet = { [weak self] in !(self?.blinderIsQuiet ?? true) }

        // After the danger monitor's: "help me" stays an SOS whatever else matches.
        let earlier = model.ask.intercept
        model.ask.intercept = { [weak self] question in
            earlier?(question) == true || self?.intercept(question) == true
        }
        // Each detection packet also feeds the finder; a door warning silences its tone at once.
        let detections = model.stream.onDetections
        model.stream.onDetections = { [weak self] result in
            detections?(result)
            self?.finder.handle(result)
        }
        let door = model.stream.onDoorAlert
        model.stream.onDoorAlert = { [weak self] alert in
            if alert.speaks { self?.finder.giveWay() } // the 2 m heads-up only taps the wrist
            door?(alert)
        }
        let obstacle = model.stream.onObstacleAhead // "something right in front of you" silences it too
        model.stream.onObstacleAhead = { [weak self] metres in
            self?.finder.giveWay()
            obstacle?(metres)
        }

        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    private func tick() {
        guard let model else { return }
        // A danger check-in or alert owns the voice and the microphone: the finder ends.
        if model.danger.phase != .idle { finder.finish(silently: true) }
        sound.tick()
        finder.tick(sessionRunning: model.stream.isRunning)
    }

    /// Nothing else is being asked, answered or said: a sound alert may speak, the finder may beep.
    private var blinderIsQuiet: Bool {
        guard let model, !answering else { return false }
        let askBusy = switch model.ask.phase {
        case .idle, .failed: false
        case .preparing, .listening, .thinking, .speaking: true
        }
        return !askBusy && model.danger.phase == .idle && !model.voice.isSpeaking
    }

    /// The phone is talking or beeping on its own speaker (or earpiece), where the microphone hears it.
    private var phoneSpeakerIsBusy: Bool {
        guard let model else { return false }
        let busy = model.ask.phase == .speaking || model.voice.isSpeaking || answering || finder.justBeeped
        guard busy else { return false }
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        return outputs.isEmpty || outputs.contains { $0.portType == .builtInSpeaker || $0.portType == .builtInReceiver }
    }

    // MARK: - Questions answered on the phone

    /// Takes a spoken question when it is for these features; false = the server answers it.
    func intercept(_ question: String) -> Bool {
        guard let model else { return false }
        if finder.isRunning, FinderIntent.isStop(question) {
            finder.stop()
            return true
        }
        if SoundQuestion.isAsking(question) {
            finder.finish(silently: true)
            say(sound.answerWhatDidIHear(), language: model.settings.language)
            return true
        }
        if FinderSettings.isEnabled(), model.stream.isRunning, let target = FinderIntent.target(in: question) {
            finder.start(target)
            return true
        }
        // Another question: the finder gives way to it.
        finder.finish(silently: true)
        return false
    }

    /// The two-finger double tap: stops the finder when it runs (true), else the Ask button's job.
    func handleMagicTap() -> Bool {
        guard finder.isRunning else { return false }
        finder.stop()
        return true
    }

    private func say(_ text: String, language: AppLanguage) {
        guard let voice = model?.voice else { return }
        answering = true
        Task {
            await voice.speak(text, language: language)
            answering = false
        }
    }
}
