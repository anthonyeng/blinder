import CoreGraphics
import Foundation

/// Danger in front of the camera, from the detections the phone already makes (no new model):
///
/// - **A vehicle coming at the person** (car, bus, truck, motorcycle, taxi, scooter): its box covers
///   ≥ 25 % of the frame AND grew ≥ 1.5× in the last second (same place in the picture: the old box
///   overlaps the new one). The person is warned at once ("Car very close, on your left"), at most
///   every 4 s. The family is alerted too when it happens in two separate approaches within 10 s,
///   or when the approaching box covers ≥ 50 % of the frame (at most once a minute).
/// - **Stairs**: a large stairs box (≥ 12 % of the frame) centred in the lower half, seen on two
///   detections within 1.5 s. The person hears "Stairs ahead" (at most every 15 s). The family is
///   NOT alerted for stairs: they are an everyday thing for someone who walks with a cane, and a
///   message for every staircase would teach the family to ignore Blinder's alerts.
nonisolated struct CameraDangerPolicy: Sendable {
    static let vehicleIDs: Set<String> = ["car", "bus", "truck", "motorcycle", "taxi", "motor_scooter"]
    static let stairsID = "stairs"

    nonisolated enum Direction: String, Sendable, Equatable {
        case ahead, left, right

        /// Left third, middle, right third of the (portrait, back camera) picture.
        init(midX: Double) {
            self = midX < 1.0 / 3 ? .left : midX > 2.0 / 3 ? .right : .ahead
        }
    }

    nonisolated struct VehicleWarning: Sendable, Equatable {
        /// The vocabulary id ("car").
        let object: String
        let direction: Direction
        /// Share of the frame the box covers (0…1).
        let area: Double
        /// How many times larger it got in the last second.
        let grew: Double
        /// Say it and vibrate (false while the 4 s cooldown runs).
        let warnPerson: Bool
        let alertFamily: Bool
    }

    nonisolated enum Event: Sendable, Equatable {
        case vehicle(VehicleWarning)
        case stairs
    }

    nonisolated struct Configuration: Sendable {
        var minConfidence = 0.45
        var vehicleArea = 0.25
        var growth = 1.5
        /// The box it grew from must be between 0.15 s and 1.2 s old ("within about 1 s").
        var growthWindow = 0.15...1.2
        var familyArea = 0.5
        /// Approaching frames less than this apart are the same approach.
        var sameApproachGap = 2.0
        var repeatWindow = 10.0
        var warnCooldown = 4.0
        var familyCooldown = 60.0
        var stairsArea = 0.12
        var stairsCentre = 0.25...0.75
        var stairsConfirmWindow = 1.5
        var stairsCooldown = 15.0
    }

    var configuration = Configuration()

    // swiftlint:disable:next large_tuple
    private var history: [(t: Double, area: Double, box: CGRect)] = []
    private var lastApproachAt: Double?
    private var approachStarts: [Double] = []
    private var lastWarnAt: Double?
    private var lastFamilyAt: Double?
    private var lastStairsSeenAt: Double?
    private var lastStairsWarnAt: Double?

    init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    /// Feeds one detection result (boxes normalised, top-left origin); `t` in seconds.
    mutating func update(items: [DetectionPacket.Item], at t: Double) -> [Event] {
        var events: [Event] = []
        if let vehicle = vehicleEvent(items, at: t) { events.append(.vehicle(vehicle)) }
        if stairsEvent(items, at: t) { events.append(.stairs) }
        return events
    }

    mutating func reset() {
        self = CameraDangerPolicy(configuration: configuration)
    }

    // MARK: - Vehicles

    private mutating func vehicleEvent(_ items: [DetectionPacket.Item], at t: Double) -> VehicleWarning? {
        let config = configuration
        history.removeAll { t - $0.t > config.growthWindow.upperBound }
        let largest = items
            .filter { Self.vehicleIDs.contains($0.id) && $0.conf >= config.minConfidence }
            .compactMap { item in item.box.map { (id: item.id, box: $0, area: Self.area($0)) } }
            .max { $0.area < $1.area }
        guard let largest else { return nil }
        defer { history.append((t, largest.area, largest.box)) }
        guard largest.area >= config.vehicleArea else { return nil }

        let earlier = history.filter {
            config.growthWindow.contains(t - $0.t) && $0.area > 0 && $0.box.intersects(largest.box)
        }
        guard let smallest = earlier.map(\.area).min() else { return nil }
        let grew = largest.area / smallest
        guard grew >= config.growth else { return nil }

        // Approaching.
        if lastApproachAt.map({ t - $0 > config.sameApproachGap }) ?? true {
            approachStarts.append(t)
        }
        lastApproachAt = t
        approachStarts.removeAll { t - $0 > config.repeatWindow }

        let warnPerson = lastWarnAt.map { t - $0 >= config.warnCooldown } ?? true
        if warnPerson { lastWarnAt = t }
        let serious = approachStarts.count >= 2 || largest.area >= config.familyArea
        let alertFamily = serious && (lastFamilyAt.map { t - $0 >= config.familyCooldown } ?? true)
        if alertFamily { lastFamilyAt = t }
        guard warnPerson || alertFamily else { return nil }
        return VehicleWarning(
            object: largest.id, direction: Direction(midX: largest.box.midX),
            area: (largest.area * 100).rounded() / 100, grew: (grew * 10).rounded() / 10,
            warnPerson: warnPerson, alertFamily: alertFamily
        )
    }

    // MARK: - Stairs

    private mutating func stairsEvent(_ items: [DetectionPacket.Item], at t: Double) -> Bool {
        let config = configuration
        let ahead = items.contains { item in
            guard item.id == Self.stairsID, item.conf >= config.minConfidence, let box = item.box else { return false }
            return Self.area(box) >= config.stairsArea && config.stairsCentre.contains(box.midX) && box.midY >= 0.5
        }
        guard ahead else { return false }
        defer { lastStairsSeenAt = t }
        guard let seen = lastStairsSeenAt, t - seen <= config.stairsConfirmWindow else { return false }
        guard lastStairsWarnAt.map({ t - $0 >= config.stairsCooldown }) ?? true else { return false }
        lastStairsWarnAt = t
        return true
    }

    /// The share of the frame a normalised box covers (clipped to the frame).
    static func area(_ box: CGRect) -> Double {
        let clipped = box.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        return clipped.isNull ? 0 : Double(clipped.width * clipped.height)
    }
}
