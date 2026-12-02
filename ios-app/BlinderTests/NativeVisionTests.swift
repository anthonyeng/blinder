import CoreGraphics
import ImageIO
import XCTest
@testable import Blinder

/// "What colour is this?" (NativeVision/ColorAnalyzer, ColorNames), the on-phone question intents, and
/// every sentence the on-phone answers can say (three languages, never caught by the "safe" filter).
final class NativeVisionTests: XCTestCase {
    // MARK: - Colour science

    func testSRGBToLabMatchesReferenceValues() {
        let white = ColorScience.lab(r: 255, g: 255, b: 255)
        XCTAssertEqual(white.l, 100, accuracy: 0.1)
        XCTAssertEqual(white.chroma, 0, accuracy: 0.1)
        let red = ColorScience.lab(r: 255, g: 0, b: 0) // CIELAB of sRGB red: 53.24, 80.09, 67.20
        XCTAssertEqual(red.l, 53.24, accuracy: 0.1)
        XCTAssertEqual(red.a, 80.09, accuracy: 0.2)
        XCTAssertEqual(red.b, 67.20, accuracy: 0.2)
        let blue = ColorScience.lab(r: 0, g: 0, b: 255) // 32.30, 79.19, -107.86
        XCTAssertEqual(blue.b, -107.86, accuracy: 0.3)
        XCTAssertEqual(ColorScience.hsv(RGB8(0, 255, 0)).h, 120, accuracy: 0.01)
        XCTAssertEqual(ColorScience.gamma(ColorScience.linear(0.5)), 0.5, accuracy: 1e-9)
    }

    // MARK: - Colour names

    func testPatchesGetTheirNames() {
        let expected: [(Int, String)] = [
            (0xFF0000, "red"), (0x8B0000, "dark red"), (0x000080, "dark blue"), (0x0000FF, "blue"),
            (0x87CEEB, "light blue"), (0xFFA500, "orange"), (0x8B4513, "brown"), (0xFFFF00, "yellow"),
            (0x008000, "green"), (0x006400, "dark green"), (0x90EE90, "light green"), (0x808000, "olive"),
            (0x008080, "teal"), (0x40E0D0, "turquoise"), (0x800080, "purple"), (0xFFC0CB, "pink"),
            (0xFF00FF, "magenta"), (0xFFFFFF, "white"), (0x000000, "black"), (0x808080, "grey"),
            (0xC8C8C8, "light grey"), (0x404040, "dark grey"), (0xFA8072, "coral"), (0xFFFDD0, "cream"),
            (0x141E46, "dark blue"), (0x32466E, "dark blue"), (0x5A6E8C, "blue"),
        ]
        for (hex, name) in expected {
            let color = ColorNames.name(for: ColorScience.lab(RGB8(hex: hex)))
            XCTAssertEqual(color.text(.english), name, String(format: "#%06X", hex))
        }
    }

    func testTheTableHasTwentyFiveNamesInThreeLanguages() {
        XCTAssertEqual(ColorNames.table.count, 25)
        XCTAssertEqual(Set(ColorNames.table.map(\.id)).count, 25)
        for entry in ColorNames.table {
            XCTAssertFalse(entry.en.isEmpty || entry.fr.isEmpty || entry.ar.isEmpty, entry.id)
            XCTAssertTrue(entry.ar.unicodeScalars.contains { (0x0600...0x06FF).contains($0.value) }, entry.id)
        }
    }

    func testModifiersInEachLanguage() {
        let darkGreen = ColorNames.name(for: ColorScience.lab(RGB8(hex: 0x006400)))
        XCTAssertEqual(darkGreen.text(.english), "dark green")
        XCTAssertEqual(darkGreen.text(.french), "vert foncé")
        XCTAssertEqual(darkGreen.text(.arabic), "أخضر داكن")
        XCTAssertEqual(darkGreen.text(.arabic, definite: true), "الأخضر الداكن")
        let lightGrey = ColorNames.grey(lightness: 75)
        XCTAssertEqual(lightGrey.text(.french), "gris clair")
        XCTAssertEqual(lightGrey.text(.arabic), "رمادي فاتح")
    }

    // MARK: - Clustering

    func testDarkBlueWithSomeWhite() {
        let image = Self.stripes([(RGB8(20, 30, 90), 70), (RGB8(245, 245, 245), 30)])
        let reading = ColorAnalyzer.analyze(image, region: Self.whole, sceneEV: 7)
        XCTAssertFalse(reading.poorLight)
        XCTAssertEqual(reading.primary?.color.id, "darkBlue")
        XCTAssertEqual(reading.primary?.share ?? 0, 0.7, accuracy: 0.02)
        XCTAssertEqual(reading.secondary?.color.id, "white")
        XCTAssertEqual(NativeVisionText.colors(reading, language: .english, notSure: "?"), "Dark blue, with some white.")
        XCTAssertEqual(NativeVisionText.colors(reading, language: .french, notSure: "?"), "Bleu foncé, avec un peu de blanc.")
        XCTAssertEqual(NativeVisionText.colors(reading, language: .arabic, notSure: "?"),
                       "اللون أزرق داكن، مع قليل من الأبيض.")
    }

    func testThreeColoursAreFoundAndASmallOneIsNotSaid() {
        let image = Self.stripes([(RGB8(200, 20, 30), 50), (RGB8(30, 140, 50), 35), (RGB8(250, 210, 30), 15)])
        let reading = ColorAnalyzer.analyze(image, region: Self.whole, sceneEV: nil)
        XCTAssertEqual(reading.clusters.map(\.color.id), ["red", "green", "yellow"])
        XCTAssertEqual(reading.clusters.map(\.share).reduce(0, +), 1, accuracy: 1e-9)
        XCTAssertEqual(NativeVisionText.colors(reading, language: .english, notSure: "?"), "Red, with some green.")
        // Two halves: "and".
        let halves = ColorAnalyzer.analyze(Self.stripes([(RGB8(200, 20, 30), 50), (RGB8(255, 255, 255), 0),
                                                         (RGB8(20, 60, 200), 50)]), region: Self.whole, sceneEV: nil)
        XCTAssertEqual(NativeVisionText.colors(halves, language: .english, notSure: "?"), "Red and blue.")
        XCTAssertEqual(NativeVisionText.colors(halves, language: .arabic, notSure: "?"), "اللون أحمر وأزرق.")
    }

    func testReflectionsAndShadowsAreLeftOut() {
        // A blue object with 10 % clipped highlights and 15 % black shadow: just blue.
        let image = Self.stripes([(RGB8(30, 70, 215), 75), (RGB8(255, 255, 255), 10), (RGB8(3, 3, 3), 15)])
        let reading = ColorAnalyzer.analyze(image, region: Self.whole, sceneEV: 7)
        XCTAssertEqual(reading.clusters.map(\.color.id), ["blue"])
        XCTAssertEqual(NativeVisionText.colors(reading, language: .french, notSure: "?"), "Bleu.")
        // But a white sheet of paper (mostly clipped) is white.
        let paper = ColorAnalyzer.analyze(Self.stripes([(RGB8(255, 255, 255), 100)]), region: Self.whole, sceneEV: 7)
        XCTAssertEqual(paper.primary?.color.id, "white")
    }

    func testPoorLightSaysNotSure() {
        let image = Self.stripes([(RGB8(20, 30, 90), 100)])
        let reading = ColorAnalyzer.analyze(image, region: Self.whole, sceneEV: 1)
        XCTAssertTrue(reading.poorLight)
        let text = NativeVisionText.colors(reading, language: .english, notSure: "?")
        XCTAssertTrue(text.hasPrefix("I'm not sure"), text)
        XCTAssertTrue(text.hasSuffix("It may be dark blue."), text)
        XCTAssertTrue(NativeVisionText.colors(reading, language: .french, notSure: "?").hasPrefix("Je ne suis pas certain"))
        XCTAssertTrue(NativeVisionText.colors(reading, language: .arabic, notSure: "?").hasPrefix("لست متأكدًا"))
        // Nothing usable at all: the shared "not sure" phrase.
        let empty = ColorAnalyzer.Reading(clusters: [], poorLight: true, castCorrected: false)
        XCTAssertEqual(NativeVisionText.colors(empty, language: .english, notSure: "NOT SURE"), "NOT SURE")
    }

    func testAWarmCastIsCorrected() throws {
        // A white wall and a grey box under a warm bulb the camera did not correct (red +15 %, blue −20 %).
        func tinted(_ level: Double) -> RGB8 {
            func encode(_ value: Double) -> UInt8 { UInt8((ColorScience.gamma(value) * 255).rounded()) }
            return RGB8(encode(level * 1.15), encode(level), encode(level * 0.8))
        }
        let image = Self.stripes([(tinted(0.8), 50), (tinted(0.3), 50)])
        let gains = try XCTUnwrap(ColorAnalyzer.whiteBalanceGains(image))
        XCTAssertLessThan(gains.r, 1)
        XCTAssertGreaterThan(gains.b, 1)
        let box = CGRect(x: 0, y: 0.55, width: 1, height: 0.45)
        let reading = ColorAnalyzer.analyze(image, region: box, sceneEV: 7)
        XCTAssertTrue(reading.castCorrected)
        XCTAssertEqual(reading.primary?.color.name.id, "grey")
        let uncorrected = ColorScience.lab(tinted(0.3))
        XCTAssertLessThan(reading.primary?.lab.chroma ?? 99, uncorrected.chroma / 2)
    }

    func testTheSkyIsNotACast() {
        let sky = Self.stripes([(RGB8(170, 200, 235), 60), (RGB8(60, 60, 60), 40)])
        XCTAssertNil(ColorAnalyzer.whiteBalanceGains(sky))
        let flat = Self.stripes([(RGB8(128, 128, 128), 100)])
        XCTAssertNil(ColorAnalyzer.whiteBalanceGains(flat))
    }

    func testKMeansIsRepeatable() {
        let image = Self.stripes([(RGB8(200, 20, 30), 40), (RGB8(30, 140, 50), 35), (RGB8(20, 60, 200), 25)])
        let first = ColorAnalyzer.analyze(image, region: Self.whole, sceneEV: nil)
        let second = ColorAnalyzer.analyze(image, region: Self.whole, sceneEV: nil)
        XCTAssertEqual(first, second)
    }

    func testRealPhotos() throws {
        let sky = try Self.photo("color-sky")
        XCTAssertEqual(ColorAnalyzer.analyze(sky, region: Self.whole, sceneEV: nil).primary?.color.id, "lightBlue")
        let trees = try Self.photo("color-trees") // leaves in the sun and in shade
        let leaves = ColorAnalyzer.analyze(trees, region: Self.whole, sceneEV: nil)
        XCTAssertTrue(["green", "olive"].contains(leaves.primary?.color.name.id ?? ""),
                      "\(leaves.clusters.map(\.color.id))")
    }

    // MARK: - Where to look

    func testRegionPrefersTheBoxAtTheCentre() {
        let chair = CGRect(x: 0.3, y: 0.3, width: 0.4, height: 0.4)
        let table = CGRect(x: 0.1, y: 0.2, width: 0.85, height: 0.7)
        let lamp = CGRect(x: 0.0, y: 0.0, width: 0.2, height: 0.2) // does not cover the centre
        let region = ColorAnalyzer.region(boxes: [("table", table), ("chair", chair), ("lamp", lamp)])
        XCTAssertEqual(region.midX, chair.midX, accuracy: 1e-9)
        XCTAssertEqual(region.width, chair.width * 0.6, accuracy: 1e-9)
        // A person: the clothes, not the face.
        let person = CGRect(x: 0.3, y: 0.1, width: 0.4, height: 0.8)
        let torso = ColorAnalyzer.region(boxes: [("person", person)])
        XCTAssertGreaterThan(torso.minY, person.minY + person.height * 0.2)
        // No box: a centred square.
        let middle = ColorAnalyzer.region(boxes: [("lamp", lamp)], frameAspect: 1080.0 / 1920.0)
        XCTAssertEqual(middle.midX, 0.5, accuracy: 1e-9)
        XCTAssertEqual(middle.midY, 0.5, accuracy: 1e-9)
        XCTAssertEqual(middle.width * 1080, middle.height * 1920, accuracy: 1e-6)
    }

    // MARK: - Intents

    func testColourQuestions() {
        for text in ["What colour is this?", "what color is it", "What colour is this shirt?", "Blinder, what colour is this, please?",
                     "C'est de quelle couleur ?", "De quelle couleur est cette veste ?", "C'est quoi la couleur ?",
                     "ما لون هذا؟", "ما لون هذه", "شو لون هيدا؟", "ما لون هذا القميص"] {
            XCTAssertEqual(NativeIntents.parse(text), .color, text)
        }
    }

    func testLightQuestions() {
        for text in ["Are the lights on?", "Is it dark in here?", "Where is the light?",
                     "Est-ce que la lumière est allumée ?", "Il fait sombre ?", "Y a-t-il de la lumière ?",
                     "هل الضوء مضاء؟", "هل الغرفة مظلمة؟", "وين الضو"] {
            XCTAssertEqual(NativeIntents.parse(text), .light, text)
        }
    }

    func testLightDetectorOnAndStop() {
        for text in ["Light detector", "Start the light detector", "Détecteur de lumière", "شغل كاشف الضوء"] {
            XCTAssertEqual(NativeIntents.parse(text), .lightDetectorOn, text)
        }
        for text in ["Stop the light detector", "Arrête le détecteur de lumière", "أوقف كاشف الضوء"] {
            XCTAssertEqual(NativeIntents.parse(text), .lightDetectorOff, text)
        }
        // A bare "stop" only while the tone plays.
        XCTAssertNil(NativeIntents.parse("Stop"))
        for text in ["Stop", "arrête", "توقف"] {
            XCTAssertEqual(NativeIntents.parse(text, detectorRunning: true), .lightDetectorOff, text)
        }
    }

    func testTrafficLightQuestions() {
        for text in ["What does the light show?", "What colour is the traffic light?", "Is the light green?",
                     "Le feu est de quelle couleur ?", "Est-ce que le feu est vert ?", "ما لون الإشارة؟",
                     "هل الإشارة خضراء؟", "شو لون الإشارة"] {
            XCTAssertEqual(NativeIntents.parse(text), .trafficLight, text)
        }
    }

    func testOtherQuestionsStillGoToTheServer() {
        for text in ["What colour was the car I just passed?", "What colour is the sign I passed earlier?",
                     "Help me read this label", "What does the sign say?", "What's in front of me?",
                     "Can I cross?", "Is it safe to cross?", "De quelle couleur était la voiture ?",
                     "ما لون السيارة التي مررت بها؟", "what colour is this sign I just passed", ""] {
            XCTAssertNil(NativeIntents.parse(text), text)
        }
    }

    func testEachQuestionHasItsSwitch() throws {
        XCTAssertEqual(NativeIntent.color.feature.key, "feature.colors")
        XCTAssertEqual(NativeIntent.light.feature.key, "feature.light")
        XCTAssertEqual(NativeIntent.lightDetectorOn.feature.key, "feature.light")
        XCTAssertEqual(NativeIntent.trafficLight.feature.key, "feature.pedestrianLight")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "NativeVisionTests"))
        defaults.removePersistentDomain(forName: "NativeVisionTests")
        XCTAssertTrue(NativeFeature.colors.isOn(defaults), "on unless turned off")
        XCTAssertFalse(NativeFeature.changeAlertIsOn(defaults), "the light-change alert starts off")
        defaults.set(false, forKey: "feature.colors")
        XCTAssertFalse(NativeFeature.colors.isOn(defaults))
        defaults.removePersistentDomain(forName: "NativeVisionTests")
    }

    // MARK: - What it says

    func testEverySentenceExistsInThreeLanguagesAndIsNeverBlocked() throws {
        let filter = try TestSupport.safetyFilter()
        for key in NativeVisionText.Key.allCases {
            let english = NativeVisionText.text(key, .english)
            for language in AppLanguage.allCases {
                let text = NativeVisionText.text(key, language)
                XCTAssertFalse(text.isEmpty, "\(key) \(language)")
                XCTAssertFalse(filter.isBlocked(text), "\(key) \(language): \(text)")
                if language != .english { XCTAssertNotEqual(text, english, "\(key) \(language) is not translated") }
            }
        }
        // Every colour answer too, with every name and modifier.
        for entry in ColorNames.table {
            for modifier in [nil, ColorModifier.light, .dark] {
                let cluster = ColorAnalyzer.Cluster(lab: entry.lab, share: 0.7, color: NamedColor(name: entry, modifier: modifier))
                let second = ColorAnalyzer.Cluster(lab: entry.lab, share: 0.3, color: NamedColor(name: entry, modifier: nil))
                let reading = ColorAnalyzer.Reading(clusters: [cluster, second], poorLight: false, castCorrected: false)
                for language in AppLanguage.allCases {
                    let text = NativeVisionText.colors(reading, language: language, notSure: "?")
                    XCTAssertFalse(filter.isBlocked(text), text)
                }
            }
        }
    }

    func testTrafficLightWordingNeverSaysGo() {
        for language in AppLanguage.allCases {
            for key in [NativeVisionText.Key.pedestrianGreen, .trafficGreen, .changedToGreen] {
                let text = NativeVisionText.text(key, language)
                let reminder = ["Listen to the traffic", "Écoutez la circulation", "استمع إلى حركة السير"]
                XCTAssertTrue(reminder.contains { text.contains($0) }, "\(key) \(language): \(text)")
            }
        }
        for key in [NativeVisionText.Key.trafficUnsure, .trafficNotSeen, .colorTooDark, .lightUnknown] {
            XCTAssertTrue(NativeVisionText.text(key, .english).hasPrefix("I'm not sure"), "\(key)")
            XCTAssertTrue(NativeVisionText.text(key, .french).hasPrefix("Je ne suis pas certain"), "\(key)")
            XCTAssertTrue(NativeVisionText.text(key, .arabic).hasPrefix("لست متأكدًا"), "\(key)")
        }
    }

    // MARK: - Helpers

    static let whole = CGRect(x: 0, y: 0, width: 1, height: 1)

    /// A 100 x 100 image of horizontal bands: (colour, percent of the rows).
    static func stripes(_ bands: [(RGB8, Int)]) -> PixelImage {
        var bytes: [UInt8] = []
        for (color, percent) in bands {
            for _ in 0..<(percent * 100) { bytes += [color.r, color.g, color.b, 255] }
        }
        return PixelImage(width: 100, height: bytes.count / 400, bytes: bytes)
    }

    static func photo(_ name: String) throws -> PixelImage {
        let url = try XCTUnwrap(TestSupport.bundle.url(forResource: name, withExtension: "jpg"), name)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return try XCTUnwrap(PixelImage(cgImage: image))
    }
}
