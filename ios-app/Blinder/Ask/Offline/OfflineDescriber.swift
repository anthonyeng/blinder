import CoreImage
import Foundation
import Network
import Observation
import Translation
import UIKit

/// "What's in front of me?" without the server: Apple's FastVLM-0.5B describes the latest
/// camera frame on the phone (MLX on the GPU), in one or two short sentences.
///
/// AskCoordinator falls back to it when the server can't be reached (OfflineFallback), or
/// always when "Always describe on the phone" is on. FastVLM answers in English, the language
/// it was trained in; for French and Arabic the phone's own Translation framework translates
/// it offline when that language is downloaded on the phone, otherwise the English is spoken
/// after a short notice. The answer then goes through the same "safe" filter as any answer.
@Observable
final class OfflineDescriber {
    enum Status: Equatable {
        /// The simulator: MLX needs a real GPU.
        case unavailable
        case notDownloaded
        case downloading(Double)
        case ready
        case failed(String)
    }

    private(set) var status: Status
    /// Settings → Offline descriptions → "Always describe on the phone".
    var offlineOnly: Bool {
        didSet { UserDefaults.standard.set(offlineOnly, forKey: Self.offlineOnlyKey) }
    }
    private(set) var networkAvailable = true
    /// Time to the first word and in all of the last description, for Settings → Status.
    private(set) var lastTiming = ""

    /// The latest camera frame (StreamController's pipeline), nil when the camera is off.
    @ObservationIgnored var frameProvider: () async -> CGImage? = { nil }
    @ObservationIgnored private var engine: FastVLMEngine?
    @ObservationIgnored private var downloadTask: Task<Void, Never>?
    @ObservationIgnored private let pathMonitor = NWPathMonitor()
    @ObservationIgnored private static let offlineOnlyKey = "offlineOnly"

    static let prompt = "Describe for a blind person what is in front of them in one or two short sentences: "
        + "main objects, where they are, any text. No guesses about people's identity."

    init() {
        offlineOnly = UserDefaults.standard.bool(forKey: Self.offlineOnlyKey)
        #if targetEnvironment(simulator)
        status = .unavailable
        #else
        status = OfflineModel.isInstalled() ? .ready : .notDownloaded
        #endif
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            Task { @MainActor in self?.networkAvailable = available }
        }
        pathMonitor.start(queue: DispatchQueue(label: "edu.blinder.offline.network"))
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.freeMemory() }
        }
    }

    var isReady: Bool { status == .ready }

    /// Ask the phone's model straight away, without trying the server first.
    var skipsServer: Bool {
        OfflineFallback.skipServer(offlineOnly: offlineOnly, networkAvailable: networkAvailable, modelReady: isReady)
    }

    // MARK: - Describing

    /// The spoken answer: the description (translated when possible), or a short reason why
    /// there is none. Never throws: the person always hears something.
    func answer(language: AppLanguage) async -> String {
        guard isReady else { return L10n.string("Offline descriptions are not downloaded.", language) }
        guard let frame = await frameProvider() else {
            return L10n.string("The camera is not on, so I can't describe anything.", language)
        }
        do {
            let engine = engine ?? FastVLMEngine(directory: OfflineModel.directory)
            self.engine = engine
            let result = try await engine.describe(CIImage(cgImage: frame), prompt: Self.prompt)
            lastTiming = String(format: "%.1f s / %.1f s", result.firstToken / .seconds(1), result.total / .seconds(1))
            Log.network.notice("Offline description: \(self.lastTiming, privacy: .public), \(result.tokens) tokens")
            return await localized(result.text, language: language)
        } catch {
            Log.network.error("Offline description failed: \(String(describing: error), privacy: .public)")
            return L10n.string("I couldn't describe the scene on the phone.", language)
        }
    }

    /// English as is; French or Arabic through Apple's on-device translation when that language
    /// is installed on the phone, else the English after a notice.
    private func localized(_ english: String, language: AppLanguage) async -> String {
        let prefix = L10n.string("Offline description:", language)
        guard language != .english else { return "\(prefix) \(english)" }
        let source = Locale.Language(identifier: "en")
        let target = Locale.Language(identifier: language.rawValue)
        if await LanguageAvailability().status(from: source, to: target) == .installed {
            let session = TranslationSession(installedSource: source, target: target)
            if let translated = try? await session.translate(english).targetText {
                return "\(prefix) \(translated)"
            }
        }
        return "\(L10n.string("Offline description, in English:", language)) \(english)"
    }

    private func freeMemory() async {
        await engine?.unload()
    }

    // MARK: - The model files

    func download() {
        guard downloadTask == nil, status != .unavailable, status != .ready else { return }
        status = .downloading(0)
        downloadTask = Task {
            do {
                try await OfflineModel.download { fraction in
                    Task { @MainActor in
                        guard case .downloading = self.status else { return }
                        self.status = .downloading(fraction)
                    }
                }
                status = .ready
            } catch is CancellationError {
                status = .notDownloaded
            } catch let error as URLError where error.code == .cancelled {
                status = .notDownloaded
            } catch {
                status = .failed(error.localizedDescription)
            }
            downloadTask = nil
        }
    }

    func cancelDownload() {
        downloadTask?.cancel()
    }

    func deleteModel() async {
        cancelDownload()
        await engine?.unload()
        engine = nil
        try? OfflineModel.delete()
        #if !targetEnvironment(simulator)
        status = .notDownloaded
        #endif
    }
}
