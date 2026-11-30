import Foundation
import LiveKit

/// What the phone's encoder and its Wi-Fi uplink did during the last second: the `stream` data
/// packet (docs/STREAMING.md). The browser only sees the receiving side; this is the sending side,
/// which is where "why is the picture soft" (bandwidth or CPU?) and "how far is the server" show.
nonisolated struct UplinkStatsPacket: Codable, Sendable, Equatable {
    struct Layer: Codable, Sendable, Equatable {
        var rid: String
        var width: Int
        var height: Int
        var fps: Double
        var kbps: Int
        var targetKbps: Int?
        var encodeMs: Double?
        var active: Bool
    }

    var t: Int64
    var layers: [Layer]
    /// "none", "bandwidth", "cpu" or "other" (WebRTC's qualityLimitationReason of the top layer).
    var limitedBy: String?
    var encoder: String?
    var rttMs: Int?
    /// WebRTC's estimate of what the uplink can carry right now.
    var bweKbps: Int?
    var nacks: Int
    var plis: Int
    var retransmittedKbps: Int
}

/// Turns the SDK's cumulative counters into per-second numbers.
nonisolated struct UplinkStatsTracker: Sendable {
    private struct Counters: Sendable {
        var at: Double
        var bytes: UInt64
        var frames: UInt
        var encodeTime: Double
        var nacks: UInt
        var plis: UInt
        var retransmitted: UInt64
    }

    private var previous: [String: Counters] = [:]

    mutating func packet(from statistics: TrackStatistics, wallClock: Date) -> UplinkStatsPacket? {
        let streams = statistics.outboundRtpStream.filter { $0.kind == nil || $0.kind == "video" }
        guard !streams.isEmpty else { return nil }
        var layers: [UplinkStatsPacket.Layer] = []
        var nacks = 0
        var plis = 0
        var retransmittedKbps = 0
        var top: OutboundRtpStreamStatistics?
        for stream in streams {
            let rid = stream.rid ?? "q"
            let now = Counters(
                at: stream.timestamp,
                bytes: stream.bytesSent ?? 0,
                frames: stream.framesEncoded ?? 0,
                encodeTime: stream.totalEncodeTime ?? 0,
                nacks: stream.nackCount ?? 0,
                plis: stream.pliCount ?? 0,
                retransmitted: stream.retransmittedBytesSent ?? 0
            )
            defer { previous[rid] = now }
            guard let before = previous[rid] else { continue }
            // The SDK hands WebRTC's timestamp_us through: microseconds.
            let seconds = (now.at - before.at) / 1_000_000
            guard seconds > 0.2 else { continue }
            let frames = now.frames >= before.frames ? now.frames - before.frames : 0
            let kbps = Int(Double(now.bytes &- before.bytes) * 8 / seconds / 1000)
            layers.append(UplinkStatsPacket.Layer(
                rid: rid,
                width: Int(stream.frameWidth ?? 0),
                height: Int(stream.frameHeight ?? 0),
                fps: (Double(frames) / seconds * 10).rounded() / 10,
                kbps: max(0, kbps),
                targetKbps: stream.targetBitrate.map { Int($0 / 1000) },
                encodeMs: frames > 0 ? ((now.encodeTime - before.encodeTime) / Double(frames) * 10000).rounded() / 10 : nil,
                active: stream.active ?? true
            ))
            nacks += Int(now.nacks >= before.nacks ? now.nacks - before.nacks : 0)
            plis += Int(now.plis >= before.plis ? now.plis - before.plis : 0)
            retransmittedKbps += max(0, Int(Double(now.retransmitted &- before.retransmitted) * 8 / seconds / 1000))
            if top == nil || (stream.frameWidth ?? 0) > (top?.frameWidth ?? 0) {
                top = stream
            }
        }
        guard !layers.isEmpty else { return nil }
        let pair = statistics.iceCandidatePair.first { $0.nominated == true } ?? statistics.iceCandidatePair.first
        let rtt = pair?.currentRoundTripTime ?? statistics.remoteInboundRtpStream.first?.roundTripTime
        return UplinkStatsPacket(
            t: Int64(wallClock.timeIntervalSince1970 * 1000),
            layers: layers.sorted { $0.width > $1.width },
            limitedBy: top?.qualityLimitationReason?.rawValue,
            encoder: top?.encoderImplementation,
            rttMs: rtt.map { Int(($0 * 1000).rounded()) },
            bweKbps: pair?.availableOutgoingBitrate.map { Int($0 / 1000) },
            nacks: nacks,
            plis: plis,
            retransmittedKbps: retransmittedKbps
        )
    }
}
