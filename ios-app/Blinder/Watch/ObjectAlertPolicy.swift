import CoreGraphics
import Foundation

/// When something other than a door is close and straight ahead, the watch taps the wrist.
/// Like `DoorAlertPolicy`: it must be seen in a few detection packets in a row (one stray box
/// is not enough), and each kind of thing has its own cooldown so a person walking ahead of
/// you doesn't buzz every second.
nonisolated struct ObjectAlertPolicy: Sendable {
    /// Packets in a row the thing must be seen in.
    var framesInARow = 3
    var cooldown: TimeInterval = 8
    var minimumConfidence = 0.5

    private var streak: [WatchObject: Int] = [:]
    private var lastAlert: [WatchObject: Date] = [:]

    /// Close enough to matter: tall in the picture, or big.
    static func isClose(_ box: CGRect) -> Bool {
        box.height >= 0.4 || box.width * box.height >= 0.12
    }

    /// Straight ahead: the middle of the box is in the middle of the picture.
    static func isCentred(_ box: CGRect) -> Bool {
        (0.3...0.7).contains(box.midX)
    }

    /// Feeds one detection packet; returns the things to alert about now.
    mutating func update(_ items: [DetectionPacket.Item], at now: Date) -> [WatchObject] {
        var seen = Set<WatchObject>()
        for item in items where item.conf >= minimumConfidence {
            guard let box = item.box, Self.isClose(box), Self.isCentred(box),
                  let object = WatchObject.matching(item.id) else { continue }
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
