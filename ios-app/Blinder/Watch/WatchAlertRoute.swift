import Foundation
import Observation

// How a wrist alert gets from the phone to the watch (12-02, iPhone 15 + Watch SE: "the Apple
// Watch is not ringing"). WatchConnectivity's sendMessage only reaches a watch app that is
// running (open, or kept running by its extended runtime session, BlinderWatch/WatchRecorder.swift
// → AlertRuntime); the phone used to drop every alert silently otherwise. Now each alert is
// routed here, and every route is logged (`watch.alert_sent` / `watch.alert_dropped`).

/// One wrist alert, as the phone hands it to the watch.
nonisolated enum WatchAlertKind: Equatable, Sendable {
    case door
    /// Something close and straight ahead (ObjectAlertPolicy).
    case object(WatchObject)
    /// A depth warning (Depth/), shown on the wrist as one of the object categories.
    case depth(WatchObject)
    /// A sound the phone heard (Sound/); `warning`: siren, horn, alarm… rather than an everyday one.
    case sound(kind: String, warning: Bool)

    /// For the logs: "door", "object.car", "depth.obstacle", "sound.siren".
    var logName: String {
        switch self {
        case .door: "door"
        case let .object(object): "object.\(object.rawValue)"
        case let .depth(object): "depth.\(object.rawValue)"
        case let .sound(kind, _): "sound.\(kind)"
        }
    }

    /// Something to act on now: tap the wrist now (or show it on the locked phone), never later.
    /// Everyday sounds (knocking, doorbell, dog, baby) are news that can wait for the watch app.
    var isUrgent: Bool {
        switch self {
        case .door, .object, .depth: true
        case let .sound(_, warning): warning
        }
    }

    /// One notification per kind: a newer one replaces the last instead of piling up.
    var notificationID: String { "\(Self.notificationPrefix)\(logName)" }

    static let notificationPrefix = "blinder.wrist."
}

/// What the phone does with one wrist alert.
nonisolated enum WatchAlertRoute: Equatable, Sendable {
    /// The watch app runs: WatchConnectivity message, the wrist taps now.
    case send
    /// The watch app can't be reached: a notification on the phone, which iOS shows (and taps)
    /// on the watch when the phone is locked.
    case notify(Reason)
    /// The watch app can't be reached and it can wait: queued (transferUserInfo), delivered when
    /// the watch app next runs.
    case queue(Reason)
    /// Nothing can carry it.
    case drop(Reason)

    enum Reason: String, Sendable {
        case notActivated = "not_activated"
        case notPaired = "not_paired"
        case notInstalled = "not_installed"
        case notReachable = "not_reachable"
        /// sendMessage was tried and failed (the watch app closed in between).
        case sendFailed = "send_failed"
    }

    /// The WatchConnectivity session as the phone sees it.
    struct Link: Equatable, Sendable {
        var activated: Bool
        var paired: Bool
        var watchAppInstalled: Bool
        var reachable: Bool

        static let none = Link(activated: false, paired: false, watchAppInstalled: false, reachable: false)
    }

    /// - Parameters:
    ///   - urgent: `WatchAlertKind.isUrgent`.
    ///   - notificationsAllowed: the person allowed Blinder's notifications on the phone.
    ///   - sendFailed: sendMessage was already tried for this alert and failed.
    static func decide(_ link: Link, urgent: Bool, notificationsAllowed: Bool, sendFailed: Bool = false) -> WatchAlertRoute {
        guard link.activated else { return .drop(.notActivated) }
        guard link.paired else { return .drop(.notPaired) }
        guard link.watchAppInstalled else { return .drop(.notInstalled) }
        if link.reachable, !sendFailed { return .send }
        let reason: Reason = sendFailed ? .sendFailed : .notReachable
        if !urgent { return .queue(reason) }
        return notificationsAllowed ? .notify(reason) : .drop(reason)
    }

    /// The `fallback=` of the log line.
    var fallbackName: String {
        switch self {
        case .send: "message"
        case .notify: "notification"
        case .queue: "userinfo"
        case .drop: "none"
        }
    }
}

/// Settings → Apple Watch: can the wrist tap right now?
nonisolated enum WatchConnection: Equatable, Sendable {
    /// No Apple Watch paired with this phone (or WatchConnectivity not ready yet).
    case noWatch
    /// A watch, but Blinder is not installed on it.
    case notInstalled
    /// Installed, but the watch app is not running: taps only as notifications while the phone is locked.
    case closed
    /// The watch app runs: alerts tap the wrist.
    case open

    init(_ link: WatchAlertRoute.Link) {
        self = if !link.activated || !link.paired {
            .noWatch
        } else if !link.watchAppInstalled {
            .notInstalled
        } else {
            link.reachable ? .open : .closed
        }
    }

    func text(_ language: AppLanguage) -> String {
        switch (self, language) {
        case (.open, .english): "Watch app open — alerts on"
        case (.open, .french): "App de la montre ouverte — alertes activées"
        case (.open, .arabic): "تطبيق الساعة مفتوح — التنبيهات مفعّلة"
        case (.closed, .english): "Open Blinder on the watch to get taps"
        case (.closed, .french): "Ouvrez Blinder sur la montre pour recevoir les vibrations"
        case (.closed, .arabic): "افتح بليندر على الساعة لتصلك الاهتزازات"
        case (.notInstalled, .english): "Install Blinder on the watch from the Watch app"
        case (.notInstalled, .french): "Installez Blinder sur la montre depuis l'app Watch"
        case (.notInstalled, .arabic): "ثبّت بليندر على الساعة من تطبيق Watch"
        case (.noWatch, .english): "No Apple Watch paired"
        case (.noWatch, .french): "Aucune Apple Watch jumelée"
        case (.noWatch, .arabic): "لا توجد ساعة Apple Watch مقترنة"
        }
    }

    var symbol: String {
        switch self {
        case .open: "applewatch.radiowaves.left.and.right"
        case .closed: "applewatch.slash"
        case .notInstalled: "applewatch"
        case .noWatch: "applewatch.slash"
        }
    }
}

/// The phone's view of the watch link, for Settings (WatchLink keeps it current).
@Observable
final class WatchConnectionState {
    static let shared = WatchConnectionState()

    private(set) var connection: WatchConnection = .noWatch

    func update(_ connection: WatchConnection) {
        if connection != self.connection { self.connection = connection }
    }
}
