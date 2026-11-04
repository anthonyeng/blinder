import SwiftUI

@main
struct BlinderWatchApp: App {
    @State private var model = WatchModel.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        WatchModel.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            AskView()
                .environment(model)
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active { model.becameActive() }
                }
        }
    }
}
