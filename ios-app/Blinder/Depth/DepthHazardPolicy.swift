import CoreGraphics
import Foundation
import Synchronization

/// Which way the back camera looks, from CoreMotion's gravity (Safety/MotionWatcher publishes it):
/// with it, every row of the picture has an elevation above or below the horizon, so "the upper part
/// of the view" and "the floor ahead" mean the same thing however the phone is tilted.
nonisolated struct CameraAttitude: Sendable, Equatable {
    /// Degrees the back camera looks below the horizon (negative: above it).
    let pitchDown: Double
    /// Degrees the phone is turned sideways from upright portrait.
    let roll: Double

    /// `gravity` in the device's frame (x right, y up the screen, z out of the screen), in g. The back
    /// camera looks along −z: its angle below the horizon is asin(−z).
    init(gravityX x: Double, y: Double, z: Double) {
        let norm = max((x * x + y * y + z * z).squareRoot(), 1e-6)
        pitchDown = asin(min(1, max(-1, -z / norm))) * 180 / .pi
        roll = atan2(x, -y) * 180 / .pi
    }

    init(pitchDown: Double, roll: Double = 0) {
        self.pitchDown = pitchDown
        self.roll = roll
    }

    private static let latest = Mutex<(attitude: CameraAttitude, at: Date)?>(nil)

    /// The latest reading, if it is fresh (the motion updates stop with the camera).
    static var current: CameraAttitude? {
        latest.withLock { value in
            guard let value, Date().timeIntervalSince(value.at) < 0.5 else { return nil }
            return value.attitude
        }
    }

    static func publish(_ attitude: CameraAttitude) {
        latest.withLock { $0 = (attitude, Date()) }
    }

    /// Degrees above the horizon (negative: below) of the ray through a frame-normalised row.
    func elevation(ofRow v: Double, optics: CameraOptics) -> Double {
        atan((0.5 - v) * 2 * optics.tanHalfHeight) * 180 / .pi - pitchDown
    }

    /// The frame-normalised row whose ray has this elevation (may lie outside 0…1).
    func row(atElevation degrees: Double, optics: CameraOptics) -> Double {
        0.5 - tan((degrees + pitchDown) * .pi / 180) / (2 * optics.tanHalfHeight)
    }
}

/// A depth warning for the person (and a tap on the wrist).
nonisolated enum DepthWarning: Sendable, Equatable {
    /// Something near in the upper part of the view with open space under it: an open cabinet door,
    /// a branch, a sign. `metres` when a thing of known size gave the scale.
    case headHeight(metres: Double?)
    /// The floor in the lower centre breaks away: a step or a drop.
    case stepDown(metres: Double?)
}

/// Decides, from one depth map per slow frame (about 2 a second), when to warn. Conservative, like the
/// door and stairs warnings: only straight ahead (the middle 30 % of the picture), only with the phone
/// roughly upright, seen on 3 depth frames in a row, then a cooldown. Scale-free: it compares depths
/// inside one frame, so it works without a known-size thing in view; with one, a head-height warning
/// farther than 2 m is dropped and the distance is said.
///
/// - **Head height**: in the rows looking 3°–22° above the horizon, a near surface (≥ 0.7 of the
///   frame's depth range) with a sharp lower edge (the depth falls by ≥ 0.25 within 3 % of the picture
///   below it), and the rows 4°–25° under that edge clearly farther (≤ 0.55 of it). A ceiling recedes
///   smoothly and has no such edge; a doorway's lintel is skipped while a door is detected ahead.
/// - **Step down**: the near floor (the lowest rows, 25°–65° below the horizon, 15 % of the picture) must be a plane receding
///   in a straight line (inverse depth is linear in the row for a flat floor); going up, the depth
///   suddenly drops below that line (≥ 0.12 and ≥ 30 % of it, within 2 % of the picture) and stays
///   below it, 15°–55° below the horizon (about 1–5 m ahead at chest height). Stairs the item
///   detectors already see are left to the "Stairs ahead" warning.
nonisolated struct DepthHazardPolicy: Sendable {
    nonisolated struct Configuration: Sendable {
        var columns = 0.35...0.65
        var maxRoll = 25.0
        var headPitch = -15.0...35.0
        var stepPitch = -5.0...60.0
        var headEdgeElevation = 3.0...22.0
        var near: Float = 0.7
        var edgeJump: Float = 0.25
        var edgeSpan = 0.03
        var belowElevation = 4.0...25.0
        var belowRatio: Float = 0.55
        var maxHeadMetres = 2.0
        /// The near floor the line is fitted on: the lowest rows looking at least 25° down, over 15 % of
        /// the picture at most (a step beyond it then shows as a break above).
        var floorFitElevation = -65.0 ... -25.0
        var floorFitSpan = 0.15
        var stepElevation = -55.0 ... -15.0
        var floorMinRSquared = 0.85
        var floorMinRise: Float = 0.05
        var stepDrop: Float = 0.12
        var stepDropFraction: Float = 0.3
        var stepSharpSpan = 0.02
        var stepHoldSpan = 0.04
        var framesInARow = 3
        var headCooldown = 8.0
        var stepCooldown = 10.0
    }

    var configuration = Configuration()
    private(set) var headStreak = 0
    private(set) var stepStreak = 0
    private var lastHeadAt: Double?
    private var lastStepAt: Double?

    init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    /// One depth frame: the warnings to give now (each after 3 frames in a row and its cooldown).
    mutating func update(map: DepthMap, items: [DetectionPacket.Item], attitude: CameraAttitude?, // swiftlint:disable:this function_parameter_count
                         optics: CameraOptics,
                         scale: DepthScale?, at time: Double) -> [DepthWarning] {
        var warnings: [DepthWarning] = []
        let head = attitude.flatMap { headHeight(map, items: items, attitude: $0, optics: optics, scale: scale) }
        headStreak = head == nil ? 0 : headStreak + 1
        if let head, headStreak >= configuration.framesInARow, lastHeadAt.map({ time - $0 >= configuration.headCooldown }) ?? true {
            lastHeadAt = time
            headStreak = 0
            warnings.append(head)
        }
        let step = attitude.flatMap { stepDown(map, items: items, attitude: $0, optics: optics, scale: scale) }
        stepStreak = step == nil ? 0 : stepStreak + 1
        if let step, stepStreak >= configuration.framesInARow, lastStepAt.map({ time - $0 >= configuration.stepCooldown }) ?? true {
            lastStepAt = time
            stepStreak = 0
            warnings.append(step)
        }
        return warnings
    }

    // MARK: - Head height

    /// This frame's head-height candidate, if any.
    func headHeight(_ map: DepthMap, items: [DetectionPacket.Item], attitude: CameraAttitude, optics: CameraOptics,
                    scale: DepthScale?) -> DepthWarning? {
        let config = configuration
        guard abs(attitude.roll) <= config.maxRoll, config.headPitch.contains(attitude.pitchDown) else { return nil }
        // Walking through a doorway: the lintel is above the head, not in its way.
        let doorAhead = items.contains { item in
            item.id == "door" && item.conf >= 0.5 && (item.box.map { (0.25...0.75).contains($0.midX) } ?? false)
        }
        guard !doorAhead else { return nil }
        let top = attitude.row(atElevation: config.headEdgeElevation.upperBound + 10, optics: optics)
        let bottom = attitude.row(atElevation: -config.belowElevation.upperBound - config.headEdgeElevation.upperBound, optics: optics)
        let rows = map.rowMedians(columns: config.columns, rows: max(0.01, top)...min(0.99, bottom))
        guard rows.count > 4 else { return nil }
        let span = max(1, Int(config.edgeSpan * Double(map.contentRect.height)))
        for index in rows.indices.dropLast() {
            let (v, value) = rows[index]
            let elevation = attitude.elevation(ofRow: v, optics: optics)
            guard config.headEdgeElevation.contains(elevation), value >= config.near else { continue }
            // A sharp lower edge: the depth falls away within a few rows below.
            let under = rows[(index + 1)...min(rows.count - 1, index + span)].map(\.value)
            guard let lowest = under.min(), value - lowest >= config.edgeJump else { continue }
            // Open space below the edge.
            let below = rows.filter { row in
                let drop = elevation - attitude.elevation(ofRow: row.v, optics: optics)
                return config.belowElevation.contains(drop)
            }.map(\.value).sorted()
            guard below.count >= 3, below[below.count / 2] <= config.belowRatio * value else { continue }
            let metres = scale?.metres(Double(value))
            if let metres, metres > config.maxHeadMetres { return nil }
            return .headHeight(metres: metres)
        }
        return nil
    }

    // MARK: - Step down

    /// This frame's step-down candidate, if any.
    func stepDown(_ map: DepthMap, items: [DetectionPacket.Item], attitude: CameraAttitude, optics: CameraOptics,
                  scale: DepthScale?) -> DepthWarning? {
        let config = configuration
        guard abs(attitude.roll) <= config.maxRoll, config.stepPitch.contains(attitude.pitchDown) else { return nil }
        let stairsAhead = items.contains { item in
            ["stairs", "step", "escalator"].contains(item.id) && item.conf >= 0.45
                && (item.box.map { (0.25...0.75).contains($0.midX) && $0.maxY >= 0.5 } ?? false)
        }
        guard !stairsAhead else { return nil }
        // Bottom to top: the floor from near the feet to the far step zone.
        let lowest = attitude.row(atElevation: config.floorFitElevation.lowerBound, optics: optics)
        let highest = attitude.row(atElevation: config.stepElevation.upperBound + 5, optics: optics)
        let rows = Array(map.rowMedians(columns: config.columns, rows: max(0.3, highest)...min(0.99, lowest)).reversed())
        let lowestFloor = rows.first?.v ?? 1
        let fit = rows.filter {
            config.floorFitElevation.contains(attitude.elevation(ofRow: $0.v, optics: optics)) && lowestFloor - $0.v <= config.floorFitSpan
        }
        guard fit.count >= 8, let line = Self.line(fit), line.slope > 0, line.rSquared >= config.floorMinRSquared,
              (fit.first?.value ?? 0) - (fit.last?.value ?? 0) >= config.floorMinRise
        else { return nil }
        let rowsPerUnit = Double(map.contentRect.height)
        let sharp = max(1, Int(config.stepSharpSpan * rowsPerUnit))
        let hold = max(2, Int(config.stepHoldSpan * rowsPerUnit))
        func residual(_ row: (v: Double, value: Float)) -> Float {
            row.value - Float(line.intercept + line.slope * row.v)
        }
        func dropNeeded(_ row: (v: Double, value: Float)) -> Float {
            max(config.stepDrop, config.stepDropFraction * Float(line.intercept + line.slope * row.v))
        }
        guard let start = rows.firstIndex(where: { $0.v < (fit.last?.v ?? 0) }) else { return nil }
        for index in start..<rows.count {
            let row = rows[index]
            guard config.stepElevation.contains(attitude.elevation(ofRow: row.v, optics: optics)),
                  residual(row) <= -dropNeeded(row), index - sharp >= 0
            else { continue }
            // Sharp: still on the floor's line just below; held: stays below it further up.
            guard residual(rows[index - sharp]) > -dropNeeded(rows[index - sharp]) / 3 else { continue }
            let above = rows[index..<min(rows.count, index + hold)]
            guard above.count >= hold, above.allSatisfy({ residual($0) <= -0.7 * dropNeeded($0) }) else { continue }
            let edge = rows[index - sharp]
            return .stepDown(metres: scale?.metres(Double(edge.value)))
        }
        return nil
    }

    /// Least-squares line value = intercept + slope · v, with its R².
    static func line(_ rows: [(v: Double, value: Float)]) -> (intercept: Double, slope: Double, rSquared: Double)? { // swiftlint:disable:this large_tuple
        let n = Double(rows.count)
        guard n >= 2 else { return nil }
        let meanV = rows.map(\.v).reduce(0, +) / n
        let meanD = rows.map { Double($0.value) }.reduce(0, +) / n
        let svv = rows.map { ($0.v - meanV) * ($0.v - meanV) }.reduce(0, +)
        let svd = rows.map { ($0.v - meanV) * (Double($0.value) - meanD) }.reduce(0, +)
        let sdd = rows.map { (Double($0.value) - meanD) * (Double($0.value) - meanD) }.reduce(0, +)
        guard svv > 0, sdd > 0 else { return nil }
        let slope = svd / svv
        return (meanD - slope * meanV, slope, (svd * svd) / (svv * sdd))
    }
}
