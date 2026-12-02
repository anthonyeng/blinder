import AVFoundation

/// The finder's tone: a short beep placed in 3D with AVAudioEngine's `AVAudioEnvironmentNode`
/// (HRTF on headphones; `.auto` lets iOS pick the best rendering for the speaker too), repeated
/// faster as the thing gets closer, and a fifth higher when it is straight ahead (a cue that also
/// works on the phone's own speaker, whose two speakers are top and bottom in portrait).
///
/// The source sits on a 1 m sphere around the listener at the thing's bearing; with head-tracking
/// AirPods the bearing is turned by how far the head has turned relative to the phone
/// (`HeadTracker`), so the sound stays where the thing is.
final class SpatialTone {
    private let engine = AVAudioEngine()
    private let environment = AVAudioEnvironmentNode()
    private let player = AVAudioPlayerNode()
    private let format: AVAudioFormat
    private let beep: AVAudioPCMBuffer?
    private let centredBeep: AVAudioPCMBuffer?
    private var loop: Task<Void, Never>?

    /// Where the tone is (nil: silent) and how often it beeps.
    private var target: FinderSighting?
    /// Degrees the head has turned to the left of the phone (0 without head tracking).
    var headTurn: Double = 0 {
        didSet { place() }
    }

    /// A warning, a question or an answer is being said: no beeps meanwhile.
    var isPaused = false
    private(set) var isRunning = false
    /// A beep was played in the last moment (sound awareness ignores its own speaker's beeps).
    private(set) var lastBeepAt = -Double.infinity

    init() {
        format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1) ?? AVAudioFormat()
        beep = Self.makeBeep(frequency: 660, format: format)
        centredBeep = Self.makeBeep(frequency: 990, format: format)
        engine.attach(environment)
        engine.attach(player)
        engine.connect(player, to: environment, format: format)
        engine.connect(environment, to: engine.mainMixerNode, format: nil)
        player.renderingAlgorithm = .auto
        player.sourceMode = .pointSource
        environment.outputType = .auto
        environment.listenerPosition = AVAudio3DPoint(x: 0, y: 0, z: 0)
        // Same loudness at every bearing: the source never moves off its 1 m sphere.
        environment.distanceAttenuationParameters.referenceDistance = 1
        environment.reverbParameters.enable = false
    }

    func start() throws {
        guard !isRunning else { return }
        engine.prepare()
        try engine.start()
        player.play()
        isRunning = true
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let interval = self.beepOnce()
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        target = nil
        guard isRunning else { return }
        player.stop()
        engine.stop()
        isRunning = false
    }

    /// The thing's bearing and nearness now; nil = not in view (silent).
    func show(_ sighting: FinderSighting?) {
        target = sighting
        place()
    }

    /// Plays one beep when there is something to point at; returns the wait until the next one.
    private func beepOnce() -> Double {
        guard let target, !isPaused else { return 0.1 }
        if !engine.isRunning {
            try? engine.start() // a route change stopped it
            player.play()
        }
        if let buffer = target.centred ? centredBeep : beep {
            player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
            lastBeepAt = ProcessInfo.processInfo.systemUptime
        }
        return FinderGeometry.beepInterval(nearness: target.nearness)
    }

    private func place() {
        guard let target else { return }
        let point = FinderGeometry.position(azimuth: target.azimuth + headTurn, elevation: target.elevation)
        player.position = AVAudio3DPoint(x: Float(point.x), y: Float(point.y), z: Float(point.z))
    }

    /// 70 ms of a sine with 8 ms fades (no clicks).
    private static func makeBeep(frequency: Double, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let rate = format.sampleRate
        let count = AVAudioFrameCount(rate * 0.07)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
              let channel = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = count
        let fade = rate * 0.008
        for index in 0..<Int(count) {
            let time = Double(index)
            let envelope = min(1, time / fade, (Double(count) - time) / fade)
            channel[index] = Float(0.6 * envelope * sin(2 * .pi * frequency * time / rate))
        }
        return buffer
    }
}
