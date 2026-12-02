import SwiftUI

/// The main screen: the live camera fills the whole screen, with the controls floating on it.
///
/// - Top: the stream status (LIVE / Connecting… / Camera off) and Settings.
/// - Over the picture: the phone's own item detections.
/// - Bottom: what was asked and answered, and the big Ask button — always a large target,
///   because a blind user finds it by position, not by looking.
///
/// For VoiceOver the picture is hidden, so the screen is still a handful of elements:
/// status, Settings, the conversation, Ask. A two-finger double tap (magic tap) asks from anywhere.
struct MainView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showSettings = Self.settingsAtLaunch

    #if DEBUG
    private static var settingsAtLaunch: Bool { DemoMode.isOn && DemoMode.screen == "settings" }
    #else
    private static let settingsAtLaunch = false
    #endif

    var body: some View {
        ZStack {
            CameraLayer()
            VStack(spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        StatusLine()
                        FamilyMessagesButton() // feat/native-family: shown once the family has written
                        if CameraBadge(model.stream.state) == .live {
                            PrivacyNote()
                            SceneChip()
                        }
                        FinderChip() // native-audio: "Looking for: cup" + Stop, while the finder runs
                    }
                    Spacer(minLength: 0)
                    SOSButton()
                    VStack(spacing: 12) { // native-color: the light detector under Settings
                        SettingsButton { showSettings = true }
                        LightDetectorButton()
                    }
                }
                Spacer(minLength: 0)
                ConversationCard()
                WalkAndPhotoRow() // feat/native-narration: Narrate + Describe a photo
                AskButton()
                    .frame(height: typeSize.isAccessibilitySize ? 220 : 148)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        // Light text and glass on top of a camera picture, whatever the phone's appearance.
        .environment(\.colorScheme, .dark)
        .accessibilityAction(.magicTap) {
            // native-audio stops the finder first; then feat/native-narration ends live narration; else Ask.
            if !model.nativeAudio.handleMagicTap() { model.magicTap() }
        }
        .overlay { DangerOverlay() } // "Are you OK?" / "Family alerted" (Safety/DangerMonitor)
        .familyLinkPrompts() // feat/native-family: "Share your location with your family?", asked once
        .sheet(isPresented: $showSettings) {
            SettingsView()
                .environment(model)
                .environment(\.locale, Locale(identifier: model.settings.language.rawValue))
                .environment(\.layoutDirection, model.settings.language.layoutDirection)
        }
    }
}

/// Which badge the camera shows for a stream state.
enum CameraBadge: Equatable {
    /// Streaming (LiveKit, or HTTP uploads in lite mode).
    case live
    case connecting
    /// Stopped or failed: a dark "Camera off" screen instead of the picture.
    case off

    init(_ state: StreamController.State) {
        switch state {
        case .running: self = .live
        case .starting: self = .connecting
        case .stopped, .failed: self = .off
        }
    }
}

/// The live picture, edge to edge, with the detections on it and soft shades at the top and
/// bottom so the floating controls stay readable on any scene. Hidden from VoiceOver.
struct CameraLayer: View {
    @Environment(AppModel.self) private var model

    private var badge: CameraBadge { CameraBadge(model.stream.state) }

    var body: some View {
        ZStack {
            Color.black
            if badge == .off {
                cameraOff
            } else {
                picture
                if badge == .live, let detections = model.stream.detections {
                    DetectionOverlay(result: detections, language: model.settings.language, showsSceneNames: false)
                }
            }
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 200)
                Spacer(minLength: 0)
                LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 360)
            }
            .allowsHitTesting(false)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    @ViewBuilder private var picture: some View {
        #if DEBUG
        if DemoMode.isOn, let image = DemoMode.image {
            Color.clear
                .overlay { Image(uiImage: image).resizable().scaledToFill().accessibilityHidden(true) }
                .clipped()
        } else {
            CameraPreview(session: model.stream.previewSession, isRunning: model.stream.isRunning)
        }
        #else
        CameraPreview(session: model.stream.previewSession, isRunning: model.stream.isRunning)
        #endif
    }

    private var cameraOff: some View {
        VStack(spacing: 12) {
            Image(systemName: "video.slash.fill")
                .font(.system(size: 44, weight: .semibold))
                .accessibilityHidden(true)
            Text("Camera off")
                .font(.title2.weight(.semibold))
        }
        .foregroundStyle(.white.opacity(0.7))
    }
}

/// "Faces are blurred before anything is sent." — a small reassurance under the status.
struct PrivacyNote: View {
    var body: some View {
        Label {
            Text("Faces are blurred before anything is sent.")
        } icon: {
            Image(systemName: "eye.slash")
        }
        .font(.footnote)
        .foregroundStyle(.white.opacity(0.85))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .glassEffect(.regular, in: .capsule)
        .accessibilityIdentifier("main.privacy")
    }
}

/// Where the phone thinks it is ("supermarket"): MobileCLIP's whole-scene matches, as one chip.
struct SceneChip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let names = (model.stream.detections?.packet.items ?? [])
            .filter { $0.box == nil }
            .map { Vocabulary.bundled.name($0.id, model.settings.language) }
        if !names.isEmpty {
            Label {
                Text(verbatim: names.joined(separator: " · "))
            } icon: {
                Image(systemName: "sparkle.magnifyingglass")
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .glassEffect(.regular.tint(.cyan.opacity(0.35)), in: .capsule)
            .accessibilityHidden(true) // the picture's details are for sighted helpers
        }
    }
}

/// Settings, as a round glass button (60 pt: a large target).
struct SettingsButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "gearshape.fill")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 60, height: 60)
        }
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(Text("Settings"))
        .accessibilityIdentifier("main.settings")
    }
}

/// Tap to start, tap again to send — or hold while speaking and let go to send.
struct AskButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var pressStarted: Date?
    @State private var holdTimer: Task<Void, Never>?
    @State private var holding = false

    private var phase: AskCoordinator.Phase { model.ask.phase }

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(spacing: 10) {
                    icon
                    labels(alignment: .center)
                }
            } else {
                HStack(spacing: 18) {
                    icon
                    labels(alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Solid, not glass: the most important control keeps full contrast on any scene.
        .background(background, in: .rect(cornerRadius: 32, style: .continuous))
        .scaleEffect(pressStarted == nil ? 1 : 0.97)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: pressStarted == nil)
        .contentShape(.rect(cornerRadius: 32, style: .continuous))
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

    private var icon: some View {
        Image(systemName: symbol)
            .font(.system(size: 34, weight: .bold))
            .symbolEffect(.pulse, isActive: [.preparing, .listening, .thinking].contains(phase))
            .frame(width: 72, height: 72)
            .background(.black.opacity(0.12), in: .circle)
            .accessibilityHidden(true)
    }

    private func labels(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 4) {
            Text(title)
                .font(.largeTitle.weight(.bold))
                .minimumScaleFactor(0.7)
                .lineLimit(1)
            Text(subtitle)
                .font(.subheadline.weight(.medium))
                .opacity(0.75)
                .multilineTextAlignment(alignment == .leading ? .leading : .center)
                .fixedSize(horizontal: false, vertical: true)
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
            VStack(alignment: .leading, spacing: 10) {
                if !ask.heard.isEmpty {
                    LabeledContent {
                        Text(ask.heard).font(.body)
                    } label: {
                        Text("You asked").font(.footnote.weight(.semibold))
                    }
                    .labeledContentStyle(.vertical)
                    .accessibilityIdentifier("main.heard")
                }
                if !ask.answer.isEmpty {
                    LabeledContent {
                        Text(ask.answer).font(.title3.weight(.semibold))
                    } label: {
                        Text("Blinder").font(.footnote.weight(.semibold))
                    }
                    .labeledContentStyle(.vertical)
                    .accessibilityIdentifier("main.answer")
                }
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .glassEffect(.regular, in: .rect(cornerRadius: 24, style: .continuous))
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

/// "Live", "Lite mode", "Connecting…", "Camera off": a glass pill at the top left.
struct StatusLine: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            if model.stream.state == .starting {
                ProgressView()
                    .controlSize(.small)
                    .tint(.white)
                    .accessibilityHidden(true)
            } else {
                Circle()
                    .fill(color)
                    .frame(width: 10, height: 10)
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(.headline)
                .foregroundStyle(.white)
                .lineLimit(2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .capsule)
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
        case .running: .red
        case .starting: .yellow
        case .failed, .stopped: .gray
        }
    }
}
