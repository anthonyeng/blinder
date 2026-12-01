import SwiftUI

/// The main screen: a small status line, what the camera sees, one huge Ask button, what was
/// heard and what Blinder answered. Designed for VoiceOver first: the camera picture is hidden
/// from it, so the whole screen is still a handful of elements.
struct MainView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showSettings = false

    var body: some View {
        VStack(spacing: 16) {
            HStack(alignment: .center) {
                StatusLine()
                Spacer(minLength: 8)
                SOSButton()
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

            // About 40% of the screen; less with the largest text sizes, so the Ask button and
            // the answer keep their room.
            CameraCard()
                .containerRelativeFrame(.vertical) { height, _ in
                    height * (typeSize.isAccessibilitySize ? 0.28 : 0.42)
                }

            AskButton()
                .frame(minHeight: 140, maxHeight: .infinity)

            ConversationCard()
        }
        .padding(16)
        // VoiceOver "magic tap" (two-finger double tap) starts or stops listening from anywhere.
        .accessibilityAction(.magicTap) { model.ask.toggle() }
        .overlay { DangerOverlay() } // "Are you OK?" / "Family alerted" (Safety/DangerMonitor)
        .sheet(isPresented: $showSettings) {
            SettingsView()
                .environment(model)
                .environment(\.locale, Locale(identifier: model.settings.language.rawValue))
                .environment(\.layoutDirection, model.settings.language.layoutDirection)
        }
    }
}

/// Which badge the camera card shows for a stream state.
enum CameraBadge: Equatable {
    /// Streaming (LiveKit, or HTTP uploads in lite mode).
    case live
    case connecting
    /// Stopped or failed: a dark "Camera off" placeholder instead of the picture.
    case off

    init(_ state: StreamController.State) {
        switch state {
        case .running: self = .live
        case .starting: self = .connecting
        case .stopped, .failed: self = .off
        }
    }
}

/// The camera card on the main screen: the live picture with a LIVE / Connecting… badge, or
/// "Camera off", and a line saying faces are blurred before anything is sent.
///
/// For VoiceOver the picture and its badge are hidden: they say nothing a blind user needs,
/// and the status line above already reads "Live", "Connecting…" or "Camera off".
struct CameraCard: View {
    @Environment(AppModel.self) private var model

    private var badge: CameraBadge { CameraBadge(model.stream.state) }

    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .topLeading) {
                CameraPreview(session: model.stream.previewSession, isRunning: model.stream.isRunning)
                if badge == .live, let detections = model.stream.detections {
                    DetectionOverlay(result: detections, language: model.settings.language)
                }
                if badge == .off {
                    placeholder
                } else {
                    badgeView
                        .padding(12)
                }
            }
            .clipShape(.rect(cornerRadius: 24))
            .accessibilityHidden(true)

            Text("Faces are blurred before anything is sent.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("main.privacy")
        }
    }

    private var badgeView: some View {
        HStack(spacing: 6) {
            if badge == .live {
                Circle()
                    .fill(.red)
                    .frame(width: 10, height: 10)
                Text("LIVE")
                    .font(.caption.bold())
            } else {
                ProgressView()
                    .controlSize(.small)
                    .tint(.white)
                Text("Connecting…")
                    .font(.caption.bold())
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.black.opacity(0.65), in: .capsule)
    }

    private var placeholder: some View {
        ZStack {
            Color(white: 0.12)
            VStack(spacing: 8) {
                Image(systemName: "video.slash.fill")
                    .font(.largeTitle)
                    .accessibilityHidden(true)
                Text("Camera off")
                    .font(.title3.bold())
            }
            .foregroundStyle(.white.opacity(0.85))
            .padding()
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
