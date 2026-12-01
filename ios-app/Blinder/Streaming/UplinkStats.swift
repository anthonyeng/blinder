import Foundation
import LiveKit
import os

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
    /// The phone's own steps during the last second (PipelineTimings).
    var costs: PipelineTimings.Snapshot?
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
            retransmittedKbps: retransmittedKbps,
            costs: PipelineTimings.shared.snapshot()
        )
    }
}

/// How long the phone's own steps took during the last second, and how often they ran: the
/// `costs` part of the `stream` packet. The frame pipeline and the item detector record; the
/// publisher reads and resets it once a second. This is how docs/STREAMING.md finds what heats
/// the phone (face detection, rendering, the GPU filter, the detector's models).
nonisolated final class PipelineTimings: Sendable {
    static let shared = PipelineTimings()

    enum Step: String, CaseIterable, Sendable {
        case face, render, filter, detect
    }

    struct Snapshot: Codable, Sendable, Equatable {
        /// Average milliseconds per run, and runs during the window, per step.
        var ms: [String: Double]
        var runs: [String: Int]
        /// "nominal", "fair", "serious", "critical": the heat level the pipeline acted on.
        var heat: String
    }

    private struct State {
        var total: [Step: Double] = [:]
        var count: [Step: Int] = [:]
        var heat = "nominal"
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func record(_ step: Step, milliseconds: Double) {
        state.withLock {
            $0.total[step, default: 0] += milliseconds
            $0.count[step, default: 0] += 1
        }
    }

    func setHeat(_ heat: String) {
        state.withLock { $0.heat = heat }
    }

    /// The window's numbers, and a new window.
    func snapshot() -> Snapshot {
        state.withLock { current in
            var ms: [String: Double] = [:]
            var runs: [String: Int] = [:]
            for step in Step.allCases {
                let count = current.count[step] ?? 0
                runs[step.rawValue] = count
                if count > 0 {
                    ms[step.rawValue] = ((current.total[step] ?? 0) / Double(count) * 10).rounded() / 10
                }
            }
            let heat = current.heat
            current = State()
            current.heat = heat
            return Snapshot(ms: ms, runs: runs, heat: heat)
        }
    }
}
