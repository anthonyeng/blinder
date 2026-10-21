import AppIntents

/// "Hey Siri, open Blinder".
struct OpenBlinderIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Blinder"
    static let description = IntentDescription("Opens Blinder and starts the camera.")
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        .result()
    }
}

/// "Hey Siri, ask Blinder" → Siri: "What's your question?" → the answer is read out.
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

    func perform() async throws -> some IntentResult & ProvidesDialog {
        // Siri speaks the returned text; the server already applied the safety filter and
        // `ask` filters it again on the phone.
        let answer = await model.ask.ask(question, speakAloud: false)
        return .result(dialog: IntentDialog(stringLiteral: answer))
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
