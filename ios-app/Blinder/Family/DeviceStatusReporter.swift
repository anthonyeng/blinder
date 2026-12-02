import Foundation
import Network
import UIKit

/// What the family panel shows about the phone (POST /api/device/status): battery, camera, live
/// video, heat, network and app version. Sent every 60 s while Blinder is in the foreground, and at
/// once (within the family link's 1 s tick) when the camera or the live video starts or stops, or the
/// battery crosses 20 % or 10 %.
final class DeviceStatusReporter {
    static let interval = 60.0
    /// After a failed send (offline): wait this long before trying again.
    static let retryDelay = 15.0
    /// After a 404 (a server without the family routes): ask again this much later.
    static let unsupportedDelay = 300.0

    /// The current status, made when it is checked.
    var current: () -> DeviceStatus
    var transport: () -> (any FamilyTransport)?
    private let now: () -> Double

    private(set) var lastSent: DeviceStatus?
    private var lastSentAt = -Double.infinity
    private var notBefore = -Double.infinity
    private var inFlight = false
    /// Sends completed (for the tests and the log).
    private(set) var sentCount = 0

    init(current: @escaping () -> DeviceStatus, transport: @escaping () -> (any FamilyTransport)?,
         now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.current = current
        self.transport = transport
        self.now = now
    }

    /// Sends when it is time (60 s), or at once when the camera, the live video or the battery band
    /// changed since the last status the server got. `force`: at the start of a session.
    func check(force: Bool = false) async {
        guard !inFlight else { return }
        let time = now()
        let status = current()
        let due = force || time - lastSentAt >= Self.interval || Self.needsImmediateSend(last: lastSent, now: status)
        guard due, time >= notBefore, let transport = transport() else { return }
        inFlight = true
        defer { inFlight = false }
        do {
            try await transport.sendDeviceStatus(status)
            lastSent = status
            lastSentAt = time
            sentCount += 1
        } catch {
            let failure = FamilyCallFailure(error)
            notBefore = time + (failure == .notSupported ? Self.unsupportedDelay : Self.retryDelay)
            Log.network.notice("Device status not sent: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Forget what was sent (a new sign-in): the next check sends at once.
    func reset() {
        lastSent = nil
        lastSentAt = -.infinity
        notBefore = -.infinity
    }

    // MARK: - When to send at once

    /// The camera or live video changed, or the battery crossed 20 % or 10 % (either way).
    nonisolated static func needsImmediateSend(last: DeviceStatus?, now: DeviceStatus) -> Bool {
        guard let last else { return true }
        return last.cameraOn != now.cameraOn || last.streaming != now.streaming
            || batteryBand(last.batteryLevel) != batteryBand(now.batteryLevel)
    }

    /// 2: 20 % or more, 1: 10–19 %, 0: under 10 %, -1: unknown.
    nonisolated static func batteryBand(_ level: Double?) -> Int {
        guard let level else { return -1 }
        if level >= 0.2 - 1e-9 { return 2 }
        return level >= 0.1 - 1e-9 ? 1 : 0
    }

    // MARK: - Building the status

    nonisolated static func batteryLevel(_ raw: Float) -> Double? {
        guard raw >= 0 else { return nil } // -1: unknown, or monitoring off
        return (Double(raw) * 100).rounded() / 100
    }

    nonisolated static func batteryState(_ state: UIDevice.BatteryState) -> DeviceStatus.BatteryState {
        switch state {
        case .unplugged: .unplugged
        case .charging: .charging
        case .full: .full
        case .unknown: .unknown
        @unknown default: .unknown
        }
    }

    nonisolated static func thermal(_ state: ProcessInfo.ThermalState) -> DeviceStatus.Thermal {
        switch state {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        @unknown default: .serious
        }
    }

    /// The path's own interface first; behind a VPN (Tailscale) the path uses "other", so the
    /// interfaces it can use decide.
    nonisolated static func network(satisfied: Bool, uses: (NWInterface.InterfaceType) -> Bool,
                                    available: [NWInterface.InterfaceType]) -> DeviceStatus.Network {
        guard satisfied else { return .none }
        let order: [(NWInterface.InterfaceType, DeviceStatus.Network)] = [
            (.wifi, .wifi), (.cellular, .cellular), (.wiredEthernet, .wired),
        ]
        if let used = order.first(where: { uses($0.0) }) { return used.1 }
        if let listed = order.first(where: { available.contains($0.0) }) { return listed.1 }
        return .wifi // connected through something else (the simulator's loopback, a VPN only)
    }

    /// "1.4 (27)"
    nonisolated static func appVersion(_ info: [String: Any]?) -> String {
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    /// The camera is on while the stream runs; live video only over LiveKit.
    static func camera(_ state: StreamController.State) -> (cameraOn: Bool, streaming: Bool) {
        switch state {
        case .running(.liveKit): (true, true)
        case .running(.httpUpload): (true, false)
        case .starting, .stopped, .failed: (false, false)
        }
    }
}

/// The network the phone is on right now (NWPathMonitor), for the status.
final class NetworkWatcher {
    private(set) var network: DeviceStatus.Network = .none
    private var monitor: NWPathMonitor?

    func start() {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        self.monitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            let kind = DeviceStatusReporter.network(satisfied: path.status == .satisfied, uses: path.usesInterfaceType,
                                                    available: path.availableInterfaces.map(\.type))
            Task { @MainActor in self?.network = kind }
        }
        monitor.start(queue: DispatchQueue(label: "edu.blinder.family.network"))
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
    }
}
