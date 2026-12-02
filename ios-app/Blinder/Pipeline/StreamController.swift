import AVFoundation
import Foundation
import LiveKit
import Observation

/// Starts and stops the camera → pipeline → server path, and reacts to what the pipeline
/// reports (stats, door alerts, frames to upload in lite mode).
@Observable
final class StreamController {
    enum Transport: Equatable {
        case liveKit(room: String)
        case httpUpload
    }

    enum State: Equatable {
        case stopped
        case starting
        case running(Transport)
        case failed(String)
    }

    private(set) var state: State = .stopped
    private(set) var lastStats: StreamStatsPacket?
    private(set) var gpuAPI = ""
    private(set) var doorDetectionActive = false
    private(set) var lastRecording: URL?
    /// The latest item detection (drawn on the camera card); nil when not streaming.
    private(set) var detections: DetectionResult?
    /// "YOLO 4.9/s · MobileCLIP 2.1/s · 31 ms", for Settings → Status.
    private(set) var itemDetectionStatus = ""

    @ObservationIgnored let pipeline = FramePipeline()
    @ObservationIgnored private let camera = CameraController()
    @ObservationIgnored private let publisher = LiveKitPublisher()
    /// Receives camera frames for the pipeline. Owned here so it lives as long as the stream.
    @ObservationIgnored private lazy var frameReceiver = FrameDelegate(pipeline: pipeline)
    @ObservationIgnored private var uploadInFlight = false
    /// YOLO + MobileCLIP (Detection/); its focus list comes from GET /api/vocabulary.
    @ObservationIgnored private let itemDetector = ItemDetector()
    @ObservationIgnored private var focusTask: Task<Void, Never>?
    @ObservationIgnored private var detectionLog: [DetectionTiming] = []
    @ObservationIgnored private var lastStatusUpdate = ContinuousClock.now
    @ObservationIgnored private var api: APIClient?

    /// One id per app launch, sent with frames and questions.
    let sessionID = "s-" + UUID().uuidString.prefix(8).lowercased()

    /// Called on the main actor when a door passes the alert policy.
    @ObservationIgnored var onDoorAlert: ((DoorAlert) -> Void)?
    /// Called on the main actor with every detection result (Safety/DangerMonitor: vehicles, stairs).
    @ObservationIgnored var onDetections: ((DetectionResult) -> Void)?
    /// Called on the main actor when the camera lens has looked smudged for a while.
    @ObservationIgnored var onLensDirty: (() -> Void)?
    /// Depth (Depth/): a head-height or step-down warning; `lastDepth` keeps the latest distances.
    @ObservationIgnored var onDepthWarning: ((DepthWarning) -> Void)?
    @ObservationIgnored private(set) var lastDepth: DepthReading?
    /// "2.1/s · 48 ms" while depth runs, for Settings → On-phone vision.
    private(set) var depthStatus = ""
    @ObservationIgnored private var depthLog: [(at: ContinuousClock.Instant, ms: Double)] = []
    @ObservationIgnored private var lensCheck = LensCheckPolicy()

    var isRunning: Bool {
        if case .running = state { return true }
        return false
    }

    /// The camera's capture session, for the preview on the main screen. The preview stays on
    /// this phone; what leaves it is the pipeline's output, with faces already blurred.
    var previewSession: AVCaptureSession { camera.previewSession }

    func start(api: APIClient, config: ServerConfig?, doorWarnings: Bool, recordWalks: Bool, language: AppLanguage) async {
        guard state != .starting, !isRunning else { return }
        self.api = api
        state = .starting

        // 1. The LiveKit track first (unless the server runs in lite mode): its frames must
        //    already be flowing when it is published, see LiveKitPublisher.prepareTrack().
        let plan = StreamPlan(config: config)
        let doorAlerts = doorWarnings && (config?.doorAlerts ?? true)
        let capturer = plan.liveKit ? await publisher.prepareTrack() : nil
        publisher.onConnected = { [weak self] room in self?.liveKitConnected(room: room) }
        let callbacks = makeCallbacks()
        await pipeline.configure(
            capturer: capturer,
            uploadInterval: plan.uploadInterval,
            doorWarnings: doorAlerts,
            callbacks: callbacks
        )
        await pipeline.setItemDetection(itemDetector, language: language)
        _ = await pipeline.setRecording(recordWalks)
        gpuAPI = await pipeline.gpuAPIName
        doorDetectionActive = await pipeline.doorDetectionAvailable

        // 2. The camera: the preview shows at once and frames start flowing.
        do {
            #if DEBUG
            // The watch end-to-end test: the simulator has no camera (App/UITestHooks.swift).
            if !UITestHooks.fakeCamera {
                try await camera.start(delegate: frameReceiver, frameQueue: pipeline.queue)
            }
            #else
            try await camera.start(delegate: frameReceiver, frameQueue: pipeline.queue)
            #endif
        } catch {
            state = .failed(error.localizedDescription)
            await publisher.disconnect()
            return
        }

        // 3. Publish while frames flow. If LiveKit is unreachable, fall back to HTTP uploads so
        //    the demo still works end to end.
        var transport = Transport.httpUpload
        if plan.liveKit {
            do {
                try await publisher.connect(api: api)
                if case let .connected(room) = publisher.state {
                    transport = .liveKit(room: room)
                }
            } catch {
                let fallback = plan.afterLiveKitFailed()
                if fallback.retriesLiveKit {
                    // "livekit+http": the uploads already carry the questions; the video track keeps
                    // its frames and LiveKit keeps retrying until it connects (then "Live").
                    Log.stream.error("LiveKit unavailable, frames still upload; retrying: \(error.localizedDescription, privacy: .public)")
                    publisher.keepConnecting(api: api)
                } else {
                    Log.stream.error("LiveKit unavailable, using HTTP uploads: \(error.localizedDescription, privacy: .public)")
                    await pipeline.configure(
                        capturer: nil, uploadInterval: fallback.uploadInterval, doorWarnings: doorAlerts, callbacks: callbacks
                    )
                }
            }
        }
        state = .running(transport)
        startFocusUpdates(api: api)
    }

    #if DEBUG
    /// Screenshots in the simulator (no camera there): pretend to stream, with fixed detections.
    func showDemo(state: State, detections: DetectionResult?) {
        self.state = state
        self.detections = detections
        doorDetectionActive = true // the model is bundled; only the camera is missing here
    }
    #endif

    func stop() async {
        focusTask?.cancel()
        focusTask = nil
        await camera.stop()
        detections = nil
        lastDepth = nil
        depthStatus = ""
        depthLog.removeAll()
        detectionLog.removeAll()
        itemDetectionStatus = ""
        if let url = await pipeline.setRecording(false) {
            lastRecording = url
        }
        await publisher.disconnect()
        state = .stopped
    }

    /// The language of the item names in the detection packets.
    func setLanguage(_ language: AppLanguage) async {
        await pipeline.setItemLanguage(language)
    }

    /// Every 10 s while streaming: the items MobileCLIP should look for (Claude's focus for this
    /// account, else the server's default), or the bundled default focus when the server
    /// cannot be reached.
    private func startFocusUpdates(api: APIClient) {
        focusTask?.cancel()
        let detector = itemDetector
        focusTask = Task {
            while !Task.isCancelled {
                let server = try? await api.vocabulary()
                await detector.setFocus(Vocabulary.bundled.focus(fromServer: server?.focus))
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    /// Test mode switched on or off while streaming.
    func setRecording(_ enabled: Bool) async {
        if let url = await pipeline.setRecording(enabled) {
            lastRecording = url
        }
    }

    // MARK: - Pipeline callbacks (they arrive on the pipeline queue → hop to the main actor)

    private func makeCallbacks() -> PipelineCallbacks {
        PipelineCallbacks(
            onStats: { [weak self] packet in
                Task { @MainActor in self?.handleStats(packet) }
            },
            onUpload: { [weak self] upload in
                Task { @MainActor in self?.handleUpload(upload) }
            },
            onDoorAlert: { [weak self] alert in
                Task { @MainActor in self?.onDoorAlert?(alert) }
            },
            onDetections: { [weak self] result in
                Task { @MainActor in self?.handleDetections(result) }
            },
            onDepth: { [weak self] reading in
                Task { @MainActor in self?.handleDepth(reading) }
            }
        )
    }

    /// A detection result: draw it on the camera card and send it to the dashboard (LiveKit
    /// data, topic "detections"; nothing is sent in lite mode, which has no LiveKit).
    private func handleDetections(_ result: DetectionResult) {
        guard isRunning else { return }
        detections = result
        onDetections?(result)
        Task { await publisher.send(result.packet) }
        if let smudge = result.lensSmudge, lensCheck.record(smudge, at: Date()) {
            onLensDirty?()
        }

        let now = ContinuousClock.now
        detectionLog.append(DetectionTiming(at: now, clip: result.ranClip, ms: result.milliseconds))
        detectionLog.removeAll { now - $0.at > .seconds(5) }
        guard now - lastStatusUpdate >= .seconds(1), let first = detectionLog.first else { return }
        lastStatusUpdate = now
        let span = max(1, (now - first.at) / .seconds(1))
        let yolo = Double(detectionLog.count) / span
        let clip = Double(detectionLog.filter(\.clip).count) / span
        let ms = detectionLog.map(\.ms).reduce(0, +) / Double(detectionLog.count)
        itemDetectionStatus = String(format: "YOLO %.1f/s · MobileCLIP %.1f/s · %.0f ms", yolo, clip, ms)
    }

    private func handleDepth(_ reading: DepthReading) {
        guard isRunning else { return }
        lastDepth = reading
        reading.warnings.forEach { onDepthWarning?($0) }
        let now = ContinuousClock.now
        depthLog.append((now, reading.milliseconds))
        depthLog.removeAll { now - $0.at > .seconds(5) }
        let span = max(1, (now - (depthLog.first?.at ?? now)) / .seconds(1))
        let ms = depthLog.map(\.ms).reduce(0, +) / Double(depthLog.count)
        depthStatus = String(format: "%.1f/s · %.0f ms", Double(depthLog.count) / span, ms)
    }

    /// "livekit+http": LiveKit connected after the session started on uploads alone (see `start`).
    private func liveKitConnected(room: String) {
        guard state == .running(.httpUpload) else { return }
        state = .running(.liveKit(room: room))
    }

    private func handleStats(_ packet: StreamStatsPacket) {
        lastStats = packet
        Task { await publisher.send(packet) }
    }

    /// "http" and "livekit+http": at most one upload in flight; if the network is slow, frames are
    /// skipped. An upload error never touches the live video.
    private func handleUpload(_ upload: FrameUpload) {
        guard !uploadInFlight, let api else { return }
        uploadInFlight = true
        let sessionID = sessionID
        Task {
            defer { uploadInFlight = false }
            do {
                _ = try await api.uploadFrame(
                    jpeg: upload.jpeg, capturedAt: upload.capturedAt, sessionID: sessionID, scores: upload.scores
                )
            } catch {
                Log.network.error("Frame upload failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}

/// What the server's `stream` mode turns on (docs/API.md, /api/config), decided once per start.
/// "livekit+http" (Render + LiveKit Cloud) runs both paths, independently.
nonisolated struct StreamPlan: Equatable, Sendable {
    /// Publish the camera to LiveKit (the video track, the stats and detections packets).
    var liveKit: Bool
    /// Seconds between two kept frames sent to POST /api/frames (1 / `max_kept_fps`); nil: none.
    var uploadInterval: Double?
    /// A failed first LiveKit connect is retried in the background (the uploads go on meanwhile)
    /// instead of moving the session to uploads alone.
    var retriesLiveKit: Bool
    /// The server's upload pace, for the "livekit" fallback.
    private var keptInterval: Double

    init(config: ServerConfig?) {
        // No config (server unreachable at start): try LiveKit, as before.
        let mode = config?.stream ?? .livekit
        keptInterval = 1.0 / (config?.maxKeptFps ?? 1.0)
        liveKit = mode.publishesVideo
        uploadInterval = mode.uploadsFrames ? keptInterval : nil
        retriesLiveKit = mode == .livekitAndHTTP
    }

    /// After LiveKit could not connect: "livekit" falls back to uploads alone for this session (as
    /// before); "livekit+http" already uploads, so nothing changes and LiveKit keeps retrying.
    func afterLiveKitFailed() -> StreamPlan {
        guard !retriesLiveKit else { return self }
        var fallback = self
        fallback.liveKit = false
        fallback.uploadInterval = keptInterval
        return fallback
    }
}

/// When an item detection finished, whether MobileCLIP ran, and how long it took.
private struct DetectionTiming {
    let at: ContinuousClock.Instant
    let clip: Bool
    let ms: Double
}
