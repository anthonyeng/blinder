import SwiftUI

/// The main screen: one huge Ask button, what was heard, what Blinder answered, and a small
/// status line. Designed for VoiceOver first: the whole screen is three or four elements.
struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var showSettings = false

    var body: some View {
        VStack(spacing: 16) {
            HStack(alignment: .center) {
                StatusLine()
                Spacer(minLength: 8)
                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.title)
                        .frame(width: 60, height: 60)
                }
                .accessibilityLabel(Text("Settings"))
                .accessibilityIdentifier("main.settings")
            }

            AskButton()
                .frame(maxHeight: .infinity)

            ConversationCard()
        }
        .padding(16)
        // VoiceOver "magic tap" (two-finger double tap) starts or stops listening from anywhere.
        .accessibilityAction(.magicTap) { model.ask.toggle() }
        .sheet(isPresented: $showSettings) {
            SettingsView()
                .environment(model)
                .environment(\.locale, Locale(identifier: model.settings.language.rawValue))
                .environment(\.layoutDirection, model.settings.language.layoutDirection)
        }
    }
}

/// Tap to start, tap again to send — or hold while speaking and let go to send.
struct AskButton: View {
    @Environment(AppModel.self) private var model
    @State private var pressStarted: Date?
    @State private var holdTimer: Task<Void, Never>?
    @State private var holding = false

    private var phase: AskCoordinator.Phase { model.ask.phase }

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: symbol)
                .font(.system(size: 96, weight: .bold))
                .symbolEffect(.pulse, isActive: [.preparing, .listening, .thinking].contains(phase))
                .accessibilityHidden(true)
            Text(title)
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.6)
            Text(subtitle)
                .font(.title3)
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(.black)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(background, in: .rect(cornerRadius: 32))
        .contentShape(.rect(cornerRadius: 32))
        .gesture(pressGesture)
        // One accessible element: VoiceOver double tap = tap.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityHint(Text(subtitle))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.ask.toggle() }
        .accessibilityIdentifier("main.ask")
        .onChange(of: phase) { _, newPhase in
            announce(newPhase)
        }
    }

    /// Short tap → toggle. Held longer than 0.35 s → listen while held, ask on release.
    private var pressGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard pressStarted == nil else { return }
                pressStarted = Date()
                holdTimer = Task {
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled else { return }
                    holding = true
                    if model.ask.phase != .listening, model.ask.phase != .preparing {
                        model.ask.beginListening()
                    }
                }
            }
            .onEnded { _ in
                holdTimer?.cancel()
                holdTimer = nil
                pressStarted = nil
                if holding {
                    holding = false
                    model.ask.endListening()
                } else {
                    model.ask.toggle()
                }
            }
    }

    private var symbol: String {
        switch phase {
        case .idle, .failed: "mic.fill"
        case .preparing, .listening: "waveform"
        case .thinking: "ellipsis"
        case .speaking: "speaker.wave.3.fill"
        }
    }

    private var title: LocalizedStringKey {
        switch phase {
        case .idle: "Ask"
        case .preparing, .listening: "Listening"
        case .thinking: "Thinking"
        case .speaking: "Speaking"
        case .failed: "Try again"
        }
    }

    private var subtitle: LocalizedStringKey {
        switch phase {
        case .idle, .failed: "Tap, then ask your question. Or hold while you speak."
        case .preparing, .listening: "Tap when you are done."
        case .thinking: "Looking at what the camera saw."
        case .speaking: "Tap to ask something else."
        }
    }

    private var background: Color {
        switch phase {
        case .preparing, .listening: .orange
        case .failed: .red
        default: .accentColor
        }
    }

    private func announce(_ phase: AskCoordinator.Phase) {
        guard UIAccessibility.isVoiceOverRunning else { return }
        let language = model.settings.language
        switch phase {
        case .thinking:
            AccessibilityNotification.Announcement(L10n.string("Thinking", language)).post()
        case let .failed(message):
            AccessibilityNotification.Announcement(message).post()
        default:
            break
        }
    }
}

/// What the user asked and what Blinder answered.
struct ConversationCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let ask = model.ask
        if !ask.heard.isEmpty || !ask.answer.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                if !ask.heard.isEmpty {
                    LabeledContent {
                        Text(ask.heard).font(.title3)
                    } label: {
                        Text("You asked").font(.headline)
                    }
                    .labeledContentStyle(.vertical)
                    .accessibilityIdentifier("main.heard")
                }
                if !ask.answer.isEmpty {
                    LabeledContent {
                        Text(ask.answer).font(.title2.bold())
                    } label: {
                        Text("Blinder").font(.headline)
                    }
                    .labeledContentStyle(.vertical)
                    .accessibilityIdentifier("main.answer")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(.thinMaterial, in: .rect(cornerRadius: 20))
            .accessibilityElement(children: .combine)
        }
    }
}

/// Stacks the label above the content (used in the conversation card).
struct VerticalLabeledContentStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            configuration.label.foregroundStyle(.secondary)
            configuration.content
        }
    }
}

extension LabeledContentStyle where Self == VerticalLabeledContentStyle {
    static var vertical: VerticalLabeledContentStyle { VerticalLabeledContentStyle() }
}

/// "Live", "Lite mode", "Connecting…", "Camera off".
struct StatusLine: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 14, height: 14)
                .accessibilityHidden(true)
            Text(text)
                .font(.headline)
                .lineLimit(2)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("main.status")
    }

    private var text: LocalizedStringKey {
        switch model.stream.state {
        case .running(.liveKit): "Live"
        case .running(.httpUpload): "Live (lite mode)"
        case .starting: "Connecting…"
        case .failed: "Camera off"
        case .stopped: model.notice == nil ? "Camera off" : "Server unreachable"
        }
    }

    private var color: Color {
        switch model.stream.state {
        case .running: .green
        case .starting: .yellow
        case .failed, .stopped: .red
        }
    }
}
