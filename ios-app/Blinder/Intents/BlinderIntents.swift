import AppIntents

/// "Hey Siri, open Blinder" → the camera starts and Blinder says "Blinder is ready." in the
/// server's voice, the one the answers use (AppModel.openedWithSiri).
struct OpenBlinderIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Blinder"
    static let description = IntentDescription("Opens Blinder and starts the camera.")
    static let openAppWhenRun = true

    @Dependency private var model: AppModel

    func perform() async throws -> some IntentResult {
        // Siri is done once the app is open. The camera and "Blinder is ready." follow in the app,
        // right after the disclaimer when it is read at this launch, so the two never overlap.
        let app = self.model
        Task { await app.openedWithSiri() }
        return .result()
    }
}

/// "Hey Siri, ask Blinder" → Siri: "What's your question?" → Blinder speaks the answer.
///
/// Siri cannot take free text inside the trigger phrase itself (decision D6), so the
/// question is requested as a parameter right after the trigger.
struct AskBlinderIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Blinder"
    static let description = IntentDescription("Asks Blinder about what the camera saw in the last few minutes.")
    /// The camera only runs in the foreground, so asking brings Blinder to the front.
    static let openAppWhenRun = true

    @Parameter(title: "Question", requestValueDialog: IntentDialog("What's your question?"))
    var question: String

    @Dependency private var model: AppModel

    func perform() async throws -> some IntentResult {
        // Blinder speaks the answer itself, in the server's ElevenLabs voice like the Ask button
        // (the phone's voice as backup), so there is no Siri dialog and Siri doesn't read it again.
        // The server already applied the safety filter and the phone filters every sentence again.
        let app = self.model
        let asked = self.question
        Task { await app.askedWithSiri(asked) }
        return .result()
    }
}

/// The Siri phrases. Free text can't be part of a phrase, so "Ask Blinder" triggers a
/// follow-up question from Siri.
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
