import Foundation
import LiveKit

/// Publishes the phone's processed camera frames to our self-hosted LiveKit server (WebRTC).
///
/// - The video track is a *buffer track*: LiveKit does not open the camera itself; it only
///   receives the frames our pipeline hands it, which already have faces blurred.
/// - Encoding is done by WebRTC, which uses the iPhone's VideoToolbox hardware H.264 encoder
///   (decision D1). One track named "camera", no simulcast.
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
    static let maxFPS = 15

    /// Connects and publishes the "camera" track. Returns the capturer the pipeline feeds.
    func connect(api: APIClient) async throws -> BufferCapturer {
        await disconnect()
        state = .connecting
        do {
            // Blinder manages the audio session itself (speech in, answers out); we publish no
            // audio, so LiveKit must not reconfigure it.
            AudioManager.shared.audioSession.isAutomaticConfigurationEnabled = false

            let grant = try await api.liveKitToken()
            let room = Room()
            try await room.connect(url: grant.url, token: grant.token, connectOptions: ConnectOptions(autoSubscribe: false))

            let track = await LocalVideoTrack.createBufferTrack(
                name: "camera",
                source: .camera,
                options: BufferCaptureOptions(dimensions: Self.dimensions, fps: Self.maxFPS)
            )
            let options = VideoPublishOptions(
                name: "camera",
                encoding: VideoEncoding(maxBitrate: 1_500_000, maxFps: Self.maxFPS),
                simulcast: false,
                preferredCodec: .h264
            )
            try await room.localParticipant.publish(videoTrack: track, options: options)

            guard let capturer = track.capturer as? BufferCapturer else {
                throw APIError.badResponse
            }
            self.room = room
            self.track = track
            state = .connected(room: grant.room)
            Log.stream.info("Publishing to LiveKit room \(grant.room, privacy: .public)")
            return capturer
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

    func disconnect() async {
        if let room {
            await room.disconnect()
        }
        room = nil
        track = nil
        state = .disconnected
    }
}
