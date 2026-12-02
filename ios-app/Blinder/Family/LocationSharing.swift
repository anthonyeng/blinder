import CoreLocation
import Foundation

/// When a new fix is worth sending: every 60 s, or as soon as the person has moved 50 m from the last
/// one sent, whichever comes first.
nonisolated struct LocationThrottle {
    struct Kept: Equatable {
        var latitude: Double
        var longitude: Double
        var at: Double
    }

    var minInterval = 60.0
    var minDistance = 50.0
    private(set) var last: Kept?

    /// Whether to keep this fix; when it does, it becomes the last one.
    mutating func shouldRecord(latitude: Double, longitude: Double, at time: Double) -> Bool {
        if let last, time - last.at < minInterval,
           Self.metres(from: (last.latitude, last.longitude), to: (latitude, longitude)) < minDistance {
            return false
        }
        last = Kept(latitude: latitude, longitude: longitude, at: time)
        return true
    }

    /// 60 s since the last fix kept (or none yet): time to ask for a fresh one.
    func isDue(at time: Double) -> Bool {
        guard let last else { return true }
        return time - last.at >= minInterval
    }

    mutating func reset() { last = nil }

    /// Great-circle distance (haversine), in metres.
    static func metres(from a: (Double, Double), to b: (Double, Double)) -> Double {
        let radius = 6_371_000.0
        let lat1 = a.0 * .pi / 180, lat2 = b.0 * .pi / 180
        let dLat = lat2 - lat1, dLon = (b.1 - a.1) * .pi / 180
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * radius * asin(min(1, sqrt(h)))
    }
}

/// The points waiting to be sent: at most 20, oldest first. While offline the oldest are dropped,
/// so the family gets the most recent 20 when the connection comes back.
nonisolated struct LocationBatcher {
    static let maxPoints = 20
    private(set) var points: [LocationPoint] = []

    mutating func add(_ point: LocationPoint) {
        points.append(point)
        if points.count > Self.maxPoints {
            points.removeFirst(points.count - Self.maxPoints)
        }
    }

    /// What one POST carries (1...20 points, oldest first); nil when there is nothing to send.
    var batch: [LocationPoint]? {
        points.isEmpty ? nil : Array(points.prefix(Self.maxPoints))
    }

    /// The server has these: they leave the buffer (points added meanwhile stay).
    mutating func delivered(_ sent: [LocationPoint]) {
        let done = Set(sent)
        points.removeAll { done.contains($0) }
    }

    mutating func clear() { points.removeAll() }
}

/// The fixes on their way to POST /api/device/location: the throttle decides which to keep, the
/// buffer holds up to 20 while the server can't be reached, and each send carries all of them.
final class LocationOutbox {
    static let retryDelay = 15.0
    static let unsupportedDelay = 300.0
    /// Fixes less accurate than this are not sent.
    static let worstAccuracy = 150.0

    var transport: () -> (any FamilyTransport)? = { nil }
    private let now: () -> Double
    private(set) var throttle = LocationThrottle()
    private(set) var buffer = LocationBatcher()
    private var inFlight = false
    private var notBefore = -Double.infinity
    /// POSTs that reached the server (for the tests and the log).
    private(set) var batchesSent = 0

    init(now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
    }

    /// A new fix: kept when it is 60 s or 50 m from the last one kept. True when kept.
    @discardableResult
    func offer(_ fix: LocationPoint) -> Bool {
        guard fix.accuracyM >= 0, fix.accuracyM <= Self.worstAccuracy,
              throttle.shouldRecord(latitude: fix.latitude, longitude: fix.longitude, at: now())
        else { return false }
        buffer.add(fix)
        return true
    }

    /// No fix kept for 60 s.
    var isDue: Bool { throttle.isDue(at: now()) }

    /// Sends what is waiting (all of it, oldest first), unless a send is under way or the last one
    /// failed less than 15 s ago (5 minutes after a 404: a server without the family routes).
    func flush() async {
        guard !inFlight, now() >= notBefore, let batch = buffer.batch, let transport = transport() else { return }
        inFlight = true
        defer { inFlight = false }
        do {
            try await transport.sendLocations(batch)
            buffer.delivered(batch)
            batchesSent += 1
        } catch {
            switch FamilyCallFailure(error) {
            case .retry: notBefore = now() + Self.retryDelay
            case .notSupported: notBefore = now() + Self.unsupportedDelay
            case .drop: buffer.delivered(batch) // the server will refuse these again
            }
            Log.network.notice("Location not sent: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The switch went off: the points not sent yet are forgotten.
    func clear() {
        buffer.clear()
        throttle.reset()
    }
}

/// "Share my location with my family": while it is on and Blinder runs in the foreground, CoreLocation
/// (When In Use, never in the background) gives a fix every 60 s or after 50 m, and the fixes go to
/// POST /api/device/location in batches (`LocationOutbox`). Turning it off stops the updates and
/// forgets the points not sent yet.
final class LocationSharer: NSObject, CLLocationManagerDelegate {
    enum Access: Equatable {
        case notAsked, allowed, denied
    }

    private(set) var access: Access = .notAsked
    private(set) var isRunning = false
    let outbox: LocationOutbox
    var transport: () -> (any FamilyTransport)? {
        get { outbox.transport }
        set { outbox.transport = newValue }
    }
    /// Called when the person answers the system's location question.
    var onAccessChanged: () -> Void = {}

    private let manager = CLLocationManager()
    private let now: () -> Double
    private var lastRestart = -Double.infinity

    init(now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
        outbox = LocationOutbox(now: now)
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = 10 // a person standing still gives no updates; 50 m is decided by the throttle
        manager.activityType = .fitness // on foot
        access = Self.access(manager.authorizationStatus)
    }

    /// Shows the system question (the reason is NSLocationWhenInUseUsageDescription, EN/FR/AR).
    func requestPermission() {
        guard manager.authorizationStatus == .notDetermined else { return }
        manager.requestWhenInUseAuthorization()
    }

    /// Called every second by the family link: starts or stops with the switch, asks for a fresh
    /// fix when 60 s passed without one, and sends what is waiting.
    func update(enabled: Bool) {
        guard enabled, access == .allowed else {
            stop(forget: !enabled)
            return
        }
        if !isRunning {
            isRunning = true
            lastRestart = now()
            manager.startUpdatingLocation()
        } else if outbox.isDue, now() - lastRestart >= 30 {
            // Standing still: no update comes by itself. Restarting gives one fresh fix at once.
            lastRestart = now()
            manager.stopUpdatingLocation()
            manager.startUpdatingLocation()
        }
        Task { await outbox.flush() }
    }

    /// Stops the updates. `forget`: the switch was turned off, so the points not sent yet are
    /// dropped (nothing reaches the family after "off").
    func stop(forget: Bool) {
        if isRunning {
            isRunning = false
            manager.stopUpdatingLocation()
        }
        if forget { outbox.clear() }
    }

    private func received(_ fix: LocationPoint) {
        guard isRunning, outbox.offer(fix) else { return }
        Task { await outbox.flush() }
    }

    nonisolated static func access(_ status: CLAuthorizationStatus) -> Access {
        switch status {
        case .authorizedWhenInUse, .authorizedAlways: .allowed
        case .notDetermined: .notAsked
        default: .denied
        }
    }

    nonisolated static func point(_ location: CLLocation) -> LocationPoint {
        LocationPoint(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude,
                      accuracyM: (location.horizontalAccuracy * 10).rounded() / 10,
                      recordedAt: APITime.string(from: location.timestamp))
    }

    // MARK: CLLocationManagerDelegate (called on the main thread, where the manager was made)

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // A fresh start can hand over a cached fix first: only fixes from the last 30 s count.
        let points = locations.filter { $0.horizontalAccuracy >= 0 && -$0.timestamp.timeIntervalSinceNow < 30 }
            .map(Self.point)
        Task { @MainActor in
            for point in points {
                self.received(point)
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        Log.app.notice("Location sharing: no fix (\(error.localizedDescription, privacy: .public))")
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let access = Self.access(manager.authorizationStatus)
        Task { @MainActor in
            self.access = access
            if access != .allowed { self.stop(forget: false) }
            self.onAccessChanged()
        }
    }
}
