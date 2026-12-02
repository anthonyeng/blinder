import CoreGraphics
import Foundation
import Observation

/// Where the photo came from (sent to the server for its logs only).
nonisolated enum PhotoSource: String, Sendable {
    case library, clipboard, picker
}

/// POST /api/describe (the real one is `APIClient`; tests use a fake).
protocol PhotoDescribeTransport {
    func describePhoto(jpeg: Data, language: AppLanguage, audio: Bool, source: String)
        -> AsyncThrowingStream<AskEvent, any Error>
}

/// The phone's own model for a photo (the real one is `OfflineDescriber`; tests use a fake).
protocol PhotoOfflineDescribing: AnyObject {
    var isReady: Bool { get }
    var skipsServer: Bool { get }
    func describePhoto(_ image: CGImage, language: AppLanguage) async -> String
}

/// "Describe a photo someone sent": the last photo in the library ("Describe my last photo"), the
/// clipboard ("Describe what I copied": WhatsApp → touch and hold → Copy), or one chosen with the
/// photo picker. The photo is shrunk and stripped of its metadata on the phone (`PhotoImage`), sent
/// to POST /api/describe, and the answer is played exactly like an answer to a question (the route
/// speaks /api/ask's NDJSON: `AnswerPlayback`, server voice first, the phone's voice as backup).
/// Offline, or when the server or Claude can't be reached, FastVLM describes it on the phone
/// (`OfflineFallback`, the same rules as questions).
///
/// The on/off switch is the UserDefaults key `feature.photoDescribe`, read at every use (the
/// remote-switch layer may force it off).
@Observable
final class PhotoDescriber {
    enum Phase: Equatable {
        case idle
        /// Getting the photo (permission, library, clipboard).
        case reading
        /// Waiting for the description.
        case describing
        case speaking
    }

    static let enabledKey = "feature.photoDescribe"

    private(set) var phase: Phase = .idle
    /// The last description, as text (shown under the button for sighted helpers).
    private(set) var lastDescription = ""

    var isBusy: Bool { phase != .idle }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let language: () -> AppLanguage
    @ObservationIgnored private let phrases: Phrases
    @ObservationIgnored private let voice: any AnswerVoiceOutput
    @ObservationIgnored private let audio: any AnswerAudioOutput
    @ObservationIgnored private let library: any PhotoLibraryReading
    @ObservationIgnored private let pasteboard: any PasteboardReading
    /// The signed-in server client; nil when signed out.
    @ObservationIgnored var transport: () -> (any PhotoDescribeTransport)? = { nil }
    @ObservationIgnored var offline: (any PhotoOfflineDescribing)?
    /// Silences the Ask flow (its microphone and answer) before a photo is described.
    @ObservationIgnored var interruptOthers: () -> Void = {}

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var playback: AnswerPlayback?

    init(language: @escaping () -> AppLanguage, phrases: Phrases, voice: any AnswerVoiceOutput,
         audio: any AnswerAudioOutput, library: any PhotoLibraryReading = SystemPhotoLibrary(),
         pasteboard: any PasteboardReading = SystemPasteboard(), defaults: UserDefaults = .standard) {
        self.language = language
        self.phrases = phrases
        self.voice = voice
        self.audio = audio
        self.library = library
        self.pasteboard = pasteboard
        self.defaults = defaults
    }

    var enabled: Bool {
        defaults.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    // MARK: - The three ways in

    /// "Describe my last photo": the newest image in the photo library. The first time, the reason
    /// is said aloud before iOS asks for access.
    func describeLatestPhoto() async {
        guard let token = await begin() else { return }
        var access = library.access
        if access == .notDetermined {
            await say(.askLibraryAccess)
            guard token == generation else { return }
            access = await library.requestAccess()
            guard token == generation else { return }
        }
        guard access != .denied else { return await end(saying: .libraryDenied, token) }
        guard let data = await library.latestImageData() else {
            return await end(saying: access == .limited ? .noPhotosLimited : .noPhotos, token)
        }
        guard token == generation else { return }
        await describe(data, source: .library, token: token)
    }

    /// "Describe what I copied": an image on the clipboard.
    func describeCopiedImage() async {
        guard let token = await begin() else { return }
        guard pasteboard.hasImage, let data = pasteboard.imageData() else {
            return await end(saying: .clipboardEmpty, token)
        }
        await describe(data, source: .clipboard, token: token)
    }

    /// A photo chosen with the "Describe a photo" button (PhotosPicker).
    func describe(imageData data: Data, source: PhotoSource) async {
        guard let token = await begin() else { return }
        await describe(data, source: source, token: token)
    }

    /// Stops the description being fetched or spoken (a new question, or another photo).
    func cancel() {
        generation += 1
        playback?.cancel()
        playback = nil
        audio.stop()
        phase = .idle
    }

    // MARK: - Describing

    /// Starts a new description; nil (after saying why) when the feature is switched off.
    private func begin() async -> Int? {
        guard enabled else {
            await say(.switchedOff)
            return nil
        }
        interruptOthers() // may call `cancel()` through AskCoordinator: before taking the token
        cancel()
        phase = .reading
        return generation
    }

    private func describe(_ data: Data, source: PhotoSource, token: Int) async {
        let photo = await Task.detached(priority: .userInitiated) { PhotoImage(data: data) }.value
        guard token == generation else { return }
        guard let photo else { return await end(saying: .notAnImage, token) }
        let language = language()
        phase = .describing
        lastDescription = ""
        let run = AnswerPlayback(language: language, speakAloud: true, audio: audio, voice: voice, phrases: phrases)
        playback = run
        Task { await say(.describing) } // the description itself takes a second or two
        do {
            guard offline?.skipsServer != true, let transport = transport() else {
                throw URLError(.notConnectedToInternet) // offline, or "always on the phone"
            }
            for try await event in transport.describePhoto(jpeg: photo.jpeg, language: language, audio: true,
                                                           source: source.rawValue) {
                if case let .error(code, _) = event, run.sentences.isEmpty,
                   OfflineFallback.afterServerError(code: code, modelReady: offline?.isReady == true) {
                    throw URLError(.cannotLoadFromNetwork) // Claude is down: the phone describes it
                }
                handle(event, run: run)
            }
        } catch {
            Log.network.error("Describe failed: \(error.localizedDescription, privacy: .public)")
            await fallBack(after: error, photo: photo, run: run, language: language)
        }
        guard token == generation, !run.isCancelled else { return }
        phase = .speaking
        await run.finish()
        guard token == generation, !run.isCancelled else { return }
        phase = .idle
        playback = nil
    }

    private func fallBack(after error: any Error, photo: PhotoImage, run: AnswerPlayback, language: AppLanguage) async {
        guard run.sentences.isEmpty, !run.isCancelled else { return }
        // An older server without POST /api/describe (404) counts as unreachable for photos.
        let serverCannot = OfflineFallback.isUnreachable(error) || Self.routeMissing(error)
        let text: String
        if let offline, offline.isReady, serverCannot {
            text = await offline.describePhoto(photo.image, language: language)
        } else if serverCannot {
            text = PhotoText.text(.offlineNotReady, language)
        } else {
            text = phrases.text(.error, language)
        }
        guard !run.isCancelled else { return }
        lastDescription = text
        run.receivedText(text, isTextEvent: false, forceLocal: true)
    }

    static func routeMissing(_ error: any Error) -> Bool {
        if case .http(404, _)? = error as? APIError { return true }
        return false
    }

    private func handle(_ event: AskEvent, run: AnswerPlayback) {
        guard !run.isCancelled else { return }
        switch event {
        case let .meta(meta):
            if !meta.tts { run.useLocalVoiceForEverything() }
        case let .text(text):
            lastDescription = lastDescription.isEmpty ? text : lastDescription + " " + text
            phase = .speaking
            run.receivedText(text)
        case let .audio(chunk):
            run.receivedAudio(chunk.data)
        case let .error(_, text):
            lastDescription = text
            run.receivedText(text, isTextEvent: false)
        case let .ttsUnavailable(index):
            run.ttsUnavailable(fromTextIndex: index)
        case let .done(done):
            if !done.answer.isEmpty { lastDescription = done.answer }
        case .unknown:
            break
        }
    }

    private func end(saying phrase: PhotoText.Phrase, _ token: Int) async {
        guard token == generation else { return }
        phase = .idle
        await say(phrase)
    }

    private func say(_ phrase: PhotoText.Phrase) async {
        let language = language()
        await voice.speakSentence(PhotoText.text(phrase, language), language: language)
    }
}

// MARK: - The real transport and offline model

extension APIClient: PhotoDescribeTransport {}

extension OfflineDescriber: PhotoOfflineDescribing {}
