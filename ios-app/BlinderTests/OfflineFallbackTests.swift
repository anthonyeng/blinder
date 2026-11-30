import XCTest
@testable import Blinder

/// When a question goes to the phone's own model (FastVLM) instead of the server.
final class OfflineFallbackTests: XCTestCase {
    func testServerIsSkippedOnlyWithTheModelReady() {
        XCTAssertTrue(OfflineFallback.skipServer(offlineOnly: true, networkAvailable: true, modelReady: true))
        XCTAssertTrue(OfflineFallback.skipServer(offlineOnly: false, networkAvailable: false, modelReady: true))
        XCTAssertFalse(OfflineFallback.skipServer(offlineOnly: false, networkAvailable: true, modelReady: true))
        // No model: always try the server (it may still answer, or the usual apology is said).
        XCTAssertFalse(OfflineFallback.skipServer(offlineOnly: true, networkAvailable: false, modelReady: false))
    }

    func testUnreachableServerFallsBack() {
        for code: URLError.Code in [.notConnectedToInternet, .cannotConnectToHost, .timedOut, .cannotFindHost,
                                    .networkConnectionLost] {
            XCTAssertTrue(OfflineFallback.afterFailure(URLError(code), modelReady: true), "\(code)")
            XCTAssertFalse(OfflineFallback.afterFailure(URLError(code), modelReady: false), "\(code)")
        }
        XCTAssertTrue(OfflineFallback.afterFailure(APIError.http(status: 502, detail: "Bad Gateway"), modelReady: true))
    }

    func testOtherFailuresKeepTheirOwnAnswer() {
        // The person has to act on these (sign in again, restart the plan): no description instead.
        XCTAssertFalse(OfflineFallback.afterFailure(APIError.http(status: 401, detail: "signed out"), modelReady: true))
        XCTAssertFalse(OfflineFallback.afterFailure(APIError.http(status: 402, detail: "plan ended"), modelReady: true))
        XCTAssertFalse(OfflineFallback.afterFailure(APIError.http(status: 500, detail: "bug"), modelReady: true))
        XCTAssertFalse(OfflineFallback.afterFailure(APIError.badResponse, modelReady: true))
        XCTAssertFalse(OfflineFallback.afterFailure(URLError(.cancelled), modelReady: true))
        XCTAssertFalse(OfflineFallback.afterFailure(CancellationError(), modelReady: true))
    }

    func testClaudeDownFallsBack() {
        XCTAssertTrue(OfflineFallback.afterServerError(code: "llm_unavailable", modelReady: true))
        XCTAssertFalse(OfflineFallback.afterServerError(code: "llm_unavailable", modelReady: false))
        XCTAssertFalse(OfflineFallback.afterServerError(code: "bad_request", modelReady: true))
    }

    @MainActor
    func testTheSimulatorReportsUnavailable() {
        #if targetEnvironment(simulator)
        let describer = OfflineDescriber()
        XCTAssertEqual(describer.status, .unavailable)
        XCTAssertFalse(describer.isReady)
        XCTAssertFalse(describer.skipsServer)
        #endif
    }

    func testTheModelFilesArePinned() {
        XCTAssertEqual(OfflineModel.revision.count, 40)
        XCTAssertTrue(OfflineModel.files.contains { $0.name == "model.safetensors" })
        XCTAssertGreaterThan(OfflineModel.totalBytes, 1_000_000_000)
        XCTAssertFalse(OfflineModel.isInstalled(in: FileManager.default.temporaryDirectory.appending(path: "none")))
    }
}
