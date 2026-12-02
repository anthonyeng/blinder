// swiftlint:disable file_length
import AVFoundation
import Observation
import UIKit

/// The app's composition root: owns the settings, the services, and this phone's sign-in.
/// Views read it from the SwiftUI environment; App Intents get it through
/// `AppDependencyManager` (see BlinderApp).
@Observable
final class AppModel {
    let settings: AppSettings
    let phrases: Phrases
    let stream: StreamController
    let ask: AskCoordinator
    /// Danger alerts to the family: SOS, a fall, a vehicle coming, not moving (Safety/DangerMonitor).
    let danger: DangerMonitor
    /// FastVLM on the phone, for questions when the server can't be reached (Ask/Offline/).
    let offline = OfflineDescriber()
    /// native-audio: sound awareness and the 3D-audio object finder (App/NativeAudio.swift, Sound/, Finder/).
    let nativeAudio = NativeAudio()
    // native-color: colours, light and traffic lights answered from the camera on the phone (NativeVision/).
    let nativeVision: NativeVision
    // feat/native-narration: live narration (Narration/) and "Describe a photo" (Photos/).
    let narrator: Narrator
    let photos: PhotoDescriber
    /// feat/native-family: status, location sharing and messages for the family panel, and Blinder
    /// support's remote switches (Family/FamilyLink.swift).
    let family = FamilyLink()
    /// native-vision: "What am I pointing at?", "Read this", barcodes, answered on the phone
    /// (NativeVision/NativeVisionAnswers.swift; named onPhoneVision next to native-color's nativeVision).
    let onPhoneVision: NativeVisionAnswers

    /// The disclaimer is shown once at every app start (rule 7).
    var disclaimerAccepted = false {
        didSet { if disclaimerAccepted { LaunchTimeline.continued() } }
    }
    /// "Blinder is ready." was said at this launch (once the camera started, or by the Siri opening).
    @ObservationIgnored private var readyAnnounced = false
    /// The phone's voice has read the disclaimer to the end at this launch (DisclaimerView): what a
    /// Siri request that opened the app waits for (`openedWithSiri`, `askedWithSiri`).
    @ObservationIgnored var disclaimerReadAloud = false
    private(set) var serverConfig: ServerConfig?
    /// This phone's token for its account, from signing in (kept in the Keychain).
    private(set) var token: String?
    /// The signed-in account (email, name, plan), refreshed at every session start.
    private(set) var account: Account?
    /// A short message for the status line or the sign-in screen ("Server unreachable", ...).
    private(set) var notice: String?
    /// The server said the plan for this account has ended (402). The phone stays signed in,
    /// the camera stays off, and every session start checks again (PlanEndedView).
    private(set) var planEnded = false

    @ObservationIgnored let voice: LocalVoice
    @ObservationIgnored let feedback: WarningFeedback
    @ObservationIgnored private let keychain: Keychain
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private static let tokenAccount = "account-token"
    /// Where QR pairing kept its token. Those tokens no longer work, so they are removed.
    @ObservationIgnored private static let legacyTokenAccount = "device-token"

    init(settings: AppSettings = AppSettings(), keychain: Keychain = Keychain(), phrases: Phrases = .bundled,
         session: URLSession = .shared) {
        self.settings = settings
        self.keychain = keychain
        self.phrases = phrases
        self.session = session
        let voice = LocalVoice()
        let feedback = WarningFeedback()
        let stream = StreamController()
        self.voice = voice
        self.feedback = feedback
        self.stream = stream
        keychain.delete(Self.legacyTokenAccount)
        #if DEBUG
        // UI tests start signed out (`-signedOut` launch argument), whatever an earlier run left.
        if ProcessInfo.processInfo.arguments.contains("-signedOut") {
            keychain.delete(Self.tokenAccount)
        }
        // The watch end-to-end test drives the phone with launch arguments (App/UITestHooks.swift).
        if UITestHooks.skipDisclaimer {
            disclaimerAccepted = true
        }
        UITestHooks.listenForDoorAlerts(stream)
        DepthBenchmark.runIfAsked() // `-depthBenchmark`: ms per depth inference to the console (Depth/)
        #endif
        token = keychain.read(Self.tokenAccount)
        #if DEBUG
        if DemoMode.isOn { // simulator screenshots: signed in, past the disclaimer, no network
            token = DemoMode.screen == "account" ? nil : "demo"
            disclaimerAccepted = DemoMode.screen != "disclaimer"
        }
        #endif
        voice.rateMultiplier = settings.speechRate
        // feat/native-narration: live narration (Narration/) and "Describe a photo" (Photos/).
        narrator = Narrator(settings: NarrationSettings(), voice: voice) { [settings] in settings.language }
        photos = PhotoDescriber(language: { [settings] in settings.language }, phrases: phrases, voice: voice,
                                audio: PCMStreamPlayer())

        danger = DangerMonitor(settings: settings, voice: voice, feedback: feedback)
        ask = AskCoordinator(settings: settings, phrases: phrases, voice: voice, feedback: feedback,
                             sessionID: stream.sessionID)
        nativeVision = NativeVision(settings: settings, phrases: phrases, voice: voice) // native-color
        onPhoneVision = NativeVisionAnswers(pipeline: stream.pipeline, sessionID: stream.sessionID) // native-vision
        // The coordinator asks for the API client each time, so a new sign-in applies at once.
        ask.apiProvider = { [weak self] in self?.api }
        ask.offline = offline
        wireWalkAndPhotos() // feat/native-narration (App/AppModel+WalkAndPhotos.swift)
        offline.frameProvider = { [pipeline = stream.pipeline] in await pipeline.latestFrameImage() }
        danger.apiProvider = { [weak self] in self?.api }
        danger.snapshotProvider = { [pipeline = stream.pipeline] in await pipeline.latestFrameImage(maxAge: 30) }
        danger.isCameraRunning = { [weak stream] in stream?.isRunning ?? false }
        danger.interruptAsk = { [weak self] in self?.ask.interrupt() }
        // "Help me" goes to the family instead of Claude; "I'm OK" answers an alert.
        // "Help me" goes to the family instead of Claude; "I'm OK" answers an alert. Then, whole utterances only:
        // feat/native-family "Reply …" after a family message (Family/FamilyReply.swift), then
        // native-color "What colour is this?", "Are the lights on?", "Light detector", "What does the light show?"
        // (NativeVision/NativeIntents.swift), then feat/native-narration "start narrating", "stop", "describe my
        // last photo"… (native-audio chains its own after these in NativeAudio.attach).
        ask.intercept = { [weak self] question in
            guard let self else { return false }
            return danger.handleSpokenQuestion(question) || family.handleSpokenQuestion(question)
                || nativeVision.handleSpokenQuestion(question)
                || handleWalkAndPhotoCommand(question)
        }
        wireOnPhoneAnswers() // native-color + native-vision, and the detections hand-off (AppModel+OnPhoneAnswers.swift)
        stream.onDoorAlert = { [weak self] alert in self?.handleDoorAlert(alert) }
        stream.onDepthWarning = { [weak self] warning in self?.handleDepthWarning(warning) } // Depth/DepthWarnings.swift
        stream.onObstacleAhead = { [weak self] metres in self?.handleObstacleAhead(metres) } // Warnings/ObstacleAhead.swift
        stream.onLensDirty = { [weak self] in
            guard let self else { return }
            say(L10n.string("Your camera lens looks smudged. Wipe it gently for better answers.", settings.language))
        }
        Self.configureAudioSession()
        family.attach(to: self) // feat/native-family
        nativeAudio.attach(to: self) // native-audio: last, after the danger monitor's hooks
        connectServerVoice() // every line in the server's ElevenLabs voice (Speech/ServerVoice.swift)
    }

    var isSignedIn: Bool { token != nil }

    /// The client for this phone's account; nil when signed out.
    var api: APIClient? {
        guard let token else { return nil }
        return client(token: token)
    }

    /// A client for the current server address. Every refused token, whichever call it came
    /// from (asking, streaming, alerts), brings the app back to the sign-in screen.
    private func client(token: String?) -> APIClient? {
        try? APIClient(serverAddress: settings.serverAddress, token: token, session: session) { [weak self] error in
            Task { @MainActor in self?.tokenRefused(error) }
        }
    }

    // MARK: - Lifecycle

    func stopSession() async {
        family.stop() // feat/native-family: nothing for the family in the background
        ask.interrupt()
        await stream.stop()
    }

    // MARK: - Siri (Intents/BlinderIntents.swift)

    /// "Hey Siri, open Blinder": the camera starts (signed in, not running yet), then Blinder says
    /// "Blinder is ready." in the server's voice, the one the answers use (the phone's own voice
    /// when the server has none or can't be reached).
    func openedWithSiri() async {
        await letDisclaimerFinish()
        guard disclaimerAccepted, isSignedIn, !planEnded else { return }
        readyAnnounced = true // said below, once the camera runs, not twice
        if !stream.isRunning {
            await startSession()
            // Coming to the front starts the camera too: wait for whichever start is under way.
            await waitUntil(.seconds(20)) { stream.state != .starting }
        }
        guard isSignedIn, !planEnded, stream.isRunning || stream.state == .starting else { return }
        Self.configureAudioSession() // Siri had the audio a moment ago
        await ask.sayPhrase(.ready)
    }

    /// "Hey Siri, ask Blinder": Blinder speaks the answer itself, in the server's voice, after the
    /// disclaimer when it is being read at this launch.
    func askedWithSiri(_ question: String) async {
        if await letDisclaimerFinish() {
            Task { await startSession() } // what Continue does; the answer doesn't wait for the camera
        }
        Self.configureAudioSession()
        await ask.ask(question, speakAloud: true)
    }

    /// The disclaimer comes first at every start (rule 7). A Siri request waits until the phone's
    /// voice has read it to the end, then counts as Continue (returns true then); with VoiceOver on,
    /// VoiceOver reads it and the person taps Continue as usual.
    @discardableResult
    private func letDisclaimerFinish() async -> Bool {
        guard !disclaimerAccepted else { return false }
        await waitUntil(.seconds(600)) { disclaimerAccepted || disclaimerReadAloud }
        guard !disclaimerAccepted, disclaimerReadAloud else { return false }
        disclaimerAccepted = true
        return true
    }

    /// Checks `condition` every 0.1 s until it holds or `timeout` has passed.
    private func waitUntil(_ timeout: Duration, _ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + timeout
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    // MARK: - The plan

    /// "Try again" on the plan screen. Back to the camera when the plan was restarted;
    /// otherwise says why not (still ended, or the server could not be reached).
    func checkPlanAgain() async {
        notice = nil
        await startSession()
        if planEnded {
            say(notice ?? L10n.string("The plan has not been restarted yet.", settings.language))
        } else if isSignedIn {
            say(L10n.string("Your plan is active again.", settings.language))
        }
    }

    /// Camera off and the plan screen up (RootView). Said once, not at every refused call.
    private func planHasEnded() {
        guard isSignedIn, !planEnded else { return }
        planEnded = true
        ask.interrupt()
        family.stop() // feat/native-family
        Task { await stream.stop() }
        say(L10n.string("Your Blinder plan has ended. Ask the family member who set it up to restart it on the Blinder website.", settings.language))
    }

    // MARK: - Signing in

    func signIn(email: String, password: String) async throws {
        let request = SignInRequest(email: AccountForm.normalizedEmail(email), password: password,
                                    deviceName: DeviceName.current)
        try await completeSignIn { api in try await api.signIn(request) }
    }

    func createAccount(email: String, password: String, name: String) async throws {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = SignUpRequest(email: AccountForm.normalizedEmail(email), password: password,
                                    name: trimmedName.isEmpty ? nil : trimmedName, deviceName: DeviceName.current)
        try await completeSignIn { api in try await api.signUp(request) }
    }

    /// `rawNonce`: the nonce whose SHA-256 went into Apple's request (see AppleSignIn).
    func signInWithApple(_ credential: AppleCredential, rawNonce: String) async throws {
        let request = AppleSignInRequest(identityToken: credential.identityToken, nonce: rawNonce,
                                         name: credential.name, deviceName: DeviceName.current)
        try await completeSignIn { api in try await api.signInWithApple(request) }
    }

    private func completeSignIn(_ call: (APIClient) async throws -> SignInResponse) async throws {
        guard let api = client(token: nil) else { throw APIError.invalidServerURL }
        let response = try await call(api)
        keychain.write(response.token, for: Self.tokenAccount)
        token = response.token
        account = response.account
        notice = nil
        await startSession()
    }

    /// Signs this phone out. The phone forgets its token at once, even when the server
    /// cannot be reached; the server is then told to forget it too.
    func signOut() async {
        let api = api
        forgetAccount()
        try? await api?.signOut()
    }

    /// Deletes the account on the server — its frames, questions, alerts and every phone —
    /// then forgets it here. Throws (and stays signed in) when the server could not do it.
    func deleteAccount() async throws {
        guard let api else { throw APIError.signedOut }
        try await api.deleteAccount()
        forgetAccount()
        notice = L10n.string("Your account was deleted.", settings.language)
        say(notice)
    }

    /// The server refused this phone's token: signed out from the dashboard, password reset,
    /// account deleted (401), disabled or a family account (403). Back to the sign-in screen,
    /// saying why. A 402 (plan ended) keeps the sign-in and shows the plan screen instead.
    private func tokenRefused(_ error: APIError) {
        guard isSignedIn, case let .http(status, detail) = error else { return }
        if error.isPlanEnded {
            planHasEnded()
            return
        }
        let message: String
        if error.isFamilyAccount {
            message = AccountMessages.familyAccount(settings.language)
        } else if status == 403 {
            // Otherwise a 403 on a phone route only means "account disabled" (docs/API.md).
            guard detail.lowercased().contains("disabled") else { return }
            message = L10n.string("This account is disabled. Ask the Blinder team for help.", settings.language)
        } else {
            message = L10n.string("You were signed out. Please sign in again.", settings.language)
        }
        forgetAccount()
        notice = message
        say(message)
    }

    /// Forgets the sign-in (Keychain included) and stops the camera.
    private func forgetAccount() {
        keychain.delete(Self.tokenAccount)
        token = nil
        account = nil
        serverConfig = nil
        planEnded = false
        ask.interrupt()
        family.signedOut() // feat/native-family: forgets this account's messages and unsent points
        Task { await stream.stop() }
    }

    /// Tells the person something important: VoiceOver announces it when it is on,
    /// otherwise the phone's own voice says it.
    func say(_ message: String?) {
        guard let message, !message.isEmpty else { return }
        if UIAccessibility.isVoiceOverRunning {
            AccessibilityNotification.Announcement(message).post()
        } else {
            let language = settings.language
            Task { await voice.speak(message, language: language) }
        }
    }

    // MARK: - Settings changes

    func speechRateChanged() {
        voice.rateMultiplier = settings.speechRate
    }

    /// Item names in the detection packets follow the app's language.
    func languageChanged() {
        Task { await stream.setLanguage(settings.language) }
    }

    func recordingChanged() {
        Task { await stream.setRecording(settings.recordWalks) }
    }

    /// Door warnings switched on or off, or a new server address: restart the stream so it
    /// picks the change up.
    func restartStream() {
        Task {
            await stream.stop()
            await startSession()
        }
    }

    // MARK: - Door warnings

    /// The spoken door warning (about 1 m). The 2 m heads-up is the watch's alone (WatchLink).
    private func handleDoorAlert(_ alert: DoorAlert) {
        guard settings.doorWarnings, alert.speaks else { return }
        // An SOS or "Are you OK?" owns the voice: the door warning never talks over it (the
        // watch still taps).
        guard danger.phase == .idle else { return }
        feedback.doorAhead()
        // feat/phone-door-watch: the distance in steps ("Take care, door about two steps ahead."), Warnings/StepWords.swift
        let warning = alert.sceneOnly // Apple Vision's scene label: no box, so no distance
            ? DoorWarningText.ahead(settings.language, phrases: phrases)
            : DoorWarningText.close(metres: alert.metres, settings.language, phrases: phrases)
        Task { await voice.speak(warning, language: settings.language, priority: .alert) } // cuts narration off
        guard let api else { return }
        let box = alert.detection.box
        let request = AlertRequest(
            kind: "door", confidence: alert.detection.confidence,
            box: [box.minX, box.minY, box.maxX, box.maxY], at: APITime.string(from: alert.at)
        )
        Task { _ = try? await api.sendAlert(request) }
    }

    private static func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            // Record the question and play the answer without switching categories each time.
            try session.setCategory(.playAndRecord, mode: .default,
                                    options: [.defaultToSpeaker, .allowBluetoothHFP, .duckOthers])
            try session.setActive(true)
        } catch {
            Log.speech.error("Audio session setup failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}

// MARK: - Starting a session (launch: the camera first, the network in parallel)

extension AppModel {
    /// After the disclaimer (and signing in): the camera at once, and in parallel the server config
    /// and a LiveKit token; then the stream to the server (the account is refreshed on the side). Nothing waits for the network
    /// before the camera: the preview, the door warnings and the Ask button work while the server
    /// answers (Render can take a while), and nothing leaves the phone before the config came back
    /// (a refused token or an ended plan stops the camera again, as before).
    func startSession() async {
        #if DEBUG
        if DemoMode.isOn {
            DemoMode.apply(to: self)
            return
        }
        #endif
        guard disclaimerAccepted, isSignedIn, let api else { return }
        // Behind the plan screen the camera waits for the server to say the plan is active again.
        let cameraFirst = !stream.isRunning && stream.state != .starting && !planEnded
        if cameraFirst { stream.prefetchLiveKitToken(api: api) }
        async let configResult = Self.fetchConfig(api)
        if cameraFirst {
            await startCamera()
        }
        switch await configResult {
        case let .success(config):
            serverConfig = config
            prefetchVoice() // the ElevenLabs clips of the fixed lines (Speech/ServerVoice)
            notice = nil
            planEnded = false // the family member restarted it
            refreshAccount(api) // the name and plan for Settings: the stream does not wait for it
        case let .failure(error as APIError) where error.isAuthFailure:
            await stream.stop() // `tokenRefused` already signed this phone out and said why
            return
        case let .failure(error as APIError) where error.isPlanEnded:
            planHasEnded()
            await stream.stop()
            return
        case .failure:
            notice = L10n.string("Server unreachable. Check that the phone and the server are on the same Wi-Fi.", settings.language)
        }
        // No camera behind the plan screen when the check above could not reach the server.
        guard isSignedIn, !planEnded else {
            await stream.stop()
            return
        }
        family.start() // feat/native-family: status, location, messages, remote switches
        if !cameraFirst {
            await startCamera()
        }
        await stream.connect(api: api, config: serverConfig, doorWarnings: settings.doorWarnings)
        if stream.isRunning {
            danger.sessionStarted() // motion on; the location permission is asked the first time
        }
    }

    /// The camera and the phone's own processing (StreamController.startCamera), then "Blinder is
    /// ready." once per launch, as soon as the preview runs.
    private func startCamera() async {
        await stream.startCamera(doorWarnings: settings.doorWarnings, recordWalks: settings.recordWalks,
                                 language: settings.language)
        guard stream.state == .starting || stream.isRunning, !readyAnnounced else { return }
        readyAnnounced = true
        Task { await ask.sayPhrase(.ready) }
    }

    private func refreshAccount(_ api: APIClient) {
        Task {
            if let fresh = try? await api.account(), isSignedIn {
                account = fresh
            }
        }
    }

    /// GET /api/config as a result, so it can run next to the camera start (`async let`).
    nonisolated private static func fetchConfig(_ api: APIClient) async -> Result<ServerConfig, any Error> {
        do {
            return try await .success(api.config())
        } catch {
            return .failure(error)
        }
    }
}
