import CoreGraphics
import CoreImage
import CoreVideo
import XCTest
@testable import Blinder

/// Native vision on the phone: which spoken questions it takes (EN/FR/AR), "Read this" (reading order,
/// parts, framing advice), barcodes (check digits, Open Food Facts), "What am I pointing at?" (fingertip
/// geometry), the burst, and the Settings switches.
final class VisionQuestionTests: XCTestCase {
    func testReadRequestsInThreeLanguages() {
        let cases: [(String, VisionQuestion)] = [
            ("Read this", .read(thing: nil)),
            ("read this for me please", .read(thing: nil)),
            ("Read the menu", .read(thing: "menu")),
            ("Can you read me the letter?", .read(thing: "letter")),
            ("Blinder, read the label.", .read(thing: "label")),
            ("What does this say?", .read(thing: nil)),
            ("Lis-moi ça", .read(thing: nil)),
            ("Peux-tu lire l'étiquette s'il te plaît ?", .read(thing: "etiquette")),
            ("Lis la lettre", .read(thing: "lettre")),
            ("Qu'est-ce qui est écrit ?", .read(thing: nil)),
            ("اقرأ هذا", .read(thing: nil)),
            ("اقرأ لي الرسالة", .read(thing: "الرساله")),
            ("اقرأ القائمة من فضلك", .read(thing: "القائمه")),
            ("شو مكتوب هون؟", .read(thing: nil)),
        ]
        for (text, expected) in cases {
            XCTAssertEqual(VisionQuestion.parse(text), expected, text)
        }
    }

    func testPointingProductAndContinue() {
        let cases: [(String, VisionQuestion)] = [
            ("What am I pointing at?", .pointing),
            ("What is this?", .pointing),
            ("What's this?", .pointing),
            ("Qu'est-ce que je montre ?", .pointing),
            ("C'est quoi ça ?", .pointing),
            ("ما هذا الذي أشير إليه؟", .pointing),
            ("ما هذا؟", .pointing),
            ("شو هيدا", .pointing),
            ("What product is this?", .product),
            ("Scan the barcode", .product),
            ("Quel est ce produit ?", .product),
            ("ما هذا المنتج؟", .product),
            ("Continue", .continueReading),
            ("La suite", .continueReading),
            ("تابع", .continueReading),
        ]
        for (text, expected) in cases {
            XCTAssertEqual(VisionQuestion.parse(text), expected, text)
        }
    }

    /// Whole utterances only (like the SOS check): everything else stays a question for the server.
    func testOtherQuestionsGoToTheServer() {
        for text in [
            "What did that sign say?", "Read the sign we just passed", "What is this street called?",
            "What's in front of me?", "Help me", "Can you help me read this label?", "Lis le panneau de la rue",
            "Qu'est-ce qu'il y a devant moi ?", "ماذا يوجد أمامي؟", "اقرأ اللافتة التي مررت بها", "", "   ",
        ] {
            XCTAssertNil(VisionQuestion.parse(text), text)
        }
    }
}

@MainActor
final class DocumentScriptTests: XCTestCase {
    /// The menu measured on macOS 26.6 (2026-12-02): Vision returned the title, every list item and every
    /// table cell again as paragraphs; boxes here are that page's, top-left origin.
    static func menu() -> DocumentContent {
        let paragraphs: [(text: String, box: CGRect)] = [
            ("Cafe Lumiere", CGRect(x: 0.32, y: 0.03, width: 0.37, height: 0.05)),
            ("Welcome to our small cafe. Call us at +1 415 555 0132 to book a table.", CGRect(x: 0.06, y: 0.13, width: 0.73, height: 0.05)),
            ("Today's specials", CGRect(x: 0.06, y: 0.21, width: 0.26, height: 0.03)),
            ("• Croissant with butter", CGRect(x: 0.08, y: 0.26, width: 0.26, height: 0.02)),
            ("• Banana bread", CGRect(x: 0.08, y: 0.29, width: 0.18, height: 0.02)),
            ("Item", CGRect(x: 0.08, y: 0.41, width: 0.06, height: 0.02)),
            ("$2.50", CGRect(x: 0.49, y: 0.44, width: 0.08, height: 0.03)),
            ("Open until 14 December 2026.", CGRect(x: 0.06, y: 0.59, width: 0.34, height: 0.02)),
        ]
        return DocumentContent.assemble(
            title: ("Cafe Lumiere", CGRect(x: 0.32, y: 0.03, width: 0.37, height: 0.05)),
            paragraphs: paragraphs,
            lists: [(["Croissant with butter", "Banana bread"], CGRect(x: 0.08, y: 0.25, width: 0.26, height: 0.06))],
            tables: [([["Item", "Small", "Large"], ["Espresso", "$2.50", "$3.20"], ["Tea", "$2.00", "$2.70"]],
                      CGRect(x: 0.07, y: 0.40, width: 0.76, height: 0.15))],
            data: [
                .init(kind: .phone, text: "+1 415 555 0132"), .init(kind: .date, text: "Today"),
                .init(kind: .date, text: "until 14 December 2026"), .init(kind: .price, text: "$2.50"),
            ],
            lineBoxes: [CGRect(x: 0.06, y: 0.13, width: 0.73, height: 0.03)]
        )
    }

    func testListsAndTablesReplaceTheirParagraphsInReadingOrder() {
        let content = Self.menu()
        XCTAssertEqual(content.title, "Cafe Lumiere")
        XCTAssertEqual(content.blocks.map(\.block), [
            .paragraph("Welcome to our small cafe. Call us at +1 415 555 0132 to book a table."),
            .paragraph("Today's specials"),
            .list(["Croissant with butter", "Banana bread"]),
            .table([["Item", "Small", "Large"], ["Espresso", "$2.50", "$3.20"], ["Tea", "$2.00", "$2.70"]]),
            .paragraph("Open until 14 December 2026."),
        ])
    }

    func testTitleThenBodyTablesWithHeadersThenData() {
        let units = DocumentScript.units(Self.menu(), language: .english)
        XCTAssertEqual(units, [
            "Cafe Lumiere.",
            "Welcome to our small cafe. Call us at +1 415 555 0132 to book a table.",
            "Today's specials.",
            "A list of 2 items:", "Croissant with butter.", "Banana bread.",
            "A table with 3 rows.", "Item, Small, Large.", "Espresso: Small $2.50, Large $3.20.", "Tea: Small $2.00, Large $2.70.",
            "Open until 14 December 2026.",
            // "Today" has no digit: not a date. Prices: the table already read them.
            "Dates: until 14 December 2026.", "Phone numbers: +1 415 555 0132.",
        ])
    }

    func testATitleThatStartsAParagraphIsSaidOnce() {
        // Measured on a real receipt (tools/native-eval): Vision's title was also the first line of the first paragraph.
        let content = DocumentContent.assemble(
            title: ("TOUTE LA MODE POUR", CGRect(x: 0.2, y: 0.06, width: 0.5, height: 0.03)),
            paragraphs: [("TOUTE LA MODE POUR\nFEMMES HOMMES ET ENFANTS", CGRect(x: 0.17, y: 0.06, width: 0.62, height: 0.06)),
                         ("TOUTE LA MODE POUR", CGRect(x: 0.2, y: 0.9, width: 0.5, height: 0.03))],
            lists: [], tables: [], data: [], lineBoxes: []
        )
        XCTAssertEqual(DocumentScript.units(content, language: .french),
                       ["TOUTE LA MODE POUR.", "FEMMES HOMMES ET ENFANTS.", "TOUTE LA MODE POUR."],
                       "a paragraph elsewhere on the page that repeats the title is still read")
    }

    func testTableWithoutHeaderIsReadRowByRow() {
        XCTAssertEqual(DocumentScript.tableUnits([["Mon", "9-17"], ["Tue", "9-12"]], language: .english),
                       ["A table with 2 rows.", "Row 1: Mon, 9-17.", "Row 2: Tue, 9-12."])
        XCTAssertEqual(DocumentScript.tableUnits([["Lun", "9-17"]], language: .french).first, "Un tableau de 1 lignes.")
    }

    func testPricesAreReadWhenThereIsNoTableAndCappedAtSix() {
        let prices = (1...8).map { DocumentContent.DataItem(kind: .price, text: "$\($0).00") }
        let units = DocumentScript.dataUnits(prices, skipPrices: false, language: .english)
        XCTAssertEqual(units, ["Prices: $1.00, $2.00, $3.00, $4.00, $5.00, $6.00 and 2 more."])
        XCTAssertEqual(DocumentScript.dataUnits(prices, skipPrices: true, language: .english), [])
    }

    func testLongTextIsCutIntoPartsAtSentences() {
        let sentence = "This sentence has exactly eight words in it."
        let units = Array(repeating: sentence, count: 20) // 160 words
        let parts = DocumentScript.parts(units, wordsPerPart: 70)
        XCTAssertEqual(parts.count, 3)
        XCTAssertTrue(parts.allSatisfy { DocumentScript.words($0) <= 70 })
        XCTAssertEqual(parts.joined(separator: " "), units.joined(separator: " "))
        // One very long sentence is cut between words.
        let long = Array(repeating: "word", count: 150).joined(separator: " ")
        XCTAssertEqual(DocumentScript.parts([long], wordsPerPart: 70).map(DocumentScript.words), [70, 70, 10])
    }

    func testPageLanguageChoosesTheVoice() {
        XCTAssertEqual(DocumentScript.spokenLanguage(for: "Bienvenue dans notre petit café, ouvert tous les jours.", fallback: .english), .french)
        XCTAssertEqual(DocumentScript.spokenLanguage(for: "مرحبا بكم في مقهانا الصغير المفتوح كل يوم", fallback: .english), .arabic)
        XCTAssertEqual(DocumentScript.spokenLanguage(for: "OK", fallback: .french), .french)
        // A bilingual sign (measured, tools/native-eval): the Arabic voice reads both halves, a French one only one.
        XCTAssertEqual(DocumentScript.spokenLanguage(for: "Information استعلامات. Informaffon الاتعالمات.", fallback: .english), .arabic)
        XCTAssertEqual(DocumentScript.spokenLanguage(for: "Welcome to the Airport Hotel, all lounges and gates 3-8. فندق", fallback: .french),
                       .english, "a few Arabic letters on an English page")
    }

    func testFramingAdvice() {
        let inside = CGRect(x: 0.1, y: 0.2, width: 0.6, height: 0.03)
        XCTAssertEqual(FramingAdvice.advice(lineBoxes: [inside], sharpness: 300, brightness: 0.5), .none)
        XCTAssertEqual(FramingAdvice.advice(lineBoxes: [inside, CGRect(x: 0.0, y: 0.5, width: 0.5, height: 0.03)],
                                            sharpness: 300, brightness: 0.5), .moveBack)
        XCTAssertEqual(FramingAdvice.advice(lineBoxes: [CGRect(x: 0.2, y: 0.97, width: 0.5, height: 0.03)],
                                            sharpness: 300, brightness: 0.5), .moveBack)
        XCTAssertEqual(FramingAdvice.advice(lineBoxes: [], sharpness: 20, brightness: 0.5), .holdStill)
        XCTAssertEqual(FramingAdvice.advice(lineBoxes: [], sharpness: 20, brightness: 0.05), .tooDark)
        XCTAssertEqual(FramingAdvice.advice(lineBoxes: [], sharpness: 300, brightness: 0.5), .noText)
        XCTAssertNil(FramingAdvice.none.sentence(.english))
        XCTAssertEqual(FramingAdvice.moveBack.sentence(.french), "Une partie de la page est coupée. Reculez un peu le téléphone.")
    }

    func testFirstPartThenSayContinueThenTheRest() {
        let model = NativeVisionAnswers(pipeline: FramePipeline(), sessionID: "s-test", defaults: Self.defaults())
        let long = (1...30).map { _ in "This sentence has exactly eight words in it." }.joined(separator: " ")
        let content = DocumentContent(title: "Letter", blocks: [.init(block: .paragraph(long), box: CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.5))],
                                      data: [], lineBoxes: [CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.03)])
        let speech = model.textSpeech(content, sharpness: 300, brightness: 0.5, language: .english, saidProduct: false)
        XCTAssertEqual(speech.count, 2)
        XCTAssertTrue(speech[0].text.hasPrefix("Letter. This sentence"))
        XCTAssertEqual(speech[1], LocalSpeech(text: "Say continue to hear more.", language: .english))
        XCTAssertEqual(model.pending?.parts.count, 3)
        // Now "continue" is ours; before a long text it was not.
        XCTAssertNotNil(model.answer(for: "Continue", language: .english))
        let fresh = NativeVisionAnswers(pipeline: FramePipeline(), sessionID: "s-test", defaults: Self.defaults())
        XCTAssertNil(fresh.answer(for: "Continue", language: .english))
    }

    func testNoTextAfterAProductSaysNothingMore() {
        let model = NativeVisionAnswers(pipeline: FramePipeline(), sessionID: "s-test", defaults: Self.defaults())
        let empty = DocumentContent(title: nil, blocks: [], data: [], lineBoxes: [])
        XCTAssertEqual(model.textSpeech(empty, sharpness: 300, brightness: 0.5, language: .english, saidProduct: true), [])
        XCTAssertEqual(model.textSpeech(empty, sharpness: 300, brightness: 0.5, language: .english, saidProduct: false).map(\.text),
                       ["I can't find any text. Hold the page about 30 centimetres in front of the camera."])
    }

    static func defaults() -> UserDefaults {
        let name = "native-vision-tests-\(UUID().uuidString)"
        return UserDefaults(suiteName: name) ?? .standard
    }
}

/// The real reader on a menu (Blinder's own test page): Vision's document request → `DocumentContent` → script.
final class DocumentRecognizerTests: XCTestCase {
    func testReadsTheMenuInOrder() async throws {
        let url = try XCTUnwrap(TestSupport.bundle.url(forResource: "menu-sample", withExtension: "jpg"))
        let image = try XCTUnwrap(CIImage(contentsOf: url))
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, Int(image.extent.width), Int(image.extent.height), kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()] as CFDictionary, &buffer)
        let pixels = try XCTUnwrap(buffer)
        CIContext().render(image, to: pixels)
        let reading: DocumentRecognizer.Reading
        do {
            reading = try await DocumentRecognizer.read(pixels, language: .english)
        } catch {
            throw XCTSkip("Vision's document reader does not run here: \(error.localizedDescription)")
        }
        let content = reading.content
        XCTAssertEqual(content.title, "Cafe Lumiere")
        XCTAssertEqual(content.blocks.filter { if case .list = $0.block { true } else { false } }.count, 1)
        XCTAssertEqual(content.blocks.filter { if case .table = $0.block { true } else { false } }.count, 1)
        let units = DocumentScript.units(content, language: .english)
        XCTAssertEqual(units.first, "Cafe Lumiere.")
        let list = try XCTUnwrap(units.firstIndex(of: "A list of 3 items:"))
        let table = try XCTUnwrap(units.firstIndex(of: "A table with 4 rows."))
        XCTAssertLessThan(list, table)
        XCTAssertTrue(units.contains("Espresso: Small $2.50, Large $3.20."), units.joined(separator: " | "))
        XCTAssertTrue(units.contains { $0.hasPrefix("Phone numbers: +1 415 555 0132") })
        XCTAssertEqual(reading.barcodes, [])
    }
}

final class ProductLookupTests: XCTestCase {
    func testCheckDigits() {
        XCTAssertTrue(ProductLookup.hasValidCheckDigit("4006381333931")) // EAN-13
        XCTAssertTrue(ProductLookup.hasValidCheckDigit("036000291452")) // UPC-A
        XCTAssertTrue(ProductLookup.hasValidCheckDigit("73513537")) // EAN-8
        XCTAssertFalse(ProductLookup.hasValidCheckDigit("4006381333932"))
        XCTAssertEqual(ProductLookup.retailCode("4006381333931"), "4006381333931")
        XCTAssertEqual(ProductLookup.retailCode("01234565"), "01234565") // UPC-E (checked by Vision)
        XCTAssertNil(ProductLookup.retailCode("4006381333932"))
        XCTAssertNil(ProductLookup.retailCode("https://example.com"))
        XCTAssertNil(ProductLookup.retailCode("12345"))
    }

    func testOnlyTheDigitsLeaveThePhone() throws {
        let url = try XCTUnwrap(ProductLookup.url(for: "4006381333931"))
        XCTAssertEqual(url.host(), "world.openfoodfacts.org")
        XCTAssertEqual(url.path(), "/api/v2/product/4006381333931.json")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.map(\.name), ["fields"])
        XCTAssertNil(ProductLookup.url(for: "../../etc"))
    }

    func testParseAndSentence() throws {
        let found = TestSupport.json(["status": 1, "product": [
            "product_name": "Hazelnut spread", "product_name_fr": "Pâte à tartiner", "brands": "Ferrero, Nutella",
        ]])
        XCTAssertEqual(ProductLookup.parse(found, language: .french), ProductLookup.Product(name: "Pâte à tartiner", brand: "Ferrero"))
        let english = try XCTUnwrap(ProductLookup.parse(found, language: .english))
        XCTAssertEqual(ProductLookup.sentence(english, language: .english), "Hazelnut spread, Ferrero.")
        XCTAssertEqual(ProductLookup.sentence(ProductLookup.Product(name: "Ferrero Rocher", brand: "Ferrero"), language: .english), "Ferrero Rocher.")
        XCTAssertNil(ProductLookup.parse(TestSupport.json(["status": 0, "status_verbose": "product not found"]), language: .english))
        XCTAssertEqual(ProductLookup.sentence(nil, language: .english), "A barcode; I couldn't find the product.")
        XCTAssertEqual(ProductLookup.sentence(nil, language: .arabic), "رمز شريطي؛ لم أجد المنتج.")
    }

    func testLookupSendsAGenericUserAgent() async {
        let water = TestSupport.json(["status": 1, "product": ["product_name": "Water", "brands": "Sohat"]])
        StubProtocol.responses = [.success(status: 200, body: water, chunkSize: 4096)]
        let lookup = ProductLookup(session: StubProtocol.session())
        let product = await lookup.product(for: "4006381333931", language: .english)
        XCTAssertEqual(product, ProductLookup.Product(name: "Water", brand: "Sohat"))
        XCTAssertEqual(StubProtocol.lastRequest?.value(forHTTPHeaderField: "User-Agent"), "Blinder/1.0 (course project)")
        XCTAssertNil(StubProtocol.lastRequest?.value(forHTTPHeaderField: "Authorization"))

        StubProtocol.responses = [.success(status: 404, body: TestSupport.json(["status": 0]), chunkSize: 4096)]
        let unknown = await ProductLookup(session: StubProtocol.session()).product(for: "4006381333931", language: .english)
        XCTAssertNil(unknown)
        StubProtocol.responses = [.failure(URLError(.notConnectedToInternet))]
        let offline = await ProductLookup(session: StubProtocol.session()).product(for: "4006381333931", language: .english)
        XCTAssertNil(offline)
    }
}

final class PointingGeometryTests: XCTestCase {
    let size = CGSize(width: 1080, height: 1920)

    /// An index finger pointing straight up the picture, tip at (540, 1000), 150 px long.
    var upward: PointingGeometry.Pointer? {
        PointingGeometry.pointer(tip: CGPoint(x: 540, y: 1000), pip: CGPoint(x: 540, y: 1080), mcp: CGPoint(x: 540, y: 1150),
                                 imageHeight: size.height)
    }

    func testStraightFingerPoints() throws {
        let pointer = try XCTUnwrap(upward)
        XCTAssertEqual(pointer.direction.dx, 0, accuracy: 1e-9)
        XCTAssertEqual(pointer.direction.dy, -1, accuracy: 1e-9)
        XCTAssertEqual(pointer.length, 150, accuracy: 1e-9)
        // Bent at the PIP joint (90°), or too small: not pointing.
        XCTAssertNil(PointingGeometry.pointer(tip: CGPoint(x: 620, y: 1080), pip: CGPoint(x: 540, y: 1080),
                                              mcp: CGPoint(x: 540, y: 1150), imageHeight: size.height))
        XCTAssertNil(PointingGeometry.pointer(tip: CGPoint(x: 540, y: 1000), pip: CGPoint(x: 540, y: 1008),
                                              mcp: CGPoint(x: 540, y: 1015), imageHeight: size.height))
    }

    func testReadingRegionLiesBeyondTheFingertip() throws {
        let region = PointingGeometry.readingRegion(try XCTUnwrap(upward), imageSize: size)
        // From 0.2 finger behind the tip (y 1030) to 1.4 ahead (y 790), one finger wide (465…615).
        XCTAssertEqual(region.minX * size.width, 465, accuracy: 0.5)
        XCTAssertEqual(region.maxX * size.width, 615, accuracy: 0.5)
        XCTAssertEqual(region.minY * size.height, 790, accuracy: 0.5)
        XCTAssertEqual(region.maxY * size.height, 1030, accuracy: 0.5)
        // Near the frame's edge it is clamped.
        let edge = try XCTUnwrap(PointingGeometry.pointer(tip: CGPoint(x: 30, y: 100), pip: CGPoint(x: 30, y: 180),
                                                          mcp: CGPoint(x: 30, y: 250), imageHeight: size.height))
        let clamped = PointingGeometry.readingRegion(edge, imageSize: size)
        XCTAssertEqual(clamped.minX, 0, accuracy: 1e-9)
        XCTAssertEqual(clamped.minY, 0, accuracy: 1e-9)
    }

    func testTheWordJustBeyondTheTipWins() throws {
        let pointer = try XCTUnwrap(upward)
        func box(_ x: CGFloat, _ y: CGFloat) -> CGRect { // centred at pixel (x, y), 80 x 30 px
            CGRect(x: (x - 40) / size.width, y: (y - 15) / size.height, width: 80 / size.width, height: 30 / size.height)
        }
        // Behind the hand (y 1100), just beyond the tip (y 955), far beyond (y 820), to the side (y 955, x 700).
        let words = [box(540, 1100), box(700, 955), box(540, 820), box(540, 955)]
        XCTAssertEqual(PointingGeometry.closestWord(words, pointer: pointer, imageSize: size), 3)
        XCTAssertNil(PointingGeometry.closestWord([box(540, 1100)], pointer: pointer, imageSize: size))
    }

    func testTheFingerPointsIntoTheNearestObjectButNeverAPerson() throws {
        let pointer = try XCTUnwrap(upward)
        func item(_ id: String, _ box: CGRect) -> DetectionPacket.Item {
            DetectionPacket.Item(id: id, conf: 0.8, box: box, src: .yolo)
        }
        let person = item("person", CGRect(x: 0.3, y: 0.0, width: 0.4, height: 0.6))
        let cup = item("cup", CGRect(x: 0.45, y: 0.40, width: 0.1, height: 0.05)) // y 768…864 px, on the ray
        let door = item("door", CGRect(x: 0.35, y: 0.05, width: 0.3, height: 0.3)) // farther along the ray
        let chair = item("chair", CGRect(x: 0.8, y: 0.4, width: 0.15, height: 0.2)) // off the ray
        XCTAssertEqual(PointingGeometry.pointedObject([person, door, cup, chair], pointer: pointer, imageSize: size)?.id, "cup")
        XCTAssertEqual(PointingGeometry.pointedObject([person, door, chair], pointer: pointer, imageSize: size)?.id, "door")
        XCTAssertNil(PointingGeometry.pointedObject([person, chair], pointer: pointer, imageSize: size))
        // The tip already inside a box: that box, at distance 0.
        XCTAssertEqual(PointingGeometry.rayDistance(from: CGPoint(x: 5, y: 5), direction: CGVector(dx: 1, dy: 0),
                                                    to: CGRect(x: 0, y: 0, width: 10, height: 10)), 0)
        XCTAssertEqual(PointingGeometry.rayDistance(from: .zero, direction: CGVector(dx: 1, dy: 0),
                                                    to: CGRect(x: 10, y: -5, width: 10, height: 10)), 10)
        XCTAssertNil(PointingGeometry.rayDistance(from: .zero, direction: CGVector(dx: -1, dy: 0),
                                                  to: CGRect(x: 10, y: -5, width: 10, height: 10)))
    }

    func testCropBoxesBackToTheFrame() {
        // Vision's box in a crop (bottom-left origin) → the frame (top-left origin).
        let crop = CGRect(x: 0.4, y: 0.5, width: 0.2, height: 0.1)
        let box = PointingGeometry.fromCrop(CGRect(x: 0.5, y: 0.0, width: 0.5, height: 0.5), crop: crop)
        XCTAssertEqual(box.minX, 0.5, accuracy: 1e-9)
        XCTAssertEqual(box.minY, 0.55, accuracy: 1e-9)
        XCTAssertEqual(box.width, 0.1, accuracy: 1e-9)
        XCTAssertEqual(box.height, 0.05, accuracy: 1e-9)
    }

    func testSentences() {
        XCTAssertEqual(PointingFinder.sentence(.word("Exit", line: "Exit"), language: .english), "The word is Exit.")
        XCTAssertEqual(PointingFinder.sentence(.word("Pharmacie", line: "Pharmacie de garde"), language: .french),
                       "Le mot est Pharmacie. La ligne dit : Pharmacie de garde")
        XCTAssertEqual(PointingFinder.sentence(.object("cup"), language: .english), "You are pointing at: cup.")
        XCTAssertNil(PointingFinder.sentence(.noHand, language: .english))
        XCTAssertTrue(PointingFinder.sentence(.nothing, language: .english)?.hasPrefix("I'm not sure") == true)
    }
}

@MainActor
final class NativeVisionPlumbingTests: XCTestCase {
    func testBurstKeepsTheSharpestFrameUntilItEnds() throws {
        func frame(_ sharpness: Double) throws -> SharpFrame {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 4, 4, kCVPixelFormatType_32BGRA, nil, &buffer)
            return SharpFrame(buffer: try XCTUnwrap(buffer), sharpness: sharpness, brightness: 0.5)
        }
        var burst = FrameBurst(id: 1, until: 10)
        XCTAssertFalse(burst.offer(try frame(50), at: 9.0))
        XCTAssertFalse(burst.offer(try frame(300), at: 9.4))
        XCTAssertFalse(burst.offer(try frame(120), at: 9.8))
        XCTAssertTrue(burst.offer(try frame(900), at: 10.1)) // after the end: not taken
        XCTAssertEqual(burst.best?.sharpness, 300)
        XCTAssertEqual(burst.offered, 3)
    }

    func testSwitchesUseTheContractKeysAndDefaults() throws {
        XCTAssertEqual(VisionFeature.allCases.map(\.key), ["feature.depth", "feature.pointing", "feature.documents"])
        let defaults = DocumentScriptTests.defaults()
        XCTAssertFalse(VisionFeature.depth.isOn(defaults))
        XCTAssertTrue(VisionFeature.pointing.isOn(defaults))
        XCTAssertTrue(VisionFeature.documents.isOn(defaults))
        defaults.set(false, forKey: "feature.documents")
        defaults.set(true, forKey: "feature.depth")
        XCTAssertFalse(VisionFeature.documents.isOn(defaults))
        XCTAssertTrue(VisionFeature.depth.isOn(defaults))
    }

    func testSwitchedOffOrNoCameraMeansTheServerAnswers() {
        let defaults = DocumentScriptTests.defaults()
        let model = NativeVisionAnswers(pipeline: FramePipeline(), sessionID: "s-test", defaults: defaults)
        model.isCameraRunning = { true }
        XCTAssertNotNil(model.answer(for: "Read this", language: .english))
        XCTAssertNotNil(model.answer(for: "What am I pointing at?", language: .english))
        XCTAssertNil(model.answer(for: "What's in front of me?", language: .english))
        defaults.set(false, forKey: VisionFeature.documents.key) // e.g. forced off remotely, live
        defaults.set(false, forKey: VisionFeature.pointing.key)
        XCTAssertNil(model.answer(for: "Read this", language: .english))
        XCTAssertNil(model.answer(for: "What am I pointing at?", language: .english))
        defaults.set(true, forKey: VisionFeature.documents.key)
        model.isCameraRunning = { false }
        XCTAssertNil(model.answer(for: "Read this", language: .english))
    }

    /// Hard rule 1: nothing the new features say may be blocked by the "safe" filter, in any language.
    func testNewPhrasesPassTheSafetyFilter() throws {
        let filter = try TestSupport.safetyFilter()
        let phrases = [
            "Part of the page is cut off. Move the phone back a little.", "The picture is blurry. Hold still and ask again.",
            "It is too dark to read. Turn on a light and ask again.", "Hold still.", "Say continue to hear more.",
            "I can't find any text. Hold the page about 30 centimetres in front of the camera.",
            "A barcode; I couldn't find the product.", "I can't find a barcode. Turn the package slowly and ask again.",
            "I'm not sure what you are pointing at. Point at one word or one object, a little closer to the camera.",
            "That is the end of the text.", "The camera is not sending pictures. Start the camera and ask again.",
        ]
        for phrase in phrases {
            for language in AppLanguage.allCases {
                var resource = LocalizedStringResource(String.LocalizationValue(stringLiteral: phrase))
                resource.locale = Locale(identifier: language.rawValue)
                let text = String(localized: resource)
                XCTAssertFalse(filter.isBlocked(text), "\(language): \(text)")
            }
        }
    }
}
