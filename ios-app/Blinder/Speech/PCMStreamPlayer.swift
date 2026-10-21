import AVFoundation

/// Turns the raw PCM bytes of `audio` events into float samples.
///
/// The server sends 16-bit little-endian mono PCM at 22 050 Hz. A network chunk can end in the
/// middle of a 2-byte sample, so an odd trailing byte is kept for the next chunk.
nonisolated struct PCM16Decoder: Sendable {
    static let sampleRate: Double = 22_050
    private var leftover: UInt8?

    mutating func samples(from data: Data) -> [Float] {
        var bytes = [UInt8]()
        bytes.reserveCapacity(data.count + 1)
        if let leftover { bytes.append(leftover) }
        bytes.append(contentsOf: data)
        leftover = bytes.count.isMultiple(of: 2) ? nil : bytes.removeLast()

        var samples = [Float](repeating: 0, count: bytes.count / 2)
        for index in samples.indices {
            let low = UInt16(bytes[2 * index])
            let high = UInt16(bytes[2 * index + 1])
            let value = Int16(bitPattern: low | (high << 8))
            samples[index] = Float(value) / Float(Int16.max)
        }
        return samples
    }
}

/// Plays a stream of PCM chunks gaplessly, in order, as soon as each one arrives — so speech
/// starts before the whole answer has been generated.
final class PCMStreamPlayer {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format: AVAudioFormat
    private var decoder = PCM16Decoder()
    private var scheduled = 0
    private var played = 0
    private var drainWaiters: [CheckedContinuation<Void, Never>] = []

    /// When the first chunk was handed to the audio hardware (for latency measurement).
    private(set) var firstAudioAt: ContinuousClock.Instant?

    init() {
        // Mono float32 at the server's sample rate; the mixer converts to the hardware rate.
        format = AVAudioFormat(standardFormatWithSampleRate: PCM16Decoder.sampleRate, channels: 1)
            ?? AVAudioFormat()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
    }

    /// Queues one chunk of PCM bytes. Chunks must arrive in `seq` order (the server sends
    /// them in order over a single HTTP stream).
    func enqueue(_ pcm: Data) {
        let samples = decoder.samples(from: pcm)
        guard !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0]
        else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress {
                channel.update(from: base, count: samples.count)
            }
        }

        startIfNeeded()
        scheduled += 1
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in self?.bufferFinished() }
        }
        if firstAudioAt == nil {
            firstAudioAt = .now
        }
    }

    /// Waits until every queued chunk has been played.
    func waitUntilDrained() async {
        guard played < scheduled else { return }
        await withCheckedContinuation { drainWaiters.append($0) }
    }

    /// Stops playback immediately (the user asked a new question).
    func stop() {
        player.stop()
        engine.stop()
        decoder = PCM16Decoder()
        played = scheduled
        resumeWaiters()
        firstAudioAt = nil
    }

    private func startIfNeeded() {
        do {
            if !engine.isRunning {
                try engine.start()
            }
            if !player.isPlaying {
                player.play()
            }
        } catch {
            Log.speech.error("Audio engine failed to start: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func bufferFinished() {
        played += 1
        if played >= scheduled {
            resumeWaiters()
        }
    }

    private func resumeWaiters() {
        let waiters = drainWaiters
        drainWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }
}
