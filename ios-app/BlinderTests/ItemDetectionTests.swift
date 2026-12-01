import CoreImage
import XCTest
@testable import Blinder

/// Item detection on the phone (docs/API.md → Item detection): the vocabulary and its
/// embeddings, YOLO11 and Everyday label mapping, the focus fallback, the packet's exact JSON, the grid and
/// overlay box math, MobileCLIP matching, and the real models on a real photo.
final class ItemDetectionTests: XCTestCase {
    // MARK: Vocabulary

    func testTheBundledVocabularyAndItsEmbeddingsAgree() throws {
        let vocabulary = Vocabulary.bundled
        XCTAssertEqual(vocabulary.items.count, 150)
        XCTAssertFalse(vocabulary.defaultFocus.isEmpty)
        let embeddings = try XCTUnwrap(TextEmbeddings.bundled, "VocabularyEmbeddings.bin must be bundled")
        XCTAssertEqual(embeddings.dimension, 512)
        for item in vocabulary.items {
            XCTAssertNotNil(embeddings.row(of: item.id), "\(item.id) has no text embedding: run embed_vocabulary.py")
        }
        XCTAssertEqual(embeddings.backgroundIDs.count, 9)
        for row in [0, embeddings.ids.count - 1] {
            let start = row * embeddings.dimension
            let norm = embeddings.vectors[start..<start + embeddings.dimension].reduce(0) { $0 + $1 * $1 }.squareRoot()
            XCTAssertEqual(norm, 1, accuracy: 0.01, "vectors are normalized")
        }
    }

    func testNamesComeInTheAppLanguage() {
        let vocabulary = Vocabulary.bundled
        XCTAssertEqual(vocabulary.name("chair", .english), "chair")
        XCTAssertEqual(vocabulary.name("chair", .french), "chaise")
        XCTAssertEqual(vocabulary.name("chair", .arabic), "كرسي")
        XCTAssertEqual(vocabulary.name("not-an-item", .french), "not-an-item")
    }

    func testYOLOLabelsMapToVocabularyIDs() {
        let vocabulary = Vocabulary.bundled
        XCTAssertEqual(vocabulary.id(forYOLOLabel: "person"), "person")
        XCTAssertEqual(vocabulary.id(forYOLOLabel: "chair"), "chair")
        // Apple's YOLOv3 keeps darknet's names for these
        XCTAssertEqual(vocabulary.id(forYOLOLabel: "motorbike"), "motorcycle")
        XCTAssertEqual(vocabulary.id(forYOLOLabel: "sofa"), "couch")
        XCTAssertEqual(vocabulary.id(forYOLOLabel: "tvmonitor"), "tv")
        XCTAssertEqual(vocabulary.id(forYOLOLabel: "diningtable"), "dining_table")
        XCTAssertEqual(vocabulary.id(forYOLOLabel: "pottedplant"), "potted_plant")
        // Not in Blinder's vocabulary: dropped
        XCTAssertNil(vocabulary.id(forYOLOLabel: "elephant"))
        XCTAssertNil(vocabulary.id(forYOLOLabel: "kite"))
    }

    func testFocusFallsBackToTheDefaults() {
        let vocabulary = Vocabulary.bundled
        XCTAssertEqual(vocabulary.focus(fromServer: nil), vocabulary.defaultFocus, "server unreachable")
        XCTAssertEqual(vocabulary.focus(fromServer: []), vocabulary.defaultFocus, "nothing usable")
        XCTAssertEqual(vocabulary.focus(fromServer: ["made-up"]), vocabulary.defaultFocus)
        XCTAssertEqual(vocabulary.focus(fromServer: ["stairs", "made-up", "pharmacy"]), ["stairs", "pharmacy"])
    }

    // MARK: The packet

    func testThePacketIsExactlyTheContractsJSON() throws {
        let packet = DetectionPacket(
            capturedAt: Date(timeIntervalSince1970: 1_761_055_387.123),
            language: .french,
            items: [
                .init(id: "chair", conf: 0.823_456, box: CGRect(x: 0.1, y: 0.5, width: 0.3, height: 0.4), src: .yolo),
                .init(id: "stairs", conf: 0.31, box: nil, src: .clip),
            ]
        )
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: packet.json()) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["t", "lang", "items"])
        XCTAssertEqual(object["t"] as? Int64, 1_761_055_387_123)
        XCTAssertEqual(object["lang"] as? String, "fr")
        let items = try XCTUnwrap(object["items"] as? [[String: Any]])
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(Set(items[0].keys), ["id", "conf", "box", "src"])
        XCTAssertEqual(items[0]["id"] as? String, "chair")
        XCTAssertEqual(items[0]["conf"] as? Double, 0.823)
        XCTAssertEqual(items[0]["box"] as? [Double], [0.1, 0.5, 0.4, 0.9])
        XCTAssertEqual(items[0]["src"] as? String, "yolo")
        XCTAssertEqual(Set(items[1].keys), ["id", "conf", "box", "src"], "a whole-frame match keeps its box key")
        XCTAssertTrue(items[1]["box"] is NSNull, "box is null, not missing")
        XCTAssertEqual(items[1]["src"] as? String, "clip")
    }

    // MARK: Boxes

    func testGridRegionsCoverTheFrame() {
        let regions = ClipRegions.all
        XCTAssertEqual(regions.count, 10)
        XCTAssertNil(regions[0], "the whole frame first")
        let third = 1.0 / 3.0
        let middle = regions[5]
        XCTAssertEqual(middle?.minX ?? -1, third, accuracy: 1e-9)
        XCTAssertEqual(middle?.minY ?? -1, third, accuracy: 1e-9)
        let last = regions[9]
        XCTAssertEqual(last?.maxX ?? -1, 1, accuracy: 1e-9)
        XCTAssertEqual(last?.maxY ?? -1, 1, accuracy: 1e-9)
        let area = regions.compactMap { $0 }.reduce(0) { $0 + $1.width * $1.height }
        XCTAssertEqual(area, 1, accuracy: 1e-9)
    }

    func testVisionRegionsAreFlippedToABottomLeftOrigin() {
        let topRow = CGRect(x: 0, y: 0, width: 1.0 / 3, height: 1.0 / 3)
        let vision = ClipRegions.visionRegion(for: topRow)
        XCTAssertEqual(vision.minY, 2.0 / 3, accuracy: 1e-9)
        XCTAssertEqual(vision.height, 1.0 / 3, accuracy: 1e-9)
        XCTAssertEqual(ClipRegions.visionRegion(for: nil), CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    func testBoxesLandWhereTheAspectFillPictureShowsThem() {
        // A 720 x 1280 portrait frame in a 360 x 360 card: scaled to 360 x 640, 140 pt cut top and bottom.
        let frame = CGSize(width: 720, height: 1280)
        let card = CGSize(width: 360, height: 360)
        let centre = OverlayGeometry.viewRect(for: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5), imageSize: frame, in: card)
        XCTAssertEqual(centre.minX, 90, accuracy: 0.01)
        XCTAssertEqual(centre.minY, 20, accuracy: 0.01)
        XCTAssertEqual(centre.width, 180, accuracy: 0.01)
        XCTAssertEqual(centre.height, 320, accuracy: 0.01)
        let top = OverlayGeometry.viewRect(for: CGRect(x: 0, y: 0, width: 1, height: 0.1), imageSize: frame, in: card)
        XCTAssertEqual(top.minY, -140, accuracy: 0.01, "the top of the frame is cut off by aspect fill")
    }

    // MARK: MobileCLIP matching

    func testMatcherNamesFocusItemsAndKeepsTheWallQuiet() {
        // Three orthogonal "text" directions: door, stairs, and a background wall.
        let embeddings = TextEmbeddings(ids: ["door", "stairs", "_bg:wall"], dimension: 3,
                                        vectors: [1, 0, 0, 0, 1, 0, 0, 0, 1])
        let matcher = ClipMatcher()
        let cell = CGRect(x: 0, y: 0, width: 1.0 / 3, height: 1.0 / 3)
        let found = matcher.matches(
            regions: [(nil, [0, 0, 1]), (cell, Self.normalized([0.3, 0.05, 0.2]))],
            focus: ["door", "stairs"], embeddings: embeddings
        )
        XCTAssertEqual(found.map(\.id), ["door"], "the wall region names nothing; the cell is a door")
        XCTAssertEqual(found.first?.box, cell)
        XCTAssertTrue(matcher.matches(regions: [(cell, [0.8, 0, 0.6])], focus: ["stairs"], embeddings: embeddings).isEmpty,
                      "a door-and-wall region does not become stairs, and door is not in focus")
    }

    func testSelectionKeepsAtMostFiveAndPrefersRegions() {
        let cell = CGRect(x: 0, y: 0, width: 0.3, height: 0.3)
        let found: [ClipMatcher.Match] = [
            .init(id: "door", probability: 0.9, box: nil),
            .init(id: "door", probability: 0.8, box: cell),
            .init(id: "door", probability: 0.7, box: cell),
            .init(id: "door", probability: 0.6, box: cell),
            .init(id: "a", probability: 0.5, box: cell), .init(id: "b", probability: 0.5, box: cell),
            .init(id: "c", probability: 0.5, box: cell), .init(id: "d", probability: 0.5, box: cell),
        ]
        let chosen = ClipMatcher.select(found, maxItems: 5, perItem: 2)
        XCTAssertEqual(chosen.count, 5)
        XCTAssertEqual(chosen.filter { $0.id == "door" }.count, 2, "two regions per item at most")
        XCTAssertFalse(chosen.contains { $0.box == nil }, "a whole-frame match is dropped when a region named it")
    }

    // MARK: Apple Vision

    func testAppleSceneLabelsMapToVocabularyIDs() {
        let vocabulary = Vocabulary.bundled
        XCTAssertEqual(AppleVision.vocabularyID(forScene: "door", in: vocabulary), "door")
        XCTAssertEqual(AppleVision.vocabularyID(forScene: "escalator", in: vocabulary), "escalator")
        XCTAssertEqual(AppleVision.vocabularyID(forScene: "interior_shop", in: vocabulary), "supermarket")
        XCTAssertEqual(AppleVision.vocabularyID(forScene: "sofa", in: vocabulary), "couch")
        XCTAssertNil(AppleVision.vocabularyID(forScene: "structure", in: vocabulary), "broad parents are not items")
        XCTAssertNil(AppleVision.vocabularyID(forScene: "money", in: vocabulary), "too easy to get wrong")
        for (apple, id) in AppleVision.renamed {
            XCTAssertTrue(vocabulary.contains(id), "\(apple) maps to unknown id \(id)")
        }
    }

    func testSignsAreNamedByWhatTheySay() {
        XCTAssertEqual(AppleVision.signID(for: "EXIT", shopping: false), "exit_sign")
        XCTAssertEqual(AppleVision.signID(for: "Sortie de secours", shopping: false), "exit_sign")
        XCTAssertEqual(AppleVision.signID(for: "Toilettes →", shopping: true), "restroom_sign")
        XCTAssertEqual(AppleVision.signID(for: "Bus stop 12", shopping: false), "bus_stop")
        XCTAssertEqual(AppleVision.signID(for: "STOP", shopping: false), "stop_sign")
        XCTAssertEqual(AppleVision.signID(for: "صيدلية", shopping: false), "pharmacy")
        XCTAssertEqual(AppleVision.signID(for: "WAIT HERE", shopping: true), "shop_sign")
        XCTAssertEqual(AppleVision.signID(for: "WAIT HERE", shopping: false), "street_sign")
        XCTAssertEqual(AppleVision.signID(for: "Exiting soon", shopping: false), "street_sign", "whole words only")
    }

    func testOnlyReadableSignsAreKept() {
        let big = CGRect(x: 0.1, y: 0.4, width: 0.8, height: 0.1)
        let lines: [AppleVision.TextLine] = [
            .init(text: "WAIT HERE", confidence: 0.9, box: big),
            .init(text: "fine print", confidence: 0.9, box: CGRect(x: 0, y: 0, width: 0.2, height: 0.01)),
            .init(text: "blurry", confidence: 0.3, box: big),
            .init(text: "._", confidence: 0.9, box: big),
            .init(text: "tjf ._", confidence: 0.9, box: big),
            .init(text: "25", confidence: 0.9, box: big),
        ]
        XCTAssertTrue(AppleVision.looksLikeWords("Sortie de secours"))
        XCTAssertTrue(AppleVision.looksLikeWords("خروج"))
        let items = AppleVision.signItems(lines, shopping: true)
        XCTAssertEqual(items.map(\.text), ["WAIT HERE"])
        XCTAssertEqual(items.first?.id, "shop_sign")
        XCTAssertEqual(items.first?.box, big)
        XCTAssertEqual(items.first?.src, .vision)
    }

    func testANameWithoutABoxGivesWayToTheSameItemWithOne() {
        let box = CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        let merged = ItemDetector.merged(
            boxed: [.init(id: "person", conf: 0.9, box: box, src: .yolo)],
            slow: [.init(id: "person", conf: 0.7, box: nil, src: .vision), .init(id: "supermarket", conf: 0.5, box: nil, src: .vision)]
        )
        XCTAssertEqual(merged.map(\.id), ["person", "supermarket"])
        XCTAssertEqual(merged.first?.src, .yolo)
    }

    // MARK: YOLOE-Blinder (open vocabulary)

    func testYOLOELabelsMapToVocabularyOrStableIDs() {
        let open = OpenVocabulary.bundled
        XCTAssertEqual(open.id(forLabel: "phone charger"), "charger", "same thing as a vocabulary item")
        XCTAssertEqual(open.id(forLabel: "television"), "tv")
        XCTAssertEqual(open.id(forLabel: "sofa"), "couch")
        XCTAssertEqual(open.id(forLabel: "door handle"), "door_handle")
        XCTAssertEqual(open.id(forLabel: "bow (weapon)"), "bow_weapon")
        XCTAssertEqual(open.id(forLabel: "giraffe"), "giraffe")
        XCTAssertEqual(OpenVocabulary.snakeID("Café  au-lait (hot)"), "cafe_au_lait_hot")
        XCTAssertEqual(OpenVocabulary.snakeID("USB cable"), "usb_cable")
    }

    func testEveryYOLOELabelHasNamesInThreeLanguages() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "yoloe_labels", withExtension: "json"), "yoloe_labels.json must be bundled")
        struct Labels: Decodable { let labels: [String] }
        let labels = try JSONDecoder().decode(Labels.self, from: Data(contentsOf: url)).labels
        XCTAssertEqual(labels.count, 1360)
        let vocabulary = Vocabulary.bundled
        XCTAssertEqual(vocabulary.open.names.count, 1199)
        var ids = Set<String>()
        for label in labels {
            let id = vocabulary.open.id(forLabel: label)
            ids.insert(id)
            if vocabulary.contains(id) { continue } // named by vocabulary.json
            let names = try XCTUnwrap(vocabulary.open.names[id], "\(label) → \(id) has no names: run translate_labels.py")
            XCTAssertEqual(vocabulary.name(id, .english), label)
            XCTAssertFalse(names.fr.isEmpty || names.ar.isEmpty, "\(id)")
            XCTAssertNil(names.ar.range(of: "[a-z]", options: .regularExpression), "\(id): Arabic in Latin letters")
        }
        XCTAssertTrue(Set(vocabulary.open.names.keys).isSubset(of: ids), "open_vocabulary.json ids are the app's ids (translate_labels.py)")
    }

    func testOpenVocabularyNamesAreTheFallback() {
        let vocabulary = Vocabulary.bundled
        XCTAssertEqual(vocabulary.name("bow_weapon", .english), "bow (weapon)")
        XCTAssertEqual(vocabulary.name("bow_weapon", .french), "arc")
        XCTAssertEqual(vocabulary.name("bow_weapon", .arabic), "قوس")
        XCTAssertEqual(vocabulary.name("door_handle", .french), "poignée de porte")
        XCTAssertEqual(vocabulary.name("door_handle", .arabic), "مقبض الباب")
        XCTAssertEqual(vocabulary.name("chair", .french), "chaise", "vocabulary.json comes first")
        XCTAssertEqual(vocabulary.name("not-an-item", .arabic), "not-an-item")
        XCTAssertFalse(vocabulary.contains("bow_weapon"), "open names are not focus items")
    }

    func testYOLOEBoxesForYOLOClassesAreDropped() {
        let yoloIDs = Vocabulary.bundled.yoloIDs
        XCTAssertTrue(yoloIDs.isSuperset(of: ["person", "chair", "tv", "couch"]))
        XCTAssertFalse(yoloIDs.contains("door"))
        let merged = ItemDetector.mergedOpen(main: [], open: [
            .init(id: "chair", conf: 0.9, box: Self.box(0), src: .open),
            .init(id: "tv", conf: 0.8, box: Self.box(1), src: .open),
            .init(id: "door_handle", conf: 0.5, box: Self.box(2), src: .open),
        ], mainIDs: yoloIDs)
        XCTAssertEqual(merged.map(\.id), ["door_handle"], "YOLO11 is better at its own classes")
    }

    func testTheSameObjectKeepsTheHigherScore() {
        let door = CGRect(x: 0.2, y: 0.1, width: 0.4, height: 0.8)
        let almost = CGRect(x: 0.22, y: 0.12, width: 0.4, height: 0.78) // IoU ≈ 0.86
        let half = CGRect(x: 0.4, y: 0.1, width: 0.4, height: 0.8) // IoU = 1/3
        XCTAssertGreaterThanOrEqual(ItemDetector.iou(door, almost), 0.7)
        XCTAssertLessThan(ItemDetector.iou(door, half), 0.7)
        let yoloIDs = Vocabulary.bundled.yoloIDs

        let twoNames = ItemDetector.mergedOpen(main: [], open: [
            .init(id: "door", conf: 0.5, box: door, src: .open),
            .init(id: "garage_door", conf: 0.55, box: almost, src: .open),
            .init(id: "handrail", conf: 0.45, box: half, src: .open),
        ], mainIDs: yoloIDs)
        XCTAssertEqual(twoNames.map(\.id), ["garage_door", "handrail"], "YOLOE vs YOLOE: one name per object")

        let againstYOLO = ItemDetector.mergedOpen(
            main: [.init(id: "chair", conf: 0.6, box: door, src: .yolo), .init(id: "person", conf: 0.9, box: half, src: .yolo)],
            open: [.init(id: "armchair", conf: 0.8, box: almost, src: .open), .init(id: "backpack", conf: 0.5, box: almost.offsetBy(dx: 0.3, dy: 0), src: .open)],
            mainIDs: yoloIDs
        )
        XCTAssertEqual(againstYOLO.map(\.id), ["person", "armchair"], "the higher score wins, YOLO11 or YOLOE")
        XCTAssertEqual(againstYOLO.map(\.src), [.yolo, .open])

        let specificName = ItemDetector.mergedOpen(
            main: [.init(id: "chair", conf: 0.9, box: door, src: .yolo)],
            open: [.init(id: "armchair", conf: 0.8, box: almost, src: .open)], mainIDs: yoloIDs
        )
        XCTAssertEqual(specificName.map(\.id), ["armchair"], "YOLOE's more specific name, on YOLO11's box")
        XCTAssertEqual(specificName.first?.box, door)

        let twoYOLO = ItemDetector.mergedOpen(main: [
            .init(id: "person", conf: 0.9, box: door, src: .yolo), .init(id: "person", conf: 0.6, box: almost, src: .yolo),
        ], open: [], mainIDs: yoloIDs)
        XCTAssertEqual(twoYOLO.count, 2, "YOLO11's own boxes are left as it gave them")
    }

    func testYOLOEsSpecificNameReplacesYOLO11sOnTheSameObject() throws {
        let yoloIDs = Vocabulary.bundled.yoloIDs
        let phone = CGRect(x: 0.30, y: 0.40, width: 0.20, height: 0.30)
        let wallet = CGRect(x: 0.33, y: 0.44, width: 0.20, height: 0.30) // IoU ≈ 0.6: same object
        XCTAssertGreaterThanOrEqual(ItemDetector.iou(phone, wallet), 0.5)
        XCTAssertLessThan(ItemDetector.iou(phone, wallet), 0.7)

        let merged = ItemDetector.mergedOpen(
            main: [.init(id: "cell_phone", conf: 0.83, box: phone, src: .yolo)],
            open: [.init(id: "wallet", conf: 0.35, box: wallet, src: .open)], mainIDs: yoloIDs
        )
        let item = try XCTUnwrap(merged.first)
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(item.id, "wallet")
        XCTAssertEqual(item.src, .open)
        XCTAssertEqual(item.conf, 0.35)
        XCTAssertEqual(item.box, phone, "YOLO11's box")

        let sameName = ItemDetector.mergedOpen(
            main: [.init(id: "cell_phone", conf: 0.83, box: phone, src: .yolo)],
            open: [.init(id: "cell_phone", conf: 0.6, box: wallet, src: .open)], mainIDs: yoloIDs
        )
        XCTAssertEqual(sameName.map(\.src), [.yolo], "the same name: YOLO11's item stays")

        let alone = ItemDetector.mergedOpen(
            main: [], open: [.init(id: "wallet", conf: 0.35, box: wallet, src: .open)], mainIDs: yoloIDs
        )
        XCTAssertTrue(alone.isEmpty, "a lone YOLOE box needs 0.4")
    }

    func testAtMostTwelveBoxes() {
        let yolo = (0..<8).map { DetectionPacket.Item(id: "person", conf: 0.5 + Double($0) / 100, box: Self.box($0), src: .yolo) }
        let open = (8..<16).map { DetectionPacket.Item(id: "shelf", conf: 0.4 + Double($0) / 100, box: Self.box($0), src: .open) }
        let merged = ItemDetector.mergedOpen(main: yolo, open: open, mainIDs: Vocabulary.bundled.yoloIDs)
        XCTAssertEqual(merged.count, ItemDetector.maxBoxes)
        XCTAssertEqual(ItemDetector.maxBoxes, 12)
        XCTAssertEqual(merged.map(\.conf), (yolo + open).map(\.conf).sorted(by: >).prefix(12).map { $0 }, "the highest scores")
    }

    // MARK: Everyday (the box detector when bundled)

    func testEveryEverydayLabelHasAVocabularyIDAndThreeNames() throws {
        let labels = try XCTUnwrap(EverydayLabels.bundled(), "everyday_labels.json must be bundled")
        XCTAssertEqual(labels.labels.count, 80)
        let vocabulary = Vocabulary.bundled
        let items = Dictionary(vocabulary.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for label in labels.labels {
            let id = labels.id(forLabel: label)
            // In vocabulary.json, not only open_vocabulary.json: the dashboard and the server name it too.
            let item = try XCTUnwrap(items[id], "\(label) → \(id) is not in shared/vocabulary.json")
            XCTAssertFalse(item.en.isEmpty || item.fr.isEmpty || item.ar.isEmpty, id)
            XCTAssertNil(item.ar.range(of: "[a-z]", options: .regularExpression), "\(id): Arabic in Latin letters")
        }
        XCTAssertEqual(labels.ids.count, 80, "one id per label")
        XCTAssertEqual(labels.id(forLabel: "mobile phone"), "cell_phone")
        XCTAssertEqual(labels.id(forLabel: "key"), "keys")
        XCTAssertEqual(labels.id(forLabel: "table"), "dining_table")
        XCTAssertEqual(labels.id(forLabel: "traffic sign"), "street_sign")
        XCTAssertEqual(labels.id(forLabel: "tap"), "faucet", "YOLOE's id for the same thing")
        XCTAssertEqual(labels.id(forLabel: "street light"), "streetlight")
        XCTAssertEqual(labels.id(forLabel: "door handle"), "door_handle")
        XCTAssertEqual(vocabulary.name("door_handle", .french), "poignée de porte")
        XCTAssertEqual(vocabulary.name("faucet", .english), "tap")
        XCTAssertEqual(vocabulary.name("sculpture", .arabic), "منحوتة")
    }

    func testAnEverydayLabelWithoutAVocabularyIDGetsItsSnakeCaseID() throws {
        let json = Data(#"{"labels": ["wallet", "door handle"], "vocab_id": {"wallet": "wallet", "door handle": null}}"#.utf8)
        let labels = try EverydayLabels(jsonData: json)
        XCTAssertEqual(labels.id(forLabel: "wallet"), "wallet")
        XCTAssertEqual(labels.id(forLabel: "door handle"), "door_handle")
        XCTAssertEqual(labels.ids, ["wallet", "door_handle"])
    }

    func testEverydayBoxesWhenBundledElseYOLO11() async throws {
        XCTAssertNotNil(Bundle.main.url(forResource: ItemDetector.everydayModelName, withExtension: "mlmodelc"),
                        "Everyday missing from the app bundle: run models/everyday/export_coreml.py")
        let everyday = await ItemDetector().mainDetector
        XCTAssertEqual(everyday.name, "Everyday")
        XCTAssertEqual(everyday.ids, try XCTUnwrap(EverydayLabels.bundled()).ids)
        XCTAssertTrue(everyday.ids.isSuperset(of: ["wallet", "keys", "headphones", "sculpture", "door", "door_handle", "stairs"]))

        let fallback = await ItemDetector(everyday: false).mainDetector
        XCTAssertEqual(fallback.name, "YOLO11", "without Everyday, YOLO11 boxes as before")
        XCTAssertEqual(fallback.ids, Vocabulary.bundled.yoloIDs)
    }

    func testYOLOEDoesNotOverrideEverydaysOwnClasses() throws {
        let everydayIDs = try XCTUnwrap(EverydayLabels.bundled()).ids
        let phone = CGRect(x: 0.30, y: 0.40, width: 0.20, height: 0.30)
        let wallet = CGRect(x: 0.33, y: 0.44, width: 0.20, height: 0.30) // IoU ≈ 0.6: same object

        let own = ItemDetector.mergedOpen(
            main: [.init(id: "cell_phone", conf: 0.83, box: phone, src: .yolo)],
            open: [.init(id: "wallet", conf: 0.35, box: wallet, src: .open)], mainIDs: everydayIDs
        )
        XCTAssertEqual(own.map(\.id), ["cell_phone"], "Everyday knows wallets: its own name stays")
        XCTAssertEqual(own.map(\.src), [.yolo])
        let withYOLO11 = ItemDetector.mergedOpen(
            main: [.init(id: "cell_phone", conf: 0.83, box: phone, src: .yolo)],
            open: [.init(id: "wallet", conf: 0.35, box: wallet, src: .open)], mainIDs: Vocabulary.bundled.yoloIDs
        )
        XCTAssertEqual(withYOLO11.map(\.id), ["wallet"], "YOLO11 does not: YOLOE's name wins, as before")

        let specific = ItemDetector.mergedOpen(
            main: [.init(id: "door", conf: 0.7, box: phone, src: .yolo)],
            open: [.init(id: "garage_door", conf: 0.5, box: wallet, src: .open)], mainIDs: everydayIDs
        )
        XCTAssertEqual(specific.map(\.id), ["garage_door"], "a name Everyday does not have still replaces its own")
        XCTAssertEqual(specific.first?.box, phone)

        let alone = ItemDetector.mergedOpen(main: [], open: [
            .init(id: "wallet", conf: 0.9, box: Self.box(0), src: .open),
            .init(id: "headphones", conf: 0.8, box: Self.box(1), src: .open),
            .init(id: "sculpture", conf: 0.8, box: Self.box(2), src: .open),
            .init(id: "door_handle", conf: 0.8, box: Self.box(3), src: .open),
            .init(id: "handrail", conf: 0.5, box: Self.box(4), src: .open),
        ], mainIDs: everydayIDs)
        XCTAssertEqual(alone.map(\.id), ["handrail"], "YOLOE's boxes for Everyday's classes are dropped")
    }

    func testAnOpenBoxIsSentAsSrcOpen() throws {
        let packet = DetectionPacket(capturedAt: Date(timeIntervalSince1970: 1), language: .arabic, items: [
            .init(id: "door_handle", conf: 0.61, box: CGRect(x: 0.4, y: 0.4, width: 0.1, height: 0.1), src: .open),
        ])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: packet.json()) as? [String: Any])
        let items = try XCTUnwrap(object["items"] as? [[String: Any]])
        XCTAssertEqual(items[0]["src"] as? String, "open")
        XCTAssertEqual(items[0]["id"] as? String, "door_handle")
    }

    /// Non-overlapping boxes on a 4 x 4 grid.
    private static func box(_ index: Int) -> CGRect {
        CGRect(x: Double(index % 4) / 4, y: Double(index / 4) / 4, width: 0.2, height: 0.2)
    }

    func testASignCarriesItsTextInThePacket() throws {
        let packet = DetectionPacket(capturedAt: Date(timeIntervalSince1970: 1), language: .english, items: [
            .init(id: "exit_sign", conf: 0.9, box: CGRect(x: 0, y: 0, width: 0.5, height: 0.1), src: .vision, text: "EXIT"),
            .init(id: "door", conf: 0.4, box: nil, src: .vision),
        ])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: packet.json()) as? [String: Any])
        let items = try XCTUnwrap(object["items"] as? [[String: Any]])
        XCTAssertEqual(items[0]["text"] as? String, "EXIT")
        XCTAssertEqual(items[0]["src"] as? String, "vision")
        XCTAssertNil(items[1]["text"], "no text key when there is none")
        XCTAssertTrue(items[1].keys.contains("box"), "box stays, as null")
    }

    func testAppleVisionReadsTheDemoSign() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "sign-sample", withExtension: "jpg"))
        let buffer = try XCTUnwrap(Self.pixelBuffer(from: XCTUnwrap(CIImage(contentsOf: url))))
        let detector = ItemDetector()
        let result = await detector.detect(DetectionFrame(buffer: buffer, capturedAt: Date(), runClip: true), language: .english)
        let items = result.packet.items
        let sign = try XCTUnwrap(items.first { $0.text == "WAIT HERE" }, "\(items)")
        XCTAssertEqual(items.filter { $0.text != nil }.count, 1, "prices and noise are not signs: \(items)")
        #if targetEnvironment(simulator)
        // Apple's scene classifier needs the Neural Engine: it does not run in the simulator.
        XCTAssertEqual(sign.id, "street_sign")
        #else
        XCTAssertEqual(sign.id, "shop_sign", "the supermarket makes it a shop sign")
        XCTAssertTrue(items.contains { $0.id == "supermarket" && $0.src == .vision }, "\(items)")
        #endif
    }

    func testALensIsCalledDirtyOnlyAfterThreeSmudgedReadingsAndNotTooOften() {
        var policy = LensCheckPolicy()
        let start = Date(timeIntervalSince1970: 0)
        XCTAssertFalse(policy.record(0.9, at: start))
        XCTAssertFalse(policy.record(0.2, at: start.addingTimeInterval(10)), "a clean reading resets the count")
        XCTAssertFalse(policy.record(0.9, at: start.addingTimeInterval(20)))
        XCTAssertFalse(policy.record(0.9, at: start.addingTimeInterval(30)))
        XCTAssertTrue(policy.record(0.9, at: start.addingTimeInterval(40)), "third dirty reading in a row")
        for second in stride(from: 50.0, to: 600, by: 10) {
            XCTAssertFalse(policy.record(0.95, at: start.addingTimeInterval(second)), "not again within 10 minutes")
        }
        XCTAssertTrue(policy.record(0.95, at: start.addingTimeInterval(650)))
    }

    // MARK: The real models

    func testTheModelsFindChairsAndADoorInARealRoom() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "room-sample", withExtension: "jpg"))
        let buffer = try XCTUnwrap(Self.pixelBuffer(from: XCTUnwrap(CIImage(contentsOf: url))))
        let detector = ItemDetector()
        let available = await detector.modelsAvailable
        XCTAssertTrue(available, "Everyday or YOLO11 / MobileCLIP missing from the app bundle")
        let openAvailable = await detector.openModelAvailable
        XCTAssertTrue(openAvailable, "YOLOE-Blinder missing from the app bundle")
        await detector.setFocus(Vocabulary.bundled.defaultFocus)

        let result = await detector.detect(DetectionFrame(buffer: buffer, capturedAt: Date(), runClip: true), language: .english)
        let items = result.packet.items
        XCTAssertTrue(items.contains { $0.id == "chair" && $0.src == .yolo }, "YOLO should see the chairs: \(items)")
        // A door: boxed by Everyday or YOLOE-Blinder, or else named for the whole scene by MobileCLIP
        // or Apple's scene labels (a boxed name drops the whole-scene one, ItemDetector.merged).
        XCTAssertTrue(items.contains { $0.id == "door" && ($0.box != nil ? [.yolo, .open].contains($0.src) : [.clip, .vision].contains($0.src)) },
                      "Everyday, YOLOE, MobileCLIP or Apple's scene labels should name a door: \(items)")
        XCTAssertLessThanOrEqual(items.filter { $0.src == .clip }.count, 5)
        XCTAssertFalse(items.contains { $0.src == .clip && $0.box != nil }, "grid cells are not drawn as boxes")
        XCTAssertEqual(Set(items.filter { $0.box == nil }.map(\.id)).count, items.filter { $0.box == nil }.count,
                       "each whole-scene name once")
        let mainIDs = await detector.mainDetector.ids
        let openItems = items.filter { $0.src == .open }
        XCTAssertTrue(openItems.contains { !mainIDs.contains($0.id) && $0.box != nil },
                      "YOLOE-Blinder should name something the box detector cannot (desk, carpet…): \(items)")
        XCTAssertFalse(openItems.contains { mainIDs.contains($0.id) }, "no YOLOE box for a box detector class")
        XCTAssertLessThanOrEqual(items.filter { [.yolo, .open].contains($0.src) }.count, ItemDetector.maxBoxes)
        XCTAssertTrue(result.ranClip)
        XCTAssertEqual(result.frameSize, CGSize(width: 640, height: 480))
        for item in items {
            if let box = item.box {
                XCTAssertTrue(box.minX >= -0.01 && box.maxX <= 1.01 && box.minY >= -0.01 && box.maxY <= 1.01, "\(box)")
            }
        }
    }

    private static func normalized(_ values: [Float]) -> [Float] {
        let norm = values.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return values.map { $0 / norm }
    }

    private static func pixelBuffer(from image: CIImage) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        CVPixelBufferCreate(kCFAllocatorDefault, Int(image.extent.width), Int(image.extent.height),
                            kCVPixelFormatType_32BGRA, attributes, &buffer)
        guard let buffer else { return nil }
        CIContext().render(image, to: buffer)
        return buffer
    }
}
