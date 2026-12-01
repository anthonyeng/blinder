import CoreGraphics
import ImageIO
import XCTest
@testable import Blinder

// Danger alerts to the family (Safety/): the four triggers' logic on synthetic data, the retrying
// outbox against a scripted transport, and the two endpoints against a stub server.

// MARK: - SOS and "I'm OK" in what the person said

final class DangerPhrasesTests: XCTestCase {
    func testCallsForHelpInAllThreeLanguages() {
        let calls = [
            "help", "Help me", "I need help", "Call my family", "Emergency!", "Help me, please.", "help help",
            "This is an emergency", "à l'aide", "Au secours !", "Aidez-moi", "aide-moi", "J'ai besoin d'aide",
            "ساعدني", "النجدة", "نجدة", "أحتاج مساعدة", "ساعدني من فضلك",
        ]
        for text in calls {
            XCTAssertTrue(DangerPhrases.isCallForHelp(text), text)
        }
    }

    func testQuestionsThatContainHelpWordsStillGoToClaude() {
        let questions = [
            "Can you help me read this label?", "help me find the door", "What is in front of me?",
            "Is there an emergency exit?", "Aidez-moi à trouver la porte", "Qu'est-ce qu'il y a devant moi ?",
            "ساعدني في قراءة هذا", "", "please",
        ]
        for text in questions {
            XCTAssertFalse(DangerPhrases.isCallForHelp(text), text)
        }
    }

    func testAnswersToAreYouOK() {
        // swiftlint:disable:next large_tuple
        let cases: [(String, Bool, DangerPhrases.Answer)] = [
            ("I'm OK", false, .ok), ("I'm okay", false, .ok), ("Yes, I'm fine", true, .ok), ("No, I'm fine", true, .ok),
            ("I'm OK, I don't need help", true, .ok), ("ça va", false, .ok), ("Je vais bien", true, .ok),
            ("أنا بخير", false, .ok), ("نعم", true, .ok),
            ("I'm not OK", false, .notOK), ("ça va pas", true, .notOK), ("Je ne vais pas bien", true, .notOK),
            ("لست بخير", true, .notOK), ("help", false, .notOK), ("au secours", true, .notOK),
            ("no", true, .notOK), ("Non", true, .notOK),
            ("no", false, .none), // "no, I'm fine" starts the same way: wait for the end
            ("what time is it", true, .none), ("", true, .none),
        ]
        for (text, isFinal, expected) in cases {
            XCTAssertEqual(DangerPhrases.answer(text, isFinal: isFinal), expected, text)
        }
    }

    func testTheSpokenLinesNeverSaySafeAndAreTranslated() throws {
        guard let folder = TestSupport.iosAppFolder else { throw XCTSkip("Sources are not readable on this device") }
        let filter = try TestSupport.safetyFilter()
        let url = folder.appending(path: "Blinder/Resources/Localizable.xcstrings")
        let strings = try XCTUnwrap((JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])?["strings"]
            as? [String: [String: Any]])
        let spoken = [
            "Alerting your family.", "Your family has been alerted. Say I'm OK to cancel.",
            "Are you OK? Say I'm OK, or tap the screen.", "Good. Your family was not alerted.",
            "Still trying to reach your family.", "Alert cancelled. Your family will see that you are OK.",
            "Your family could not be alerted. Check the internet connection, or call someone for help.",
            "%@ very close, %@.", "ahead", "on your left", "on your right", "Stairs ahead.", "Alert cancelled.",
            "Blinder will now ask to use your location. It is sent to your family only if you may need help.",
            "I could not cancel the alert. Please call your family to tell them you are OK.",
            "Your family has been alerted.",
        ]
        for key in spoken {
            let localizations = try XCTUnwrap(strings[key]?["localizations"] as? [String: [String: [String: String]]], key)
            for text in [key, localizations["fr"]?["stringUnit"]?["value"] ?? "", localizations["ar"]?["stringUnit"]?["value"] ?? ""] {
                XCTAssertFalse(text.isEmpty, key)
                XCTAssertEqual(filter.filter(text).hits, 0, "the safety filter would drop: \(text)")
            }
        }
        XCTAssertEqual(L10n.string("\("Voiture") very close, \(L10n.string("on your left", .french)).", .french),
                       "Voiture très proche, à votre gauche.")
    }
}

// MARK: - Fall and not moving (synthetic CoreMotion traces, 50 readings per second)

final class FallDetectorTests: XCTestCase {
    /// A stretch of readings: `user` and `total` in g (or functions of the time within it).
    private struct Segment {
        var seconds: Double
        var user: (Double) -> Double
        var total: (Double) -> Double
        var rotation: (Double) -> Double = { _ in 0.02 }

        static func still(_ seconds: Double, jitter: Double = 0.01) -> Segment {
            Segment(seconds: seconds, user: { t in jitter * (1 + sin(t * 37)) / 2 }, total: { _ in 1 })
        }

        static func freeFall(_ seconds: Double) -> Segment {
            Segment(seconds: seconds, user: { _ in 0.97 }, total: { _ in 0.05 })
        }

        static func impact(_ g: Double) -> Segment {
            Segment(seconds: 0.06, user: { _ in g }, total: { _ in g + 0.4 }, rotation: { _ in 4 })
        }

        static func bounce(_ seconds: Double = 0.5) -> Segment {
            Segment(seconds: seconds, user: { t in 1.2 * abs(sin(t * 20)) }, total: { t in 1 + abs(sin(t * 20)) },
                    rotation: { _ in 3 })
        }

        /// Walking: about 2 steps per second, peaks of `peak` g, never a free fall.
        static func walking(_ seconds: Double, peak: Double = 1.2) -> Segment {
            Segment(seconds: seconds, user: { t in 0.15 + (peak - 0.15) * abs(sin(t * .pi * 2)) },
                    total: { t in 1 + 0.6 * sin(t * .pi * 4) }, rotation: { _ in 0.8 })
        }
    }

    private func samples(_ segments: [Segment], rate: Double = 50) -> [MotionSample] {
        var t = 100.0
        var result: [MotionSample] = []
        for segment in segments {
            let count = max(1, Int((segment.seconds * rate).rounded()))
            for index in 0..<count {
                let local = Double(index) / rate
                result.append(MotionSample(t: t, userG: segment.user(local), totalG: segment.total(local),
                                           rotation: segment.rotation(local)))
                t += 1 / rate
            }
        }
        return result
    }

    private func falls(_ segments: [Segment]) -> [(at: Double, event: FallEvent)] {
        var detector = FallDetector()
        return samples(segments).compactMap { sample in detector.add(sample).map { (sample.t, $0) } }
    }

    func testAPhoneDroppedToTheFloorThatStaysThereIsAFall() throws {
        let found = falls([.still(2), .freeFall(0.45), .impact(4.2), .bounce(), .still(15)])
        XCTAssertEqual(found.count, 1)
        let fall = try XCTUnwrap(found.first)
        XCTAssertEqual(fall.event, FallEvent(impactG: 4.2, stillSeconds: 10))
        // Impact at 102.45 s: asked about 11 s later (1 s of bounces + 10 s still).
        XCTAssertEqual(fall.at, 102.45 + 11, accuracy: 0.1)
    }

    func testAFallWithThePhoneInAPocketHasNoCleanFreeFallButAHardImpact() {
        let falling = Segment(seconds: 0.4, user: { _ in 0.5 }, total: { _ in 0.55 })
        let breathing = Segment(seconds: 14, user: { t in 0.03 + (Int(t * 50) % 200 < 8 ? 0.12 : 0) }, total: { _ in 1 })
        XCTAssertEqual(falls([.walking(3), falling, .impact(4.5), .bounce(), breathing]).count, 1)
    }

    func testWalkingAndRunningAreNotFalls() {
        XCTAssertTrue(falls([.walking(60)]).isEmpty)
        XCTAssertTrue(falls([.walking(30, peak: 3.2)]).isEmpty, "running: hard peaks, but never still afterwards")
    }

    func testSittingDownIsNotAFall() {
        let lowering = Segment(seconds: 0.4, user: { _ in 0.4 }, total: { _ in 0.6 })
        XCTAssertTrue(falls([.walking(3), lowering, .impact(2.4), .still(20)]).isEmpty)
        XCTAssertTrue(falls([.walking(3), lowering, .impact(3.0), .still(20)]).isEmpty, "sitting down hard")
    }

    func testPuttingThePhoneOnATableIsNotAFall() {
        let putDown = Segment(seconds: 1, user: { t in 0.3 + 0.3 * sin(t * 6) }, total: { _ in 1.1 })
        XCTAssertTrue(falls([.walking(2), putDown, .impact(0.9), .still(30, jitter: 0.004)]).isEmpty)
        // Dropped from a few centimetres (0.1 s of free fall): too short to count.
        XCTAssertTrue(falls([.still(2), .freeFall(0.1), .impact(3.0), .still(30)]).isEmpty)
    }

    func testFallingAndGettingStraightUpIsNotAnAlert() {
        XCTAssertTrue(falls([.still(1), .freeFall(0.5), .impact(5), .bounce(), .still(3), .walking(20)]).isEmpty)
    }

    func testNotMovingFor15MinutesWhileTheCameraRuns() {
        var detector = StillnessDetector()
        var fired: [(t: Double, minutes: Double)] = []
        // 10 readings per second is enough here: 20 minutes of a phone lying still.
        for step in 0...(20 * 60 * 10) {
            let t = Double(step) / 10
            if let minutes = detector.add(MotionSample(t: t, userG: 0.01, totalG: 1, rotation: 0.01)) {
                fired.append((t, minutes))
            }
        }
        XCTAssertEqual(fired.count, 1, "asked once, not every reading after")
        XCTAssertEqual(fired.first?.t ?? 0, 15 * 60, accuracy: 0.2)
        XCTAssertEqual(fired.first?.minutes, 15)
    }

    func testAnyStepOrTurnRestartsTheCount() {
        var detector = StillnessDetector()
        var fired = 0
        for step in 0...(40 * 60 * 10) {
            let t = Double(step) / 10
            let moving = step % (10 * 60 * 10) == 0 // a step every 10 minutes
            if detector.add(MotionSample(t: t, userG: moving ? 0.4 : 0.01, totalG: 1, rotation: moving ? 1 : 0.01)) != nil {
                fired += 1
            }
        }
        XCTAssertEqual(fired, 0)
    }
}

// MARK: - Camera danger (synthetic detection sequences, 5 per second)

final class CameraDangerPolicyTests: XCTestCase {
    private func vehicle(_ id: String = "car", area: Double, midX: Double = 0.5, conf: Double = 0.8) -> DetectionPacket.Item {
        let side = area.squareRoot()
        let box = CGRect(x: midX - side / 2, y: 0.55 - side / 2, width: side, height: side)
        return DetectionPacket.Item(id: id, conf: conf, box: box, src: .yolo)
    }

    private func stairs(midX: Double = 0.5, midY: Double = 0.72, area: Double = 0.2) -> DetectionPacket.Item {
        let side = area.squareRoot()
        return DetectionPacket.Item(id: "stairs", conf: 0.7, box: CGRect(x: midX - side / 2, y: midY - side / 2, width: side, height: side), src: .yolo)
    }

    /// Feeds one frame list per 0.2 s from `start`; returns the events with their times.
    private func run(_ policy: inout CameraDangerPolicy, _ frames: [[DetectionPacket.Item]], start: Double = 0)
        -> [(t: Double, event: CameraDangerPolicy.Event)] {
        var events: [(Double, CameraDangerPolicy.Event)] = []
        for (index, items) in frames.enumerated() {
            let t = start + Double(index) * 0.2
            events += policy.update(items: items, at: t).map { (t, $0) }
        }
        return events
    }

    private func warnings(_ events: [(t: Double, event: CameraDangerPolicy.Event)]) -> [CameraDangerPolicy.VehicleWarning] {
        events.compactMap { if case let .vehicle(warning) = $0.event { warning } else { nil } }
    }

    func testACarGrowingFastAheadWarnsThePersonOnce() throws {
        var policy = CameraDangerPolicy()
        let events = run(&policy, [0.10, 0.15, 0.20, 0.27, 0.35, 0.42].map { [vehicle(area: $0)] })
        let found = warnings(events)
        XCTAssertEqual(found.count, 1, "the 4 s cooldown keeps it to one warning")
        let warning = try XCTUnwrap(found.first)
        XCTAssertEqual(warning.object, "car")
        XCTAssertEqual(warning.direction, .ahead)
        XCTAssertTrue(warning.warnPerson)
        XCTAssertFalse(warning.alertFamily, "one approach under 50 % of the frame: the person only")
        XCTAssertEqual(warning.area, 0.27, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(warning.grew, 1.5)
        XCTAssertEqual(events.first?.t ?? -1, 0.6, accuracy: 0.001)
    }

    func testDirectionsFollowTheBox() {
        var left = CameraDangerPolicy()
        XCTAssertEqual(warnings(run(&left, [0.12, 0.3].map { [vehicle("bus", area: $0, midX: 0.2)] })).first?.direction, .left)
        var right = CameraDangerPolicy()
        XCTAssertEqual(warnings(run(&right, [0.12, 0.3].map { [vehicle("truck", area: $0, midX: 0.8)] })).first?.direction, .right)
    }

    func testAParkedCarThatDoesNotGrowIsNotADanger() {
        var policy = CameraDangerPolicy()
        XCTAssertTrue(run(&policy, Array(repeating: [vehicle(area: 0.4)], count: 30)).isEmpty)
    }

    func testSlowGrowthOrASmallBoxIsNotADanger() {
        var slow = CameraDangerPolicy()
        // 0.25 → 0.33 over 2 s: never 1.5× within a second.
        XCTAssertTrue(run(&slow, (0..<10).map { [vehicle(area: 0.25 + Double($0) * 0.009)] }).isEmpty)
        var small = CameraDangerPolicy()
        XCTAssertTrue(run(&small, [0.02, 0.05, 0.1, 0.2].map { [vehicle(area: $0)] }).isEmpty, "under 25 % of the frame")
    }

    func testAHalfFrameVehicleComingAtThePersonAlsoAlertsTheFamily() throws {
        // 0.2 → 0.3 is already an approach (the person is warned); at 0.55 the family is alerted too,
        // while the person's 4 s cooldown keeps them from hearing it twice.
        var policy = CameraDangerPolicy()
        let found = warnings(run(&policy, [0.2, 0.3, 0.55].map { [vehicle("motorcycle", area: $0)] }))
        XCTAssertEqual(found.map(\.warnPerson), [true, false])
        XCTAssertEqual(found.map(\.alertFamily), [false, true])
        XCTAssertEqual(found.last?.object, "motorcycle")
        // Out of nowhere to half the frame in one step: both at once.
        var sudden = CameraDangerPolicy()
        let warning = try XCTUnwrap(warnings(run(&sudden, [0.1, 0.55].map { [vehicle(area: $0)] })).first)
        XCTAssertTrue(warning.warnPerson)
        XCTAssertTrue(warning.alertFamily)
    }

    func testTwoApproachesWithin10SecondsAlertTheFamily() {
        var policy = CameraDangerPolicy()
        let approach = [0.1, 0.3, 0.35].map { [vehicle(area: $0)] }
        let gap = Array(repeating: [DetectionPacket.Item](), count: 25) // 5 s with no vehicle
        let found = warnings(run(&policy, approach + gap + approach))
        XCTAssertEqual(found.map(\.alertFamily), [false, true])
        XCTAssertEqual(found.map(\.warnPerson), [true, true])
    }

    func testTwoApproaches15SecondsApartOnlyWarnThePerson() {
        var policy = CameraDangerPolicy()
        let approach = [0.1, 0.3, 0.35].map { [vehicle(area: $0)] }
        let gap = Array(repeating: [DetectionPacket.Item](), count: 75) // 15 s
        let found = warnings(run(&policy, approach + gap + approach))
        XCTAssertEqual(found.map(\.alertFamily), [false, false])
    }

    func testPeopleAndOtherBoxesAreIgnored() {
        var policy = CameraDangerPolicy()
        let frames = [0.1, 0.3, 0.6].map { area in
            [DetectionPacket.Item(id: "person", conf: 0.9, box: CGRect(x: 0, y: 0, width: area.squareRoot(), height: area.squareRoot()), src: .yolo)]
        }
        XCTAssertTrue(run(&policy, frames).isEmpty)
        XCTAssertTrue(CameraDangerPolicy.vehicleIDs.union([CameraDangerPolicy.stairsID]).isSubset(of: Set(Vocabulary.bundled.items.map(\.id))))
    }

    func testStairsAheadWarnTheCooldownAndNeverTheFamily() {
        var policy = CameraDangerPolicy()
        var events = run(&policy, Array(repeating: [stairs()], count: 25)) // 5 s of stairs
        XCTAssertEqual(events.map(\.event), [.stairs], "once, on the second sighting")
        XCTAssertEqual(events.first?.t ?? -1, 0.2, accuracy: 0.001)
        events = run(&policy, [[stairs()], [stairs()]], start: 16)
        XCTAssertEqual(events.map(\.event), [.stairs], "again after the 15 s cooldown")
        // The policy has no way to alert the family for stairs: `.stairs` carries no family flag.
    }

    func testStairsOffToTheSideOrHighOrSmallAreNotAhead() {
        for item in [stairs(midX: 0.1), stairs(midY: 0.3), stairs(area: 0.05)] {
            var policy = CameraDangerPolicy()
            XCTAssertTrue(run(&policy, Array(repeating: [item], count: 10)).isEmpty)
        }
    }
}

// MARK: - Sending with retries

/// A transport that answers from a script; records what it was sent.
private final class ScriptedTransport: DangerAlertTransport, @unchecked Sendable {
    enum Step {
        case ok(String)
        case fail(any Error)
    }

    private let lock = NSLock()
    private var steps: [Step]
    private(set) var sent: [DangerAlertRequest] = []
    private(set) var cancelled: [String] = []

    init(_ steps: [Step]) {
        self.steps = steps
    }

    private func next() throws -> String {
        let step = lock.withLock { steps.isEmpty ? Step.fail(URLError(.notConnectedToInternet)) : steps.removeFirst() }
        switch step {
        case let .ok(id): return id
        case let .fail(error): throw error
        }
    }

    func sendDangerAlert(_ alert: DangerAlertRequest) async throws -> DangerAlertResponse {
        lock.withLock { sent.append(alert) }
        return DangerAlertResponse(id: try next(), status: "open", createdAt: nil)
    }

    func cancelDangerAlert(id: String) async throws -> DangerAlertCancelResponse {
        lock.withLock { cancelled.append(id) }
        return DangerAlertCancelResponse(id: try next(), status: "cancelled")
    }
}

@MainActor
final class DangerAlertOutboxTests: XCTestCase {
    private var clock = 0.0
    private var slept: [Double] = []

    private func outbox(_ transport: ScriptedTransport?, onSleep: @escaping () -> Void = {}) -> DangerAlertOutbox {
        clock = 0
        slept = []
        return DangerAlertOutbox(
            transport: { transport },
            sleep: { [weak self] seconds in
                self?.slept.append(seconds)
                self?.clock += seconds
                onSleep()
            },
            now: { [weak self] in self?.clock ?? 0 }
        )
    }

    private let alert = DangerAlertRequest(kind: .fall, trigger: "no_answer", details: ["impact_g": .number(3.1)],
                                           snapshotJpeg: "abc", latitude: 33.9, longitude: 35.5, accuracyM: 12)

    func testAWifiBlipIsRetriedUntilItGetsThrough() async {
        let transport = ScriptedTransport([.fail(URLError(.notConnectedToInternet)), .fail(URLError(.timedOut)),
                                           .fail(APIError.http(status: 503, detail: "busy")), .ok("a1")])
        let outbox = outbox(transport)
        var told = 0
        let result = await outbox.send(alert) { told += 1 }
        XCTAssertEqual(result, .sent(id: "a1"))
        XCTAssertEqual(transport.sent.count, 4)
        XCTAssertEqual(slept, [1, 2, 4], "backoff")
        XCTAssertEqual(told, 1, "the person is told once that it is still being tried")
        XCTAssertEqual(transport.sent.last, alert, "the same alert every time")
    }

    func testItGivesUpAfterFiveMinutes() async {
        let transport = ScriptedTransport([])
        let outbox = outbox(transport)
        let result = await outbox.send(alert)
        XCTAssertEqual(result, .failed)
        XCTAssertLessThanOrEqual(slept.reduce(0, +), 300)
        XCTAssertGreaterThan(slept.reduce(0, +), 280)
        XCTAssertEqual(slept.prefix(6), [1, 2, 4, 8, 15, 15])
    }

    func testARefusedTokenIsNotRetried() async {
        let transport = ScriptedTransport([.fail(APIError.http(status: 401, detail: "bad token")), .ok("never")])
        let result = await outbox(transport).send(alert)
        XCTAssertEqual(result, .failed)
        XCTAssertEqual(transport.sent.count, 1)
    }

    func testARefusedSnapshotIsDroppedNotTheAlert() async {
        let transport = ScriptedTransport([.fail(APIError.http(status: 413, detail: "too large")), .ok("a2")])
        let result = await outbox(transport).send(alert)
        XCTAssertEqual(result, .sent(id: "a2"))
        XCTAssertEqual(transport.sent.map { $0.snapshotJpeg }, ["abc", nil])
        XCTAssertEqual(transport.sent.last?.latitude, 33.9)
    }

    func testSignedOutFailsAtOnce() async {
        let result = await outbox(nil).send(alert)
        XCTAssertEqual(result, .failed)
    }

    func testImOKWhileRetryingDropsTheAlert() async {
        let transport = ScriptedTransport([])
        var outboxRef: DangerAlertOutbox?
        let outbox = outbox(transport) { outboxRef?.cancelPending() }
        outboxRef = outbox
        let result = await outbox.send(alert)
        XCTAssertEqual(result, .cancelled)
        XCTAssertEqual(transport.sent.count, 1)
    }

    func testACancelIsRetriedToo() async {
        let transport = ScriptedTransport([.fail(URLError(.networkConnectionLost)), .ok("a1")])
        let confirmed = await outbox(transport).cancel(id: "a1")
        XCTAssertTrue(confirmed)
        XCTAssertEqual(transport.cancelled, ["a1", "a1"])
    }
}

// MARK: - The endpoints and the snapshot

final class DangerAlertAPITests: XCTestCase {
    override func setUp() {
        super.setUp()
        StubProtocol.responses = []
        StubProtocol.lastRequest = nil
    }

    func testAnAlertIsPostedWithTheDeviceTokenInTheServersShape() async throws {
        StubProtocol.responses = [
            .success(status: 201, body: Data(#"{"id":"7f3c","status":"open","created_at":"2026-12-01T18:00:00Z"}"#.utf8), chunkSize: 1024),
        ]
        let client = AccountFixtures.client(token: "blt_phone")
        let alert = DangerAlertRequest(kind: .cameraDanger, trigger: "vehicle_approaching",
                                       details: ["object": .text("car"), "area": .number(0.31), "grew": .number(1.8)],
                                       snapshotJpeg: "/9j/AA==", latitude: 33.89, longitude: 35.5, accuracyM: 8)
        let response = try await client.sendDangerAlert(alert)
        XCTAssertEqual(response, DangerAlertResponse(id: "7f3c", status: "open", createdAt: "2026-12-01T18:00:00Z"))

        let request = try XCTUnwrap(StubProtocol.lastRequest)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/danger-alerts")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer blt_phone")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: AccountFixtures.body(request)) as? [String: Any])
        XCTAssertEqual(json["kind"] as? String, "camera_danger")
        XCTAssertEqual(json["trigger"] as? String, "vehicle_approaching")
        XCTAssertEqual(json["snapshot_jpeg"] as? String, "/9j/AA==")
        XCTAssertEqual(json["accuracy_m"] as? Double, 8)
        XCTAssertEqual(json["latitude"] as? Double, 33.89)
        let details = try XCTUnwrap(json["details"] as? [String: Any])
        XCTAssertEqual(details["object"] as? String, "car")
        XCTAssertEqual(details["grew"] as? Double, 1.8)
    }

    func testOptionalFieldsAreLeftOutAndADuplicateIsFine() async throws {
        StubProtocol.responses = [.success(status: 200, body: Data(#"{"id":"7f3c","status":"open"}"#.utf8), chunkSize: 1024)]
        let response = try await AccountFixtures.client(token: "t").sendDangerAlert(DangerAlertRequest(kind: .sos, trigger: "voice"))
        XCTAssertEqual(response.id, "7f3c")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: AccountFixtures.body(XCTUnwrap(StubProtocol.lastRequest))) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["kind", "trigger"])
    }

    func testCancelPostsToTheAlertsCancelRoute() async throws {
        StubProtocol.responses = [.success(status: 200, body: Data(#"{"id":"7f3c","status":"cancelled"}"#.utf8), chunkSize: 1024)]
        let response = try await AccountFixtures.client(token: "t").cancelDangerAlert(id: "7f3c")
        XCTAssertEqual(response.status, "cancelled")
        XCTAssertEqual(StubProtocol.lastRequest?.url?.path, "/api/danger-alerts/7f3c/cancel")
        XCTAssertEqual(StubProtocol.lastRequest?.httpMethod, "POST")
    }

    func testServerErrorsAreRetriedButClientErrorsAreNot() {
        XCTAssertTrue(DangerAlertOutbox.isRetryable(URLError(.notConnectedToInternet)))
        XCTAssertTrue(DangerAlertOutbox.isRetryable(APIError.http(status: 502, detail: "")))
        XCTAssertTrue(DangerAlertOutbox.isRetryable(APIError.http(status: 429, detail: "")))
        XCTAssertFalse(DangerAlertOutbox.isRetryable(APIError.http(status: 401, detail: "")))
        XCTAssertFalse(DangerAlertOutbox.isRetryable(APIError.http(status: 422, detail: "")))
        XCTAssertFalse(DangerAlertOutbox.isRetryable(APIError.signedOut))
    }

    func testTheSnapshotIs720PixelsTallAndSmall() throws {
        let width = 1080, height = 1920
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for row in 0..<16 { // a busy picture, so the JPEG is not trivially small
            context.setFillColor(CGColor(red: Double(row % 4) / 3, green: Double(row % 3) / 2, blue: Double(row % 2), alpha: 1))
            context.fill(CGRect(x: 0, y: row * 120, width: width, height: 120))
        }
        let image = try XCTUnwrap(context.makeImage())
        let base64 = try XCTUnwrap(AlertSnapshot.base64JPEG(from: image))
        let jpeg = try XCTUnwrap(Data(base64Encoded: base64))
        XCTAssertLessThan(base64.utf8.count, 600 * 1024)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(properties[kCGImagePropertyPixelHeight] as? Int, 720)
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, 405)
    }
}
