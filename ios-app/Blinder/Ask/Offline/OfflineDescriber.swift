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
        didSet {
            UserDefaults.standard.set(offlineOnly, forKey: Self.offlineOnlyKey)
            prepareIfLikely()
        }
    }
    private(set) var networkAvailable = true {
        didSet { if networkAvailable != oldValue { prepareIfLikely() } }
    }
    /// Time to the first word and in all of the last description, for Settings → Status.
    private(set) var lastTiming = ""

    /// The latest camera frame (StreamController's pipeline), nil when the camera is off.
    @ObservationIgnored var frameProvider: () async -> CGImage? = { nil }
    @ObservationIgnored private var engine: FastVLMEngine?
    @ObservationIgnored private var downloadTask: Task<Void, Never>?
    @ObservationIgnored private let pathMonitor = NWPathMonitor()
    @ObservationIgnored private static let offlineOnlyKey = "offlineOnly"
    /// FastVLM is never warmed up while the app opens: it would take about 0.8 GB and the GPU from
    /// the camera and the detectors. True once the launch models are in (and a few seconds more).
    @ObservationIgnored private var launchSettled = false

    /// Measured on the Mac with the same code: the longer "one or two short sentences" wording
    /// made FastVLM-0.5B run past 60 tokens on every test photo; this one answers in 30-50.
    static let prompt = "In one short sentence, tell a blind person what is in front of them: the main objects "
        + "and where they are. Read any text. Do not guess who people are."
    static let maxTokens = 60

    /// At most two whole sentences, without a last one cut off by the token limit, and the
    /// model's stock opening turned towards the listener.
    nonisolated static func spoken(_ text: String, maxSentences: Int = 2) -> String {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for opening in ["The main objects in front of the person are ", "The main objects in front of the camera are "]
        where text.hasPrefix(opening) {
            text = "In front of you: " + text.dropFirst(opening.count)
        }
        var sentences: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, _ in
            if let sentence { sentences.append(sentence.trimmingCharacters(in: .whitespaces)) }
        }
        if sentences.count > 1, let last = sentences.last, !(last.last.map { ".!?\"".contains($0) } ?? false) {
            sentences.removeLast()
        }
        return sentences.prefix(maxSentences).joined(separator: " ")
    }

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
        // Not now: after the launch (a question asked meanwhile still loads it when it needs it).
        Task { [weak self] in
            await ModelStore.shared.waitForLaunchModels()
            try? await Task.sleep(for: .seconds(5))
            self?.launchSettled = true
            self?.prepareIfLikely()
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
            let result = try await makeEngine().describe(CIImage(cgImage: frame), prompt: Self.prompt,
                                                         maxTokens: Self.maxTokens)
            lastTiming = String(format: "%.1f s / %.1f s", result.firstToken / .seconds(1), result.total / .seconds(1))
            Log.network.notice("Offline description: \(self.lastTiming, privacy: .public), \(result.tokens) tokens")
            return await localized(Self.spoken(result.text), language: language)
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

    private func makeEngine() -> FastVLMEngine {
        if let engine { return engine }
        let engine = FastVLMEngine(directory: OfflineModel.directory)
        self.engine = engine
        return engine
    }

    /// Loads the model and compiles its GPU kernels ahead of time, when the next question will
    /// probably be answered here (the network went away, or "always on the phone" is on), so
    /// that question doesn't wait for it. The model then stays in memory (about 0.8 GB) until a
    /// memory warning or until the model is deleted.
    private func prepareIfLikely() {
        guard launchSettled, skipsServer else { return }
        let engine = makeEngine()
        Task { await engine.warmUp() }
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
                prepareIfLikely()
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

// MARK: - A photo someone sent (feat/native-narration, Photos/PhotoDescriber.swift)

extension OfflineDescriber {
    static let photoPrompt = "In one or two short sentences, tell a blind person what this photo shows. "
        + "Read any text. Do not guess who people are."

    /// The spoken description of a still photo, made on the phone (translated like `answer`).
    func describePhoto(_ image: CGImage, language: AppLanguage) async -> String {
        guard isReady else { return L10n.string("Offline descriptions are not downloaded.", language) }
        do {
            let result = try await makeEngine().describe(CIImage(cgImage: image), prompt: Self.photoPrompt,
                                                         maxTokens: Self.maxTokens)
            lastTiming = String(format: "%.1f s / %.1f s", result.firstToken / .seconds(1), result.total / .seconds(1))
            return await localized(Self.spoken(result.text), language: language)
        } catch {
            Log.network.error("Offline photo description failed: \(String(describing: error), privacy: .public)")
            return L10n.string("I couldn't describe the scene on the phone.", language)
        }
    }
}
