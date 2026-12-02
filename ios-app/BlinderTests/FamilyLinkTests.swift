import Network
import UIKit
import XCTest
@testable import Blinder

// The family panel's phone side (Family/): the status payload and when it is sent, location batching
// and its thresholds, the /api/device/* calls against a stub server, and the remote switches.
// Messages and replies are in FamilyMessageTests.swift.

/// A transport that records every call and answers from a script (nil = success).
final class FakeFamilyTransport: FamilyTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _statuses: [DeviceStatus] = []
    private var _locations: [[LocationPoint]] = []
    private var _spoken: [String] = []
    private var _replies: [FamilyReplyRequest] = []
    private var _errors: [(any Error)?] = []
    var messages: [FamilyMessage] = []
    var features: [String: Bool] = [:]

    var statuses: [DeviceStatus] { lock.withLock { _statuses } }
    var locations: [[LocationPoint]] { lock.withLock { _locations } }
    var spoken: [String] { lock.withLock { _spoken } }
    var replies: [FamilyReplyRequest] { lock.withLock { _replies } }

    /// The next calls fail with these, in order (nil = that call works).
    func failNext(_ errors: [(any Error)?]) {
        lock.withLock { _errors = errors }
    }

    private func nextError() throws {
        let error = lock.withLock { _errors.isEmpty ? nil : _errors.removeFirst() }
        if let error { throw error }
    }

    func sendDeviceStatus(_ status: DeviceStatus) async throws {
        lock.withLock { _statuses.append(status) }
        try nextError()
    }

    func sendLocations(_ points: [LocationPoint]) async throws {
        lock.withLock { _locations.append(points) }
        try nextError()
    }

    func familyMessages() async throws -> [FamilyMessage] {
        try nextError()
        return messages
    }

    func markMessageSpoken(id: String) async throws {
        lock.withLock { _spoken.append(id) }
        try nextError()
    }

    func replyToFamily(_ reply: FamilyReplyRequest) async throws -> FamilyReplyResponse {
        lock.withLock { _replies.append(reply) }
        try nextError()
        return FamilyReplyResponse(id: "r\(replies.count)")
    }

    func deviceFeatures() async throws -> [String: Bool] {
        try nextError()
        return features
    }
}

// MARK: - Status

final class DeviceStatusTests: XCTestCase {
    private func status(battery: Double? = 0.62, camera: Bool = true, streaming: Bool = true) -> DeviceStatus {
        DeviceStatus(batteryLevel: battery, batteryState: .unplugged, cameraOn: camera, streaming: streaming,
                     thermal: .nominal, network: .wifi, appVersion: "1.4 (27)")
    }

    func testThePayloadIsTheContractsShape() throws {
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder.api.encode(status())) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["battery_level", "battery_state", "camera_on", "streaming", "thermal", "network",
                                        "app_version"])
        XCTAssertEqual(json["battery_level"] as? Double, 0.62)
        XCTAssertEqual(json["battery_state"] as? String, "unplugged")
        XCTAssertEqual(json["camera_on"] as? Bool, true)
        XCTAssertEqual(json["streaming"] as? Bool, true)
        XCTAssertEqual(json["thermal"] as? String, "nominal")
        XCTAssertEqual(json["network"] as? String, "wifi")
        XCTAssertEqual(json["app_version"] as? String, "1.4 (27)")
    }

    func testAnUnknownBatteryIsSentAsNull() throws {
        let data = try JSONEncoder.api.encode(DeviceStatus(batteryLevel: nil, batteryState: .unknown, cameraOn: false,
                                                           streaming: false, thermal: .critical, network: .none,
                                                           appVersion: "1.0 (1)"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertTrue(json["battery_level"] is NSNull, "null, not left out")
        XCTAssertEqual(json["battery_state"] as? String, "unknown")
        XCTAssertEqual(json["network"] as? String, "none")
        XCTAssertEqual(json["thermal"] as? String, "critical")
    }

    func testDeviceReadingsBecomeTheContractsValues() {
        XCTAssertNil(DeviceStatusReporter.batteryLevel(-1), "the simulator: unknown")
        XCTAssertEqual(DeviceStatusReporter.batteryLevel(0.6249), 0.62)
        XCTAssertEqual(DeviceStatusReporter.batteryLevel(1), 1)
        XCTAssertEqual(DeviceStatusReporter.batteryState(.charging), .charging)
        XCTAssertEqual(DeviceStatusReporter.batteryState(.full), .full)
        XCTAssertEqual(DeviceStatusReporter.batteryState(.unplugged), .unplugged)
        XCTAssertEqual(DeviceStatusReporter.batteryState(.unknown), .unknown)
        XCTAssertEqual(DeviceStatusReporter.thermal(.nominal), .nominal)
        XCTAssertEqual(DeviceStatusReporter.thermal(.fair), .fair)
        XCTAssertEqual(DeviceStatusReporter.thermal(.serious), .serious)
        XCTAssertEqual(DeviceStatusReporter.thermal(.critical), .critical)
        XCTAssertEqual(DeviceStatusReporter.appVersion(["CFBundleShortVersionString": "1.4", "CFBundleVersion": "27"]), "1.4 (27)")
        XCTAssertEqual(DeviceStatusReporter.appVersion(nil), "? (?)")
    }

    func testTheNetworkKind() {
        func kind(_ satisfied: Bool, uses: [NWInterface.InterfaceType], available: [NWInterface.InterfaceType]) -> DeviceStatus.Network {
            DeviceStatusReporter.network(satisfied: satisfied, uses: { uses.contains($0) }, available: available)
        }
        XCTAssertEqual(kind(false, uses: [.wifi], available: [.wifi]), .none)
        XCTAssertEqual(kind(true, uses: [.wifi], available: [.wifi, .cellular]), .wifi)
        XCTAssertEqual(kind(true, uses: [.cellular], available: [.cellular]), .cellular)
        XCTAssertEqual(kind(true, uses: [.wiredEthernet], available: [.wiredEthernet]), .wired)
        XCTAssertEqual(kind(true, uses: [.other], available: [.other, .cellular]), .cellular, "behind a VPN")
        XCTAssertEqual(kind(true, uses: [.loopback], available: [.loopback]), .wifi)
    }

    @MainActor
    func testCameraAndLiveVideoComeFromTheStreamState() {
        func flags(_ state: StreamController.State) -> [Bool] {
            let camera = DeviceStatusReporter.camera(state)
            return [camera.cameraOn, camera.streaming]
        }
        XCTAssertEqual(flags(.running(.liveKit(room: "r"))), [true, true])
        XCTAssertEqual(flags(.running(.httpUpload)), [true, false], "lite mode: no live video")
        XCTAssertEqual(flags(.starting), [false, false])
        XCTAssertEqual(flags(.stopped), [false, false])
        XCTAssertEqual(flags(.failed("no camera")), [false, false])
    }

    func testWhatIsSentAtOnce() {
        let base = status(battery: 0.5)
        XCTAssertTrue(DeviceStatusReporter.needsImmediateSend(last: nil, now: base), "nothing sent yet")
        XCTAssertFalse(DeviceStatusReporter.needsImmediateSend(last: base, now: status(battery: 0.49)))
        XCTAssertTrue(DeviceStatusReporter.needsImmediateSend(last: base, now: status(battery: 0.5, camera: false)))
        XCTAssertTrue(DeviceStatusReporter.needsImmediateSend(last: base, now: status(battery: 0.5, streaming: false)))
        // Battery crossing 20 % and 10 %, both ways.
        XCTAssertTrue(DeviceStatusReporter.needsImmediateSend(last: status(battery: 0.21), now: status(battery: 0.19)))
        XCTAssertFalse(DeviceStatusReporter.needsImmediateSend(last: status(battery: 0.20), now: status(battery: 0.21)))
        XCTAssertFalse(DeviceStatusReporter.needsImmediateSend(last: status(battery: 0.19), now: status(battery: 0.12)))
        XCTAssertTrue(DeviceStatusReporter.needsImmediateSend(last: status(battery: 0.11), now: status(battery: 0.09)))
        XCTAssertTrue(DeviceStatusReporter.needsImmediateSend(last: status(battery: 0.09), now: status(battery: 0.25)),
                      "charged back up")
        XCTAssertEqual(DeviceStatusReporter.batteryBand(0.2), 2)
        XCTAssertEqual(DeviceStatusReporter.batteryBand(0.1), 1)
        XCTAssertEqual(DeviceStatusReporter.batteryBand(0.0), 0)
        XCTAssertEqual(DeviceStatusReporter.batteryBand(nil), -1)
    }

    @MainActor
    func testEvery60SecondsAndAtOnceWhenTheCameraChanges() async {
        let transport = FakeFamilyTransport()
        var clock = 0.0
        var current = status()
        let reporter = DeviceStatusReporter(current: { current }, transport: { transport }, now: { clock })
        await reporter.check()
        XCTAssertEqual(transport.statuses.count, 1, "at once at the start")
        clock = 10
        await reporter.check()
        XCTAssertEqual(transport.statuses.count, 1, "nothing changed")
        clock = 20
        current.cameraOn = false
        current.streaming = false
        await reporter.check()
        XCTAssertEqual(transport.statuses.count, 2, "the camera stopped: at once")
        XCTAssertEqual(transport.statuses.last?.cameraOn, false)
        clock = 79
        await reporter.check()
        XCTAssertEqual(transport.statuses.count, 2)
        clock = 80
        await reporter.check()
        XCTAssertEqual(transport.statuses.count, 3, "60 s after the last one")
        clock = 81
        current.batteryLevel = 0.15
        await reporter.check()
        XCTAssertEqual(transport.statuses.count, 4, "the battery went under 20 %")
    }

    @MainActor
    func testOfflineItWaits15SecondsAndA404Waits5Minutes() async {
        let transport = FakeFamilyTransport()
        var clock = 0.0
        let reporter = DeviceStatusReporter(current: { self.status() }, transport: { transport }, now: { clock })
        transport.failNext([URLError(.notConnectedToInternet)])
        await reporter.check()
        clock = 14
        await reporter.check()
        XCTAssertEqual(transport.statuses.count, 1, "no retry before 15 s")
        clock = 15
        await reporter.check()
        XCTAssertEqual(transport.statuses.count, 2)
        XCTAssertEqual(reporter.sentCount, 1)

        let older = FakeFamilyTransport()
        clock = 0
        let reporter2 = DeviceStatusReporter(current: { self.status() }, transport: { older }, now: { clock })
        older.failNext([APIError.http(status: 404, detail: "Not Found")])
        await reporter2.check()
        clock = 299
        await reporter2.check()
        XCTAssertEqual(older.statuses.count, 1, "a server without the family routes is asked again later")
        clock = 300
        await reporter2.check()
        XCTAssertEqual(older.statuses.count, 2)
    }

    @MainActor
    func testSignedOutSendsNothing() async {
        let reporter = DeviceStatusReporter(current: { self.status() }, transport: { nil }, now: { 0 })
        await reporter.check(force: true)
        XCTAssertNil(reporter.lastSent)
    }
}

// MARK: - Location

final class LocationSharingTests: XCTestCase {
    /// Degrees of latitude per metre.
    private let metre = 1 / 111_195.0
    private let beirut = (33.8938, 35.5018)

    private func point(_ north: Double, _ id: Int = 0) -> LocationPoint {
        LocationPoint(latitude: beirut.0 + north * metre, longitude: beirut.1, accuracyM: 12,
                      recordedAt: "2026-12-02T13:40:\(String(format: "%02d", id % 60)).000Z")
    }

    func testDistanceIsInMetres() {
        XCTAssertEqual(LocationThrottle.metres(from: beirut, to: (beirut.0 + 50 * metre, beirut.1)), 50, accuracy: 0.1)
        XCTAssertEqual(LocationThrottle.metres(from: (0, 0), to: (0, 1)), 111_195, accuracy: 10)
    }

    func testAFixEvery60SecondsOrAfter50MetresWhicheverFirst() {
        var throttle = LocationThrottle()
        XCTAssertTrue(throttle.isDue(at: 0))
        XCTAssertTrue(throttle.shouldRecord(latitude: beirut.0, longitude: beirut.1, at: 0), "the first one")
        XCTAssertFalse(throttle.shouldRecord(latitude: beirut.0 + 20 * metre, longitude: beirut.1, at: 30))
        XCTAssertTrue(throttle.shouldRecord(latitude: beirut.0 + 55 * metre, longitude: beirut.1, at: 40), "moved 55 m")
        XCTAssertFalse(throttle.shouldRecord(latitude: beirut.0 + 90 * metre, longitude: beirut.1, at: 70),
                       "35 m from the last one kept, 30 s later")
        XCTAssertFalse(throttle.isDue(at: 99))
        XCTAssertTrue(throttle.isDue(at: 100))
        XCTAssertTrue(throttle.shouldRecord(latitude: beirut.0 + 55 * metre, longitude: beirut.1, at: 100),
                      "standing still: one a minute")
    }

    func testTheBufferKeepsTheNewest20OldestFirst() throws {
        var buffer = LocationBatcher()
        XCTAssertNil(buffer.batch)
        for index in 0..<25 { buffer.add(point(Double(index) * 60, index)) }
        let batch = try XCTUnwrap(buffer.batch)
        XCTAssertEqual(batch.count, 20)
        XCTAssertEqual(batch.first, point(5 * 60, 5), "the 5 oldest were dropped")
        XCTAssertEqual(batch.last, point(24 * 60, 24))
    }

    func testDeliveredPointsLeaveAndNewerOnesStay() {
        var buffer = LocationBatcher()
        buffer.add(point(0, 0))
        buffer.add(point(60, 1))
        let sent = buffer.batch ?? []
        buffer.add(point(120, 2)) // arrived while sending
        buffer.delivered(sent)
        XCTAssertEqual(buffer.points, [point(120, 2)])
    }

    @MainActor
    func testOfflineFixesAreBatchedAndSentTogetherWhenTheServerIsBack() async throws {
        let transport = FakeFamilyTransport()
        var clock = 0.0
        let outbox = LocationOutbox(now: { clock })
        outbox.transport = { transport }
        let offline = URLError(.notConnectedToInternet)
        transport.failNext([offline, offline, offline, offline])
        XCTAssertTrue(outbox.offer(point(0, 0)))
        await outbox.flush()
        for step in 1...3 {
            clock = Double(step) * 60
            XCTAssertTrue(outbox.offer(point(0, step)), "one a minute while standing still")
            await outbox.flush()
        }
        XCTAssertEqual(outbox.buffer.points.count, 4, "kept while offline")
        XCTAssertEqual(transport.locations.map(\.count), [1, 2, 3, 4], "each attempt carries everything waiting")
        clock += 5
        await outbox.flush()
        XCTAssertEqual(transport.locations.count, 4, "not again within 15 s of a failure")
        clock += 10
        await outbox.flush()
        XCTAssertEqual(transport.locations.count, 5)
        XCTAssertEqual(transport.locations.last, [point(0, 0), point(0, 1), point(0, 2), point(0, 3)], "oldest first")
        XCTAssertTrue(outbox.buffer.points.isEmpty)
        XCTAssertEqual(outbox.batchesSent, 1)
    }

    @MainActor
    func testInaccurateFixesAndRefusedBatchesAreDropped() async {
        let transport = FakeFamilyTransport()
        let outbox = LocationOutbox(now: { 0 })
        outbox.transport = { transport }
        var vague = point(0)
        vague.accuracyM = 400
        XCTAssertFalse(outbox.offer(vague))
        XCTAssertTrue(outbox.offer(point(0)))
        transport.failNext([APIError.http(status: 422, detail: "bad point")])
        await outbox.flush()
        XCTAssertTrue(outbox.buffer.points.isEmpty, "a batch the server refuses would be refused again")
    }

    @MainActor
    func testTurningItOffForgetsWhatWasNotSent() {
        let outbox = LocationOutbox(now: { 0 })
        outbox.offer(point(0))
        outbox.clear()
        XCTAssertTrue(outbox.buffer.points.isEmpty)
        XCTAssertTrue(outbox.isDue)
    }

    func testTheBatchJSONIsTheContractsShape() throws {
        let data = try JSONEncoder.api.encode(LocationBatch(points: [point(0)]))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let points = try XCTUnwrap(json["points"] as? [[String: Any]])
        XCTAssertEqual(points.count, 1)
        XCTAssertEqual(Set(points[0].keys), ["latitude", "longitude", "accuracy_m", "recorded_at"])
        XCTAssertEqual(points[0]["accuracy_m"] as? Double, 12)
        XCTAssertEqual(points[0]["recorded_at"] as? String, "2026-12-02T13:40:00.000Z")
    }
}

// MARK: - The /api/device/* calls

final class FamilyAPITests: XCTestCase {
    override func setUp() {
        super.setUp()
        StubProtocol.responses = []
        StubProtocol.lastRequest = nil
    }

    private func stub(_ status: Int, _ body: String = "") {
        StubProtocol.responses = [.success(status: status, body: Data(body.utf8), chunkSize: 4096)]
    }

    private func lastJSON() throws -> [String: Any] {
        let request = try XCTUnwrap(StubProtocol.lastRequest)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: AccountFixtures.body(request)) as? [String: Any])
    }

    private func assertRequest(_ method: String, _ path: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(StubProtocol.lastRequest?.httpMethod, method, file: file, line: line)
        XCTAssertEqual(StubProtocol.lastRequest?.url?.path, path, file: file, line: line)
        XCTAssertEqual(StubProtocol.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer blt_phone", file: file, line: line)
    }

    func testStatusIsPostedWithTheDeviceToken() async throws {
        stub(204)
        try await AccountFixtures.client(token: "blt_phone").sendDeviceStatus(
            DeviceStatus(batteryLevel: 0.18, batteryState: .charging, cameraOn: true, streaming: true, thermal: .fair,
                         network: .cellular, appVersion: "1.0 (1)"))
        assertRequest("POST", "/api/device/status")
        let json = try lastJSON()
        XCTAssertEqual(json["battery_level"] as? Double, 0.18)
        XCTAssertEqual(json["network"] as? String, "cellular")
    }

    func testLocationsArePostedAsOneBatch() async throws {
        stub(204)
        let points = [LocationPoint(latitude: 33.8938, longitude: 35.5018, accuracyM: 12, recordedAt: "2026-12-02T13:40:00.000Z")]
        try await AccountFixtures.client(token: "blt_phone").sendLocations(points)
        assertRequest("POST", "/api/device/location")
        let sent = try XCTUnwrap(try lastJSON()["points"] as? [[String: Any]])
        XCTAssertEqual(sent.first?["latitude"] as? Double, 33.8938)
    }

    func testMessagesAreReadOldestFirst() async throws {
        stub(200, #"{"messages":[{"id":"m1","text":"Coming in two minutes.","from_name":"Nadia","language":"en","#
             + #""created_at":"2026-12-02T15:40:00+02:00"},{"id":"m2","text":"J'arrive","from_name":null,"language":"fr","#
             + #""created_at":"2026-12-02T15:41:00+02:00"}]}"#)
        let messages = try await AccountFixtures.client(token: "blt_phone").familyMessages()
        assertRequest("GET", "/api/device/messages")
        XCTAssertEqual(messages.map(\.id), ["m1", "m2"])
        XCTAssertEqual(messages.first?.fromName, "Nadia")
        XCTAssertNil(messages.last?.fromName)
        XCTAssertEqual(messages.last?.language, "fr")
    }

    func testSpokenIsPostedToTheMessagesOwnRoute() async throws {
        stub(204)
        try await AccountFixtures.client(token: "blt_phone").markMessageSpoken(id: "6f1c2b9e-0a3d-4c55-9a51-2b8e0f6d7a10")
        assertRequest("POST", "/api/device/messages/6f1c2b9e-0a3d-4c55-9a51-2b8e0f6d7a10/spoken")
        XCTAssertEqual(APIClient.pathSegment("a/../b"), "a%2F%2E%2E%2Fb", "an odd id stays one path segment")
    }

    func testAReplyCarriesInReplyToEvenWhenNull() async throws {
        stub(201, #"{"id":"r1"}"#)
        let client = AccountFixtures.client(token: "blt_phone")
        let response = try await client.replyToFamily(FamilyReplyRequest(text: "On my way.", language: "en", inReplyTo: "m1"))
        assertRequest("POST", "/api/device/messages/reply")
        XCTAssertEqual(response.id, "r1")
        var json = try lastJSON()
        XCTAssertEqual(json["text"] as? String, "On my way.")
        XCTAssertEqual(json["language"] as? String, "en")
        XCTAssertEqual(json["in_reply_to"] as? String, "m1")

        stub(201, #"{"id":"r2"}"#)
        _ = try await client.replyToFamily(FamilyReplyRequest(text: "Bonjour", language: "fr", inReplyTo: nil))
        json = try lastJSON()
        XCTAssertTrue(json["in_reply_to"] is NSNull, "null, not left out")
    }

    func testAReplyIsTrimmedAndCutTo500Characters() throws {
        XCTAssertNil(FamilyReplyRequest.make(text: "  \n ", language: .english, inReplyTo: nil))
        let long = try XCTUnwrap(FamilyReplyRequest.make(text: " " + String(repeating: "a", count: 600), language: .arabic,
                                                         inReplyTo: "m1"))
        XCTAssertEqual(long.text.count, 500)
        XCTAssertEqual(long.language, "ar")
    }

    func testFeaturesAreReadAsTheyAreNamed() async throws {
        stub(200, #"{"features":{"depth":false,"narration":true,"pedestrianLight":false,"photoDescribe":true}}"#)
        let features = try await AccountFixtures.client(token: "blt_phone").deviceFeatures()
        assertRequest("GET", "/api/device/features")
        XCTAssertEqual(features, ["depth": false, "narration": true, "pedestrianLight": false, "photoDescribe": true])
    }

    func testWhichFailuresAreTriedAgain() {
        XCTAssertEqual(FamilyCallFailure(URLError(.notConnectedToInternet)), .retry)
        XCTAssertEqual(FamilyCallFailure(APIError.http(status: 503, detail: "")), .retry)
        XCTAssertEqual(FamilyCallFailure(APIError.http(status: 429, detail: "")), .retry)
        XCTAssertEqual(FamilyCallFailure(APIError.http(status: 404, detail: "Not Found")), .notSupported)
        XCTAssertEqual(FamilyCallFailure(APIError.http(status: 401, detail: "")), .drop)
        XCTAssertEqual(FamilyCallFailure(APIError.http(status: 422, detail: "")), .drop)
        XCTAssertEqual(FamilyCallFailure(APIError.signedOut), .drop)
    }
}

// MARK: - Remote switches

final class RemoteSwitchTests: XCTestCase {
    private var suiteName = ""
    private var defaults = UserDefaults.standard

    override func setUp() {
        super.setUp()
        suiteName = "blinder-remote-switch-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private var switches: RemoteSwitches { RemoteSwitches(defaults: defaults) }

    func testTheContractsKeys() {
        XCTAssertEqual(FeatureKey.allCases.map(\.rawValue), [
            "soundAlerts", "objectFinder", "depth", "pointing", "documents", "colors", "light", "pedestrianLight",
            "narration", "photoDescribe", "locationSharing", "familyMessages",
        ])
        XCTAssertEqual(FeatureKey.pedestrianLight.defaultsKey, "feature.pedestrianLight")
        XCTAssertFalse(FeatureKey.locationSharing.defaultValue, "location sharing starts off")
        XCTAssertTrue(FeatureKey.familyMessages.defaultValue, "family messages start on")
    }

    func testFalseForcesTheSwitchOffAndKeepsThePersonsOwnValue() {
        defaults.set(true, forKey: "feature.depth")
        let changes = switches.apply(["depth": false, "narration": true])
        XCTAssertEqual(changes.forced, ["depth"])
        XCTAssertEqual(defaults.object(forKey: "feature.depth") as? Bool, false)
        XCTAssertEqual(defaults.object(forKey: "feature.depth.ownValue") as? Bool, true)
        XCTAssertNil(defaults.object(forKey: "feature.narration"), "true: the phone decides, nothing written")
        XCTAssertEqual(switches.forcedKeys, ["depth"])
        XCTAssertFalse(switches.isOn("depth", default: true))
        XCTAssertEqual(switches.ownValue("depth"), true)
    }

    func testTrueOrMissingGivesThePersonsValueBack() {
        defaults.set(true, forKey: "feature.depth")
        defaults.set(true, forKey: "feature.colors")
        switches.apply(["depth": false, "colors": false])
        let changes = switches.apply(["depth": true]) // colors missing
        XCTAssertEqual(changes.restored, ["depth", "colors"])
        XCTAssertEqual(defaults.object(forKey: "feature.depth") as? Bool, true)
        XCTAssertEqual(defaults.object(forKey: "feature.colors") as? Bool, true)
        XCTAssertNil(defaults.object(forKey: "feature.depth.ownValue"))
        XCTAssertTrue(switches.forcedKeys.isEmpty)
    }

    func testANeverTouchedSwitchGoesBackToNeverTouched() {
        switches.apply(["pointing": false])
        XCTAssertEqual(defaults.object(forKey: "feature.pointing") as? Bool, false)
        XCTAssertNil(defaults.object(forKey: "feature.pointing.ownValue"), "absent stays absent")
        switches.apply([:])
        XCTAssertNil(defaults.object(forKey: "feature.pointing"), "the feature's own default applies again")
    }

    func testAPersonWhoHadItOffKeepsItOff() {
        defaults.set(false, forKey: "feature.light")
        switches.apply(["light": false])
        switches.apply(["light": true])
        XCTAssertEqual(defaults.object(forKey: "feature.light") as? Bool, false)
    }

    func testTheSameAnswerEveryMinuteKeepsTheOwnValue() {
        defaults.set(true, forKey: "feature.narration")
        for _ in 0..<3 { switches.apply(["narration": false]) }
        XCTAssertEqual(defaults.object(forKey: "feature.narration.ownValue") as? Bool, true, "not overwritten by the forced false")
        switches.apply([:])
        XCTAssertEqual(defaults.object(forKey: "feature.narration") as? Bool, true)
    }

    func testATrueWrittenWhileForcedIsForcedBackAndBecomesTheOwnValue() {
        switches.apply(["documents": false])
        defaults.set(true, forKey: "feature.documents") // a feature's own switch, not disabled
        switches.reassert()
        XCTAssertEqual(defaults.object(forKey: "feature.documents") as? Bool, false)
        XCTAssertEqual(defaults.object(forKey: "feature.documents.ownValue") as? Bool, true)
        switches.apply([:])
        XCTAssertEqual(defaults.object(forKey: "feature.documents") as? Bool, true)
    }

    func testTheSettingsSwitchOnlyChangesTheOwnValueWhileForced() {
        defaults.set(true, forKey: "feature.familyMessages")
        switches.apply(["familyMessages": false])
        switches.setOwnValue("familyMessages", false)
        XCTAssertEqual(defaults.object(forKey: "feature.familyMessages") as? Bool, false)
        XCTAssertEqual(switches.ownValue("familyMessages"), false)
        switches.apply([:])
        XCTAssertEqual(defaults.object(forKey: "feature.familyMessages") as? Bool, false, "the person's later choice wins")
        switches.setOwnValue("familyMessages", true)
        XCTAssertEqual(defaults.object(forKey: "feature.familyMessages") as? Bool, true)
    }

    func testFeaturesThatAreNotInThisBuildYetWorkTheSameWay() {
        switches.apply(["holoDeck": false])
        XCTAssertEqual(defaults.object(forKey: "feature.holoDeck") as? Bool, false)
        switches.apply(["holoDeck": true])
        XCTAssertNil(defaults.object(forKey: "feature.holoDeck"))
    }

    func testOddKeysAreIgnored() {
        switches.apply(["bad.key": false, "": false, "with space": false, String(repeating: "x", count: 51): false,
                        "ok_key2": false])
        XCTAssertEqual(switches.forcedKeys, ["ok_key2"])
        XCTAssertNil(defaults.object(forKey: "feature.bad.key"))
    }

    func testDefaultsWhenNothingIsStored() {
        XCTAssertFalse(switches.isOn("locationSharing", default: FeatureKey.locationSharing.defaultValue))
        XCTAssertTrue(switches.isOn("familyMessages", default: FeatureKey.familyMessages.defaultValue))
    }

    @MainActor
    func testTheBoardForcesItBackTheMomentAnythingWritesTrue() {
        let board = FeatureSwitchBoard(defaults: defaults)
        defaults.set(true, forKey: "feature.colors")
        board.apply(["colors": false])
        XCTAssertTrue(board.isForced("colors"))
        XCTAssertFalse(board.isOn("colors", default: true))
        defaults.set(true, forKey: "feature.colors") // didChangeNotification → forced back at once
        XCTAssertEqual(defaults.object(forKey: "feature.colors") as? Bool, false)
        board.set("colors", on: false)
        board.apply([:])
        XCTAssertFalse(board.isForced("colors"))
        XCTAssertEqual(defaults.object(forKey: "feature.colors") as? Bool, false, "turned off while forced: stays off")
    }

    @MainActor
    func testTheForcedListSurvivesARestart() {
        defaults.set(true, forKey: "feature.depth")
        FeatureSwitchBoard(defaults: defaults).apply(["depth": false])
        let restarted = FeatureSwitchBoard(defaults: defaults)
        XCTAssertTrue(restarted.isForced(.depth))
        XCTAssertFalse(restarted.isOn(.depth))
    }
}
