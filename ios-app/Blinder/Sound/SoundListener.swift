import AVFoundation
import SoundAnalysis

/// The microphone → Apple's sound classifier, on the phone (SoundAnalysis, `.version1`).
///
/// Its own AVAudioEngine taps the input in the app's audio session (play-and-record, set up by
/// AppModel). Buffers are analysed on a serial queue and dropped: no audio is kept or sent. Each
/// result (one `SoundWindow`, about every 0.75 s) is delivered on the main actor.
///
/// Windows are 1.5 s long; they overlap by half when the phone is cool and not at all when it is
/// hot (`overlapping`), which halves the work (the heat ladder, docs/STREAMING.md).
final class SoundListener {
    nonisolated static let windowSeconds = 1.5

    /// Each analysis window, on the main actor.
    var onWindow: ((SoundWindow) -> Void)?
    private(set) var isRunning = false
    private(set) var overlapping = true

    private var engine: AVAudioEngine?
    private var analysis: SoundAnalysisBox?
    private var configurationObserver: (any NSObjectProtocol)?

    /// Starts listening. Throws when the microphone or the classifier is not available.
    func start(overlapping: Bool) throws {
        guard !isRunning else { return }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw SpeechInputError.audioFormatUnavailable }
        let box = try SoundAnalysisBox(format: format, overlap: overlapping ? 0.5 : 0) { [weak self] window in
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                self.onWindow?(window)
            }
        }
        // Core Audio's real-time thread calls this: @Sendable, so it is not taken for main-actor code.
        input.installTap(onBus: 0, bufferSize: 8192, format: format) { @Sendable buffer, _ in
            box.analyze(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        // A new route (AirPods in or out) or a session change stops the engine: let it go, and the
        // owner's next check starts a fresh one with the new format.
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
        self.engine = engine
        analysis = box
        self.overlapping = overlapping
        isRunning = true
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
        configurationObserver = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        analysis?.finish()
        analysis = nil
    }

    /// The classifier's class names (for the tests and the logs); nil when it can't be created.
    nonisolated static func knownClassifications() -> [String]? {
        try? SNClassifySoundRequest(classifierIdentifier: .version1).knownClassifications
    }
}

/// The stream analyzer and its queue. `SNAudioStreamAnalyzer` is not thread-safe: it is only ever
/// touched on `queue`, one buffer after another — the invariant behind `@unchecked Sendable`.
nonisolated private final class SoundAnalysisBox: NSObject, SNResultsObserving, @unchecked Sendable {
    private let queue = DispatchQueue(label: "edu.blinder.sound", qos: .utility)
    private let analyzer: SNAudioStreamAnalyzer
    private var framePosition: AVAudioFramePosition = 0
    private let deliver: @Sendable (SoundWindow) -> Void

    init(format: AVAudioFormat, overlap: Double, deliver: @escaping @Sendable (SoundWindow) -> Void) throws {
        analyzer = SNAudioStreamAnalyzer(format: format)
        self.deliver = deliver
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        request.windowDuration = CMTime(seconds: SoundListener.windowSeconds, preferredTimescale: 48_000)
        request.overlapFactor = overlap
        super.init()
        try analyzer.add(request, withObserver: self)
    }

    /// Called on the audio tap's thread: the buffer is handed to the queue (Apple's own sample
    /// does the same) and analysed there.
    func analyze(_ buffer: AVAudioPCMBuffer) {
        nonisolated(unsafe) let buffer = buffer
        queue.async { [self] in
            analyzer.analyze(buffer, atAudioFramePosition: framePosition)
            framePosition += AVAudioFramePosition(buffer.frameLength)
        }
    }

    func finish() {
        queue.async { [self] in
            analyzer.completeAnalysis()
        }
    }

    // MARK: SNResultsObserving

    func request(_ request: any SNRequest, didProduce result: any SNResult) {
        guard let result = result as? SNClassificationResult else { return }
        var confidences: [String: Double] = [:]
        for classification in result.classifications where classification.confidence >= 0.05 {
            confidences[classification.identifier] = classification.confidence
        }
        deliver(SoundWindow(confidences: confidences))
    }

    func request(_ request: any SNRequest, didFailWithError error: any Error) {
        Log.speech.error("Sound classifier failed: \(error.localizedDescription, privacy: .public)")
    }
}
