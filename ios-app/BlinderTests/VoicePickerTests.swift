import XCTest
@testable import Blinder

/// `VoicePicker`: the best installed voice per language, never a novelty or Personal Voice.
final class VoicePickerTests: XCTestCase {
    private func voice(_ name: String, _ language: String, quality: Int, novelty: Bool = false,
                       personal: Bool = false) -> VoicePicker.Candidate {
        .init(identifier: "id.\(name).\(language)", name: name, language: language, quality: quality,
              isNovelty: novelty, isPersonal: personal)
    }

    func testPremiumBeatsEnhancedBeatsDefault() {
        let voices = [voice("Samantha", "en-US", quality: 1), voice("Evan", "en-US", quality: 2),
                      voice("Ava", "en-US", quality: 3)]
        XCTAssertEqual(VoicePicker.best(of: voices, for: "en-US")?.name, "Ava")
    }

    func testSameQualityPrefersTheRegionThenTheNiceNames() {
        let voices = [voice("Daniel", "en-GB", quality: 2), voice("Zoe", "en-US", quality: 2),
                      voice("Aaron", "en-US", quality: 2)]
        XCTAssertEqual(VoicePicker.best(of: voices, for: "en-US")?.name, "Zoe", "region, then Zoe before Aaron")
        XCTAssertEqual(VoicePicker.best(of: voices, for: "en-GB")?.name, "Daniel")
    }

    func testNoveltyAndPersonalVoicesAreNeverPicked() {
        let voices = [voice("Bubbles", "en-US", quality: 3, novelty: true),
                      voice("My Voice", "en-US", quality: 3, personal: true),
                      voice("Samantha", "en-US", quality: 1)]
        XCTAssertEqual(VoicePicker.best(of: voices, for: "en-US")?.name, "Samantha")
    }

    func testArabicAndFrenchMatchOnTheLanguageNotTheRegion() {
        let voices = [voice("Majed", "ar-001", quality: 2), voice("Thomas", "fr-FR", quality: 1),
                      voice("Audrey", "fr-FR", quality: 3)]
        XCTAssertEqual(VoicePicker.best(of: voices, for: "ar-SA")?.name, "Majed")
        XCTAssertEqual(VoicePicker.best(of: voices, for: "fr-CA")?.name, "Audrey")
        XCTAssertNil(VoicePicker.best(of: voices, for: "de-DE"))
    }
}
