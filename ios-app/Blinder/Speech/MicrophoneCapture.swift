import AVFoundation

/// Taps the microphone with AVAudioEngine and hands every buffer to a handler.
///
/// The handler runs on Core Audio's real-time thread, so it is `@Sendable` and must not touch
/// main-actor state; the recognizers below only forward buffers into streams or files.
final class MicrophoneCapture {
    typealias BufferHandler = @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void

    private let engine = AVAudioEngine()
    private(set) var isRunning = false

    /// The microphone's native format (what the handler receives).
    var inputFormat: AVAudioFormat { engine.inputNode.outputFormat(forBus: 0) }

    func start(handler: @escaping BufferHandler) throws {
        guard !isRunning else { return }
        MicrophoneSharing.captureWillStart(self) // native-audio: sound awareness lets go of the microphone first
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 2048, format: input.outputFormat(forBus: 0), block: handler)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            MicrophoneSharing.captureDidStop(self) // native-audio
            throw error
        }
        isRunning = true
    }

    func stop() {
        guard isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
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
