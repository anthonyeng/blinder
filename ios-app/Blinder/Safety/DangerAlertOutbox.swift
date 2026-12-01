import Foundation

/// Sends danger alerts and their cancellations so that a Wi-Fi blip never loses one: a failed send
/// is retried with backoff (1, 2, 4, 8, then every 15 s) for up to 5 minutes before giving up.
///
/// Retried: no connection, timeouts, 5xx, 408 and 429. Not retried: a refused token (401/403, the
/// app signs out) and other 4xx, which would fail the same way again. A 413 or 422 with a snapshot
/// is retried once without it, so a picture the server does not take never costs the alert.
final class DangerAlertOutbox {
    nonisolated struct RetryPolicy: Sendable {
        /// Wait before the 1st, 2nd, ... retry; the last one repeats.
        var delays: [Double] = [1, 2, 4, 8, 15]
        /// Stop retrying an alert after this many seconds and tell the person.
        var giveUpAfter: Double = 300
        /// A cancellation matters less than the alert itself: 2 minutes.
        var cancelGiveUpAfter: Double = 120

        func delay(beforeRetry retry: Int) -> Double {
            delays[min(max(retry - 1, 0), delays.count - 1)]
        }
    }

    enum SendResult: Equatable {
        /// Delivered. `id` is nil only if the server's answer could not be read (it was still a 2xx).
        case sent(id: String?)
        /// `cancelPending()` was called before it could be delivered: nothing reached the family.
        case cancelled
        /// Not delivered (gave up after retrying, or an error that retrying cannot fix).
        case failed
    }

    private let transport: () -> (any DangerAlertTransport)?
    private let policy: RetryPolicy
    private let sleep: (Double) async throws -> Void
    private let now: () -> Double
    private var cancelRequested = false
    /// How many attempts the last `send` made (for the tests and the log).
    private(set) var lastAttempts = 0

    init(transport: @escaping () -> (any DangerAlertTransport)?, policy: RetryPolicy = RetryPolicy(),
         sleep: @escaping (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
         now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.transport = transport
        self.policy = policy
        self.sleep = sleep
        self.now = now
    }

    /// Sends the alert, retrying as described above. `onRetrying` is called once, after the
    /// first failed attempt, so the person can be told it is still being tried.
    func send(_ alert: DangerAlertRequest, onRetrying: () -> Void = {}) async -> SendResult {
        cancelRequested = false
        var alert = alert
        let started = now()
        var attempt = 0
        var toldRetrying = false
        while true {
            if cancelRequested { return .cancelled }
            attempt += 1
            lastAttempts = attempt
            guard let transport = transport() else {
                Log.network.error("Danger alert not sent: signed out")
                return .failed
            }
            do {
                let response = try await transport.sendDangerAlert(alert)
                Log.network.notice("Danger alert \(alert.kind.rawValue, privacy: .public) sent after \(attempt) attempt(s)")
                return .sent(id: response.id)
            } catch is DecodingError {
                return .sent(id: nil) // the server said 2xx: it has the alert, we just can't read its id
            } catch {
                Log.network.error("Danger alert attempt \(attempt) failed: \(error.localizedDescription, privacy: .public)")
                if Self.isPayloadRefused(error), alert.snapshotJpeg != nil {
                    alert.snapshotJpeg = nil
                    continue
                }
                guard Self.isRetryable(error) else { return .failed }
            }
            if cancelRequested { return .cancelled }
            if !toldRetrying {
                toldRetrying = true
                onRetrying()
            }
            let delay = policy.delay(beforeRetry: attempt)
            guard now() - started + delay <= policy.giveUpAfter else { return .failed }
            do {
                try await sleep(delay)
            } catch {
                return .cancelled // the task was cancelled
            }
        }
    }

    /// Stops a `send` that is still retrying: the alert is dropped, not delivered.
    func cancelPending() {
        cancelRequested = true
    }

    /// Cancels a delivered alert on the server, retrying for up to 2 minutes. Returns whether
    /// the server confirmed it.
    func cancel(id: String) async -> Bool {
        let started = now()
        var attempt = 0
        while true {
            attempt += 1
            guard let transport = transport() else { return false }
            do {
                _ = try await transport.cancelDangerAlert(id: id)
                return true
            } catch is DecodingError {
                return true
            } catch {
                Log.network.error("Danger alert cancel attempt \(attempt) failed: \(error.localizedDescription, privacy: .public)")
                guard Self.isRetryable(error) else { return false }
            }
            let delay = policy.delay(beforeRetry: attempt)
            guard now() - started + delay <= policy.cancelGiveUpAfter else { return false }
            do {
                try await sleep(delay)
            } catch {
                return false
            }
        }
    }

    /// Network trouble, a busy or broken server: worth trying again.
    nonisolated static func isRetryable(_ error: any Error) -> Bool {
        if let error = error as? APIError {
            switch error {
            case let .http(status, _): return status >= 500 || status == 408 || status == 429
            case .badResponse: return true
            case .signedOut, .invalidServerURL: return false
            }
        }
        return error is URLError || (error as NSError).domain == NSURLErrorDomain
    }

    /// The server would not take this body (too large, or a field it rejects).
    nonisolated static func isPayloadRefused(_ error: any Error) -> Bool {
        if case let .http(status, _) = error as? APIError {
            return status == 413 || status == 422
        }
        return false
    }
}
