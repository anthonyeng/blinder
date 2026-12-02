import CoreGraphics
import Foundation
import Observation

/// Danger alerts to the family: watches for the four triggers, tells the person what is happening
/// out loud at every step, sends the alert (with a snapshot and the location), and lets the person
/// cancel it by saying "I'm OK" or double tapping the screen.
///
/// 1. **SOS** — a call for help asked through the Ask button ("help me", "au secours", "ساعدني";
///    `DangerPhrases`), or the SOS button held for 1.5 s (UI/SOSButton.swift).
/// 2. **Fall** — `FallDetector` on CoreMotion device motion → "Are you OK?" → no answer in 30 s.
/// 3. **Camera danger** — `CameraDangerPolicy` on the detections the pipeline already makes: a
///    vehicle coming at the person (warned at once; the family too when serious); stairs are
///    announced to the person only.
/// 4. **Not moving** — `StillnessDetector`: no movement for 15 minutes while the camera runs →
///    "Are you OK?" → no answer in 60 s.
///
/// Heat: fall and not-moving use CoreMotion only (50 readings per second, a few comparisons each);
/// camera danger reads detections that exist anyway. No new model runs.
///
/// The danger lines use the phone's own voice even with VoiceOver on: they must be heard, and
/// listening for "I'm OK" can only start once the question has been spoken.
@Observable
final class DangerMonitor { // swiftlint:disable:this type_body_length
    enum Phase: Equatable {
        case idle
        /// "Are you OK?": waiting for an answer until `deadline` (a fall, or not moving).
        case checkingIn(DangerKind, deadline: Date)
        /// Sending to the family (retrying while the network is down).
        case sending(DangerKind)
        /// Delivered; "I'm OK" or a double tap cancels it until `cancelUntil`.
        case alerted(DangerKind, cancelUntil: Date)
    }

    /// How the person answered, or didn't.
    private enum Response: Equatable {
        case ok
        case help(trigger: String)
        case timeout
    }

    static let fallAnswerSeconds = 30.0
    static let notMovingAnswerSeconds = 60.0
    static let cancelSeconds = 60.0

    private(set) var phase: Phase = .idle

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let voice: LocalVoice
    @ObservationIgnored private let feedback: WarningFeedback
    /// The current API client (nil when signed out).
    @ObservationIgnored var apiProvider: () -> APIClient? = { nil }
    /// The latest processed frame (faces blurred), for the snapshot.
    @ObservationIgnored var snapshotProvider: () async -> CGImage? = { nil }
    @ObservationIgnored var isCameraRunning: () -> Bool = { false }
    /// Stops the ask flow (its microphone and answer) before Blinder speaks and listens.
    @ObservationIgnored var interruptAsk: () -> Void = {}

    @ObservationIgnored private var outbox: DangerAlertOutbox?
    @ObservationIgnored private let motion = MotionWatcher()
    @ObservationIgnored private let location = LocationFix()
    @ObservationIgnored private var fall = FallDetector()
    @ObservationIgnored private var stillness = StillnessDetector()
    @ObservationIgnored private var camera = CameraDangerPolicy()
    @ObservationIgnored private var cameraWasRunning = false
    @ObservationIgnored private var askedForLocation = false

    @ObservationIgnored private var flow: Task<Void, Never>?
    /// Bumped by every new flow: an older flow that wakes up after it sees it is stale and stops.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var answerWaiter: CheckedContinuation<Response, Never>?
    @ObservationIgnored private var speech: (any SpeechInput)?
    @ObservationIgnored private var alertID: String?
    /// The flow whose alert the person cancelled while it was still being sent.
    @ObservationIgnored private var cancelledWhileSending: Int?

    init(settings: AppSettings, voice: LocalVoice, feedback: WarningFeedback) {
        self.settings = settings
        self.voice = voice
        self.feedback = feedback
    }

    private var language: AppLanguage { settings.language }

    private var sender: DangerAlertOutbox {
        if let outbox { return outbox }
        let made = DangerAlertOutbox(transport: { [weak self] in self?.apiProvider() })
        outbox = made
        return made
    }

    // MARK: - Inputs

    /// The camera started: motion on (fall and not moving), and the location permission asked
    /// once, with the reason said first, so it is never asked in the middle of an emergency.
    func sessionStarted() {
        motion.start { [weak self] sample in self?.handle(sample) }
        guard location.needsPermission, !askedForLocation else { return }
        askedForLocation = true
        Task {
            await speak(L10n.string("Blinder will now ask to use your location. It is sent to your family only if you may need help.", language))
            location.requestPermission()
        }
    }

    /// A detection result from the frame pipeline (about 5 per second while streaming).
    func handle(detections: DetectionResult) {
        let t = Double(detections.packet.t) / 1000
        for event in camera.update(items: detections.packet.items, at: t) {
            switch event {
            case let .vehicle(warning): vehicleApproaching(warning)
            case .stairs: stairsAhead()
            }
        }
    }

    /// The Ask flow heard a question. Returns true when it was for this monitor: a call for help
    /// (sent as an SOS instead of asking Claude), or an answer while an alert is up.
    func handleSpokenQuestion(_ text: String) -> Bool {
        guard phase == .idle else {
            let answer = DangerPhrases.answer(text, isFinal: true)
            switch answer {
            case .ok: personIsOK()
            case .notOK: sos(trigger: "voice")
            case .none: break
            }
            return answer != .none
        }
        guard DangerPhrases.isCallForHelp(text) else { return false }
        sos(trigger: "voice")
        return true
    }

    /// SOS: the button held for 1.5 s ("long_press") or a call for help ("voice").
    func sos(trigger: String) {
        switch phase {
        case .checkingIn:
            resolveAnswer(.help(trigger: trigger)) // the check-in sends its alert now
        case .sending, .alerted:
            Task { await speak(L10n.string("Your family has been alerted.", language)) }
        case .idle:
            phase = .sending(.sos) // the screen shows it at once; a double tap still cancels
            begin { [self] generation in
                interruptAsk()
                feedback.danger()
                await speak(L10n.string("Alerting your family.", language))
                guard generation == self.generation else { return }
                await sendAlert(.sos, trigger: trigger, details: [:], generation: generation)
            }
        }
    }

    /// A tap on the "Are you OK?" screen, or a double tap on the "family alerted" screen.
    func personIsOK() {
        switch phase {
        case .idle:
            break
        case .checkingIn, .alerted:
            resolveAnswer(.ok)
        case .sending:
            cancelledWhileSending = generation
            sender.cancelPending()
            stopListening()
            phase = .idle
            Task { await speak(L10n.string("Alert cancelled.", language)) }
        }
    }

    // MARK: - Triggers

    private func handle(_ sample: MotionSample) {
        if let event = fall.add(sample), phase == .idle, apiProvider() != nil {
            checkIn(.fall, details: ["impact_g": .number(event.impactG), "still_s": .number(event.stillSeconds)],
                    seconds: Self.fallAnswerSeconds)
        }
        let running = isCameraRunning()
        if running != cameraWasRunning {
            cameraWasRunning = running
            stillness.reset()
        }
        guard running, phase == .idle, let minutes = stillness.add(sample), apiProvider() != nil else { return }
        // The family page reads `minutes`; `still_min` is the name in the original contract.
        checkIn(.notMoving, details: ["minutes": .number(minutes), "still_min": .number(minutes)],
                seconds: Self.notMovingAnswerSeconds)
    }

    private func vehicleApproaching(_ warning: CameraDangerPolicy.VehicleWarning) {
        if warning.warnPerson {
            if phase == .idle { interruptAsk() } // a car coming matters more than the answer
            feedback.vehicleClose()
            let line = Self.vehicleLine(warning.object, warning.direction, language)
            Task { await speak(line) }
        }
        guard warning.alertFamily, phase == .idle, apiProvider() != nil else { return }
        let details: [String: DangerDetail] = [
            "object": .text(warning.object), "area": .number(warning.area), "grew": .number(warning.grew),
        ]
        phase = .sending(.cameraDanger)
        begin { [self] generation in
            await sendAlert(.cameraDanger, trigger: "vehicle_approaching", details: details, generation: generation)
        }
    }

    /// The person only: stairs are everyday, the family is not alerted (CameraDangerPolicy).
    private func stairsAhead() {
        feedback.doorAhead()
        Task { await speak(L10n.string("Stairs ahead.", language)) }
    }

    // MARK: - Flows

    /// "Are you OK?" — then nothing (OK), or an alert (no answer, or not OK).
    private func checkIn(_ kind: DangerKind, details: [String: DangerDetail], seconds: Double) {
        let deadline = Date().addingTimeInterval(seconds)
        phase = .checkingIn(kind, deadline: deadline)
        begin { [self] generation in
            interruptAsk()
            feedback.danger()
            let question = L10n.string("Are you OK? Say I'm OK, or tap the screen.", language)
            await speak(question)
            guard generation == self.generation else { return }
            let response = await waitForAnswer(until: deadline, askAgain: question)
            guard generation == self.generation else { return }
            switch response {
            case .ok:
                phase = .idle
                fall.reset()
                stillness.reset()
                await speak(L10n.string("Good. Your family was not alerted.", language))
            case let .help(trigger):
                await sendAlert(kind, trigger: trigger, details: details, generation: generation)
            case .timeout:
                await sendAlert(kind, trigger: "no_answer", details: details, generation: generation)
            }
        }
    }

    // swiftlint:disable:next cyclomatic_complexity
    private func sendAlert(_ kind: DangerKind, trigger: String, details: [String: DangerDetail],
                           generation: Int) async {
        guard generation == self.generation, cancelledWhileSending != generation else { return }
        phase = .sending(kind)
        alertID = nil
        guard apiProvider() != nil else {
            phase = .idle
            await speak(L10n.string("Your family could not be alerted. Check the internet connection, or call someone for help.", language))
            return
        }
        // The location (at most 3 s) while the snapshot is taken and encoded.
        let fixTask = Task { await location.current(timeout: 3) }
        var snapshot: String?
        if let image = await snapshotProvider() {
            snapshot = await Task.detached(priority: .userInitiated) { AlertSnapshot.base64JPEG(from: image) }.value
        }
        let fix = await fixTask.value
        guard generation == self.generation, cancelledWhileSending != generation else { return }

        let request = DangerAlertRequest(
            kind: kind, trigger: trigger, details: details.isEmpty ? nil : details, snapshotJpeg: snapshot,
            latitude: fix?.latitude, longitude: fix?.longitude, accuracyM: fix?.accuracyM
        )
        let result = await sender.send(request) { [weak self] in
            guard let self else { return }
            Task { await self.speak(L10n.string("Still trying to reach your family.", self.language)) }
        }
        if cancelledWhileSending == generation {
            // "I'm OK" while it was still being sent: if it got there anyway, take it back.
            if case let .sent(id?) = result { _ = await sender.cancel(id: id) }
            return
        }
        guard generation == self.generation else { return }

        switch result {
        case let .sent(id):
            alertID = id
            let until = Date().addingTimeInterval(Self.cancelSeconds)
            phase = .alerted(kind, cancelUntil: until)
            feedback.answerReady()
            await speak(L10n.string("Your family has been alerted. Say I'm OK to cancel.", language))
            guard generation == self.generation else { return }
            let response = await waitForAnswer(until: until, askAgain: nil)
            guard generation == self.generation else { return }
            phase = .idle
            switch response {
            case .ok: await cancelAlert()
            case .help: await speak(L10n.string("Your family has been alerted.", language))
            case .timeout: break // the alert stays open for the family
            }
        case .cancelled:
            phase = .idle
        case .failed:
            phase = .idle
            await speak(L10n.string("Your family could not be alerted. Check the internet connection, or call someone for help.", language))
        }
    }

    private func cancelAlert() async {
        guard let id = alertID else {
            await speak(L10n.string("I could not cancel the alert. Please call your family to tell them you are OK.", language))
            return
        }
        alertID = nil
        let cancelling = Task { await sender.cancel(id: id) }
        await speak(L10n.string("Alert cancelled. Your family will see that you are OK.", language))
        if await !cancelling.value {
            await speak(L10n.string("I could not cancel the alert. Please call your family to tell them you are OK.", language))
        }
    }

    /// Starts a new flow; an older one stops at its next step.
    private func begin(_ body: @escaping (Int) async -> Void) {
        flow?.cancel()
        resolveAnswer(.timeout) // wakes the older flow, which then sees it is stale
        stopListening()
        generation += 1
        let current = generation
        flow = Task { await body(current) }
    }

    // MARK: - Listening for "I'm OK"

    /// Waits for a tap, "I'm OK" (or "help"), or the deadline. `askAgain` is said once more
    /// halfway through.
    private func waitForAnswer(until deadline: Date, askAgain: String?) async -> Response {
        let listener = Task { await listen(until: deadline, askAgain: askAgain) }
        let timer = Task {
            try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            if !Task.isCancelled { resolveAnswer(.timeout) }
        }
        let response = await withCheckedContinuation { continuation in
            answerWaiter = continuation
        }
        listener.cancel()
        timer.cancel()
        stopListening()
        return response
    }

    private func resolveAnswer(_ response: Response) {
        guard let waiter = answerWaiter else { return }
        answerWaiter = nil
        waiter.resume(returning: response)
    }

    /// On-device speech-to-text in chunks of up to 8 s (the server-STT fallback only answers at
    /// the end of a chunk), checking every partial result for "I'm OK".
    private func listen(until deadline: Date, askAgain: String?) async {
        let halfway = Date().addingTimeInterval(deadline.timeIntervalSinceNow / 2)
        var askedAgain = askAgain == nil
        while !Task.isCancelled, Date() < deadline {
            if !askedAgain, Date() >= halfway, let askAgain {
                askedAgain = true
                feedback.danger()
                await speak(askAgain)
                continue
            }
            let input = await SpeechInputFactory.make(language: language, api: apiProvider)
            guard !Task.isCancelled else { return }
            speech = input
            do {
                try await input.start { [weak self] partial in self?.heard(partial, isFinal: false) }
            } catch {
                Log.speech.error("Listening for \"I'm OK\" failed: \(error.localizedDescription, privacy: .public)")
                speech = nil
                return // no microphone: tapping the screen still works
            }
            let chunkEnd = min(deadline, askedAgain ? deadline : halfway, Date().addingTimeInterval(8))
            try? await Task.sleep(for: .seconds(max(0.5, chunkEnd.timeIntervalSinceNow)))
            guard !Task.isCancelled, speech === input else {
                input.cancel()
                return
            }
            speech = nil
            let text = (try? await input.finish()) ?? ""
            heard(text, isFinal: true)
        }
    }

    private func heard(_ text: String, isFinal: Bool) {
        switch DangerPhrases.answer(text, isFinal: isFinal) {
        case .ok: resolveAnswer(.ok)
        case .notOK: resolveAnswer(.help(trigger: "voice"))
        case .none: break
        }
    }

    private func stopListening() {
        speech?.cancel()
        speech = nil
    }

    /// "Car very close, on your left." (also recorded in advance in the server's voice: ServerVoice).
    nonisolated static func vehicleLine(_ object: String, _ direction: CameraDangerPolicy.Direction,
                                        _ language: AppLanguage) -> String {
        let name = Vocabulary.bundled.name(object, language)
        let capitalised = name.prefix(1).uppercased() + name.dropFirst()
        let place = switch direction {
        case .ahead: L10n.string("ahead", language)
        case .left: L10n.string("on your left", language)
        case .right: L10n.string("on your right", language)
        }
        return L10n.string("\(capitalised) very close, \(place).", language)
    }

    /// The SOS, fall and "I'm OK" lines this monitor says, word for word, so ServerVoice records
    /// them in advance: they must never wait for the network.
    nonisolated static func fixedLines(_ language: AppLanguage) -> [String] {
        [
            L10n.string("Are you OK? Say I'm OK, or tap the screen.", language),
            L10n.string("Alerting your family.", language),
            L10n.string("Your family has been alerted.", language),
            L10n.string("Your family has been alerted. Say I'm OK to cancel.", language),
            L10n.string("Still trying to reach your family.", language),
            L10n.string("Your family could not be alerted. Check the internet connection, or call someone for help.", language),
            L10n.string("Good. Your family was not alerted.", language),
            L10n.string("Alert cancelled.", language),
            L10n.string("Alert cancelled. Your family will see that you are OK.", language),
            L10n.string("I could not cancel the alert. Please call your family to tell them you are OK.", language),
        ]
    }

    private func speak(_ text: String) async {
        await voice.speak(text, language: language, priority: .alert) // cuts live narration off (feat/native-narration)
    }
}
