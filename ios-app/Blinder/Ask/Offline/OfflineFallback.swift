import Foundation

/// When a question is answered by the phone's own model (FastVLM) instead of the server.
/// Pure rules, no MLX: BlinderTests/OfflineFallbackTests.swift checks them on the simulator.
nonisolated enum OfflineFallback {
    /// Skip the server altogether: the person chose "always on the phone", or the phone has no
    /// network at all (no point waiting for three timed-out attempts). Only with the model ready.
    static func skipServer(offlineOnly: Bool, networkAvailable: Bool, modelReady: Bool) -> Bool {
        modelReady && (offlineOnly || !networkAvailable)
    }

    /// The request failed before any sentence arrived: fall back when the server could not be
    /// reached. Not for refused tokens or an ended plan (those need the person to act), not for
    /// a cancelled question.
    static func afterFailure(_ error: any Error, modelReady: Bool) -> Bool {
        modelReady && isUnreachable(error)
    }

    /// The server answered, but Claude could not (`error` event, code `llm_unavailable`).
    static func afterServerError(code: String, modelReady: Bool) -> Bool {
        modelReady && code == "llm_unavailable"
    }

    static func isUnreachable(_ error: any Error) -> Bool {
        if let error = error as? URLError {
            return unreachableCodes.contains(error.code)
        }
        if let error = error as? APIError, case let .http(status, _) = error {
            // Gateway errors: a tunnel or proxy is up but the Blinder server behind it is not.
            return [502, 503, 504].contains(status)
        }
        return false
    }

    private static let unreachableCodes: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
        .timedOut, .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed,
        .secureConnectionFailed, .cannotLoadFromNetwork,
    ]
}
