import Foundation

// The phone's side of the family panel and the remote switches: the /api/device/* routes of
// .run/contracts/family-admin-contract.md (docs/API.md, "Family panel"). Every route uses this
// phone's account token, like /api/ask. JSON keys are snake_case (JSONEncoder.api).

/// POST /api/device/status → 204. `battery_level` is sent as `null` when unknown (never left out).
nonisolated struct DeviceStatus: Encodable, Sendable, Equatable {
    enum BatteryState: String, Encodable, Sendable {
        case unplugged, charging, full, unknown
    }

    enum Thermal: String, Encodable, Sendable {
        case nominal, fair, serious, critical
    }

    enum Network: String, Encodable, Sendable {
        case wifi, cellular, wired, none
    }

    /// 0...1, two decimals; nil when the phone can't tell (the simulator).
    var batteryLevel: Double?
    var batteryState: BatteryState
    /// The camera is capturing (the stream is running, over LiveKit or as lite-mode uploads).
    var cameraOn: Bool
    /// Live video is going out over LiveKit (false in lite mode, which uploads a frame a second).
    var streaming: Bool
    var thermal: Thermal
    var network: Network
    /// "1.4 (27)": CFBundleShortVersionString (CFBundleVersion).
    var appVersion: String

    private enum CodingKeys: String, CodingKey {
        case batteryLevel, batteryState, cameraOn, streaming, thermal, network, appVersion
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(batteryLevel, forKey: .batteryLevel) // null, not left out
        try container.encode(batteryState, forKey: .batteryState)
        try container.encode(cameraOn, forKey: .cameraOn)
        try container.encode(streaming, forKey: .streaming)
        try container.encode(thermal, forKey: .thermal)
        try container.encode(network, forKey: .network)
        try container.encode(appVersion, forKey: .appVersion)
    }
}

/// One fix in POST /api/device/location (`{"points": [...]}`, 1...20 points, oldest first).
nonisolated struct LocationPoint: Codable, Sendable, Hashable {
    var latitude: Double
    var longitude: Double
    var accuracyM: Double
    /// ISO 8601 with a time zone (`APITime`: UTC, "Z").
    var recordedAt: String
}

nonisolated struct LocationBatch: Encodable, Sendable, Equatable {
    var points: [LocationPoint]
}

/// A message from the family (GET /api/device/messages), oldest first.
nonisolated struct FamilyMessage: Codable, Sendable, Equatable, Identifiable {
    var id: String
    var text: String
    /// "Nadia"; nil or empty → "your family".
    var fromName: String?
    /// The language it was written in ("en", "fr", "ar"): the voice that reads it.
    var language: String?
    var createdAt: String?
}

nonisolated struct FamilyMessagesResponse: Decodable, Sendable {
    var messages: [FamilyMessage]
}

/// POST /api/device/messages/reply → 201 {"id"}. `in_reply_to` is sent as `null` when there is none.
nonisolated struct FamilyReplyRequest: Encodable, Sendable, Equatable {
    /// 1...500 characters (`FamilyReplyRequest.make` trims and cuts).
    var text: String
    var language: String
    var inReplyTo: String?

    static let maxCharacters = 500

    private enum CodingKeys: String, CodingKey {
        case text, language, inReplyTo
    }

    /// Trimmed and cut to 500 characters; nil when nothing is left.
    static func make(text: String, language: AppLanguage, inReplyTo: String?) -> FamilyReplyRequest? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return FamilyReplyRequest(text: String(trimmed.prefix(maxCharacters)), language: language.rawValue,
                                  inReplyTo: inReplyTo)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(text, forKey: .text)
        try container.encode(language, forKey: .language)
        try container.encode(inReplyTo, forKey: .inReplyTo) // null, not left out
    }
}

nonisolated struct FamilyReplyResponse: Decodable, Sendable, Equatable {
    var id: String?
}

/// GET /api/device/features: false = forced off on this phone; true or missing = the phone decides.
nonisolated struct DeviceFeaturesResponse: Decodable, Sendable, Equatable {
    var features: [String: Bool]
}

/// Where the family link's calls go: the real server (`APIClient`) or a script in the tests.
nonisolated protocol FamilyTransport: Sendable {
    func sendDeviceStatus(_ status: DeviceStatus) async throws
    func sendLocations(_ points: [LocationPoint]) async throws
    func familyMessages() async throws -> [FamilyMessage]
    func markMessageSpoken(id: String) async throws
    func replyToFamily(_ reply: FamilyReplyRequest) async throws -> FamilyReplyResponse
    func deviceFeatures() async throws -> [String: Bool]
}

nonisolated extension APIClient: FamilyTransport {
    func sendDeviceStatus(_ status: DeviceStatus) async throws {
        var request = try request("POST", "/api/device/status")
        request.httpBody = try JSONEncoder.api.encode(status)
        try await sendNoContent(request)
    }

    func sendLocations(_ points: [LocationPoint]) async throws {
        var request = try request("POST", "/api/device/location")
        request.httpBody = try JSONEncoder.api.encode(LocationBatch(points: points))
        try await sendNoContent(request)
    }

    /// Undelivered messages, oldest first; the server marks them delivered as it answers.
    func familyMessages() async throws -> [FamilyMessage] {
        let response: FamilyMessagesResponse = try await send(request("GET", "/api/device/messages"))
        return response.messages
    }

    /// The phone has read the message aloud.
    func markMessageSpoken(id: String) async throws {
        try await sendNoContent(request("POST", "/api/device/messages/\(Self.pathSegment(id))/spoken"))
    }

    func replyToFamily(_ reply: FamilyReplyRequest) async throws -> FamilyReplyResponse {
        var request = try request("POST", "/api/device/messages/reply")
        request.httpBody = try JSONEncoder.api.encode(reply)
        return try await send(request)
    }

    func deviceFeatures() async throws -> [String: Bool] {
        let response: DeviceFeaturesResponse = try await send(request("GET", "/api/device/features"))
        return response.features
    }

    /// A message id as one path segment (ids are UUIDs; anything else is escaped, "/" included).
    static func pathSegment(_ id: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_")
        return id.addingPercentEncoding(withAllowedCharacters: allowed) ?? id
    }
}

/// How the family link treats a failed call.
nonisolated enum FamilyCallFailure: Equatable {
    /// No connection, a timeout, 5xx, 408, 429: try again later.
    case retry
    /// 404: this server has no family routes yet (an older server). Ask again much later.
    case notSupported
    /// A refused token (the app signs out), or a request the server will refuse again (other 4xx).
    case drop

    init(_ error: any Error) {
        switch error {
        case is URLError:
            self = .retry
        case let APIError.http(status, _) where status == 404:
            self = .notSupported
        case let APIError.http(status, _) where status >= 500 || status == 408 || status == 429:
            self = .retry
        case APIError.badResponse:
            self = .retry
        default:
            self = .drop
        }
    }
}
