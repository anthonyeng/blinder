import Foundation

// The taps on the wrist for each alert, by name. The watch plays them as WKHapticType
// (BlinderWatch/WatchModel.swift); plain names here so the phone's tests can check them too.

/// One tap, named after the WKHapticType it plays.
nonisolated enum WatchHaptic: String, Codable, CaseIterable, Sendable {
    case notification, directionUp, directionDown, success, failure, retry, start, stop, click
}

/// Which taps each alert plays. 12-02 (iPhone 15 + Watch SE): the old `.retry`, `.click` and
/// single `.failure` taps were too weak to notice while walking, so every alert now uses the
/// strong ones (`.notification`, `.directionUp`, `.directionDown`), in a pattern of its own so it
/// can be told apart without looking.
nonisolated enum WatchHapticPattern {
    /// Time between two taps of one pattern.
    static let gapMilliseconds = 300

    /// Door ahead: three strong taps.
    static let door: [WatchHaptic] = [.notification, .notification, .notification]

    static func object(_ object: WatchObject) -> [WatchHaptic] {
        switch object {
        case .car: [.notification, .directionUp, .notification, .directionUp]
        case .bicycle: [.directionUp, .directionUp, .directionUp]
        case .person: [.directionUp, .directionUp]
        case .pole: [.directionUp, .notification]
        case .obstacle: [.notification, .notification]
        case .stairs: [.directionDown, .directionDown, .directionDown]
        case .furniture: [.directionUp, .click]
        }
    }

    /// A sound the phone heard: warning sounds (siren, horn, alarm…) strong, everyday ones lighter.
    static func sound(warning: Bool) -> [WatchHaptic] {
        warning ? [.notification, .directionUp, .notification] : [.directionUp, .click, .click]
    }
}
