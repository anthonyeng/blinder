import CoreMedia
import CoreVideo
import Foundation
import Synchronization

/// Where the frame pipeline (Pipeline/FramePipeline.swift) hands frames to the on-phone colour,
/// light and traffic-light answers. Called on the pipeline's queue; everything it keeps is behind
/// one lock, so the main actor can read it at any time.
///
/// - `cameraFrame`: every raw camera frame (before brightening and face blur). It measures the
///   light twice a second (ten times while the light detector plays) and, when a colour question
///   is waiting, copies that one frame for it. The copy stays on the phone, is only used for its
///   colour statistics and is dropped right after.
/// - `detections`: every item-detection result with the frame it was found on. A "traffic light"
///   box is cropped from that frame and read (TrafficLightReader), five times a second.
nonisolated final class NativeVisionTap: Sendable {
    static let shared = NativeVisionTap()

    private struct State {
        var light: LightSample?
        var lastLightAt = -Double.infinity
        var detectorRunning = false
        var rawWaiters: [UUID: CheckedContinuation<PixelImage?, Never>] = [:]
        var boxes: (items: [(id: String, box: CGRect)], at: Double)?
        var traffic = TrafficLightTracker()
        var onLightChange: (@Sendable (LampColor) -> Void)?
    }

    private let state = Mutex(State())

    init() {}

    // MARK: - From the pipeline (its queue)

    func cameraFrame(_ sampleBuffer: CMSampleBuffer, pixelBuffer: CVPixelBuffer, at time: Double) {
        let (waiters, lightDue) = state.withLock { state -> ([CheckedContinuation<PixelImage?, Never>], Bool) in
            let waiters = Array(state.rawWaiters.values)
            state.rawWaiters.removeAll()
            let interval = state.detectorRunning ? 0.1 : 0.5
            let due = time - state.lastLightAt >= interval
            if due { state.lastLightAt = time }
            return (waiters, due)
        }
        if !waiters.isEmpty {
            let image = PixelImage(pixelBuffer: pixelBuffer)
            for waiter in waiters { waiter.resume(returning: image) }
        }
        guard lightDue, NativeFeature.light.isOn(),
              let sample = LightMeter.sample(sampleBuffer, pixelBuffer: pixelBuffer, at: time)
        else { return }
        state.withLock { $0.light = sample }
    }

    func detections(_ result: DetectionResult, frame: CVPixelBuffer, at time: Double) {
        let boxes = result.packet.items.compactMap { item in item.box.map { (id: item.id, box: $0) } }
        state.withLock { $0.boxes = (boxes, time) }
        guard NativeFeature.pedestrianLight.isOn() else { return }
        let lights = boxes.filter { $0.id == "traffic_light" }
        // The biggest one is the nearest: usually the light facing the person across the street.
        let reading = lights.max { $0.box.width * $0.box.height < $1.box.width * $1.box.height }.flatMap { light in
            PixelImage(pixelBuffer: frame, normalizedCrop: light.box).map(TrafficLightReader.read)
        }
        let (change, handler) = state.withLock { state in
            (state.traffic.add(reading, at: time), state.onLightChange)
        }
        if let change, NativeFeature.changeAlertIsOn() { handler?(change) }
    }

    // MARK: - For the answers (any thread)

    /// The next raw camera frame, or nil when none arrives within `timeout` (camera off).
    func nextRawFrame(timeout: Duration = .seconds(1)) async -> PixelImage? {
        let id = UUID()
        return await withCheckedContinuation { continuation in
            state.withLock { $0.rawWaiters[id] = continuation }
            Task { [self] in
                try? await Task.sleep(for: timeout)
                let waiter = state.withLock { $0.rawWaiters.removeValue(forKey: id) }
                waiter?.resume(returning: nil)
            }
        }
    }

    /// The latest light measurement.
    var latestLight: LightSample? { state.withLock { $0.light } }

    /// The latest detection boxes (vocabulary id, normalized box) if they are at most `maxAge` seconds old.
    func latestBoxes(now: Double, maxAge: Double = 1) -> [(id: String, box: CGRect)] {
        state.withLock { state in
            guard let boxes = state.boxes, now - boxes.at <= maxAge else { return [] }
            return boxes.items
        }
    }

    func trafficStatus(now: Double) -> TrafficLightTracker.Status {
        state.withLock { $0.traffic.status(now: now) }
    }

    /// Light measured ten times a second while the light detector plays, twice otherwise.
    func setDetectorRunning(_ running: Bool) {
        state.withLock { $0.detectorRunning = running }
    }

    /// Called (on the pipeline's queue) when a traffic light turns red or green and the alert is on.
    func setLightChangeHandler(_ handler: (@Sendable (LampColor) -> Void)?) {
        state.withLock { $0.onLightChange = handler }
    }

    /// The camera's clock (host time, seconds): the frames' timestamps use it.
    static var now: Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }
}
