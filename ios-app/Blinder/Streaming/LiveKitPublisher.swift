import Foundation
import LiveKit

/// Publishes the phone's processed camera frames to our self-hosted LiveKit server (WebRTC SFU),
/// which forwards them to the family's live view and to the server's ≤ 1 fps frame ingest.
/// docs/STREAMING.md explains every number below and the measurements behind them.
///
/// - The video track is a *buffer track*: LiveKit does not open the camera itself; it only
///   receives the frames our pipeline hands it, which already have faces blurred.
/// - Encoding is WebRTC's VideoToolbox hardware H.264 encoder (decision D1).
/// - Simulcast, three layers: 1080x1920 (Full HD, up to 5.5 Mbps), 720x1280 (2 Mbps) and 360x640
///   (500 kbps). When a viewer's network can't take the full layer, the SFU switches it to a
///   smaller one instead of letting the picture freeze. Dynacast pauses a layer nobody watches,
///   so on a good network the phone encodes only the 1080p one (no extra heat).
/// - Under a weak network WebRTC lowers the resolution, never the frame rate, so the live view
///   stays fluid.
/// - If the connection drops (Wi-Fi blip, server restart), it reconnects on its own with a fresh
///   token and republishes the same track; the first connect also retries before giving up.
/// - About once per second a small JSON packet on topic "stats" tells the server and the
///   dashboard how the phone-side filter is doing, and one on topic "stream" what the encoder and
///   the uplink are doing (resolution, fps, bitrate, why quality is limited, round-trip time).
final class LiveKitPublisher {
    enum State: Equatable {
        case disconnected
        case connecting
        case connected(room: String)
        case reconnecting
        case failed(String)
    }

    private(set) var state: State = .disconnected
    private var room: Room?
    private var track: LocalVideoTrack?
    private var api: APIClient?
    private var roomName: String?
    private var reconnectTask: Task<Void, Never>?
    private lazy var watcher = RoomWatcher { [weak self] lostRoom, reason in
        self?.connectionLost(lostRoom, reason: reason)
    }
    private var uplink = UplinkStatsTracker()

    /// The frame size we publish: the pipeline delivers portrait 1080x1920 frames (Full HD).
    static let dimensions = Dimensions(width: 1080, height: 1920)
    static let maxFPS = 30
    /// 1080p at 30 fps with hardware H.264: ~5-6 Mbps holds it sharp on the home Wi-Fi.
    static let maxBitrate = 5_500_000
    /// The lower simulcast layers, used when the top one can't get through.
    static let lowerLayers = [
        VideoParameters(dimensions: Dimensions(width: 360, height: 640), encoding: VideoEncoding(maxBitrate: 500_000, maxFps: 30)),
        VideoParameters(dimensions: Dimensions(width: 720, height: 1280), encoding: VideoEncoding(maxBitrate: 2_000_000, maxFps: 30)),
    ]

    /// Makes the "camera" track and returns the capturer the pipeline feeds. Call this before the
    /// camera starts: LiveKit's publish waits for the first frame (to learn its size), so frames
    /// must already be flowing into this capturer when `connect` publishes the track. Publishing
    /// first and starting the camera afterwards made every publish time out after 10 s.
    func prepareTrack() async -> BufferCapturer? {
        let track = await LocalVideoTrack.createBufferTrack(
            name: "camera",
            source: .camera,
            options: BufferCaptureOptions(dimensions: Self.dimensions, fps: Self.maxFPS),
            // The encoder's own numbers (topic "stream"): what a viewer can't see from its side.
            reportStatistics: true
        )
        self.track = track
        uplink = UplinkStatsTracker()
        return track.capturer as? BufferCapturer
    }

    /// Connects and publishes the prepared "camera" track (the camera must already be running).
    /// Tries three times (0.5 s, 1 s apart) before giving up: one failed attempt used to send the
    /// whole session to HTTP uploads, with no live video at all.
    func connect(api: APIClient) async throws {
        reconnectTask?.cancel()
        reconnectTask = nil
        await disconnectRoom()
        guard track != nil else { throw APIError.badResponse }
        self.api = api
        state = .connecting
        var delay = 0.5
        for attempt in 1 ... 3 {
            do {
                try await connectOnce(api: api)
                return
            } catch {
                Log.stream.error("LiveKit connect attempt \(attempt) failed: \(error.localizedDescription, privacy: .public)")
                guard attempt < 3, !Task.isCancelled else {
                    state = .failed(error.localizedDescription)
                    throw error
                }
                try? await Task.sleep(for: .seconds(delay))
                delay *= 2
            }
        }
    }

    private func connectOnce(api: APIClient) async throws {
        guard let track else { throw APIError.badResponse }
        // Blinder manages the audio session itself (speech in, answers out); we publish no
        // audio, so LiveKit must not reconfigure it.
        AudioManager.shared.audioSession.isAutomaticConfigurationEnabled = false

        let grant = try await api.liveKitToken()
        let room = Room(delegate: watcher, roomOptions: RoomOptions(dynacast: true))
        do {
            try await room.connect(
                url: grant.url,
                token: grant.token,
                connectOptions: ConnectOptions(
                    autoSubscribe: false,
                    // Fail fast on a dead LAN address instead of hanging; our own loop retries.
                    reconnectAttempts: 5,
                    reconnectAttemptDelay: 0.3,
                    reconnectMaxDelay: 2,
                    socketConnectTimeoutInterval: 5
                )
            )
            let options = VideoPublishOptions(
                name: "camera",
                encoding: VideoEncoding(maxBitrate: Self.maxBitrate, maxFps: Self.maxFPS),
                simulcast: true,
                simulcastLayers: Self.lowerLayers,
                preferredCodec: .h264,
                degradationPreference: .maintainFramerate
            )
            try await room.localParticipant.publish(videoTrack: track, options: options)
        } catch {
            await room.disconnect()
            throw error
        }
        self.room = room
        roomName = grant.room
        state = .connected(room: grant.room)
        Log.stream.info("Publishing to LiveKit room \(grant.room, privacy: .public)")
    }

    /// The room went away without us asking (the SDK's own quick reconnects gave up, or the
    /// server restarted): connect again with a fresh token, backing off up to 5 s between tries,
    /// until it works or the stream is stopped.
    private func connectionLost(_ lostRoom: ObjectIdentifier, reason: String) {
        // Only the room we publish in: a room we closed ourselves reports its end too.
        guard let current = room, ObjectIdentifier(current) == lostRoom, reconnectTask == nil, let api else { return }
        Log.stream.error("LiveKit connection lost (\(reason, privacy: .public)), reconnecting")
        room = nil
        state = .reconnecting
        reconnectTask = Task { [weak self] in
            var delay = 0.25
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(delay))
                guard let self, !Task.isCancelled else { return }
                do {
                    try await self.connectOnce(api: api)
                    self.reconnectTask = nil
                    return
                } catch {
                    Log.stream.error("LiveKit reconnect failed: \(error.localizedDescription, privacy: .public)")
                    delay = min(delay * 2, 5)
                }
            }
        }
    }

    /// Sends one `stats` packet (lossy: a missed packet is replaced a second later), followed by
    /// one `stream` packet with the encoder's and the uplink's numbers.
    func send(_ stats: StreamStatsPacket) async {
        guard let room, case .connected = state, let data = try? JSONEncoder.api.encode(stats) else { return }
        try? await room.localParticipant.publish(data: data, options: DataPublishOptions(topic: "stats", reliable: false))
        if let statistics = track?.statistics,
           let packet = uplink.packet(from: statistics, wallClock: Date()),
           let data = try? JSONEncoder.api.encode(packet)
        {
            try? await room.localParticipant.publish(data: data, options: DataPublishOptions(topic: "stream", reliable: false))
        }
    }

    /// Sends one item-detection packet on topic "detections" (lossy, at most 5 per second).
    func send(_ detections: DetectionPacket) async {
        guard let room, case .connected = state, let data = try? detections.json() else { return }
        try? await room.localParticipant.publish(data: data, options: DataPublishOptions(topic: "detections", reliable: false))
    }

    func disconnect() async {
        reconnectTask?.cancel()
        reconnectTask = nil
        api = nil
        await disconnectRoom()
        track = nil
    }

    private func disconnectRoom() async {
        let room = self.room
        self.room = nil // first, so the delegate's "disconnected" is not taken for a lost connection
        if let room {
            await room.disconnect()
        }
        state = .disconnected
    }
}

/// Hears the room's connection events (LiveKit calls them on its own queues) and reports an
/// unexpected disconnect on the main actor.
nonisolated private final class RoomWatcher: RoomDelegate, Sendable {
    private let onLost: @MainActor @Sendable (ObjectIdentifier, String) -> Void

    init(onLost: @escaping @MainActor @Sendable (ObjectIdentifier, String) -> Void) {
        self.onLost = onLost
    }

    func room(_ room: Room, didDisconnectWithError error: LiveKitError?) {
        let id = ObjectIdentifier(room)
        let reason = error.map { String(describing: $0) } ?? "disconnected"
        Task { @MainActor in onLost(id, reason) }
    }
}
