import AVFoundation
import Observation
import UIKit

/// The app's composition root: owns the settings, the services, and the device token.
/// Views read it from the SwiftUI environment; App Intents get it through
/// `AppDependencyManager` (see BlinderApp).
@Observable
final class AppModel {
    let settings: AppSettings
    let phrases: Phrases
    let stream: StreamController
    let ask: AskCoordinator

    /// The disclaimer is shown once at every app start (rule 7).
    var disclaimerAccepted = false
    private(set) var serverConfig: ServerConfig?
    private(set) var deviceToken: String?
    /// A short message for the status line ("Paired", "Server unreachable", ...).
    private(set) var notice: String?

    @ObservationIgnored let voice: LocalVoice
    @ObservationIgnored let feedback: WarningFeedback
    @ObservationIgnored private let keychain: Keychain
    @ObservationIgnored private static let tokenAccount = "device-token"

    init(settings: AppSettings = AppSettings(), keychain: Keychain = Keychain(), phrases: Phrases = .bundled) {
        self.settings = settings
        self.keychain = keychain
        self.phrases = phrases
        let voice = LocalVoice()
        let feedback = WarningFeedback()
        let stream = StreamController()
        self.voice = voice
        self.feedback = feedback
        self.stream = stream
        deviceToken = keychain.read(Self.tokenAccount)
        voice.rateMultiplier = settings.speechRate

        ask = AskCoordinator(settings: settings, phrases: phrases, voice: voice, feedback: feedback,
                             sessionID: stream.sessionID)
        // The coordinator asks for the API client each time, so pairing changes apply at once.
        ask.apiProvider = { [weak self] in self?.api }
        stream.onDoorAlert = { [weak self] alert in self?.handleDoorAlert(alert) }
        Self.configureAudioSession()
    }

    var isPaired: Bool { deviceToken != nil && !settings.serverURL.isEmpty }

    var api: APIClient? {
        guard isPaired else { return nil }
        return try? APIClient(serverAddress: settings.serverURL, deviceToken: deviceToken)
    }

    // MARK: - Lifecycle

    /// After the disclaimer: fetch the server config and start the camera stream.
    func startSession() async {
        guard disclaimerAccepted, isPaired, let api else { return }
        do {
            serverConfig = try await api.config()
            notice = nil
        } catch APIError.http(status: 401, _) {
            // The token was revoked from the dashboard.
            notice = L10n.string("This phone was unpaired. Scan a new pairing code.", settings.language)
            unpair()
            return
        } catch {
            notice = L10n.string("Server unreachable. Check that the phone and the server are on the same Wi-Fi.", settings.language)
        }
        await stream.start(api: api, config: serverConfig, doorWarnings: settings.doorWarnings,
                           recordWalks: settings.recordWalks)
    }

    func stopSession() async {
        ask.cancelListening()
        await stream.stop()
    }

    // MARK: - Pairing

    /// Handles `blinder://pair?server=...&code=...` from the camera app or our scanner.
    func handle(url: URL) {
        guard let link = PairingLink(url: url) else { return }
        Task { await pair(with: link) }
    }

    func pair(with link: PairingLink) async {
        do {
            let client = try APIClient(serverAddress: link.serverURL, deviceToken: nil)
            let response = try await client.claimPairing(code: link.code, deviceName: UIDevice.current.name)
            keychain.write(response.token, for: Self.tokenAccount)
            deviceToken = response.token
            settings.serverURL = link.serverURL
            notice = L10n.string("Paired with the Blinder server.", settings.language)
            AccessibilityNotification.Announcement(notice ?? "").post()
            await startSession()
        } catch {
            notice = L10n.string("Pairing failed. Ask for a new code and try again.", settings.language)
            AccessibilityNotification.Announcement(notice ?? "").post()
            Log.network.error("Pairing failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func unpair() {
        keychain.delete(Self.tokenAccount)
        deviceToken = nil
        Task { await stream.stop() }
    }

    // MARK: - Settings changes

    func speechRateChanged() {
        voice.rateMultiplier = settings.speechRate
    }

    func recordingChanged() {
        Task { await stream.setRecording(settings.recordWalks) }
    }

    /// Door warnings or language changed: restart the stream so the pipeline picks it up.
    func restartStream() {
        Task {
            await stream.stop()
            await startSession()
        }
    }

    // MARK: - Door warnings

    private func handleDoorAlert(_ alert: DoorAlert) {
        guard settings.doorWarnings else { return }
        feedback.doorAhead()
        Task { await voice.speak(phrases.text(.doorAhead, settings.language), language: settings.language) }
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
