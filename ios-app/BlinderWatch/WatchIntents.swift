import AppIntents

/// "Hey Siri, ask Blinder" on the watch → Siri: "What's your question?" → the iPhone answers,
/// and Siri reads the answer out on the watch (or AirPods). Same phrases as on the phone.
struct AskBlinderIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Blinder"
    static let description = IntentDescription("Asks Blinder about what the camera saw in the last few minutes.")

    @Parameter(title: "Question", requestValueDialog: IntentDialog("What's your question?"))
    var question: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        // The phone already ran the "safe" filter over the answer it sends back.
        let answer = await WatchModel.shared.askBySiri(question)
        return .result(dialog: IntentDialog(stringLiteral: answer))
    }
}

/// "Hey Siri, open Blinder" on the watch.
struct OpenBlinderIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Blinder"
    static let description = IntentDescription("Opens Blinder on your Apple Watch.")
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        .result()
    }
}

struct BlinderShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskBlinderIntent(),
            phrases: [
                "Ask \(.applicationName)",
                "Ask \(.applicationName) a question",
            ],
            shortTitle: "Ask Blinder",
            systemImageName: "questionmark.bubble"
        )
        AppShortcut(
            intent: OpenBlinderIntent(),
            phrases: ["Open \(.applicationName)"],
            shortTitle: "Open Blinder",
            systemImageName: "eye"
        )
    }
}
