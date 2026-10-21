import XCTest
@testable import Blinder

/// Hard rule 1 on the phone: every case in shared/safety_cases.json — the file the server's
/// pytest suite also runs — must give the same verdict here.
final class SafetyFilterTests: XCTestCase {
    private struct Cases: Decodable {
        struct Case: Decodable {
            let text: String
            let blocked: Bool
        }

        let cases: [Case]
    }

    func testEverySharedCaseMatchesTheServer() throws {
        let url = try XCTUnwrap(TestSupport.bundle.url(forResource: "safety_cases", withExtension: "json"))
        let cases = try JSONDecoder().decode(Cases.self, from: Data(contentsOf: url)).cases
        let filter = try TestSupport.safetyFilter()
        XCTAssertGreaterThanOrEqual(cases.count, 30)

        var mismatches: [String] = []
        for item in cases where filter.isBlocked(item.text) != item.blocked {
            mismatches.append("\(item.blocked ? "should block" : "should allow"): \(item.text)")
        }
        XCTAssertEqual(mismatches, [], "SafetyFilter disagrees with shared/safety_cases.json")
    }

    func testNoFixedPhraseIsEverBlocked() throws {
        let filter = try TestSupport.safetyFilter()
        for key in Phrases.Key.allCases {
            for language in AppLanguage.allCases {
                let text = Phrases.bundled.text(key, language)
                XCTAssertFalse(filter.isBlocked(text), "\(key.rawValue).\(language.rawValue) would be blocked: \(text)")
            }
        }
    }

    func testFilterDropsOnlyTheBlockedSentence() throws {
        let filter = try TestSupport.safetyFilter()
        let result = filter.filter("A door is ahead. The way is clear. The sign says Exit.")
        XCTAssertEqual(result.text, "A door is ahead. The sign says Exit.")
        XCTAssertEqual(result.hits, 1)
    }

    func testFilterReturnsNilWhenEverythingIsBlocked() throws {
        let filter = try TestSupport.safetyFilter()
        let result = filter.filter("It is safe. Vous pouvez traverser. الطريق آمن.")
        XCTAssertNil(result.text)
        XCTAssertEqual(result.hits, 3)
    }

    /// Same word boundaries as the server's `(?<!\w)` / `(?!\w)`: a hyphen separates words,
    /// an underscore does not.
    func testWordBoundariesMatchTheServer() throws {
        let filter = try TestSupport.safetyFilter()
        XCTAssertTrue(filter.isBlocked("That looks safe-ish."))
        XCTAssertTrue(filter.isBlocked("A safe-looking path is ahead."))
        XCTAssertTrue(filter.isBlocked("It is risk-free."))
        XCTAssertFalse(filter.isBlocked("The screen shows safe_mode."), "underscore joins words, like \\w")
        XCTAssertFalse(filter.isBlocked("unsafely2"), "digits join words too")
        XCTAssertFalse(filter.isBlocked("He vouchsafed nothing."), "no match inside a longer word")
    }

    func testFrenchAccentMatters() throws {
        let filter = try TestSupport.safetyFilter()
        XCTAssertFalse(filter.isBlocked("La clé est sur la table."), "sur (on) is fine")
        XCTAssertTrue(filter.isBlocked("C'est sûr."), "sûr (safe/sure) is not")
        XCTAssertTrue(filter.isBlocked("C\u{2019}est SÛR."), "curly apostrophe and capitals")
    }

    func testArabicNormalizationAndPrefixes() {
        XCTAssertEqual(SafetyFilter.normalizeArabic("آمِنٌ"), "امن")
        XCTAssertEqual(SafetyFilter.normalizeArabic("مدرسة"), "مدرسه")
        XCTAssertEqual(SafetyFilter.normalizeArabic("على"), "علي")
    }

    func testArabicWordsThatOnlyLookSimilarAreAllowed() throws {
        let filter = try TestSupport.safetyFilter()
        XCTAssertFalse(filter.isBlocked("الباب أمامك مباشرة."), "أمام (in front) is not أمان (safety)")
        XCTAssertTrue(filter.isBlocked("وبالأمان"), "two prefixes stripped")
    }

    func testSentenceSplitting() {
        XCTAssertEqual(
            SafetyFilter.splitSentences("Hello there! Is it a door? Yes… ما هذا؟ نعم."),
            ["Hello there!", "Is it a door?", "Yes…", "ما هذا؟", "نعم."]
        )
        XCTAssertEqual(SafetyFilter.splitSentences("No final punctuation"), ["No final punctuation"])
        XCTAssertEqual(SafetyFilter.splitSentences(" . ! "), [])
    }
}
