import XCTest
@testable import Blinder

/// Which detector's boxes the phone keeps (docs/API.md → Item detection): detector_routing.json
/// (`DetectorRouting`), `ItemDetector.routedBoxes` (owner filter, today's rules outside the routed
/// classes, cross-model dedupe, the fallbacks when a model or the table is missing), the slow
/// boxes carried between runs, and the heat ladder's slow detectors.
final class DetectorRoutingTests: XCTestCase {
    /// A small table, so these tests do not depend on what routing.py chose.
    private static let routing = DetectorRouting(
        owners: ["person": .yolo11, "cell_phone": .yolo11, "tv": .yolo11, "chair": .everyday, "door": .everyday,
                 "computer_monitor": .everyday, "wallet": .yoloe, "keys": .yoloe],
        aliases: ["armchair": "chair"]
    )
    private static let yoloIDs = Vocabulary.bundled.yoloIDs

    // MARK: The table

    func testTheBundledTableGivesEveryEverydayClassOneOwner() throws {
        let routing = try XCTUnwrap(DetectorRouting.bundled(), "detector_routing.json must be bundled: run models/everyday/routing.py")
        let labels = try XCTUnwrap(EverydayLabels.bundled())
        XCTAssertEqual(Set(routing.owners.keys), labels.ids, "one owner for each of Everyday's 80 ids, nothing else")
        for (alias, id) in routing.aliases {
            XCTAssertNotNil(routing.owners[id], "\(alias) → \(id) is not one of the routed classes")
            XCTAssertNil(routing.owners[alias], "\(alias) is a routed class itself")
        }
        for (id, model) in routing.owners where model == .yolo11 {
            XCTAssertTrue(Self.yoloIDs.contains(id), "YOLO11 owns \(id) but the phone never gets it from YOLO11")
        }
        XCTAssertEqual(routing.owner(of: "armchair"), routing.owners["chair"], "YOLOE's armchair is routed as a chair")
        XCTAssertNil(routing.owner(of: "handrail"), "the long tail is not routed")
    }

    func testTheTableReadsOwnersAndAliasesAndSkipsItsNotes() throws {
        let json = #"{"_about": "a note", "door": "everyday", "wallet": "yoloe", "person": "yolo11", "_aliases": {"doorknob": "door", "armchair": "chair"}}"#
        let routing = try DetectorRouting(jsonData: Data(json.utf8))
        XCTAssertEqual(routing.owners, ["door": .everyday, "wallet": .yoloe, "person": .yolo11])
        XCTAssertEqual(routing.owner(of: "doorknob"), .everyday)
        XCTAssertNil(routing.owner(of: "armchair"), "an alias of a class the table does not route")
        XCTAssertEqual(routing.routedIDs, ["door", "wallet", "person", "doorknob"])
        XCTAssertThrowsError(try DetectorRouting(jsonData: Data(#"{"door": "yolov3"}"#.utf8)), "an unknown model")
        XCTAssertThrowsError(try DetectorRouting(jsonData: Data(#"{"_about": "no classes"}"#.utf8)))
        XCTAssertThrowsError(try DetectorRouting(jsonData: Data("[]".utf8)))
    }

    // MARK: Routing

    func testEachRoutedClassKeepsItsOwnersBoxesOnly() {
        let merged = ItemDetector.routedBoxes(
            yolo11: [Self.item("person", 0.80, 0), Self.item("chair", 0.70, 1), Self.item("cell_phone", 0.65, 2)],
            everyday: [Self.item("person", 0.90, 4), Self.item("chair", 0.60, 5), Self.item("door", 0.55, 6),
                       Self.item("wallet", 0.85, 7)],
            open: [Self.item("wallet", 0.45, 8, .open), Self.item("door", 0.95, 9, .open),
                   Self.item("armchair", 0.75, 10, .open), Self.item("keys", 0.35, 11, .open)],
            routing: Self.routing, yoloIDs: Self.yoloIDs
        )
        XCTAssertEqual(merged.map(\.id), ["person", "cell_phone", "chair", "door", "wallet"],
                       "YOLO11's person and phone, Everyday's chair and door, YOLOE's wallet; YOLOE's armchair is a chair")
        XCTAssertEqual(merged.map(\.conf), [0.80, 0.65, 0.60, 0.55, 0.45])
        XCTAssertEqual(merged.map(\.src), [.yolo, .yolo, .yolo, .yolo, .open], "Everyday's boxes go out as src yolo")
        XCTAssertFalse(merged.contains { $0.id == "keys" }, "an owned YOLOE box needs 0.4 like the others")
    }

    func testOutsideTheRoutedClassesTodaysRulesStay() throws {
        let door = CGRect(x: 0.2, y: 0.1, width: 0.4, height: 0.8)
        let garageDoor = CGRect(x: 0.28, y: 0.18, width: 0.4, height: 0.8)
        XCTAssertGreaterThanOrEqual(ItemDetector.iou(door, garageDoor), 0.5)
        XCTAssertLessThan(ItemDetector.iou(door, garageDoor), 0.7)
        let merged = ItemDetector.routedBoxes(
            yolo11: [Self.item("banana", 0.60, 0)],
            everyday: [.init(id: "door", conf: 0.70, box: door, src: .yolo)],
            open: [.init(id: "garage_door", conf: 0.50, box: garageDoor, src: .open),
                   Self.item("handrail", 0.45, 12, .open), Self.item("phone_charger", 0.35, 13, .open),
                   Self.item("banana", 0.90, 14, .open)],
            routing: Self.routing, yoloIDs: Self.yoloIDs
        )
        XCTAssertEqual(merged.map(\.id), ["banana", "garage_door", "handrail"],
                       "YOLO11 for its COCO items; YOLOE's long tail on a box or alone from 0.4")
        let renamed = try XCTUnwrap(merged.first { $0.id == "garage_door" })
        XCTAssertEqual(renamed.box, door, "YOLOE's more specific name, on Everyday's box")
        XCTAssertEqual(renamed.src, .open)
        XCTAssertEqual(merged.first?.src, .yolo, "YOLOE's banana is dropped: YOLO11's class")
    }

    func testTheSameObjectFromTwoModelsKeepsTheHigherScore() {
        let screen = CGRect(x: 0.2, y: 0.2, width: 0.4, height: 0.3)
        let sameScreen = CGRect(x: 0.21, y: 0.21, width: 0.4, height: 0.3)
        XCTAssertGreaterThanOrEqual(ItemDetector.iou(screen, sameScreen), 0.7)
        let person = Self.box(12)
        let samePerson = person.offsetBy(dx: 0.01, dy: 0)
        let merged = ItemDetector.routedBoxes(
            yolo11: [.init(id: "tv", conf: 0.60, box: screen, src: .yolo),
                     .init(id: "person", conf: 0.90, box: person, src: .yolo),
                     .init(id: "person", conf: 0.80, box: samePerson, src: .yolo)],
            everyday: [.init(id: "computer_monitor", conf: 0.80, box: sameScreen, src: .yolo)],
            open: [Self.item("wallet", 0.70, 13, .open),
                   .init(id: "wallet", conf: 0.50, box: Self.box(13).offsetBy(dx: 0.01, dy: 0), src: .open)],
            routing: Self.routing, yoloIDs: Self.yoloIDs
        )
        XCTAssertEqual(merged.map(\.id), ["person", "person", "computer_monitor", "wallet"],
                       "Everyday's monitor beats YOLO11's tv on one screen; one model's own two boxes stay; YOLOE twice is once")
        XCTAssertEqual(merged.map(\.conf), [0.90, 0.80, 0.80, 0.70])
    }

    func testARoutedYOLOEClassStillRenamesTheSameObjectsBox() {
        let phone = CGRect(x: 0.30, y: 0.40, width: 0.20, height: 0.30)
        let wallet = CGRect(x: 0.33, y: 0.44, width: 0.20, height: 0.30) // IoU ≈ 0.6
        let weak = ItemDetector.routedBoxes(
            yolo11: [.init(id: "cell_phone", conf: 0.83, box: phone, src: .yolo)], everyday: [],
            open: [.init(id: "wallet", conf: 0.35, box: wallet, src: .open)], routing: Self.routing, yoloIDs: Self.yoloIDs
        )
        XCTAssertEqual(weak.map(\.id), ["wallet"], "YOLOE's wallet (>= 0.3) beats YOLO11's wrong cell phone, as on 12-01")
        XCTAssertEqual(weak.first?.box, phone, "on YOLO11's box")
        XCTAssertEqual(weak.first?.src, .open)
        let alone = ItemDetector.routedBoxes(
            yolo11: [.init(id: "person", conf: 0.9, box: CGRect(x: 0.7, y: 0.1, width: 0.2, height: 0.8), src: .yolo)],
            everyday: [], open: [.init(id: "wallet", conf: 0.45, box: wallet, src: .open)],
            routing: Self.routing, yoloIDs: Self.yoloIDs
        )
        XCTAssertEqual(alone.map(\.id), ["person", "wallet"], "a wallet on its own needs 0.4")
        let tooWeakAlone = ItemDetector.routedBoxes(
            yolo11: [], everyday: [], open: [.init(id: "wallet", conf: 0.35, box: wallet, src: .open)],
            routing: Self.routing, yoloIDs: Self.yoloIDs
        )
        XCTAssertEqual(tooWeakAlone.map(\.id), [])
    }

    // MARK: Fallbacks

    func testWithoutEverydaysBoxesItIsThePhoneBeforeEveryday() {
        let phone = CGRect(x: 0.30, y: 0.40, width: 0.20, height: 0.30)
        let wallet = CGRect(x: 0.33, y: 0.44, width: 0.20, height: 0.30)
        let yolo = [DetectionPacket.Item(id: "cell_phone", conf: 0.83, box: phone, src: .yolo),
                    Self.item("chair", 0.70, 0), Self.item("person", 0.60, 12)]
        let open = [DetectionPacket.Item(id: "wallet", conf: 0.35, box: wallet, src: .open), Self.item("chair", 0.90, 1, .open),
                    Self.item("handrail", 0.50, 13, .open), Self.item("door", 0.45, 14, .open)]
        for routing in [Self.routing, nil] {
            let merged = ItemDetector.routedBoxes(yolo11: yolo, everyday: nil, open: open, routing: routing, yoloIDs: Self.yoloIDs)
            XCTAssertEqual(merged, ItemDetector.mergedOpen(main: yolo, open: open, mainIDs: Self.yoloIDs))
            XCTAssertEqual(merged.map(\.id), ["chair", "person", "handrail", "door", "wallet"])
            XCTAssertEqual(merged.last?.box, phone, "YOLOE's wallet on YOLO11's phone box, as before Everyday")
        }
        XCTAssertEqual(ItemDetector.routedBoxes(yolo11: yolo, everyday: nil, open: nil, routing: Self.routing, yoloIDs: Self.yoloIDs),
                       ItemDetector.mergedOpen(main: yolo, open: [], mainIDs: Self.yoloIDs), "no slow boxes yet")
    }

    func testWithoutTheRoutingFileEveryModelKeepsItsBoxesThenTheDedupe() {
        let person = CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.6)
        let samePerson = CGRect(x: 0.11, y: 0.1, width: 0.3, height: 0.6)
        let merged = ItemDetector.routedBoxes(
            yolo11: [.init(id: "person", conf: 0.80, box: person, src: .yolo), Self.item("chair", 0.70, 3)],
            everyday: [.init(id: "person", conf: 0.90, box: samePerson, src: .yolo), Self.item("chair", 0.60, 7),
                       Self.item("door", 0.50, 11)],
            open: [Self.item("wallet", 0.45, 15, .open), Self.item("keys", 0.35, 14, .open),
                   .init(id: "chair", conf: 0.65, box: Self.box(3).offsetBy(dx: 0.01, dy: 0), src: .open)],
            routing: nil, yoloIDs: Self.yoloIDs
        )
        XCTAssertEqual(merged.map(\.id), ["person", "chair", "chair", "door", "wallet"])
        XCTAssertEqual(merged.first?.box, samePerson, "Everyday's person, the higher score of the two")
        XCTAssertEqual(merged.map(\.conf), [0.90, 0.70, 0.60, 0.50, 0.45], "YOLOE's chair on YOLO11's: dropped; keys below 0.4")
    }

    func testAClassWhoseOwnerIsMissingGoesToEveryday() {
        let noYOLOE = ItemDetector.routedBoxes(
            yolo11: [Self.item("person", 0.80, 0)], everyday: [Self.item("wallet", 0.70, 1), Self.item("person", 0.90, 2)],
            open: nil, routing: Self.routing, yoloIDs: Self.yoloIDs
        )
        XCTAssertEqual(noYOLOE.map(\.id), ["person", "wallet"])
        XCTAssertEqual(noYOLOE.map(\.conf), [0.80, 0.70], "YOLOE not in hand: Everyday's wallet; YOLO11 still owns people")

        let noYOLO11 = ItemDetector.routedBoxes(
            yolo11: nil, everyday: [Self.item("person", 0.90, 2), Self.item("wallet", 0.70, 1)],
            open: [Self.item("wallet", 0.60, 5, .open)], routing: Self.routing, yoloIDs: Self.yoloIDs
        )
        XCTAssertEqual(noYOLO11.map(\.id), ["person", "wallet"])
        XCTAssertEqual(noYOLO11.map(\.conf), [0.90, 0.60], "YOLO11 not bundled: Everyday's person; YOLOE still owns wallets")
    }

    // MARK: Slow frames and heat

    func testASkippedDetectorsBoxesAreCarriedOnlyWhileFresh() {
        let ran = Date(timeIntervalSince1970: 100)
        let boxes = ItemDetector.SlowBoxes(items: [Self.item("door", 0.6, 0)], ranAt: ran)
        XCTAssertEqual(ItemDetector.carried(boxes, to: ran.addingTimeInterval(0.75)), boxes, "fair: YOLOE skips one slow frame")
        XCTAssertNil(ItemDetector.carried(boxes, to: ran.addingTimeInterval(2)), "switched off by heat: no stale boxes")
        XCTAssertNil(ItemDetector.carried(nil, to: ran))
    }

    func testTheHeatLadderSwitchesEverydayOffFirstThenYOLOE() {
        let nominal = (1...4).map { FramePipeline.slowDetectors(heat: .nominal, slowFrame: $0) }
        XCTAssertTrue(nominal.allSatisfy { $0.open && $0.everyday }, "cool: both on every slow frame")
        let fair = (1...4).map { FramePipeline.slowDetectors(heat: .fair, slowFrame: $0) }
        XCTAssertEqual(fair.map { $0.everyday }, [false, false, false, false], "fair: Everyday off first")
        XCTAssertEqual(fair.map { $0.open }, [false, true, false, true], "YOLOE on every 2nd slow frame, as before Everyday")
        for heat in [Heat.serious, .critical] {
            let slow = FramePipeline.slowDetectors(heat: heat, slowFrame: 2)
            XCTAssertFalse(slow.open || slow.everyday, "\(heat): then YOLOE")
        }
    }

    // MARK: Helpers

    /// Non-overlapping boxes on a 4 x 4 grid.
    private static func box(_ index: Int) -> CGRect {
        CGRect(x: Double(index % 4) / 4, y: Double(index / 4) / 4, width: 0.2, height: 0.2)
    }

    private static func item(_ id: String, _ conf: Double, _ cell: Int,
                             _ src: DetectionPacket.Item.Source = .yolo) -> DetectionPacket.Item {
        DetectionPacket.Item(id: id, conf: conf, box: box(cell), src: src)
    }
}
