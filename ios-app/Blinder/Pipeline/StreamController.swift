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

    @ObservationIgnored let pipeline = FramePipeline()
    @ObservationIgnored private let camera = CameraController()
    @ObservationIgnored private let publisher = LiveKitPublisher()
    /// Receives camera frames for the pipeline. Owned here so it lives as long as the stream.
    @ObservationIgnored private lazy var frameReceiver = FrameDelegate(pipeline: pipeline)
    @ObservationIgnored private var uploadInFlight = false
    @ObservationIgnored private var api: APIClient?

    /// One id per app launch, sent with frames and questions.
    let sessionID = "s-" + UUID().uuidString.prefix(8).lowercased()

    /// Called on the main actor when a door passes the alert policy.
    @ObservationIgnored var onDoorAlert: ((DoorAlert) -> Void)?

    var isRunning: Bool {
        if case .running = state { return true }
        return false
    }

    /// The camera's capture session, for the preview on the main screen. The preview stays on
    /// this phone; what leaves it is the pipeline's output, with faces already blurred.
    var previewSession: AVCaptureSession { camera.previewSession }

    func start(api: APIClient, config: ServerConfig?, doorWarnings: Bool, recordWalks: Bool) async {
        guard state != .starting, !isRunning else { return }
        self.api = api
        state = .starting

        // 1. The LiveKit track first (unless the server runs in lite mode): its frames must
        //    already be flowing when it is published, see LiveKitPublisher.prepareTrack().
        let useLiveKit = config?.stream != .http
        let uploadInterval = 1.0 / (config?.maxKeptFps ?? 1.0)
        let doorAlerts = doorWarnings && (config?.doorAlerts ?? true)
        let capturer = useLiveKit ? await publisher.prepareTrack() : nil
        let callbacks = makeCallbacks()
        await pipeline.configure(
            capturer: capturer,
            uploadInterval: useLiveKit ? nil : uploadInterval,
            doorWarnings: doorAlerts,
            callbacks: callbacks
        )
        _ = await pipeline.setRecording(recordWalks)
        gpuAPI = await pipeline.gpuAPIName
        doorDetectionActive = await pipeline.doorDetectionAvailable

        // 2. The camera: the preview shows at once and frames start flowing.
        do {
            try await camera.start(delegate: frameReceiver, frameQueue: pipeline.queue)
        } catch {
            state = .failed(error.localizedDescription)
            await publisher.disconnect()
            return
        }

        // 3. Publish while frames flow. If LiveKit is unreachable, fall back to HTTP uploads so
        //    the demo still works end to end.
        var transport = Transport.httpUpload
        if useLiveKit {
            do {
                try await publisher.connect(api: api)
                if case let .connected(room) = publisher.state {
                    transport = .liveKit(room: room)
                }
            } catch {
                Log.stream.error("LiveKit unavailable, using HTTP uploads: \(error.localizedDescription, privacy: .public)")
                await pipeline.configure(
                    capturer: nil, uploadInterval: uploadInterval, doorWarnings: doorAlerts, callbacks: callbacks
                )
            }
        }
        state = .running(transport)
    }

    func stop() async {
        await camera.stop()
        if let url = await pipeline.setRecording(false) {
            lastRecording = url
        }
        await publisher.disconnect()
        state = .stopped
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
            }
        )
    }

    private func handleStats(_ packet: StreamStatsPacket) {
        lastStats = packet
        Task { await publisher.send(packet) }
    }

    /// Lite mode: at most one upload in flight; if the network is slow, frames are skipped.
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
