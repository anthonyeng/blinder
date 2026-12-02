import CoreGraphics
import Foundation

/// Where something is, said the way a person walking needs it: left / ahead / right from the
/// middle of its box, or a clock position; how far, from the distance estimates the watch alerts
/// already use (Detection/Distance.swift: a pinhole camera and the thing's real size); and whether
/// it is coming closer, from how its box grows (no depth sensor on the iPhone 15).
nonisolated enum NarrationSector: String, Sendable, Equatable, CaseIterable {
    case left, ahead, right

    /// Left of 35 %, right of 65 % of the (portrait) picture's width, else ahead — the same split
    /// as the watch's "What's around" list (`AroundList.position`).
    init(midX: Double) {
        self = midX < 0.35 ? .left : midX > 0.65 ? .right : .ahead
    }
}

nonisolated struct NarrationBearing: Sendable, Equatable {
    let sector: NarrationSector
    /// 12 = straight ahead, 11 = a little left, 1 = a little right (9…3).
    let clock: Int

    init(box: CGRect, optics: CameraOptics = .typical) {
        sector = NarrationSector(midX: Double(box.midX))
        clock = Self.clock(midX: Double(box.midX), optics: optics)
    }

    init(sector: NarrationSector, clock: Int) {
        self.sector = sector
        self.clock = clock
    }

    /// The clock hour of a box centre: its angle from the camera's axis (the portrait frame's width
    /// spans 2·atan(tanHalfWidth), about 39° on an iPhone 15), 30° per hour. The camera sees only
    /// about 11 to 1 o'clock: anything further round is out of the picture.
    static func clock(midX: Double, optics: CameraOptics) -> Int {
        let degrees = atan((midX - 0.5) * 2 * optics.tanHalfWidth) * 180 / .pi
        let hours = Int((degrees / 30).rounded())
        return (12 + hours + 11) % 12 + 1
    }
}

/// A rough distance, for speaking.
nonisolated enum NarrationDistance: Sendable, Equatable {
    /// Metres, for things with a known real size (people, doors, vehicles, bicycles).
    case metres(Int)
    /// No known size, but the box is big (`ObjectAlertPolicy.isClose`).
    case close
    /// Further than `farMetres`.
    case far
    /// No known size and a small box: no distance is said.
    case unknown

    static let farMetres = 10.0

    static func estimate(id: String, box: CGRect, optics: CameraOptics = .typical) -> NarrationDistance {
        guard let size = RealSize.of(id) else { return ObjectAlertPolicy.isClose(box) ? .close : .unknown }
        let metres = Distance.metres(to: box, size: size, optics: optics)
        if metres > farMetres { return .far }
        return .metres(max(1, Int(metres.rounded())))
    }

    /// 0 very close (≤ 1 m), 1 near (≤ 3 m or a big box), 2 a few metres or unknown, 3 far.
    var bucket: Int {
        switch self {
        case let .metres(metres): metres <= 1 ? 0 : metres <= 3 ? 1 : metres <= 6 ? 2 : 3
        case .close: 1
        case .unknown: 2
        case .far: 3
        }
    }

    /// Within about 3 metres: what calm narration still mentions.
    var isNear: Bool { bucket <= 1 }
}

/// Coming closer or moving away, from the growth of the box over the last second or two.
nonisolated enum NarrationMotion: Sendable, Equatable {
    case approaching, leaving, steady

    /// Grew by 30 % → approaching; shrank to 70 % → moving away. Needs at least `minSpan` seconds
    /// between the two boxes so a single jittery box is not "motion".
    static let growth = 1.3
    static let shrink = 0.7
    static let minSpan = 0.6

    static func from(history: [(t: Double, area: Double)], minSpan: Double = minSpan) -> NarrationMotion {
        guard let last = history.last, let first = history.first, last.t - first.t >= minSpan, first.area > 0 else {
            return .steady
        }
        let ratio = last.area / first.area
        return ratio >= growth ? .approaching : ratio <= shrink ? .leaving : .steady
    }
}
