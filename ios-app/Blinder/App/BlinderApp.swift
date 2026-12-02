import AppIntents
import SwiftUI

@main
struct BlinderApp: App {
    @State private var model: AppModel
    /// The Apple Watch app's link to this phone (Watch/WatchLink.swift).
    private let watch: WatchLink

    init() {
        // The Core ML models load in the background from the first moment (door model and YOLO11
        // first), while the disclaimer is read: nothing waits for them (Detection/ModelStore.swift).
        // The unit tests load the models they need themselves.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            ModelStore.shared.startLaunchLoading()
        }
        let model = AppModel()
        _model = State(initialValue: model)
        // Lets the Siri intents (Intents/BlinderIntents.swift) reach the same model.
        AppDependencyManager.shared.add(dependency: model)
        watch = WatchLink(model: model)
        watch.activate()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
        }
    }
}
