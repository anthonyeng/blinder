import AVFoundation
import Synchronization

/// The light detector's sound: one continuous sine tone whose pitch follows the brightness where the
/// camera points, from 160 Hz (dark) to 2,000 Hz (a lamp or a window), the way the classic light
/// probes for blind people work. A sweep of the phone finds the window or the lamp that is still on.
///
/// The tone is made sample by sample in an `AVAudioSourceNode`; the pitch and volume glide toward their
/// targets inside the render loop (≈ 30 ms), so changes never click.
final class LightTone {
    private let engine = AVAudioEngine()
    private let renderer = ToneRenderer()
    private var node: AVAudioSourceNode?

    var isRunning: Bool { engine.isRunning }

    /// Starts (or restarts, after another audio user stopped the engine) the tone, silent at first.
    func start() throws {
        if node == nil {
            let sampleRate = engine.outputNode.outputFormat(forBus: 0).sampleRate
            let rate = sampleRate > 0 ? sampleRate : 48_000
            guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { return }
            renderer.sampleRate = rate
            let node = Self.makeNode(renderer: renderer, format: format)
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            self.node = node
        }
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
    }

    func stop() {
        renderer.set(frequency: renderer.frequency, gain: 0)
        engine.stop()
        if let node {
            engine.detach(node)
            self.node = nil
        }
    }

    func set(frequency: Double, gain: Double) {
        renderer.set(frequency: frequency, gain: gain)
    }

    /// Built outside the main actor: the render block runs on the audio thread.
    nonisolated private static func makeNode(renderer: ToneRenderer, format: AVAudioFormat) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList in
            renderer.render(frameCount: Int(frameCount), into: audioBufferList)
            return noErr
        }
    }

    /// Brightness where the camera points (EV at ISO 100; nil without exposure data) → pitch.
    /// EV 0 or less → 160 Hz, EV 14 or more → 2,000 Hz, exponential in between (equal steps of
    /// light sound like equal musical steps). Without exposure data the picture's own luma is used.
    nonisolated static func frequency(pointEV: Double?, centreLuma: Double) -> Double {
        let position: Double = if let pointEV {
            min(max(pointEV / 14, 0), 1)
        } else {
            min(max(centreLuma, 0), 1)
        }
        return 160 * pow(2000.0 / 160.0, position)
    }
}

/// The tone's sample generator. The pitch and volume targets are atomics written by the main actor;
/// the phase and the current values belong to the audio thread alone.
nonisolated final class ToneRenderer: @unchecked Sendable {
    private let targetFrequency = Atomic<UInt64>(440.0.bitPattern)
    private let targetGain = Atomic<UInt64>(0.0.bitPattern)
    // Audio thread only (and `sampleRate`, set once before the node starts).
    var sampleRate = 48_000.0
    private var phase = 0.0
    private var currentFrequency = 440.0
    private var currentGain = 0.0

    var frequency: Double { Double(bitPattern: targetFrequency.load(ordering: .relaxed)) }

    func set(frequency: Double, gain: Double) {
        targetFrequency.store(frequency.bitPattern, ordering: .relaxed)
        targetGain.store(gain.bitPattern, ordering: .relaxed)
    }

    func render(frameCount: Int, into list: UnsafeMutablePointer<AudioBufferList>) {
        let frequency = Double(bitPattern: targetFrequency.load(ordering: .relaxed))
        let gain = Double(bitPattern: targetGain.load(ordering: .relaxed))
        let glide = 1 - exp(-1 / (0.03 * sampleRate)) // ≈ 30 ms
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        for frame in 0..<frameCount {
            currentFrequency += (frequency - currentFrequency) * glide
            currentGain += (gain - currentGain) * glide
            let sample = Float(sin(phase) * currentGain)
            phase += 2 * .pi * currentFrequency / sampleRate
            if phase > 2 * .pi { phase -= 2 * .pi }
            for buffer in buffers {
                buffer.mData?.assumingMemoryBound(to: Float.self)[frame] = sample
            }
        }
    }
}
