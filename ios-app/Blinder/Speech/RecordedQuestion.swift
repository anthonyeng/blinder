import AVFoundation
import Speech

/// Turns a question recorded somewhere else (the Apple Watch) into text, with the same three
/// engines and in the same order as live listening (`SpeechInputFactory`, decision D7):
/// SpeechAnalyzer on the phone, then SFSpeechRecognizer on the phone, then the server.
enum RecordedQuestion {
    struct Transcript: Equatable {
        let text: String
        let engine: String
    }

    static func transcribe(fileURL: URL, language: AppLanguage, api: () -> APIClient?) async throws -> Transcript {
        let locale = language.speechLocale
        #if DEBUG
        // The watch end-to-end test: the simulator's on-device engines never finish a file.
        let onDevice = !UITestHooks.serverSTT
        #else
        let onDevice = true
        #endif
        // Each on-device engine gets a time limit, then the next one is tried: the watch gives
        // up after 40 s, so 10 + 8 s here leaves room for the server's 20 s.
        if onDevice, SpeechTranscriber.isAvailable,
           let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
            do {
                let text = try await withTimeout(seconds: 10) { try await analyzer(fileURL: fileURL, locale: supported) }
                return Transcript(text: text, engine: "SpeechAnalyzer")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                Log.speech.error("SpeechAnalyzer failed on a watch recording: \(error.localizedDescription, privacy: .public)")
            }
        }
        // Only when speech recognition was already allowed: asking here would put a permission
        // prompt on a phone that is in a pocket while the person talks to the watch.
        if onDevice, SFSpeechRecognizer.authorizationStatus() == .authorized,
           SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition == true {
            do {
                let text = try await withTimeout(seconds: 8) { try await recognize(fileURL: fileURL, locale: locale) }
                return Transcript(text: text, engine: "SFSpeechRecognizer (on device)")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                Log.speech.error("SFSpeechRecognizer failed on a watch recording: \(error.localizedDescription, privacy: .public)")
            }
        }
        guard let api = api() else { throw APIError.signedOut }
        let audio = try Data(contentsOf: fileURL)
        let response = try await api.transcribe(audio: audio, filename: "question.\(WatchAudioPacket.fileExtension)",
                                                mimeType: "audio/mp4", language: language)
        return Transcript(text: clean(response.text), engine: "Server STT")
    }

    /// iOS 26 SpeechAnalyzer reading the whole file, final results only.
    private static func analyzer(fileURL: URL, locale: Locale) async throws -> String {
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        if let installation = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await installation.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let results = Task {
            var text = ""
            for try await result in transcriber.results where result.isFinal {
                text += String(result.text.characters)
            }
            return text
        }
        let file = try AVAudioFile(forReading: fileURL)
        if let end = try await analyzer.analyzeSequence(from: file) {
            try await analyzer.finalizeAndFinish(through: end)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        return clean(try await results.value)
    }

    /// SFSpeechRecognizer on a file, on device only (the audio never leaves the phone).
    private static func recognize(fileURL: URL, locale: Locale) async throws -> String {
        guard let recognizer = SFSpeechRecognizer(locale: locale) else { throw SpeechInputError.recognizerUnavailable }
        let request = SFSpeechURLRecognitionRequest(url: fileURL)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        let text: String = try await withCheckedThrowingContinuation { continuation in
            // The handler can be called more than once (a result, then an error): resume once.
            let once = ResumeOnce(continuation)
            recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    once.resume(.success(result.bestTranscription.formattedString))
                } else if let error {
                    once.resume(.failure(error))
                }
            }
        }
        return clean(text)
    }

    struct TimedOut: Error {}

    /// Runs `work`, but gives up after `seconds` (or when the caller is cancelled) without waiting
    /// for it: a speech engine that never finishes a file must not hold the question forever.
    static func withTimeout<Value: Sendable>(seconds: Double,
                                             _ work: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let worker = ResumeOnceBox<Value>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                worker.set(continuation)
                worker.work = Task {
                    do {
                        worker.resume(.success(try await work()))
                    } catch {
                        worker.resume(.failure(error))
                    }
                }
                Task {
                    try? await Task.sleep(for: .seconds(seconds))
                    worker.resume(.failure(TimedOut()))
                }
            }
        } onCancel: {
            worker.resume(.failure(CancellationError()))
        }
    }

    private static func clean(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Resumes a continuation at most once, from whichever thread calls first; the losing work
/// is cancelled.
nonisolated private final class ResumeOnce<Value: Sendable>: @unchecked Sendable {
    private var continuation: CheckedContinuation<Value, any Error>?
    private let lock = NSLock()

    init(_ continuation: CheckedContinuation<Value, any Error>) {
        self.continuation = continuation
    }

    func resume(_ result: Result<Value, any Error>) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(with: result)
    }
}

/// `ResumeOnce` for `withTimeout`, where the continuation arrives after the box exists, and a
/// result (or cancellation) may arrive before it.
nonisolated final class ResumeOnceBox<Value: Sendable>: @unchecked Sendable {
    private var continuation: CheckedContinuation<Value, any Error>?
    private var early: Result<Value, any Error>?
    private var done = false
    private let lock = NSLock()
    var work: Task<Void, Never>? {
        get { lock.withLock { storedWork } }
        set { lock.withLock { storedWork = newValue } }
    }
    private var storedWork: Task<Void, Never>?

    func set(_ continuation: CheckedContinuation<Value, any Error>) {
        lock.lock()
        if let early {
            lock.unlock()
            continuation.resume(with: early)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func resume(_ result: Result<Value, any Error>) {
        lock.lock()
        guard !done else {
            lock.unlock()
            return
        }
        done = true
        let pending = continuation
        continuation = nil
        if pending == nil { early = result }
        let task = storedWork
        lock.unlock()
        pending?.resume(with: result)
        task?.cancel()
    }
}
