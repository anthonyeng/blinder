import XCTest
@testable import Blinder

/// The camera card on the main screen: its badge follows the stream (LIVE in both LiveKit and
/// lite mode, Connecting…, or the "Camera off" placeholder), in all three languages.
@MainActor
final class CameraCardTests: XCTestCase {
    func testBadgeFollowsTheStream() {
        XCTAssertEqual(CameraBadge(.running(.liveKit(room: "blinder"))), .live)
        XCTAssertEqual(CameraBadge(.running(.httpUpload)), .live, "lite mode streams too")
        XCTAssertEqual(CameraBadge(.starting), .connecting)
        XCTAssertEqual(CameraBadge(.stopped), .off)
        XCTAssertEqual(CameraBadge(.failed("This device has no back camera.")), .off)
    }

    func testTheBadgeAndCaptionAreTranslated() {
        XCTAssertEqual(L10n.string("LIVE", .french), "EN DIRECT")
        XCTAssertEqual(L10n.string("LIVE", .arabic), "مباشر")
        XCTAssertEqual(L10n.string("Faces are blurred before anything is sent.", .french),
                       "Les visages sont floutés avant tout envoi.")
        XCTAssertEqual(L10n.string("Faces are blurred before anything is sent.", .arabic),
                       "تُموَّه الوجوه قبل إرسال أي شيء.")
    }
}
