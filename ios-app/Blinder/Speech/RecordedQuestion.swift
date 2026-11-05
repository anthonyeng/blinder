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
        if onDevice, SpeechTranscriber.isAvailable,
           let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
            do {
                return Transcript(text: try await analyzer(fileURL: fileURL, locale: supported), engine: "SpeechAnalyzer")
            } catch {
                Log.speech.error("SpeechAnalyzer failed on a watch recording: \(error.localizedDescription, privacy: .public)")
            }
        }
        if onDevice, let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition,
           await authorized() {
            return Transcript(text: try await recognize(fileURL: fileURL, recognizer: recognizer),
                              engine: "SFSpeechRecognizer (on device)")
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
    private static func recognize(fileURL: URL, recognizer: SFSpeechRecognizer) async throws -> String {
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

    private static func authorized() async -> Bool {
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        return status == .authorized
    }

    private static func clean(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Resumes a continuation at most once, from whichever thread calls first.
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
