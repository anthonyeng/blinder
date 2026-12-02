import AVFoundation
import Speech

/// Turns the user's spoken question into text.
///
/// Three engines, tried in this order for the chosen language (decision D7):
/// 1. `AnalyzerSpeechInput` — iOS 26 SpeechAnalyzer + SpeechTranscriber, fully on device.
/// 2. `OnDeviceRecognizerInput` — SFSpeechRecognizer with on-device recognition required.
/// 3. `ServerSpeechInput` — records the question and sends it to POST /api/stt (the server
///    holds the ElevenLabs key). Only used when the phone cannot transcribe the language.
protocol SpeechInput: AnyObject {
    /// Which engine this is, for logs and the status screen.
    var engineName: String { get }
    /// Starts listening. `onPartial` receives the text heard so far (for the screen).
    func start(onPartial: @escaping @MainActor (String) -> Void) async throws
    /// Stops listening and returns the final transcript.
    func finish() async throws -> String
    /// Stops listening and discards everything.
    func cancel()
}

enum SpeechInputError: Error, LocalizedError {
    case microphoneDenied
    case recognizerUnavailable
    case audioFormatUnavailable

    var errorDescription: String? {
        let language = AppLanguage.current
        return switch self {
        case .microphoneDenied: L10n.string("Microphone access is off. Turn it on in Settings.", language)
        case .recognizerUnavailable: L10n.string("Speech recognition is not available for this language.", language)
        case .audioFormatUnavailable: L10n.string("The microphone format is not supported.", language)
        }
    }
}

/// Picks the best engine available on this phone for a language.
enum SpeechInputFactory {
    static func make(language: AppLanguage, api: @escaping () -> APIClient?) async -> any SpeechInput {
        let locale = language.speechLocale
        if SpeechTranscriber.isAvailable,
           let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
            return AnalyzerSpeechInput(locale: supported)
        }
        if let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition {
            return OnDeviceRecognizerInput(recognizer: recognizer)
        }
        Log.speech.notice("No on-device speech-to-text for \(language.rawValue, privacy: .public); using server STT")
        return ServerSpeechInput(language: language, api: api)
    }
}

// MARK: - 1. SpeechAnalyzer (iOS 26)

final class AnalyzerSpeechInput: SpeechInput {
    let engineName = "SpeechAnalyzer"
    private let locale: Locale
    private let microphone = MicrophoneCapture()
    private var analyzer: SpeechAnalyzer?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<String, any Error>?

    init(locale: Locale) {
        self.locale = locale
    }

    func start(onPartial: @escaping @MainActor (String) -> Void) async throws {
        guard await MicrophoneCapture.requestPermission() else { throw SpeechInputError.microphoneDenied }

        let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        // First use of a language downloads its model once; later uses are offline.
        if let installation = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await installation.downloadAndInstall()
        }
        guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw SpeechInputError.audioFormatUnavailable
        }

        let (inputs, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        inputContinuation = continuation
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        self.analyzer = analyzer

        // Collect results: finalized text is kept, the volatile (in-progress) part is shown.
        resultsTask = Task {
            var finalized = ""
            for try await result in transcriber.results {
                let text = String(result.text.characters)
                if result.isFinal {
                    finalized += text
                    onPartial(finalized)
                } else {
                    onPartial(finalized + text)
                }
            }
            return finalized
        }

        // The converter is built for the format the microphone really delivers, read once it is
        // ours (MicrophoneCapture: sound awareness has let go of it by then).
        try microphone.start { format in
            let converter = AudioBufferConverter(from: format, to: analyzerFormat)
            return { @Sendable buffer, _ in
                if let converted = converter.convert(buffer) {
                    continuation.yield(AnalyzerInput(buffer: converted))
                }
            }
        }
        try await analyzer.start(inputSequence: inputs)
    }

    func finish() async throws -> String {
        microphone.stop()
        inputContinuation?.finish()
        try await analyzer?.finalizeAndFinishThroughEndOfInput()
        let text = try await resultsTask?.value ?? ""
        reset()
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func cancel() {
        microphone.stop()
        inputContinuation?.finish()
        resultsTask?.cancel()
        if let analyzer {
            Task { await analyzer.cancelAndFinishNow() }
        }
        reset()
    }

    private func reset() {
        analyzer = nil
        inputContinuation = nil
        resultsTask = nil
    }
}

// MARK: - 2. SFSpeechRecognizer, on device only

final class OnDeviceRecognizerInput: SpeechInput {
    let engineName = "SFSpeechRecognizer (on device)"
    private let recognizer: SFSpeechRecognizer
    private let microphone = MicrophoneCapture()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var latestText = ""
    private var finalWaiter: CheckedContinuation<String, Never>?

    init(recognizer: SFSpeechRecognizer) {
        self.recognizer = recognizer
    }

    func start(onPartial: @escaping @MainActor (String) -> Void) async throws {
        guard await MicrophoneCapture.requestPermission() else { throw SpeechInputError.microphoneDenied }
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard status == .authorized else { throw SpeechInputError.recognizerUnavailable }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true // audio never leaves the phone
        request.shouldReportPartialResults = true
        self.request = request
        latestText = ""

        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = (result?.isFinal ?? false) || error != nil
            Task { @MainActor in
                guard let self else { return }
                if let text {
                    self.latestText = text
                    onPartial(text)
                }
                if isFinal {
                    self.finalWaiter?.resume(returning: self.latestText)
                    self.finalWaiter = nil
                }
            }
        }

        // Apple designed `append(_:)` to be called from the audio tap thread; the request
        // object is not marked Sendable, so we state that contract explicitly here.
        nonisolated(unsafe) let tapRequest = request
        try microphone.start { _ in
            { @Sendable buffer, _ in tapRequest.append(buffer) }
        }
    }

    func finish() async throws -> String {
        microphone.stop()
        request?.endAudio()
        // Wait for the final result, but never more than 2 s.
        let text = await withCheckedContinuation { continuation in
            finalWaiter = continuation
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard let self, let waiter = self.finalWaiter else { return }
                self.finalWaiter = nil
                waiter.resume(returning: self.latestText)
            }
        }
        task = nil
        request = nil
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func cancel() {
        microphone.stop()
        task?.cancel()
        finalWaiter?.resume(returning: "")
        finalWaiter = nil
        task = nil
        request = nil
    }
}

// MARK: - 3. Server speech-to-text (D7 fallback)

final class ServerSpeechInput: SpeechInput {
    let engineName = "Server STT"
    private let language: AppLanguage
    private let api: () -> APIClient?
    private let microphone = MicrophoneCapture()
    private var file: AudioFileSink?
    private var fileURL: URL?

    init(language: AppLanguage, api: @escaping () -> APIClient?) {
        self.language = language
        self.api = api
    }

    func start(onPartial: @escaping @MainActor (String) -> Void) async throws {
        guard await MicrophoneCapture.requestPermission() else { throw SpeechInputError.microphoneDenied }
        let url = FileManager.default.temporaryDirectory.appending(path: "question-\(UUID().uuidString).wav")
        // 16 kHz mono 16-bit WAV: small and what speech models expect.
        guard let fileFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)
        else { throw SpeechInputError.audioFormatUnavailable }
        fileURL = url
        try microphone.start { format in
            let sink = try AudioFileSink(url: url, inputFormat: format, fileFormat: fileFormat)
            self.file = sink
            return { @Sendable buffer, _ in sink.write(buffer) }
        }
    }

    func finish() async throws -> String {
        microphone.stop()
        file?.close()
        file = nil
        guard let fileURL, let api = api() else { throw APIError.signedOut }
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let audio = try Data(contentsOf: fileURL)
        let response = try await api.transcribe(audio: audio, filename: "question.wav", mimeType: "audio/wav", language: language)
        return response.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func cancel() {
        microphone.stop()
        file?.close()
        file = nil
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
    }
}

/// Writes microphone buffers to a WAV file from the audio thread. Like `AudioBufferConverter`,
/// it is only touched by one thread at a time (the tap, then `close()` after the tap stopped).
nonisolated final class AudioFileSink: @unchecked Sendable {
    private var file: AVAudioFile?
    private let converter: AudioBufferConverter
    private let processingFormat: AVAudioFormat

    init(url: URL, inputFormat: AVAudioFormat, fileFormat: AVAudioFormat) throws {
        let file = try AVAudioFile(forWriting: url, settings: fileFormat.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        self.file = file
        processingFormat = file.processingFormat
        converter = AudioBufferConverter(from: inputFormat, to: processingFormat)
    }

    func write(_ buffer: AVAudioPCMBuffer) {
        guard let file, let converted = converter.convert(buffer) else { return }
        try? file.write(from: converted)
    }

    func close() {
        file = nil // AVAudioFile finalizes the header when released
    }
}
