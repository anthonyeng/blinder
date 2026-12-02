import SwiftUI

/// The watch's main screen, top to bottom: the phone's camera status, the big Ask button, the
/// quick questions, the last answer, then "What's around" and Settings.
/// Everything is in the phone's language and reads well with VoiceOver: the button comes
/// first, a two-finger double tap (magic tap) presses it from anywhere.
struct AskView: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 8) {
                    if model.status?.waitingToStart == true {
                        startButton
                    }
                    StatusLine()
                    askButton
                    QuickQuestions()
                    if !model.lastAnswer.isEmpty {
                        AnswerCard(question: model.lastQuestion, answer: model.lastAnswer)
                    }
                    NavigationLink {
                        AroundView()
                    } label: {
                        Label { Text(verbatim: model.text(.aroundTitle)) } icon: { Image(systemName: "dot.radiowaves.left.and.right") }
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    NavigationLink {
                        WatchSettingsView()
                    } label: {
                        Label { Text(verbatim: model.text(.settings)) } icon: { Image(systemName: "gearshape") }
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                #if DEBUG
                if let answer = model.uiTestSiriAnswer {
                    // The watch end-to-end test's Siri question (BlinderWatch/UITestHooks.swift).
                    Text(verbatim: answer).font(.footnote).accessibilityIdentifier("uitest.siriAnswer")
                }
                #endif
            }
        }
        .overlay {
            if let banner = model.banner {
                AlertBanner(banner: banner)
            }
        }
        .accessibilityAction(.magicTap) { model.tap() }
        .environment(\.layoutDirection, WatchText.isRightToLeft(model.language) ? .rightToLeft : .leftToRight)
    }

    /// The phone waits on its start screen: one big button presses its Continue.
    private var startButton: some View {
        Button(action: model.startPhone) {
            Text(verbatim: model.text(.start))
                .font(.system(size: 30, weight: .bold))
                .frame(maxWidth: .infinity, minHeight: 110)
        }
        .buttonStyle(.borderedProminent)
        .tint(.blue)
        .accessibilityHint(Text(verbatim: model.text(.startHint)))
    }

    private var askButton: some View {
        Button(action: model.tap) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 34, weight: .semibold))
                    .symbolEffect(.pulse, isActive: model.askState == .recording)
                    .accessibilityHidden(true)
                Text(verbatim: title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, minHeight: 120)
        }
        .buttonStyle(.borderedProminent)
        // Double Tap (index finger + thumb, Series 9 / Ultra 2 and newer) presses Ask. Older
        // watches like the SE get the same with AssistiveTouch's clench, a system setting.
        .handGestureShortcut(.primaryAction)
        .tint(tint)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityHint(Text(verbatim: model.askState == .recording ? "" : model.text(.askHint)))
    }

    private var title: String {
        switch model.askState {
        case .idle: model.text(.askBlinder)
        case .recording: model.text(.listening)
        case .waiting: model.text(model.status?.phase == .speaking ? .answering : .thinking)
        case let .failed(message): message
        }
    }

    private var symbol: String {
        switch model.askState {
        case .idle: "mic.fill"
        case .recording: "waveform"
        case .waiting: model.status?.phase == .speaking ? "speaker.wave.2.fill" : "ellipsis"
        case .failed: "exclamationmark.circle"
        }
    }

    /// Yellow on black, like the phone; red while the microphone is open.
    private var tint: Color {
        switch model.askState {
        case .recording: .red
        case .failed: .orange
        default: .yellow
        }
    }
}

/// "Camera live" with an icon; tells the person when the phone isn't there to help.
private struct StatusLine: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        // Re-evaluated every 15 s, so an old status turns into "no news" on its own.
        TimelineView(.periodic(from: .now, by: 15)) { context in
            let line = WatchText.status(model.status, now: context.date)
            Label {
                Text(verbatim: WatchText.string(line.phrase, model.language))
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            } icon: {
                Image(systemName: line.symbol)
                    .foregroundStyle(line.phrase == .cameraLive ? .green : .secondary)
            }
            .font(.footnote)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }
}

private struct AnswerCard: View {
    @Environment(WatchModel.self) private var model
    let question: String
    let answer: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !question.isEmpty {
                Text(verbatim: model.text(.youAsked)).font(.caption2).foregroundStyle(.secondary)
                Text(verbatim: question).font(.footnote)
            }
            Text(verbatim: model.text(.answer)).font(.caption2).foregroundStyle(.secondary)
            Text(verbatim: answer).font(.body)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(.quaternary, in: .rect(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}

/// One tap each, no speaking: handy in a noisy street.
private struct QuickQuestions: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        VStack(spacing: 6) {
            ForEach(WatchText.quickQuestions, id: \.self) { phrase in
                Button {
                    model.askQuick(phrase)
                } label: {
                    Text(verbatim: model.text(phrase))
                        .font(.footnote.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: model.text(.quickTitle)))
    }
}

/// "Door ahead.", "Vehicle ahead." over everything for a few seconds, black on yellow.
private struct AlertBanner: View {
    let banner: WatchModel.Banner

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: banner.symbol)
                .font(.system(size: 40, weight: .bold))
                .accessibilityHidden(true)
            Text(verbatim: banner.text).font(.title3.bold()).multilineTextAlignment(.center)
        }
        .foregroundStyle(.black)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.yellow)
        .accessibilityElement(children: .combine)
        .allowsHitTesting(false)
    }
}
