import AppIntents
import SwiftUI

@main
struct BlinderApp: App {
    @State private var model: AppModel

    init() {
        let model = AppModel()
        _model = State(initialValue: model)
        // Lets the Siri intents (Intents/BlinderIntents.swift) reach the same model.
        AppDependencyManager.shared.add(dependency: model)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .onOpenURL { url in model.handle(url: url) }
        }
    }
}
