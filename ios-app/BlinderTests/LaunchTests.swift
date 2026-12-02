import CoreVideo
import Synchronization
import XCTest
@testable import Blinder

/// Opening the app fast (App/LaunchTimeline.swift, Detection/ModelStore.swift): the models load in
/// the background in the order that matters for safety, one load per model, and nothing waits for a
/// model that is not ready yet.
final class LaunchTests: XCTestCase {
    /// A loader that records what it loads, how many loads run at once, and can hold a load back.
    nonisolated private final class FakeLoader: Sendable {
        private struct State {
            var order: [ModelStore.Name] = []
            var running = 0
            var mostAtOnce = 0
            var calls: [ModelStore.Name: Int] = [:]
            var held: Set<ModelStore.Name> = []
        }

        private let state = Mutex(State())

        init(holding held: Set<ModelStore.Name> = []) {
            state.withLock { $0.held = held }
        }

        var order: [ModelStore.Name] { state.withLock { $0.order } }
        var mostAtOnce: Int { state.withLock { $0.mostAtOnce } }
        func calls(_ name: ModelStore.Name) -> Int { state.withLock { $0.calls[name] ?? 0 } }
        func release(_ name: ModelStore.Name) { _ = state.withLock { $0.held.remove(name) } }

        /// Never a real model here: "not bundled" (nil), after a short pretend load.
        func load(_ name: ModelStore.Name) async throws -> LoadedModel? {
            state.withLock { state in
                state.order.append(name)
                state.calls[name, default: 0] += 1
                state.running += 1
                state.mostAtOnce = max(state.mostAtOnce, state.running)
            }
            try await Task.sleep(for: .milliseconds(20))
            while state.withLock({ $0.held.contains(name) }) {
                try await Task.sleep(for: .milliseconds(10))
            }
            state.withLock { $0.running -= 1 }
            return nil
        }
    }

    func testTheWarningModelsLoadFirstOneAtATimeAndDepthNotAtLaunch() async {
        let loader = FakeLoader()
        let store = ModelStore { try await loader.load($0) }
        store.startLaunchLoading()
        store.startLaunchLoading() // a second call changes nothing
        await store.waitForLaunchModels()

        XCTAssertEqual(loader.order, [.door, .yolo11, .everyday, .yoloe, .clip], "door model and YOLO11 first")
        XCTAssertEqual(Array(ModelStore.launchOrder.prefix(2)), [.door, .yolo11])
        XCTAssertEqual(loader.mostAtOnce, 1, "one model at a time, in order")
        XCTAssertEqual(loader.calls(.depth), 0, "depth loads only when its switch is on")
        XCTAssertEqual(store.status(.depth), .notLoaded)
        for name in ModelStore.launchOrder {
            XCTAssertEqual(store.status(name), .unavailable, "not bundled here: \(name)")
            XCTAssertNil(store.model(name))
        }
    }

    func testEachModelLoadsOnceHoweverManyAskAtOnce() async {
        let loader = FakeLoader()
        let store = ModelStore { try await loader.load($0) }
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<5 {
                group.addTask { _ = await store.load(.depth) }
            }
        }
        _ = await store.load(.depth)
        XCTAssertEqual(loader.calls(.depth), 1)
    }

    func testAFailedLoadLeavesThatModelOff() async {
        struct Broken: Error {}
        let store = ModelStore { _ in throw Broken() }
        let model = await store.load(.door)
        XCTAssertNil(model)
        XCTAssertEqual(store.status(.door), .unavailable)
    }

    func testDetectionSkipsModelsThatAreStillLoading() async throws {
        let loader = FakeLoader(holding: Set(ModelStore.Name.allCases))
        let store = ModelStore { try await loader.load($0) }
        store.startLaunchLoading()
        try await waitUntil { store.status(.door) == .loading }

        let detector = ItemDetector(models: store)
        let buffer = try XCTUnwrap(Self.greyBuffer())
        let started = ContinuousClock.now
        let result = await detector.detect(DetectionFrame(buffer: buffer, capturedAt: Date(), runClip: false), language: .english)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(2), "the frame does not wait for a model")
        XCTAssertTrue(result.packet.items.isEmpty, "\(result.packet.items)")
        let boxModels = await detector.boxModels
        XCTAssertTrue(boxModels.isEmpty, "nothing loaded yet: nothing used")

        // The door model is not ready either: the pipeline still says door warnings are coming.
        let pipeline = FramePipeline(models: store)
        await pipeline.configure(capturer: nil, uploadInterval: nil, doorWarnings: true, callbacks: PipelineCallbacks())
        let doorsComing = await pipeline.doorDetectionAvailable
        XCTAssertTrue(doorsComing, "loading counts as available (the Settings notice is for a missing model)")

        for name in ModelStore.Name.allCases { loader.release(name) }
        await store.waitForLaunchModels()
        let doorsOff = await pipeline.doorDetectionAvailable
        XCTAssertFalse(doorsOff, "a door model that is not bundled: door detection off")
    }

    func testARealModelIsUsedOnceTheStoreHasIt() async throws {
        let store = ModelStore(loader: ModelStore.bundleLoader(.main))
        let detector = ItemDetector(models: store)
        let before = await detector.boxModels
        XCTAssertTrue(before.isEmpty, "nothing asked for yet")

        let yolo = await store.load(.yolo11)
        XCTAssertNotNil(yolo, "YOLO11.mlmodelc missing from the app bundle")
        let after = await detector.boxModels
        XCTAssertEqual(after, [.yolo11], "YOLO11 in, the others not loaded: skipped")
        XCTAssertEqual(store.status(.everyday), .notLoaded)
    }

    func testTheDoorDetectorRunsOnTheStoresModel() async throws {
        let store = ModelStore(loader: ModelStore.bundleLoader(.main))
        let loaded = await store.load(.door)
        let door = try XCTUnwrap(loaded, "DoorYOLO.mlmodelc missing from the app bundle")
        let detector = try DoorDetector(model: door.model)
        let buffer = try XCTUnwrap(Self.greyBuffer())
        _ = detector.detect(in: buffer) // runs, whatever it finds in a grey frame
    }

    func testAPrefetchedLiveKitTokenIsUsedOnlyWhileFresh() {
        let now = ContinuousClock.now
        XCTAssertTrue(LiveKitPublisher.usesPrefetchedToken(fetchedAt: now - .seconds(5), now: now))
        XCTAssertTrue(LiveKitPublisher.usesPrefetchedToken(fetchedAt: now - .seconds(60), now: now))
        XCTAssertFalse(LiveKitPublisher.usesPrefetchedToken(fetchedAt: now - .seconds(61), now: now))
    }

    func testLaunchTimesCountFromTheProcessStart() {
        let now = Date().timeIntervalSince1970
        XCTAssertLessThanOrEqual(LaunchTimeline.processStart, now)
        XCTAssertGreaterThan(LaunchTimeline.processStart, now - 24 * 3600, "the kernel's start time of this process")
        XCTAssertGreaterThanOrEqual(LaunchTimeline.elapsedMilliseconds, 0)
    }

    @MainActor
    func testTransportsHaveShortLogNames() {
        XCTAssertEqual(StreamController.Transport.liveKit(room: "r").logName, "livekit")
        XCTAssertEqual(StreamController.Transport.httpUpload.logName, "http")
    }

    // MARK: - Helpers

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() {
            guard ContinuousClock.now < deadline else { return XCTFail("timed out") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private static func greyBuffer(width: Int = 640, height: Int = 480) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()] as CFDictionary
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &buffer)
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            memset(base, 0x80, CVPixelBufferGetBytesPerRow(buffer) * height)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }
}
