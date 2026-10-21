import Foundation
import XCTest
@testable import Blinder

/// Shared helpers for the unit tests.
enum TestSupport {
    /// The test bundle (holds shared/safety_cases.json).
    static let bundle = Bundle(for: BundleMarker.self)

    /// The repository's ios-app folder, found from this file's path. Readable when tests run
    /// in the simulator on the Mac; nil on a physical device.
    static var iosAppFolder: URL? {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return FileManager.default.fileExists(atPath: folder.appending(path: "project.yml").path) ? folder : nil
    }

    static func safetyFilter() throws -> SafetyFilter {
        try XCTUnwrap(SafetyFilter.bundled, "safety_terms.json must be bundled in the app")
    }

    static func json(_ object: [String: Any]) -> Data {
        // swiftlint:disable:next force_try
        try! JSONSerialization.data(withJSONObject: object)
    }
}

private final class BundleMarker {}
