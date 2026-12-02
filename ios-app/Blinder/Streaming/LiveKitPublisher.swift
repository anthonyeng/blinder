import Foundation
import LiveKit
import UIKit

/// Publishes the phone's processed camera frames to our self-hosted LiveKit server (WebRTC SFU),
/// which forwards them to the family's live view and to the server's ≤ 1 fps frame ingest.
/// docs/STREAMING.md explains every number below and the measurements behind them.
///
/// - The video track is a *buffer track*: LiveKit does not open the camera itself; it only
///   receives the frames our pipeline hands it, which already have faces blurred.
/// - Encoding is WebRTC's VideoToolbox hardware H.264 encoder (decision D1).
/// - One 1080x1920 layer (Full HD), 4-8 Mbps, with a bandwidth floor. Simulcast was measured and
///   dropped: WebRTC only turns a layer on once its bandwidth estimate covers it, and on a still
///   scene the phone sends ~40 kbps, so the estimate sank to 0.1-1 Mbps (Wi-Fi power save made the
///   uplink RTT jump to 0.5 s) and the 1080p and 720p layers stayed off: the laptop got 360p.
///   With one layer and `minBitrateBps` on the sender (WebRTC's estimator never goes below the
///   streams' minimum), 1080p always goes out, and one encoder instead of three keeps the phone
///   cooler. docs/STREAMING.md has the numbers.
/// - Under a weak network WebRTC lowers the resolution, never the frame rate, so the live view
///   stays fluid.
/// - If the connection drops (Wi-Fi blip, server restart), it reconnects on its own with a fresh
///   token and republishes the same track; the first connect also retries before giving up. With
///   "livekit+http" it then keeps retrying in the background while the frames go over HTTP.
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
    /// A token asked for while the server config was still on its way (`prefetchToken`), so the
    /// first connect does not wait for one more round trip to the server.
    private var prefetched: (task: Task<LiveKitTokenResponse, any Error>, at: ContinuousClock.Instant)?
    /// A prefetched token older than this is not used (a fresh one is asked for instead).
    nonisolated static let prefetchedTokenMaxAge: Duration = .seconds(60)
    /// Called with the room's name when a background retry connected ("livekit+http" uses it to
    /// say "Live" once LiveKit got through after a failed first connect).
    var onConnected: ((String) -> Void)?

    /// The frame size we publish: the pipeline delivers portrait 1080x1920 frames (Full HD).
    static let dimensions = Dimensions(width: 1080, height: 1920)
    static let maxFPS = 30
    /// 1080p at 30 fps with hardware H.264: up to 8 Mbps when the scene moves.
    static let maxBitrate = 8_000_000
    /// The floor: at 2 Mbps the encoder settled around 3.5 Mbps and the family saw a soft picture
    /// (12-01, measured in the browser: 1080x1920, 30 fps); 4 Mbps keeps fine detail, and the LAN
    /// carries it easily (estimates of 6-9 Mbps whenever the phone actually sends).
    static let minBitrate = 4_000_000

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

    /// Asks the server for a LiveKit token now, in parallel with GET /api/config, for the first
    /// connect. In lite mode the server answers 409 and the token is simply not used.
    func prefetchToken(api: APIClient) {
        prefetched?.task.cancel()
        prefetched = (Task { try await api.liveKitToken() }, ContinuousClock.now)
    }

    /// The prefetched token (once, while fresh), else a new one.
    private func token(api: APIClient) async throws -> LiveKitTokenResponse {
        if let prefetched {
            self.prefetched = nil
            if Self.usesPrefetchedToken(fetchedAt: prefetched.at, now: .now),
               let grant = try? await prefetched.task.value {
                return grant
            }
        }
        return try await api.liveKitToken()
    }

    /// A prefetched token is used only while it is younger than `prefetchedTokenMaxAge`.
    nonisolated static func usesPrefetchedToken(fetchedAt: ContinuousClock.Instant, now: ContinuousClock.Instant) -> Bool {
        now - fetchedAt <= prefetchedTokenMaxAge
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

        let grant = try await token(api: api)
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
                simulcast: false,
                preferredCodec: .h264,
                degradationPreference: .maintainFramerate
            )
            try await room.localParticipant.publish(videoTrack: track, options: options)
            Self.setBitrateFloor(on: track, bps: Self.minBitrate)
        } catch {
            await room.disconnect()
            throw error
        }
        self.room = room
        roomName = grant.room
        state = .connected(room: grant.room)
        // Like a video call: no auto-lock while live. Auto-lock sent the app to the background
        // after the phone's Auto-Lock delay, which stops the camera and the stream (measured:
        // the phone left the room cleanly 8-70 s after starting, with nobody touching it).
        UIApplication.shared.isIdleTimerDisabled = true
        Log.stream.info("Publishing to LiveKit room \(grant.room, privacy: .public)")
    }

    /// Sets `minBitrateBps` on the WebRTC sender's encodings. The LiveKit SDK has no option for
    /// it, so this finds the sender inside the track by reflection and uses Objective-C KVC on the
    /// WebRTC objects (`RTCRtpSender.parameters`, `RTCRtpEncodingParameters.minBitrateBps`).
    /// Best effort: if a future SDK hides the sender, the stream still works, only without floor.
    static func setBitrateFloor(on track: LocalVideoTrack, bps: Int) {
        guard let sender = findObject(in: track, classNameSuffix: "RtpSender"),
              let parameters = sender.value(forKey: "parameters") as? NSObject,
              let encodings = parameters.value(forKey: "encodings") as? [NSObject], !encodings.isEmpty
        else {
            Log.stream.error("Bitrate floor not set: WebRTC sender not found")
            return
        }
        for encoding in encodings {
            encoding.setValue(NSNumber(value: bps), forKey: "minBitrateBps")
        }
        sender.setValue(parameters, forKey: "parameters")
        let applied = (sender.value(forKey: "parameters") as? NSObject)
            .flatMap { $0.value(forKey: "encodings") as? [NSObject] }?
            .compactMap { $0.value(forKey: "minBitrateBps") as? NSNumber }
        Log.stream.info("Bitrate floor \(bps, privacy: .public) bps, sender reports \(String(describing: applied), privacy: .public)")
    }

    /// Depth-first search through stored properties (Mirror) for an Objective-C object whose class
    /// name ends with `classNameSuffix`.
    private static func findObject(in root: Any, classNameSuffix: String) -> NSObject? {
        var seen = Set<ObjectIdentifier>()
        func search(_ value: Any, depth: Int) -> NSObject? {
            guard depth < 10 else { return nil }
            if let object = value as? NSObject, NSStringFromClass(type(of: object)).hasSuffix(classNameSuffix) {
                return object
            }
            var mirror: Mirror? = Mirror(reflecting: value)
            if mirror?.displayStyle == .class {
                let id = ObjectIdentifier(value as AnyObject)
                guard seen.insert(id).inserted else { return nil }
            }
            while let current = mirror {
                for child in current.children {
                    if let found = search(child.value, depth: depth + 1) { return found }
                }
                mirror = current.superclassMirror
            }
            return nil
        }
        return search(root, depth: 0)
    }

    /// The room went away without us asking (the SDK's own quick reconnects gave up, or the
    /// server restarted): connect again with a fresh token, backing off up to 5 s between tries,
    /// until it works or the stream is stopped.
    private func connectionLost(_ lostRoom: ObjectIdentifier, reason: String) {
        // Only the room we publish in: a room we closed ourselves reports its end too.
        guard let current = room, ObjectIdentifier(current) == lostRoom, reconnectTask == nil, let api else { return }
        Log.stream.error("LiveKit connection lost (\(reason, privacy: .public)), reconnecting")
        room = nil
        retry(api: api, firstDelay: 0.25)
    }

    /// "livekit+http": the first `connect` gave up while the frames go over HTTP anyway, so keep
    /// trying in the background, the same way as after a lost connection (a fresh token each try),
    /// until it works or the stream is stopped. The prepared track keeps receiving frames meanwhile.
    /// `firstDelay` 0: the first try at once ("livekit+http" now connects in the background from the
    /// start, while the uploads already run).
    func keepConnecting(api: APIClient, firstDelay: Double = 2) {
        guard track != nil, room == nil, reconnectTask == nil else { return }
        self.api = api
        retry(api: api, firstDelay: firstDelay)
    }

    private func retry(api: APIClient, firstDelay: Double) {
        state = .reconnecting
        reconnectTask = Task { [weak self] in
            var delay = firstDelay
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(delay))
                guard let self, !Task.isCancelled else { return }
                do {
                    try await self.connectOnce(api: api)
                    guard !Task.isCancelled else { // stopped while connecting: leave, publish for nobody
                        await self.disconnectRoom()
                        if self.track == nil { UIApplication.shared.isIdleTimerDisabled = false }
                        return
                    }
                    self.reconnectTask = nil
                    if case let .connected(room) = self.state { self.onConnected?(room) }
                    return
                } catch {
                    Log.stream.error("LiveKit reconnect failed: \(error.localizedDescription, privacy: .public)")
                    delay = min(max(delay * 2, 0.5), 5)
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
           let data = try? JSONEncoder.api.encode(packet) {
            try? await room.localParticipant.publish(data: data, options: DataPublishOptions(topic: "stream", reliable: false))
        }
    }

    /// Sends one item-detection packet on topic "detections" (lossy, at most 5 per second).
    func send(_ detections: DetectionPacket) async {
        guard let room, case .connected = state, let data = try? detections.json() else { return }
        try? await room.localParticipant.publish(data: data, options: DataPublishOptions(topic: "detections", reliable: false))
    }

    func disconnect() async {
        UIApplication.shared.isIdleTimerDisabled = false
        reconnectTask?.cancel()
        reconnectTask = nil
        prefetched?.task.cancel()
        prefetched = nil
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
