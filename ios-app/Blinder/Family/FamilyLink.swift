import Foundation
import Observation
import UIKit

/// The phone's side of the family panel and of Blinder support's remote switches
/// (.run/contracts/family-admin-contract.md), while Blinder is signed in and in the foreground:
///
/// - **Status** (`DeviceStatusReporter`): battery, camera, live video, heat, network, app version.
/// - **Location** (`LocationSharer`): only with "Share my location with my family" on.
/// - **Messages** (`FamilyMessenger`): read aloud without talking over warnings, answers or an SOS;
///   "Reply …" through the Ask button, or the Reply button (`FamilyReplyFlow`).
/// - **Remote switches** (`FeatureSwitchBoard`): support can turn any `feature.<key>` off.
///
/// One 1-second tick drives it all: messages every 5 s, switches every 60 s, the status when due.
/// AppModel starts it with the session and stops it when Blinder leaves the foreground.
@Observable
final class FamilyLink {
    static let tickInterval = Duration.seconds(1)
    static let messagesEvery = 5.0
    static let featuresEvery = 60.0
    /// A server without the family routes (404): ask again this much later.
    static let unsupportedDelay = 300.0
    /// "Reply …" counts as an answer to the family this long after a message.
    static let replyWindow: TimeInterval = 60 * 60
    static let historyLimit = 30
    static let historyKey = "family.history"
    static let locationOfferedKey = "family.locationSharingOffered"

    let switches: FeatureSwitchBoard
    let reply: FamilyReplyFlow
    /// The Family messages screen, newest last.
    private(set) var history: [FamilyHistoryEntry]
    /// Family messages not seen on the Family messages screen yet.
    private(set) var unread = 0
    /// "Share your location with your family?" is on screen.
    var showLocationPrompt = false
    private(set) var locationAccess: LocationSharer.Access
    private(set) var isActive = false

    @ObservationIgnored let messenger: FamilyMessenger
    @ObservationIgnored let voice: FamilyVoice
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let reporter: DeviceStatusReporter
    @ObservationIgnored private let location: LocationSharer
    @ObservationIgnored private let network = NetworkWatcher()
    @ObservationIgnored private let now: () -> Double = { ProcessInfo.processInfo.systemUptime }
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    @ObservationIgnored private var startedAt = 0.0
    @ObservationIgnored private var nextFeaturesAt = 0.0
    @ObservationIgnored private var nextMessagesAt = 0.0
    @ObservationIgnored private var featuresInFlight = false
    @ObservationIgnored private var messagesInFlight = false
    @ObservationIgnored private var featuresChecked = false
    @ObservationIgnored private var statusForced = false
    @ObservationIgnored private var promptGate = QuietGate(quietSeconds: 3)
    @ObservationIgnored private var promptSpeech: Task<Void, Never>?
    @ObservationIgnored var messagesScreenOpen = false
    /// The wall clock for the history and the reply window (the tests move it).
    @ObservationIgnored var date: () -> Date = { Date() }
    @ObservationIgnored private static let appVersion = DeviceStatusReporter.appVersion(Bundle.main.infoDictionary)

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        switches = FeatureSwitchBoard(defaults: defaults)
        let voice = FamilyVoice()
        self.voice = voice
        messenger = FamilyMessenger(speaker: voice)
        reply = FamilyReplyFlow(speaker: voice)
        let location = LocationSharer()
        self.location = location
        locationAccess = location.access
        reporter = DeviceStatusReporter(current: { DeviceStatus(batteryLevel: nil, batteryState: .unknown, cameraOn: false,
                                                                streaming: false, thermal: .nominal, network: .none,
                                                                appVersion: Self.appVersion) },
                                        transport: { nil })
        history = Self.loadHistory(defaults)
    }

    /// Connects the family link to the rest of the app (called once, at the end of AppModel.init).
    func attach(to model: AppModel) {
        self.model = model
        let api: () -> (any FamilyTransport)? = { [weak model] in model?.api }
        reporter.transport = api
        reporter.current = { [weak self] in self?.currentStatus() ?? DeviceStatus(
            batteryLevel: nil, batteryState: .unknown, cameraOn: false, streaming: false, thermal: .nominal,
            network: .none, appVersion: Self.appVersion) }
        location.transport = api
        location.onAccessChanged = { [weak self] in self?.locationAccess = self?.location.access ?? .notAsked }
        voice.rate = { [weak model] in model?.settings.speechRate ?? 1 }

        messenger.transport = api
        messenger.language = { [weak model] in model?.settings.language ?? .english }
        messenger.othersBusy = { [weak model] in model.map(Self.othersSpeaking) ?? false }
        messenger.isPaused = { [weak self] in self.map { $0.reply.isBusy || $0.showLocationPrompt } ?? false }
        messenger.onSpoken = { [weak self] message in self?.markSpoken(message.id) }

        reply.transport = api
        reply.language = { [weak model] in model?.settings.language ?? .english }
        reply.makeInput = { [weak model] language in
            await SpeechInputFactory.make(language: language, api: { [weak model] in model?.api })
        }
        reply.interruptOthers = { [weak self, weak model] in
            model?.ask.interrupt()
            self?.messenger.pause()
        }
        reply.conflicts = { [weak model] in model.map(Self.askOrDangerActive) ?? false }
        reply.onSent = { [weak self] request, id in self?.addReply(request, id: id) }
        reply.onFinished = { [weak self] in
            guard let self, self.isActive else { return }
            self.messenger.resume()
        }
    }

    // MARK: - Lifecycle

    /// Signed in, in the foreground: start (does nothing when already running).
    func start() {
        guard !isActive else { return }
        isActive = true
        startedAt = now()
        nextFeaturesAt = 0
        nextMessagesAt = 0
        statusForced = false
        UIDevice.current.isBatteryMonitoringEnabled = true
        network.start()
        messenger.resume()
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                guard let link = self else { return }
                link.tick()
                try? await Task.sleep(for: Self.tickInterval)
            }
        }
    }

    /// Blinder left the foreground (or the plan ended): no status, no location, no polling.
    /// Messages not read yet are kept for later.
    func stop() {
        guard isActive else { return }
        isActive = false
        heartbeat?.cancel()
        heartbeat = nil
        messenger.pause()
        reply.cancel()
        location.stop(forget: false)
        network.stop()
        promptSpeech?.cancel()
    }

    /// Signed out: everything about this account goes (history, unread messages, unsent points).
    func signedOut() {
        stop()
        messenger.clear()
        location.stop(forget: true)
        reporter.reset()
        history = []
        unread = 0
        saveHistory()
        featuresChecked = false
    }

    private func tick() {
        guard isActive, let model, model.isSignedIn, !model.planEnded else { return }
        let time = now()
        if time >= nextFeaturesAt {
            nextFeaturesAt = time + Self.featuresEvery
            fetchFeatures()
        }
        if switches.isOn(.familyMessages) {
            if time >= nextMessagesAt {
                nextMessagesAt = time + Self.messagesEvery
                pollMessages()
            }
        } else if messenger.pendingCount > 0 {
            messenger.clear() // switched off (by the person or by support): nothing more is read
        }
        let force = !statusForced
        statusForced = true
        Task { await reporter.check(force: force) }
        location.update(enabled: switches.isOn(.locationSharing))
        if locationAccess != location.access { locationAccess = location.access }
        offerLocationSharingIfDue(at: time)
    }

    // MARK: - Remote switches

    private func fetchFeatures() {
        guard !featuresInFlight, let api = model?.api else { return }
        featuresInFlight = true
        Task {
            defer {
                featuresInFlight = false
                featuresChecked = true
            }
            do {
                switches.apply(try await api.deviceFeatures())
            } catch {
                if FamilyCallFailure(error) == .notSupported { nextFeaturesAt = now() + Self.unsupportedDelay }
                Log.network.notice("Remote switches not read: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: - Messages

    private func pollMessages() {
        guard !messagesInFlight, let api = model?.api else { return }
        messagesInFlight = true
        Task {
            defer { messagesInFlight = false }
            do {
                let messages = try await api.familyMessages()
                if !messages.isEmpty { received(messages) }
            } catch {
                if FamilyCallFailure(error) == .notSupported { nextMessagesAt = now() + Self.unsupportedDelay }
            }
        }
    }

    /// New messages: on the screen at once, read aloud when it is quiet.
    func received(_ messages: [FamilyMessage]) {
        var known = Set(history.map(\.id))
        let fresh = messages.filter { known.insert($0.id).inserted } // new, and once each
        guard !fresh.isEmpty else { return }
        for message in fresh {
            history.append(FamilyHistoryEntry(id: message.id, direction: .fromFamily, text: message.text,
                                              fromName: message.fromName, at: date()))
        }
        if !messagesScreenOpen { unread += fresh.count }
        trimAndSaveHistory()
        if switches.isOn(.familyMessages) {
            messenger.receive(fresh)
        }
    }

    private func markSpoken(_ id: String) {
        guard let index = history.firstIndex(where: { $0.id == id }) else { return }
        history[index].spoken = true
        saveHistory()
    }

    private func addReply(_ request: FamilyReplyRequest, id: String?) {
        history.append(FamilyHistoryEntry(id: id ?? "reply-" + UUID().uuidString, direction: .toFamily,
                                          text: request.text, fromName: nil, at: date()))
        trimAndSaveHistory()
    }

    /// The newest message from the family: what a reply answers.
    var latestFromFamily: FamilyHistoryEntry? {
        history.last { $0.direction == .fromFamily }
    }

    /// The Ask flow heard something: "Reply …" shortly after a family message is a reply to it.
    func handleSpokenQuestion(_ text: String) -> Bool {
        guard let latest = latestFromFamily, date().timeIntervalSince(latest.at) < Self.replyWindow else { return false }
        let names = Set(history.compactMap(\.fromName))
        guard let command = ReplyIntent.parse(text, senderNames: Array(names)) else { return false }
        switch command {
        case .record: reply.record(inReplyTo: latest.id)
        case let .send(body): reply.send(body, inReplyTo: latest.id)
        }
        return true
    }

    /// The Reply button on the Family messages screen.
    func replyFromScreen() {
        reply.record(inReplyTo: latestFromFamily?.id)
    }

    /// "Read aloud" on a message of the Family messages screen.
    func readAgain(_ entry: FamilyHistoryEntry) {
        guard let model else { return }
        let language = model.settings.language
        let message = FamilyMessage(id: entry.id, text: entry.text, fromName: entry.fromName, language: nil)
        voice.stop()
        Task {
            if entry.direction == .fromFamily {
                await voice.say(FamilyMessenger.introduction(message, language: language), language: language)
            } else {
                await voice.say(FamilyText.string("You replied:", language), language: language)
            }
            await voice.say(entry.text, language: language)
        }
    }

    func markAllRead() {
        if unread != 0 { unread = 0 }
    }

    // MARK: - Location sharing

    /// The Settings switch changed.
    func locationSharingChanged(on: Bool) {
        defaults.set(true, forKey: Self.locationOfferedKey) // chosen: no need to ask any more
        if on { checkLocationAccess() }
    }

    /// "Share your location with your family?" answered on screen.
    func answerLocationPrompt(share: Bool) {
        showLocationPrompt = false
        promptSpeech?.cancel()
        voice.stop()
        switches.set(.locationSharing, on: share)
        guard let model else { return }
        let language = model.settings.language
        if share {
            model.say(FamilyText.string("Location sharing is on. Your family sees where you are while Blinder is open.", language))
            checkLocationAccess()
        } else {
            model.say(FamilyText.string("Location sharing is off. You can turn it on in Settings.", language))
        }
    }

    private func checkLocationAccess() {
        switch location.access {
        case .notAsked:
            location.requestPermission()
        case .denied:
            guard let model else { return }
            model.say(FamilyText.string("Location access is off for Blinder. Turn it on in the Settings app.",
                                        model.settings.language))
        case .allowed:
            break
        }
    }

    /// Once, at the first session after this update: ask on screen and by voice whether to share.
    private func offerLocationSharingIfDue(at time: Double) {
        guard !showLocationPrompt, featuresChecked, Self.promptsAllowed,
              !defaults.bool(forKey: Self.locationOfferedKey), let model
        else { return }
        guard !switches.isForced(.locationSharing) else { return } // asked once support allows it again
        if switches.isOn(.locationSharing) {
            defaults.set(true, forKey: Self.locationOfferedKey)
            return
        }
        // The danger alerts ask for the location permission when the camera first starts: let that go first.
        if location.access == .notAsked, time - startedAt < 60 { return }
        let busy = Self.othersSpeaking(model) || reply.isBusy || messenger.isSpeaking || messenger.pendingCount > 0
        guard promptGate.mayStart(busy: busy, at: time) else { return }
        defaults.set(true, forKey: Self.locationOfferedKey)
        showLocationPrompt = true
        // VoiceOver reads the screen itself; otherwise Blinder says it.
        guard !UIAccessibility.isVoiceOverRunning else { return }
        let language = model.settings.language
        promptSpeech = Task { [voice] in
            await voice.say(FamilyText.string("Share your location with your family?", language), language: language)
            guard !Task.isCancelled else { return }
            await voice.say(FamilyText.string("They see where you are on the Blinder website, only while Blinder is open.", language),
                            language: language)
            guard !Task.isCancelled else { return }
            await voice.say(FamilyText.string("Tap the top half of the screen to share it, or the bottom half for not now.", language),
                            language: language)
        }
    }
}

// Helpers kept out of the class body (same file: they may use its private members).
extension FamilyLink {
    /// No questions over the UI tests and the watch end-to-end test.
    private static var promptsAllowed: Bool {
        #if DEBUG
        return !ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("-uiTest") || $0 == "-signedOut" }
        #else
        return true
        #endif
    }

    // MARK: - Status

    private func currentStatus() -> DeviceStatus {
        let device = UIDevice.current
        let camera = DeviceStatusReporter.camera(model?.stream.state ?? .stopped)
        return DeviceStatus(
            batteryLevel: DeviceStatusReporter.batteryLevel(device.batteryLevel),
            batteryState: DeviceStatusReporter.batteryState(device.batteryState),
            cameraOn: camera.cameraOn, streaming: camera.streaming,
            thermal: DeviceStatusReporter.thermal(ProcessInfo.processInfo.thermalState),
            network: network.network, appVersion: Self.appVersion
        )
    }

    // MARK: - Who has the voice

    /// Blinder is saying (or listening for) something that matters more than a family message: an
    /// answer or a question being asked, a warning on the main voice, an SOS or "Are you OK?".
    static func othersSpeaking(_ model: AppModel) -> Bool {
        askOrDangerActive(model) || model.voice.isSpeaking
    }

    static func askOrDangerActive(_ model: AppModel) -> Bool {
        let askIdle = switch model.ask.phase {
        case .idle, .failed: true
        case .preparing, .listening, .thinking, .speaking: false
        }
        return !askIdle || model.danger.phase != .idle
    }

    // MARK: - History on this phone

    private func trimAndSaveHistory() {
        if history.count > Self.historyLimit {
            history.removeFirst(history.count - Self.historyLimit)
        }
        saveHistory()
    }

    private func saveHistory() {
        if history.isEmpty {
            defaults.removeObject(forKey: Self.historyKey)
        } else if let data = try? JSONEncoder().encode(history) {
            defaults.set(data, forKey: Self.historyKey)
        }
    }

    private static func loadHistory(_ defaults: UserDefaults) -> [FamilyHistoryEntry] {
        guard let data = defaults.data(forKey: historyKey) else { return [] }
        return (try? JSONDecoder().decode([FamilyHistoryEntry].self, from: data)) ?? []
    }
}
