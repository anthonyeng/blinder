import XCTest
@testable import Blinder

/// `stream` in GET /api/config (docs/API.md, "`stream`, what the phone does with its camera") and
/// what each mode turns on: "livekit" (video), "http" (kept frames), "livekit+http" (both, Render +
/// LiveKit Cloud).
final class StreamModeTests: XCTestCase {
    private func config(_ json: String) throws -> ServerConfig {
        try JSONDecoder.api.decode(ServerConfig.self, from: Data(json.utf8))
    }

    private func config(stream: String, maxKeptFps: Double = 1.0) throws -> ServerConfig {
        try config("""
        {"mode": "cloud", "stream": "\(stream)", "livekit_url": "wss://demo.livekit.cloud", "room": "person-1",
         "languages": ["en", "fr", "ar"], "retention_seconds": 600, "max_kept_fps": \(maxKeptFps),
         "tts": "device", "door_alerts": true, "confidence_threshold": 0.20}
        """)
    }

    func testTheContractsCloudConfigsDecode() throws {
        // The two examples in docs/API.md, word for word (placeholders filled in).
        let withCloud = try config("""
        {"mode": "cloud", "stream": "livekit+http", "livekit_url": "wss://blinder.livekit.cloud",
         "room": "person-42", "languages": ["en", "fr", "ar"], "retention_seconds": 600,
         "max_kept_fps": 1.0, "tts": "device", "door_alerts": true, "confidence_threshold": 0.20}
        """)
        XCTAssertEqual(withCloud.stream, .livekitAndHTTP)
        XCTAssertEqual(withCloud.livekitUrl, "wss://blinder.livekit.cloud")
        XCTAssertEqual(withCloud.room, "person-42")
        let withoutCloud = try config("""
        {"mode": "cloud", "stream": "http", "livekit_url": "ws://100.64.0.1:7880",
         "room": "person-42", "languages": ["en", "fr", "ar"], "retention_seconds": 600,
         "max_kept_fps": 1.0, "tts": "device", "door_alerts": true, "confidence_threshold": 0.20}
        """)
        XCTAssertEqual(withoutCloud.stream, .http)
    }

    func testEveryStreamValueParses() throws {
        XCTAssertEqual(try config(stream: "livekit").stream, .livekit)
        XCTAssertEqual(try config(stream: "http").stream, .http)
        XCTAssertEqual(try config(stream: "livekit+http").stream, .livekitAndHTTP)
        XCTAssertEqual(ServerConfig.StreamMode.livekitAndHTTP.rawValue, "livekit+http")
    }

    func testAnUnknownStreamValueIsTreatedAsHTTP() throws {
        // The contract: "a phone that does not know a value should treat it as http", and the rest
        // of the config must still be read (it used to fail as a whole).
        let future = try config(stream: "webrtc+quic", maxKeptFps: 0.5)
        XCTAssertEqual(future.stream, .http)
        XCTAssertEqual(future.maxKeptFps, 0.5)
    }

    func testStreamValuesRoundTrip() throws {
        for mode in [ServerConfig.StreamMode.livekit, .http, .livekitAndHTTP] {
            let data = try JSONEncoder().encode(mode)
            XCTAssertEqual(try JSONDecoder().decode(ServerConfig.StreamMode.self, from: data), mode)
        }
    }

    func testLiveKitPlusHTTPRunsBothPathsAtTheServersRate() throws {
        let plan = StreamPlan(config: try config(stream: "livekit+http", maxKeptFps: 0.5))
        XCTAssertTrue(plan.liveKit, "the live video for the website")
        XCTAssertEqual(plan.uploadInterval, 2, "the kept frames, one every 2 s (max_kept_fps 0.5)")
        XCTAssertTrue(plan.retriesLiveKit)
    }

    func testLiveKitPlusHTTPKeepsUploadingWhenLiveKitFails() throws {
        let plan = StreamPlan(config: try config(stream: "livekit+http", maxKeptFps: 0.5))
        let after = plan.afterLiveKitFailed()
        XCTAssertEqual(after.uploadInterval, 2, "questions still work without the live view")
        XCTAssertTrue(after.liveKit, "the track keeps its frames for the retry")
        XCTAssertTrue(after.retriesLiveKit, "LiveKit keeps retrying in the background")
    }

    func testLiveKitAndHTTPBehaveAsBefore() throws {
        let video = StreamPlan(config: try config(stream: "livekit", maxKeptFps: 0.5))
        XCTAssertTrue(video.liveKit)
        XCTAssertNil(video.uploadInterval, "full mode: the server's ingest reads the video")
        XCTAssertFalse(video.retriesLiveKit)
        let fallback = video.afterLiveKitFailed()
        XCTAssertFalse(fallback.liveKit, "LiveKit down: the session moves to uploads, as before")
        XCTAssertEqual(fallback.uploadInterval, 2)
        XCTAssertFalse(fallback.retriesLiveKit)

        let lite = StreamPlan(config: try config(stream: "http"))
        XCTAssertFalse(lite.liveKit, "no live video in lite mode")
        XCTAssertEqual(lite.uploadInterval, 1)
        XCTAssertFalse(lite.retriesLiveKit)
    }

    func testNoConfigTriesLiveKitFirstAsBefore() {
        let plan = StreamPlan(config: nil)
        XCTAssertTrue(plan.liveKit)
        XCTAssertNil(plan.uploadInterval)
        XCTAssertEqual(plan.afterLiveKitFailed().uploadInterval, 1)
    }
}
