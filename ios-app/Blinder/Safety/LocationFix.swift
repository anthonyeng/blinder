import CoreLocation

/// Where the phone is, for a danger alert: one CoreLocation fix (When In Use), waited for at most
/// 3 s. The permission is asked when the camera first starts, never in the middle of an emergency.
final class LocationFix: NSObject, CLLocationManagerDelegate {
    nonisolated struct Fix: Sendable, Equatable {
        let latitude: Double
        let longitude: Double
        let accuracyM: Double
    }

    private let manager = CLLocationManager()
    private var waiters: [CheckedContinuation<Fix?, Never>] = []

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
    }

    var needsPermission: Bool { manager.authorizationStatus == .notDetermined }

    private var isAuthorized: Bool {
        [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus)
    }

    /// Shows the system prompt (the reason is NSLocationWhenInUseUsageDescription, EN/FR/AR).
    func requestPermission() {
        guard needsPermission else { return }
        manager.requestWhenInUseAuthorization()
    }

    /// A fresh fix, or the last known one if it is under 2 minutes old when no fresh one comes
    /// within `timeout`; nil without permission.
    func current(timeout: Double = 3) async -> Fix? {
        guard isAuthorized else { return nil }
        manager.requestLocation()
        let timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled else { return }
            self?.finish(with: self?.recentCachedFix())
        }
        defer { timer.cancel() }
        return await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func recentCachedFix() -> Fix? {
        guard let location = manager.location, location.horizontalAccuracy >= 0,
              -location.timestamp.timeIntervalSinceNow < 120
        else { return nil }
        return Self.fix(location)
    }

    private func finish(with fix: Fix?) {
        let waiting = waiters
        waiters.removeAll()
        waiting.forEach { $0.resume(returning: fix) }
    }

    nonisolated private static func fix(_ location: CLLocation) -> Fix {
        Fix(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude,
            accuracyM: (location.horizontalAccuracy * 10).rounded() / 10)
    }

    // MARK: CLLocationManagerDelegate (called on the main thread, where the manager was made)

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last, location.horizontalAccuracy >= 0 else { return }
        let fix = Self.fix(location)
        Task { @MainActor in self.finish(with: fix) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        Log.app.error("Location fix failed: \(error.localizedDescription, privacy: .public)")
        // The timer still answers with the last known fix, if any.
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {}
}
