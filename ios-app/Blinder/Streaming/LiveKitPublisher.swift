import Foundation
import LiveKit

/// Publishes the phone's processed camera frames to our self-hosted LiveKit server (WebRTC).
///
/// - The video track is a *buffer track*: LiveKit does not open the camera itself; it only
///   receives the frames our pipeline hands it, which already have faces blurred.
/// - Encoding is done by WebRTC, which uses the iPhone's VideoToolbox hardware H.264 encoder
///   (decision D1). One track named "camera", no simulcast: 720x1280 at a steady 30 fps.
///   Under a weak network WebRTC lowers the resolution, never the frame rate, so the live view
///   stays fluid.
/// - About once per second a small JSON packet on topic "stats" tells the server and the
///   dashboard how the phone-side filter is doing.
final class LiveKitPublisher {
    enum State: Equatable {
        case disconnected
        case connecting
        case connected(room: String)
        case failed(String)
    }

    private(set) var state: State = .disconnected
    private var room: Room?
    private var track: LocalVideoTrack?

    /// The frame size we publish: the pipeline delivers portrait 720x1280 frames.
    static let dimensions = Dimensions(width: 720, height: 1280)
    static let maxFPS = 30
    /// 720p at 30 fps: enough for a sharp picture on the Wi-Fi without queueing.
    static let maxBitrate = 2_500_000

    /// Makes the "camera" track and returns the capturer the pipeline feeds. Call this before the
    /// camera starts: LiveKit's publish waits for the first frame (to learn its size), so frames
    /// must already be flowing into this capturer when `connect` publishes the track. Publishing
    /// first and starting the camera afterwards made every publish time out after 10 s.
    func prepareTrack() async -> BufferCapturer? {
        let track = await LocalVideoTrack.createBufferTrack(
            name: "camera",
            source: .camera,
            options: BufferCaptureOptions(dimensions: Self.dimensions, fps: Self.maxFPS)
        )
        self.track = track
        return track.capturer as? BufferCapturer
    }

    /// Connects and publishes the prepared "camera" track (the camera must already be running).
    func connect(api: APIClient) async throws {
        await disconnectRoom()
        guard let track else { throw APIError.badResponse }
        state = .connecting
        do {
            // Blinder manages the audio session itself (speech in, answers out); we publish no
            // audio, so LiveKit must not reconfigure it.
            AudioManager.shared.audioSession.isAutomaticConfigurationEnabled = false

            let grant = try await api.liveKitToken()
            let room = Room()
            try await room.connect(url: grant.url, token: grant.token, connectOptions: ConnectOptions(autoSubscribe: false))
            let options = VideoPublishOptions(
                name: "camera",
                encoding: VideoEncoding(maxBitrate: Self.maxBitrate, maxFps: Self.maxFPS),
                simulcast: false,
                preferredCodec: .h264,
                degradationPreference: .maintainFramerate
            )
            try await room.localParticipant.publish(videoTrack: track, options: options)
            self.room = room
            state = .connected(room: grant.room)
            Log.stream.info("Publishing to LiveKit room \(grant.room, privacy: .public)")
        } catch {
            state = .failed(error.localizedDescription)
            throw error
        }
    }

    /// Sends one `stats` packet (lossy: a missed packet is replaced a second later).
    func send(_ stats: StreamStatsPacket) async {
        guard let room, case .connected = state, let data = try? JSONEncoder.api.encode(stats) else { return }
        try? await room.localParticipant.publish(data: data, options: DataPublishOptions(topic: "stats", reliable: false))
    }

    /// Sends one item-detection packet on topic "detections" (lossy, at most 5 per second).
    func send(_ detections: DetectionPacket) async {
        guard let room, case .connected = state, let data = try? detections.json() else { return }
        try? await room.localParticipant.publish(data: data, options: DataPublishOptions(topic: "detections", reliable: false))
    }

    func disconnect() async {
        await disconnectRoom()
        track = nil
    }

    private func disconnectRoom() async {
        if let room {
            await room.disconnect()
        }
        room = nil
        state = .disconnected
    }
}
