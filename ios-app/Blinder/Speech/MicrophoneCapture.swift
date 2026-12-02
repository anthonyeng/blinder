import AVFoundation

/// Taps the microphone with AVAudioEngine and hands every buffer to a handler.
///
/// The handler runs on Core Audio's real-time thread, so it is `@Sendable` and must not touch
/// main-actor state; the recognizers below only forward buffers into streams or files.
///
/// The microphone handoff (12-02: with Sound alerts on, questions recorded nothing on the iPhone):
/// sound awareness's listening engine is stopped first (`MicrophoneSharing`, synchronously), and
/// only then is this capture's engine created and its input format read, the format the handler is
/// built for and the tap uses. An engine made, or a format read, while the listener still held
/// the input could disagree with what the microphone delivers once it is ours.
final class MicrophoneCapture {
    typealias BufferHandler = @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void

    private var engine: AVAudioEngine?
    private(set) var isRunning = false

    /// Takes the microphone and starts. `makeHandler` gets the microphone's real format (what the
    /// handler will receive) once the microphone is free. A failed start is retried once after
    /// re-activating the audio session, then thrown, never swallowed.
    func start(_ makeHandler: (AVAudioFormat) throws -> BufferHandler) throws {
        guard !isRunning else { return }
        MicrophoneSharing.captureWillStart(self) // native-audio: sound awareness lets go of the microphone first
        do {
            engine = try Self.startEngine(makeHandler)
        } catch {
            Log.speech.error("Microphone did not start: \(error.localizedDescription, privacy: .public); retrying")
            try? AVAudioSession.sharedInstance().setActive(true)
            do {
                engine = try Self.startEngine(makeHandler)
            } catch {
                Log.speech.error("Microphone did not start again: \(error.localizedDescription, privacy: .public)")
                MicrophoneSharing.captureDidStop(self) // native-audio
                throw error
            }
        }
        isRunning = true
    }

    private static func startEngine(_ makeHandler: (AVAudioFormat) throws -> BufferHandler) throws -> AVAudioEngine {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw SpeechInputError.audioFormatUnavailable }
        input.installTap(onBus: 0, bufferSize: 2048, format: format, block: try makeHandler(format))
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        return engine
    }

    func stop() {
        guard isRunning else { return }
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        isRunning = false
        MicrophoneSharing.captureDidStop(self) // native-audio: sound awareness may listen again
    }

    /// Asks for microphone permission once; returns whether it is granted.
    static func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }
}

/// Converts microphone buffers to the format a recognizer wants.
///
/// Only ever used from the audio tap thread, one buffer after another, so the converter's
/// internal state is never touched concurrently — that is the invariant behind
/// `@unchecked Sendable`.
nonisolated final class AudioBufferConverter: @unchecked Sendable {
    private let converter: AVAudioConverter?
    private let outputFormat: AVAudioFormat

    init(from inputFormat: AVAudioFormat, to outputFormat: AVAudioFormat) {
        self.outputFormat = outputFormat
        converter = inputFormat == outputFormat ? nil : AVAudioConverter(from: inputFormat, to: outputFormat)
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let converter else { return buffer }
        let ratio = outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 64)
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return nil }

        nonisolated(unsafe) var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil, output.frameLength > 0 else { return nil }
        return output
    }
}
