import XCTest
@testable import Blinder

/// Hard rule 6: English, French and Arabic everywhere.
final class LocalizationTests: XCTestCase {
    func testEverySpokenPhraseExistsInAllThreeLanguages() {
        XCTAssertEqual(Phrases.bundled.missingEntries(), [])
    }

    func testRuntimeLookupUsesTheChosenLanguage() {
        XCTAssertEqual(L10n.string("Ask", .english), "Ask")
        XCTAssertEqual(L10n.string("Ask", .french), "Demander")
        XCTAssertEqual(L10n.string("Ask", .arabic), "اسأل")
    }

    func testEveryCatalogEntryIsTranslated() throws {
        for name in ["Localizable", "InfoPlist", "AppShortcuts"] {
            let catalog = try loadCatalog(name)
            XCTAssertFalse(catalog.isEmpty, name)
            for (key, entry) in catalog {
                for language in ["fr", "ar"] {
                    XCTAssertTrue(Self.hasValue(entry, language), "\(name): \"\(key)\" has no \(language) translation")
                }
            }
        }
    }

    /// Every user-facing literal in the Swift sources must be in Localizable.xcstrings, so a
    /// new button can't ship in English only.
    func testEveryUserFacingLiteralIsInTheCatalog() throws {
        guard let folder = TestSupport.iosAppFolder else { throw XCTSkip("Sources are not readable on this device") }
        let catalog = try loadCatalog("Localizable")
        let rules: [ScanRule] = try [
            (#"Text\("((?:[^"\\]|\\.)+)"\)"#, false, false),
            (#"(?:Button|Label|Section|Toggle|TextField|LabeledContent)\("((?:[^"\\]|\\.)+)""#, false, false),
            (#"L10n\.string\("((?:[^"\\]|\\.)+)""#, false, false),
            (#"(?:title|shortTitle|IntentDialog|IntentDescription)\(?\s*:?\s*"((?:[^"\\]|\\.)+)""#, false, false),
            (#"LocalizedStringResource = "((?:[^"\\]|\\.)+)""#, false, false),
            // `case .idle: "Ask"` in views that return LocalizedStringKey (symbol names are lowercase)
            (#"case \.[a-zA-Z]+(?:, \.[a-zA-Z]+)*: "((?:[^"\\]|\\.)+)"$"#, true, true),
        ].map { pattern, onlyUI, capital in
            ScanRule(regex: try NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]),
                     onlyUI: onlyUI, mustBeCapitalized: capital)
        }

        var missing: Set<String> = []
        var checked = 0
        let sources = FileManager.default.enumerator(at: folder.appending(path: "Blinder"), includingPropertiesForKeys: nil)
        while let file = sources?.nextObject() as? URL {
            guard file.pathExtension == "swift", file.lastPathComponent != "Log.swift" else { continue }
            let isUI = file.deletingLastPathComponent().lastPathComponent == "UI"
            let text = try String(contentsOf: file, encoding: .utf8)
            for rule in rules where isUI || !rule.onlyUI {
                for match in rule.regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                    guard let range = Range(match.range(at: 1), in: text) else { continue }
                    let key = Self.catalogKey(String(text[range]))
                    if rule.mustBeCapitalized, key.first?.isUppercase != true { continue }
                    guard Self.isUserFacing(key) else { continue }
                    checked += 1
                    if catalog[key] == nil {
                        missing.insert("\(file.lastPathComponent): \(key)")
                    }
                }
            }
        }
        XCTAssertGreaterThan(checked, 50, "the scan should find the app's UI strings")
        XCTAssertEqual(missing.sorted(), [], "Add these strings to Localizable.xcstrings (fr + ar)")
    }

    func testSystemLanguagePicksOneOfOurs() {
        XCTAssertEqual(AppLanguage.fromSystem(["fr-CA", "en-US"]), .french)
        XCTAssertEqual(AppLanguage.fromSystem(["ar-LB"]), .arabic)
        XCTAssertEqual(AppLanguage.fromSystem(["de-DE", "es-ES"]), .english)
        XCTAssertEqual(AppLanguage.arabic.layoutDirection, .rightToLeft)
        XCTAssertEqual(AppLanguage.arabic.speechLocale.identifier, "ar-SA")
    }

    // MARK: - Helpers

    /// One way a user-facing string literal appears in the source.
    private struct ScanRule {
        let regex: NSRegularExpression
        /// Only scan files in Blinder/UI.
        let onlyUI: Bool
        /// Skip literals that start lowercase (SF Symbol names, identifiers).
        let mustBeCapitalized: Bool
    }

    private func loadCatalog(_ name: String) throws -> [String: Any] {
        guard let folder = TestSupport.iosAppFolder else { throw XCTSkip("Sources are not readable on this device") }
        let url = folder.appending(path: "Blinder/Resources/\(name).xcstrings")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        return json?["strings"] as? [String: Any] ?? [:]
    }

    private static func hasValue(_ entry: Any, _ language: String) -> Bool {
        guard let localizations = (entry as? [String: Any])?["localizations"] as? [String: Any],
              let localization = localizations[language] as? [String: Any]
        else { return false }
        if let unit = localization["stringUnit"] as? [String: Any] {
            return !((unit["value"] as? String) ?? "").isEmpty
        }
        if let set = localization["stringSet"] as? [String: Any] {
            return !((set["values"] as? [String]) ?? []).isEmpty
        }
        return false
    }

    /// Swift interpolation "\(x)" becomes %lld / %@ in the catalog.
    private static func catalogKey(_ literal: String) -> String {
        let interpolation = try? NSRegularExpression(pattern: #"\\\(([^)]*)\)"#)
        var key = literal
        if let interpolation {
            let range = NSRange(key.startIndex..., in: key)
            var replaced = ""
            var last = key.startIndex
            for match in interpolation.matches(in: key, range: range) {
                guard let whole = Range(match.range, in: key), let inner = Range(match.range(at: 1), in: key) else { continue }
                replaced += key[last..<whole.lowerBound]
                replaced += key[inner].contains("status") ? "%lld" : "%@"
                last = whole.upperBound
            }
            replaced += key[last...]
            key = replaced
        }
        return key.replacingOccurrences(of: "\\\"", with: "\"")
    }

    /// Identifiers such as "disclaimer.text" or "mic.fill" are not user-facing; sentences are.
    private static func isUserFacing(_ key: String) -> Bool {
        guard key.contains(where: \.isLetter) else { return false }
        return key.contains(" ") || key.hasSuffix(".") || !key.contains(".")
    }
}

/// The pairing QR code from the dashboard.
final class PairingLinkTests: XCTestCase {
    func testParsesTheDashboardQRCode() throws {
        let url = try XCTUnwrap(URL(string: "blinder://pair?server=http%3A%2F%2F172.16.186.59%3A8000&code=482913"))
        let link = try XCTUnwrap(PairingLink(url: url))
        XCTAssertEqual(link.serverURL, "http://172.16.186.59:8000")
        XCTAssertEqual(link.code, "482913")
    }

    func testRejectsOtherLinks() {
        XCTAssertNil(PairingLink(string: "https://example.com/pair?server=http://x:8000&code=123456"))
        XCTAssertNil(PairingLink(string: "blinder://open?server=http%3A%2F%2Fx%3A8000&code=123456"))
        XCTAssertNil(PairingLink(string: "blinder://pair?server=http%3A%2F%2Fx%3A8000&code=12345"))
        XCTAssertNil(PairingLink(string: "blinder://pair?server=http%3A%2F%2Fx%3A8000&code=12a456"))
        XCTAssertNil(PairingLink(string: "blinder://pair?server=ftp%3A%2F%2Fx&code=123456"))
        XCTAssertNil(PairingLink(string: "blinder://pair?code=123456"))
    }

    func testManualEntryIsNormalized() throws {
        let link = try XCTUnwrap(PairingLink(server: " http://192.168.1.20:8000/ ", code: "48 29 13"))
        XCTAssertEqual(link.serverURL, "http://192.168.1.20:8000")
        XCTAssertEqual(link.code, "482913")
    }
}
