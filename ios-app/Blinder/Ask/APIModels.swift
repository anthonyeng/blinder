import Foundation

// Swift mirrors of the JSON shapes in docs/API.md. Field names are converted from
// snake_case automatically (see APIClient.decoder / encoder).

/// GET /api/config
nonisolated struct ServerConfig: Codable, Sendable, Equatable {
    /// What the phone does with its camera (docs/API.md, "`stream`, what the phone does with its camera").
    enum StreamMode: String, Codable, Sendable {
        /// Live video to LiveKit; the server's ingest reads the video (full mode).
        case livekit
        /// Kept frames to POST /api/frames only, no live video (lite mode, cloud mode without LiveKit Cloud).
        case http
        /// Both at once, independently (cloud mode with LiveKit Cloud): the live video for the website
        /// AND the kept frames, because the cloud server cannot read the video.
        case livekitAndHTTP = "livekit+http"

        /// The contract: a phone that does not know a value treats it as "http" (instead of failing
        /// to read the whole config).
        init(from decoder: any Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .http
        }

        /// Publishes the camera (and the stats + detections packets) to LiveKit.
        var publishesVideo: Bool { self != .http }
        /// Uploads the kept frames to POST /api/frames.
        var uploadsFrames: Bool { self != .livekit }
    }

    enum TTSMode: String, Codable, Sendable {
        case elevenlabs
        case device
    }

    var mode: String
    var stream: StreamMode
    var livekitUrl: String?
    var room: String?
    var languages: [String]
    var retentionSeconds: Int
    var maxKeptFps: Double
    var tts: TTSMode
    var doorAlerts: Bool
}

/// The signed-in person's account (GET /api/account, and part of every sign-in answer).
nonisolated struct Account: Codable, Sendable, Equatable {
    var id: String
    /// Nil when Apple hides the email; may be a private relay address.
    var email: String?
    var name: String?
    /// The ways this account can sign in: "apple", "password".
    var signIn: [String]
    /// Reserved for payments (added later); "free" for everyone now.
    var plan: String
    var createdAt: String?
}

/// POST /api/account/signup
nonisolated struct SignUpRequest: Codable, Sendable, Equatable {
    var email: String
    var password: String
    var name: String?
    var deviceName: String
}

/// POST /api/account/signin
nonisolated struct SignInRequest: Codable, Sendable, Equatable {
    var email: String
    var password: String
    var deviceName: String
}

/// POST /api/account/apple — `nonce` is the RAW nonce; Apple got its SHA-256.
nonisolated struct AppleSignInRequest: Codable, Sendable, Equatable {
    var identityToken: String
    var nonce: String
    var name: String?
    var deviceName: String
}

/// Every sign-in answers with this phone's own token (kept in the Keychain) and the account.
nonisolated struct SignInResponse: Codable, Sendable, Equatable {
    var token: String
    var account: Account
    /// Sign in with Apple only: true when this sign-in created the account.
    var created: Bool?
}

/// GET /api/vocabulary
nonisolated struct VocabularyFocus: Codable, Sendable, Equatable {
    var focus: [String]
    var updatedAt: String?
}

/// POST /api/livekit/token
nonisolated struct LiveKitTokenResponse: Codable, Sendable {
    var url: String
    var token: String
    var room: String
    var identity: String
}

/// POST /api/ask (request body; the response is an NDJSON stream of `AskEvent`)
nonisolated struct AskRequest: Codable, Sendable {
    var question: String
    var language: String?
    var sessionId: String?
    var audio: Bool
}

/// POST /api/questions/{id}/client-timing
nonisolated struct ClientTiming: Codable, Sendable, Equatable {
    var speechEndToFirstAudioMs: Int?
    var requestToFirstAudioMs: Int?
    var sttMs: Int?
}

/// POST /api/alerts
nonisolated struct AlertRequest: Codable, Sendable {
    var kind: String
    var confidence: Double
    /// Normalized [x1, y1, x2, y2], origin top-left.
    var box: [Double]
    var at: String
}

nonisolated struct AlertResponse: Codable, Sendable {
    var id: String
}

/// POST /api/frames (multipart) response
nonisolated struct FrameUploadResponse: Codable, Sendable {
    var accepted: Bool
    var kept: Bool?
    var frameId: String?
}

/// POST /api/stt (multipart) response
nonisolated struct STTResponse: Codable, Sendable {
    var text: String
    var language: String?
}

/// The `stats` data packet published on LiveKit about once per second.
nonisolated struct StreamStatsPacket: Codable, Sendable, Equatable {
    var t: Int64
    var cameraFps: Double
    var sentFps: Double
    var droppedBlurry: Int
    var droppedRepeat: Int
    var facesBlurred: Int
    var avgSharpness: Double
    var avgBrightness: Double
    var enhanced: Int
    var thermal: String
}

/// ISO 8601 with milliseconds, UTC ("2026-10-21T14:03:07.123Z") — the format every
/// timestamp in the API uses.
nonisolated enum APITime {
    static func string(from date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
}
