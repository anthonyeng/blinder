import CoreML
import Foundation
import Synchronization

/// A loaded Core ML model. `MLModel` is safe to use from several threads for predictions
/// (Apple's documentation); each detector still runs it on its own queue.
nonisolated struct LoadedModel: @unchecked Sendable {
    let model: MLModel
}

/// The phone's Core ML models, loaded once each, in the background, in the order that matters for
/// safety, and shared by everything that uses them (the door detector, the item detector, depth).
///
/// At launch (`startLaunchLoading`, while the disclaimer is read) the models load one after another:
/// the door model and YOLO11 first (the warnings), then Everyday, YOLOE-Blinder and MobileCLIP.
/// Depth Anything loads only when its switch is on (`load(.depth)`), FastVLM is not a Core ML model
/// and is never loaded here. Nothing waits for a model: `model(_:)` answers at once with the model
/// or nil, and the detectors simply skip a model until it is ready.
///
/// The models are compiled to .mlmodelc by Xcode at build time (project.yml), so nothing is
/// compiled at runtime; `MLModel.load(contentsOf:configuration:)` is the async loader, off the main
/// actor. The first launch after an install still lets Core ML specialise each model for the
/// Neural Engine (seconds per model); later launches reuse the system's cache.
nonisolated final class ModelStore: Sendable {
    enum Name: String, CaseIterable, Sendable {
        case door = "DoorYOLO"
        case yolo11 = "YOLO11"
        case everyday = "Everyday"
        case yoloe = "YOLOE-Blinder"
        case clip = "MobileCLIPImage"
        case depth = "DepthAnything"

        /// Depth keeps the GPU for the live video's filters and face blur (DepthEstimator).
        var computeUnits: MLComputeUnits {
            self == .depth ? .cpuAndNeuralEngine : .all
        }
    }

    enum Status: Equatable, Sendable {
        case notLoaded, loading, ready
        /// Not bundled, or it failed to load: the feature that uses it stays off.
        case unavailable
    }

    /// The launch order: the warnings first. Depth is not here (only when its switch is on).
    static let launchOrder: [Name] = [.door, .yolo11, .everyday, .yoloe, .clip]

    /// Loads one model; nil when it is not bundled.
    typealias Loader = @Sendable (Name) async throws -> LoadedModel?

    static let shared = ModelStore()

    private struct State {
        var ready: [Name: LoadedModel] = [:]
        var unavailable: Set<Name> = []
        var loads: [Name: Task<LoadedModel?, Never>] = [:]
        var launchLoading: Task<Void, Never>?
    }

    private let state = Mutex(State())
    private let loader: Loader

    init(loader: @escaping Loader = ModelStore.bundleLoader(.main)) {
        self.loader = loader
    }

    /// The model if it is loaded; nil otherwise (never waits, never starts a load).
    func model(_ name: Name) -> LoadedModel? {
        state.withLock { $0.ready[name] }
    }

    func status(_ name: Name) -> Status {
        state.withLock { state in
            if state.ready[name] != nil { return .ready }
            if state.unavailable.contains(name) { return .unavailable }
            return state.loads[name] != nil ? .loading : .notLoaded
        }
    }

    /// Starts loading `launchOrder`, one model after another, in the background. Only the first
    /// call does anything.
    func startLaunchLoading(priority: TaskPriority = .userInitiated) {
        state.withLock { state in
            guard state.launchLoading == nil else { return }
            state.launchLoading = Task.detached(priority: priority) { [self] in
                for name in Self.launchOrder {
                    _ = await load(name)
                }
            }
        }
    }

    /// Waits until the launch loading has finished (every launch model ready or unavailable).
    func waitForLaunchModels() async {
        let task = state.withLock { $0.launchLoading }
        await task?.value
    }

    /// Loads `name` if it is not loaded or loading yet, and waits for it. One load per model,
    /// however many callers ask at once.
    func load(_ name: Name) async -> LoadedModel? {
        let task = state.withLock { state -> Task<LoadedModel?, Never>? in
            if let existing = state.loads[name] { return existing }
            guard state.ready[name] == nil, !state.unavailable.contains(name) else { return nil }
            let task = Task.detached(priority: .userInitiated) { [self] in await run(name) }
            state.loads[name] = task
            return task
        }
        guard let task else { return model(name) }
        return await task.value
    }

    private func run(_ name: Name) async -> LoadedModel? {
        let started = ContinuousClock.now
        let loaded: LoadedModel?
        do {
            loaded = try await loader(name)
            if loaded == nil {
                Log.pipeline.notice("\(name.rawValue, privacy: .public) is not bundled: that part of detection is off")
            }
        } catch {
            Log.pipeline.error("\(name.rawValue, privacy: .public) failed to load: \(error.localizedDescription, privacy: .public)")
            loaded = nil
        }
        state.withLock { state in
            if let loaded {
                state.ready[name] = loaded
            } else {
                state.unavailable.insert(name)
            }
        }
        if loaded != nil {
            LaunchTimeline.modelReady(name.rawValue, loadMilliseconds: Int((ContinuousClock.now - started) / .milliseconds(1)))
        }
        return loaded
    }

    /// The app's loader: the compiled model in `bundle`, loaded asynchronously.
    static func bundleLoader(_ bundle: Bundle) -> Loader {
        { name in
            guard let url = bundle.url(forResource: name.rawValue, withExtension: "mlmodelc") else { return nil }
            let configuration = MLModelConfiguration()
            configuration.computeUnits = name.computeUnits // the Neural Engine when it can
            return LoadedModel(model: try await MLModel.load(contentsOf: url, configuration: configuration))
        }
    }
}
