import CoreGraphics
import Foundation

/// When something other than a door is near and straight ahead, the watch taps the wrist.
/// Near by the estimated distance when the thing has a known real size (Detection/Distance.swift):
/// vehicles within 4 m (they move), bicycles and scooters 2.5 m, people 2 m. Stairs, poles,
/// obstacles and furniture have no reliable size and keep the box rule (`isClose`).
/// Like `DoorAlertPolicy`: it must be seen in a few detection packets in a row (one stray box
/// is not enough), and each kind of thing has its own cooldown so a person walking ahead of
/// you doesn't buzz every second.
nonisolated struct ObjectAlertPolicy: Sendable {
    /// Packets in a row the thing must be seen in.
    var framesInARow = 3
    var cooldown: TimeInterval = 8
    var minimumConfidence = 0.5
    /// The camera's field of view, for distances (`CameraOptics.current` while it runs).
    var optics = CameraOptics.typical

    private var streak: [WatchObject: Int] = [:]
    private var lastAlert: [WatchObject: Date] = [:]

    /// How near a thing of a known size must be to tap the wrist, in metres; nil for the kinds
    /// without a reliable size, which use `isClose`.
    static func alertDistance(_ object: WatchObject) -> Double? {
        switch object {
        case .car: 4.0 // cars, buses, trucks, motorcycles: they move
        case .bicycle: 2.5 // bicycles and scooters
        case .person: 2.0
        case .stairs, .pole, .obstacle, .furniture: nil
        }
    }

    /// Close enough to matter, for things without a known size: tall in the picture, or big.
    static func isClose(_ box: CGRect) -> Bool {
        box.height >= 0.4 || box.width * box.height >= 0.12
    }

    /// Near enough to tap the wrist: within `alertDistance` when the thing has a known real size,
    /// otherwise within `depthDistance` when the depth model measured it (Depth/), else `isClose`.
    func isNear(_ id: String, box: CGRect, as object: WatchObject, depthMetres: Double? = nil) -> Bool {
        guard let limit = Self.alertDistance(object), let size = RealSize.of(id) else {
            if let depthMetres { return depthMetres <= Self.depthDistance(object) }
            return Self.isClose(box)
        }
        return Distance.metres(to: box, size: size, optics: optics) <= limit
    }

    /// For the kinds without a known size, measured by depth: steps 2 m, the rest 1.5 m.
    static func depthDistance(_ object: WatchObject) -> Double {
        object == .stairs ? 2.0 : 1.5
    }

    /// Straight ahead: the middle of the box is in the middle of the picture.
    static func isCentred(_ box: CGRect) -> Bool {
        (0.3...0.7).contains(box.midX)
    }

    /// Feeds one detection packet; returns the things to alert about now. `depthMetres`: the depth
    /// model's distance to an item, when it measured one in this frame (Depth/).
    mutating func update(_ items: [DetectionPacket.Item], at now: Date,
                         depthMetres: (DetectionPacket.Item) -> Double? = { _ in nil }) -> [WatchObject] {
        var seen = Set<WatchObject>()
        for item in items where item.conf >= minimumConfidence {
            guard let box = item.box, let object = WatchObject.matching(item.id), Self.isCentred(box),
                  isNear(item.id, box: box, as: object, depthMetres: depthMetres(item)) else { continue }
            seen.insert(object)
        }
        var alerts: [WatchObject] = []
        for object in WatchObject.allCases {
            guard seen.contains(object) else {
                streak[object] = 0
                continue
            }
            let count = (streak[object] ?? 0) + 1
            streak[object] = count
            let rested = lastAlert[object].map { now.timeIntervalSince($0) >= cooldown } ?? true
            if count >= framesInARow, rested {
                lastAlert[object] = now
                alerts.append(object)
            }
        }
        return alerts
    }
}

/// What the camera sees, as the watch's Digital Crown list.
nonisolated enum AroundList {
    static let maxItems = 12

    static func position(_ box: CGRect?) -> WatchItem.Position {
        guard let box else { return .around }
        if box.midX < 0.35 { return .left }
        if box.midX > 0.65 { return .right }
        return .ahead
    }

    /// Closest first (biggest boxes), then the whole-scene names; one entry per thing and place.
    /// Names that the "safe" filter would block are left out.
    static func items(_ packet: DetectionPacket, language: AppLanguage, vocabulary: Vocabulary,
                      safety: SafetyFilter?) -> [WatchItem] {
        let sorted = packet.items.sorted { lhs, rhs in
            area(lhs.box) > area(rhs.box)
        }
        var result: [WatchItem] = []
        var keys = Set<String>()
        for item in sorted {
            let place = position(item.box)
            guard keys.insert("\(item.id)/\(place.rawValue)").inserted else { continue }
            let name = vocabulary.name(item.id, language)
            if let safety, safety.isBlocked(name) { continue }
            result.append(WatchItem(id: item.id, name: name, position: place,
                                    close: item.box.map(ObjectAlertPolicy.isClose) ?? false))
            if result.count == maxItems { break }
        }
        return result
    }

    private static func area(_ box: CGRect?) -> CGFloat {
        box.map { $0.width * $0.height } ?? -1
    }
}
