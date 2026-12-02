import Observation
import UIKit

/// The questions the phone answers from its own camera, without the server (course: pure image
/// processing, no model):
///
/// - **"What colour is this?"**: the next raw camera frame → `ColorAnalyzer` (k-means in CIELAB) →
///   "Dark blue, with some white."
/// - **"Are the lights on?"**: the camera's exposure and the picture's luminance → `LightMeter` →
///   "The room is dim. … There is a bright light on your left."
/// - **"Light detector"**: a tone whose pitch follows the light where the camera points (`LightTone`),
///   until "stop" or the button on the main screen.
/// - **"What does the light show?"**: YOLO11's traffic-light boxes → `TrafficLightReader` every frame →
///   `TrafficLightTracker`: an answer only when 3 frames in a row agree, otherwise "I'm not sure".
///
/// `AskCoordinator.intercept` hands every spoken question to `handleSpokenQuestion` after the SOS check;
/// only whole-utterance matches (NativeIntents) are taken, everything else goes to the server. Each
/// question has its own switch in Settings (`NativeFeature`, read when it is asked).
@Observable
final class NativeVision {
    /// The light detector's tone is playing (the main screen's button shows it).
    private(set) var detectorOn = false

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let phrases: Phrases
    @ObservationIgnored private let voice: LocalVoice
    @ObservationIgnored let tap: NativeVisionTap
    @ObservationIgnored private let tone = LightTone()
    @ObservationIgnored private var toneTask: Task<Void, Never>?
    @ObservationIgnored private var answerTask: Task<Void, Never>?
    /// Whether the camera is streaming (no camera, no answer).
    @ObservationIgnored var isCameraRunning: () -> Bool = { false }
    /// Whether Blinder is listening or speaking: the tone goes quiet meanwhile.
    @ObservationIgnored var isAskBusy: () -> Bool = { false }
    /// Shows the question and the answer in the conversation card.
    @ObservationIgnored var showAnswer: (_ question: String, _ answer: String) -> Void = { _, _ in }

    init(settings: AppSettings, phrases: Phrases, voice: LocalVoice, tap: NativeVisionTap = .shared) {
        self.settings = settings
        self.phrases = phrases
        self.voice = voice
        self.tap = tap
        tap.setLightChangeHandler { [weak self] color in
            Task { @MainActor in self?.lightChanged(to: color) }
        }
    }

    private var language: AppLanguage { settings.language }

    // MARK: - Questions

    /// Takes the question when it is one of ours and its switch is on (returns true); otherwise the
    /// server answers it as before.
    func handleSpokenQuestion(_ text: String) -> Bool {
        guard let intent = NativeIntents.parse(text, detectorRunning: detectorOn), intent.feature.isOn() else {
            return false
        }
        answerTask?.cancel()
        answerTask = Task { await answer(intent, question: text) }
        return true
    }

    private func answer(_ intent: NativeIntent, question: String) async {
        switch intent {
        case .lightDetectorOn:
            await startDetector(question: question)
            return
        case .lightDetectorOff:
            await stopDetector(question: question)
            return
        default:
            break
        }
        guard isCameraRunning() else {
            await say(NativeVisionText.text(.cameraOff, language), question: question)
            return
        }
        let text: String = switch intent {
        case .color: await colorAnswer()
        case .light: await lightAnswer()
        default: await trafficAnswer()
        }
        guard !Task.isCancelled else { return }
        await say(text, question: question)
    }

    /// The next raw frame's colours, in the detection box at the centre (or the middle of the frame).
    func colorAnswer() async -> String {
        let notSure = phrases.text(.notSure, language)
        guard let frame = await tap.nextRawFrame() else { return notSure }
        let region = ColorAnalyzer.region(boxes: tap.latestBoxes(now: NativeVisionTap.now),
                                          frameAspect: Double(frame.width) / Double(max(frame.height, 1)))
        let sceneEV = tap.latestLight.flatMap(LightMeter.sceneEV)
        let reading = await Task.detached(priority: .userInitiated) {
            ColorAnalyzer.analyze(frame, region: region, sceneEV: sceneEV)
        }.value
        return NativeVisionText.colors(reading, language: language, notSure: notSure)
    }

    /// The light measured in the last second and a half (waiting up to a second for one).
    func lightAnswer() async -> String {
        for _ in 0..<10 {
            if let sample = tap.latestLight, NativeVisionTap.now - sample.at <= 1.5 {
                return LightMeter.sentence(LightMeter.reading(sample), language: language)
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return NativeVisionText.text(.lightUnknown, language)
    }

    /// The traffic light's stable state; up to 1.5 s more for 3 frames in a row to agree.
    func trafficAnswer() async -> String {
        var status = tap.trafficStatus(now: NativeVisionTap.now)
        for _ in 0..<15 {
            if case .stable = status { break }
            try? await Task.sleep(for: .milliseconds(100))
            status = tap.trafficStatus(now: NativeVisionTap.now)
        }
        return TrafficLightTracker.sentence(status, language: language)
    }

    /// "The light changed to green." (the alert is off unless the person turned it on in Settings).
    private func lightChanged(to color: LampColor) {
        guard NativeFeature.pedestrianLight.isOn(), NativeFeature.changeAlertIsOn(), isCameraRunning(),
              !isAskBusy()
        else { return }
        let text = NativeVisionText.text(color == .green ? .changedToGreen : .changedToRed, language)
        Task { await say(text, question: nil) }
    }

    // MARK: - The light detector

    /// The main screen's button.
    func toggleDetector() {
        answerTask?.cancel()
        answerTask = Task {
            if detectorOn {
                await stopDetector(question: nil)
            } else {
                await startDetector(question: nil)
            }
        }
    }

    private func startDetector(question: String?) async {
        guard NativeFeature.light.isOn() else { return }
        guard isCameraRunning() else {
            await say(NativeVisionText.text(.cameraOff, language), question: question)
            return
        }
        await say(NativeVisionText.text(.detectorOn, language), question: question)
        guard !Task.isCancelled else { return }
        do {
            try tone.start()
        } catch {
            Log.speech.error("Light detector tone failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        detectorOn = true
        tap.setDetectorRunning(true)
        toneTask?.cancel()
        toneTask = Task { await followTheLight() }
    }

    private func stopDetector(question: String?) async {
        stopTone()
        await say(NativeVisionText.text(.detectorOff, language), question: question)
    }

    /// Stops the tone at once, without a word (the switch was turned off).
    func stopTone() {
        toneTask?.cancel()
        toneTask = nil
        tone.stop()
        detectorOn = false
        tap.setDetectorRunning(false)
    }

    /// Ten times a second: the pitch from the latest light sample; quiet while Blinder listens or speaks,
    /// or when no fresh sample comes (camera stopped). Stops when the switch goes off.
    private func followTheLight() async {
        while !Task.isCancelled {
            guard NativeFeature.light.isOn() else {
                stopTone()
                return
            }
            let sample = tap.latestLight
            let fresh = sample.map { NativeVisionTap.now - $0.at <= 0.6 } ?? false
            if let sample, fresh, !isAskBusy(), !voice.isSpeaking {
                if !tone.isRunning { try? tone.start() }
                let frequency = LightTone.frequency(pointEV: LightMeter.pointEV(sample), centreLuma: sample.centreLuma)
                tone.set(frequency: frequency, gain: 0.25)
            } else {
                tone.set(frequency: 440, gain: 0)
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    // MARK: - Speaking

    /// Shows the answer and says it: VoiceOver announces it when it is on, otherwise the phone's voice
    /// (which drops any sentence the "safe" filter catches, like every phone-spoken answer).
    private func say(_ text: String, question: String?) async {
        if let question { showAnswer(question, text) }
        if UIAccessibility.isVoiceOverRunning {
            AccessibilityNotification.Announcement(text).post()
        } else {
            await voice.speak(text, language: language, notSureFallback: phrases.text(.notSure, language))
        }
    }
}
