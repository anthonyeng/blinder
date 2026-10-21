import Foundation

/// One line of the NDJSON stream returned by POST /api/ask (see docs/API.md).
nonisolated enum AskEvent: Sendable, Equatable {
    struct Meta: Sendable, Equatable {
        var questionId: String
        var language: String
        var intent: String?
        var confidence: Double
        var saidNotSure: Bool
        var frameIds: [String]
        var model: String?
        var tts: Bool
    }

    struct Audio: Sendable, Equatable {
        var seq: Int
        var format: String
        /// Raw PCM bytes (already base64-decoded).
        var data: Data
    }

    struct Done: Sendable, Equatable {
        var answer: String
        var latencyMs: [String: Double]
        var safetyHits: Int
    }

    case meta(Meta)
    case text(String)
    case audio(Audio)
    case error(code: String, text: String)
    /// ElevenLabs failed mid-answer: `text` events from this index on (0-based, counting
    /// `text` events only) come without audio and must be spoken by the phone.
    case ttsUnavailable(fromTextIndex: Int)
    case done(Done)
    /// A line with a `type` this app version does not know. Ignored, never fatal.
    case unknown(String)

    /// Decodes one JSON line. Throws only for malformed JSON.
    static func decode(line: Data) throws -> AskEvent {
        let wire = try JSONDecoder.api.decode(Wire.self, from: line)
        switch wire.type {
        case "meta":
            return .meta(Meta(
                questionId: wire.questionId ?? "",
                language: wire.language ?? "en",
                intent: wire.intent,
                confidence: wire.confidence ?? 0,
                saidNotSure: wire.saidNotSure ?? false,
                frameIds: wire.frameIds ?? [],
                model: wire.model,
                tts: wire.tts ?? false
            ))
        case "text":
            return .text(wire.text ?? "")
        case "audio":
            guard let base64 = wire.data, let bytes = Data(base64Encoded: base64) else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "audio without valid base64 data"))
            }
            return .audio(Audio(seq: wire.seq ?? 0, format: wire.format ?? "", data: bytes))
        case "error":
            return .error(code: wire.code ?? "error", text: wire.text ?? "")
        case "tts_unavailable":
            return .ttsUnavailable(fromTextIndex: max(0, wire.fromTextIndex ?? 0))
        case "done":
            return .done(Done(
                answer: wire.answer ?? "",
                latencyMs: wire.latencyMs ?? [:],
                safetyHits: wire.safetyHits ?? 0
            ))
        default:
            return .unknown(wire.type)
        }
    }

    /// Every field any event may carry; each event uses a few of them.
    private struct Wire: Decodable {
        var type: String
        var questionId: String?
        var language: String?
        var intent: String?
        var confidence: Double?
        var saidNotSure: Bool?
        var frameIds: [String]?
        var model: String?
        var tts: Bool?
        var text: String?
        var seq: Int?
        var format: String?
        var data: String?
        var code: String?
        var answer: String?
        var latencyMs: [String: Double]?
        var safetyHits: Int?
        var fromTextIndex: Int?
    }
}

/// Collects bytes and hands out complete lines. NDJSON lines can be split across network
/// chunks in any way, so we only parse a line once its "\n" has arrived.
nonisolated struct NDJSONLineBuffer: Sendable {
    private var pending = Data()

    /// Appends bytes and returns every complete, non-empty line they finish.
    mutating func append(_ bytes: Data) -> [Data] {
        pending.append(bytes)
        var lines: [Data] = []
        while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
            let line = pending[pending.startIndex..<newline]
            pending = Data(pending[pending.index(after: newline)...])
            if !line.allSatisfy({ $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\r") }) {
                lines.append(Data(line))
            }
        }
        return lines
    }

    /// The last line, if the stream ended without a trailing newline.
    mutating func finish() -> Data? {
        defer { pending = Data() }
        let trimmed = pending.filter { $0 != UInt8(ascii: "\r") && $0 != UInt8(ascii: " ") }
        return trimmed.isEmpty ? nil : pending
    }
}

nonisolated extension JSONDecoder {
    /// snake_case JSON → camelCase Swift.
    static var api: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }
}

nonisolated extension JSONEncoder {
    /// camelCase Swift → snake_case JSON.
    static var api: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return encoder
    }
}
