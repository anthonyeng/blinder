import XCTest
@testable import Blinder

/// 12-02 (iPhone 15 + Watch SE: "the Apple Watch is not ringing"): how a wrist alert leaves the
/// phone (Watch/WatchAlertRoute.swift), the taps each one plays on the watch
/// (Shared/WatchHaptics.swift), and the Settings line that says whether the wrist can tap.
final class WatchAlertRouteTests: XCTestCase {
    private let appOpen = WatchAlertRoute.Link(activated: true, paired: true, watchAppInstalled: true, reachable: true)
    private var appClosed: WatchAlertRoute.Link {
        var link = appOpen
        link.reachable = false
        return link
    }

    // MARK: - Routes

    func testARunningWatchAppGetsTheMessage() {
        for urgent in [true, false] {
            for allowed in [true, false] {
                XCTAssertEqual(WatchAlertRoute.decide(appOpen, urgent: urgent, notificationsAllowed: allowed), .send)
            }
        }
    }

    /// The old behaviour was to drop these silently: now an urgent one becomes a notification on
    /// the phone (shown on the watch while the phone is locked).
    func testAClosedWatchAppGetsUrgentAlertsAsANotification() {
        XCTAssertEqual(WatchAlertRoute.decide(appClosed, urgent: true, notificationsAllowed: true), .notify(.notReachable))
        XCTAssertEqual(WatchAlertRoute.decide(appClosed, urgent: true, notificationsAllowed: false), .drop(.notReachable))
    }

    func testEverydayNewsWaitsInTheQueue() {
        XCTAssertEqual(WatchAlertRoute.decide(appClosed, urgent: false, notificationsAllowed: true), .queue(.notReachable))
        XCTAssertEqual(WatchAlertRoute.decide(appClosed, urgent: false, notificationsAllowed: false), .queue(.notReachable))
    }

    /// sendMessage failed (the watch app closed in between): the same fallbacks, with the reason.
    func testAFailedSendFallsBackLikeAClosedApp() {
        XCTAssertEqual(WatchAlertRoute.decide(appOpen, urgent: true, notificationsAllowed: true, sendFailed: true),
                       .notify(.sendFailed))
        XCTAssertEqual(WatchAlertRoute.decide(appOpen, urgent: false, notificationsAllowed: true, sendFailed: true),
                       .queue(.sendFailed))
        XCTAssertEqual(WatchAlertRoute.decide(appOpen, urgent: true, notificationsAllowed: false, sendFailed: true),
                       .drop(.sendFailed))
    }

    func testNoWatchNoAppOrNoSessionDropsWithItsReason() {
        var link = appOpen
        link.watchAppInstalled = false
        XCTAssertEqual(WatchAlertRoute.decide(link, urgent: true, notificationsAllowed: true), .drop(.notInstalled))
        link.paired = false
        XCTAssertEqual(WatchAlertRoute.decide(link, urgent: true, notificationsAllowed: true), .drop(.notPaired))
        XCTAssertEqual(WatchAlertRoute.decide(.none, urgent: true, notificationsAllowed: true), .drop(.notActivated))
    }

    func testLogNamesOfTheFallbacks() {
        XCTAssertEqual(WatchAlertRoute.send.fallbackName, "message")
        XCTAssertEqual(WatchAlertRoute.notify(.notReachable).fallbackName, "notification")
        XCTAssertEqual(WatchAlertRoute.queue(.notReachable).fallbackName, "userinfo")
        XCTAssertEqual(WatchAlertRoute.drop(.notPaired).fallbackName, "none")
        XCTAssertEqual(WatchAlertRoute.Reason.notReachable.rawValue, "not_reachable")
        XCTAssertEqual(WatchAlertRoute.Reason.sendFailed.rawValue, "send_failed")
    }

    // MARK: - Which alerts are urgent

    func testDoorsThingsAheadDepthAndWarningSoundsAreUrgent() {
        XCTAssertTrue(WatchAlertKind.door.isUrgent)
        for object in WatchObject.allCases {
            XCTAssertTrue(WatchAlertKind.object(object).isUrgent, "\(object)")
        }
        XCTAssertTrue(WatchAlertKind.depth(.obstacle).isUrgent)
        XCTAssertTrue(WatchAlertKind.depth(.stairs).isUrgent)
        XCTAssertTrue(WatchAlertKind.sound(kind: "siren", warning: true).isUrgent)
        XCTAssertFalse(WatchAlertKind.sound(kind: "doorbell", warning: false).isUrgent)
    }

    func testOneNotificationPerKindReplacesTheLast() {
        XCTAssertEqual(WatchAlertKind.door.notificationID, "blinder.wrist.door")
        XCTAssertEqual(WatchAlertKind.object(.car).notificationID, "blinder.wrist.object.car")
        XCTAssertEqual(WatchAlertKind.depth(.obstacle).logName, "depth.obstacle")
        XCTAssertEqual(WatchAlertKind.sound(kind: "siren", warning: true).logName, "sound.siren")
        XCTAssertTrue(WatchAlertKind.door.notificationID.hasPrefix(WatchAlertKind.notificationPrefix))
    }

    // MARK: - Taps on the watch

    private let strong: Set<WatchHaptic> = [.notification, .directionUp, .directionDown]

    /// Door, vehicle, obstacle and warning sounds: at least two taps, and strong ones (the old
    /// `.retry` / single `.failure` taps went unnoticed while walking).
    func testDangerAlertsTapStrongAndMoreThanOnce() {
        let patterns: [String: [WatchHaptic]] = [
            "door": WatchHapticPattern.door,
            "car": WatchHapticPattern.object(.car),
            "obstacle": WatchHapticPattern.object(.obstacle),
            "stairs": WatchHapticPattern.object(.stairs),
            "warning sound": WatchHapticPattern.sound(warning: true),
        ]
        for (name, taps) in patterns {
            XCTAssertGreaterThanOrEqual(taps.count, 2, name)
            XCTAssertTrue(taps.allSatisfy(strong.contains), "\(name): \(taps)")
            XCTAssertTrue(taps.contains(.notification) || taps.contains(.directionUp) || taps.contains(.directionDown), name)
        }
        XCTAssertEqual(WatchHapticPattern.door, [.notification, .notification, .notification])
    }

    func testEveryAlertTapsAndStartsWithAStrongTap() {
        let all = WatchObject.allCases.map(WatchHapticPattern.object) + [WatchHapticPattern.door,
                                                                         WatchHapticPattern.sound(warning: true),
                                                                         WatchHapticPattern.sound(warning: false)]
        for taps in all {
            XCTAssertGreaterThanOrEqual(taps.count, 2)
            XCTAssertTrue(strong.contains(taps[0]), "\(taps)")
        }
    }

    /// Patterns tell the things apart without looking: no two categories share one.
    func testEachCategoryHasItsOwnPattern() {
        let all = WatchObject.allCases.map(WatchHapticPattern.object) + [WatchHapticPattern.door,
                                                                         WatchHapticPattern.sound(warning: true),
                                                                         WatchHapticPattern.sound(warning: false)]
        XCTAssertEqual(Set(all.map { $0.map(\.rawValue).joined(separator: ",") }).count, all.count)
    }

    // MARK: - Settings → Apple Watch

    func testTheSettingsLineSaysWhetherTheWristCanTap() {
        XCTAssertEqual(WatchConnection(appOpen), .open)
        XCTAssertEqual(WatchConnection(appClosed), .closed)
        var noApp = appClosed
        noApp.watchAppInstalled = false
        XCTAssertEqual(WatchConnection(noApp), .notInstalled)
        var noWatch = noApp
        noWatch.paired = false
        XCTAssertEqual(WatchConnection(noWatch), .noWatch)
        XCTAssertEqual(WatchConnection(.none), .noWatch)

        XCTAssertEqual(WatchConnection.open.text(.english), "Watch app open — alerts on")
        XCTAssertEqual(WatchConnection.closed.text(.english), "Open Blinder on the watch to get taps")
        let cases: [WatchConnection] = [.open, .closed, .notInstalled, .noWatch]
        for language in AppLanguage.allCases {
            let texts = cases.map { $0.text(language) }
            XCTAssertFalse(texts.contains(where: \.isEmpty), "\(language)")
            XCTAssertEqual(Set(texts).count, cases.count, "\(language): four different lines")
        }
    }

    @MainActor
    func testTheSharedStateFollowsTheLink() {
        let state = WatchConnectionState()
        XCTAssertEqual(state.connection, .noWatch)
        state.update(WatchConnection(appOpen))
        XCTAssertEqual(state.connection, .open)
    }
}
