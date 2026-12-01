import Foundation

// Danger alerts for the family (POST /api/danger-alerts): the phone sends one when the person may
// be in danger, the family sees it on the website with a snapshot and the location, and the person
// can cancel it ("I'm OK"). Not the same thing as POST /api/alerts, the phone's "Door ahead" log.

/// What kind of danger (the server's `kind`).
nonisolated enum DangerKind: String, Codable, Sendable, CaseIterable {
    case sos
    case fall
    case cameraDanger = "camera_danger"
    case notMoving = "not_moving"
}

/// A value in an alert's `details` object (numbers and short strings only).
nonisolated enum DangerDetail: Encodable, Sendable, Equatable {
    case number(Double)
    case text(String)

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .number(value): try container.encode(value)
        case let .text(value): try container.encode(value)
        }
    }
}

/// POST /api/danger-alerts. Optional fields are left out of the JSON when nil.
nonisolated struct DangerAlertRequest: Encodable, Sendable, Equatable {
    var kind: DangerKind
    /// What set it off: "voice", "long_press", "no_answer", "vehicle_approaching" (≤ 32 characters).
    var trigger: String?
    var details: [String: DangerDetail]?
    /// The latest processed frame (faces already blurred), base64 JPEG, ≤ 600 KB.
    var snapshotJpeg: String?
    var latitude: Double?
    var longitude: Double?
    var accuracyM: Double?
}

/// 201 for a new alert, 200 with the same alert for a duplicate of the same kind within 60 s.
nonisolated struct DangerAlertResponse: Decodable, Sendable, Equatable {
    var id: String
    var status: String?
    var createdAt: String?
}

/// POST /api/danger-alerts/{id}/cancel
nonisolated struct DangerAlertCancelResponse: Decodable, Sendable, Equatable {
    var id: String?
    var status: String?
}

/// Where alerts go: the real server (`APIClient`) or a stub in the tests.
nonisolated protocol DangerAlertTransport: Sendable {
    func sendDangerAlert(_ alert: DangerAlertRequest) async throws -> DangerAlertResponse
    func cancelDangerAlert(id: String) async throws -> DangerAlertCancelResponse
}

extension APIClient: DangerAlertTransport {}
