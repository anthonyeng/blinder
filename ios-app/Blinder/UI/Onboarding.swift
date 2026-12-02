import SwiftUI

// The screens before the camera (notice, sign-in, plan ended) share one Apple-style layout:
// black ground, the app's mark, a large title, content in #1C1C1E cards with continuous
// corners, and one filled blue button pinned above the home indicator.

/// The app icon (the speaking eye), at the top of the screens before the camera.
struct BrandMark: View {
    var size: CGFloat = 88

    var body: some View {
        Image("BrandMark")
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: size * 0.225, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                    .strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
            }
            .accessibilityHidden(true)
    }
}

/// Title and one line under it, left-aligned like Apple's own set-up screens.
struct OnboardingHeader: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.largeTitle.bold())
                .tracking(-0.4)
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle)
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The one filled button of a screen: blue, white semibold label, 56 pt tall, presses in.
struct PrimaryButtonStyle: ButtonStyle {
    var working = false
    /// Taller and bigger text for the buttons a blind user must find first (the disclaimer's Continue).
    var minHeight: CGFloat = 56
    var font: Font = .headline
    var cornerRadius: CGFloat = 14
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            if working {
                ProgressView()
                    .tint(.white)
            }
            configuration.label
        }
        .font(font)
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, minHeight: minHeight)
        .background(Color.accentColor.opacity(isEnabled || working ? 1 : 0.4),
                    in: .rect(cornerRadius: cornerRadius, style: .continuous))
        .contentShape(.rect(cornerRadius: cornerRadius, style: .continuous))
        .scaleEffect(configuration.isPressed ? 0.97 : 1)
        .opacity(configuration.isPressed ? 0.85 : 1)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: configuration.isPressed)
    }
}

/// A text-only button under the primary one ("Sign out", "Create an account").
struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(Color.accentColor)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(.rect)
            .opacity(configuration.isPressed ? 0.5 : 1)
    }
}

/// Rows on a #1C1C1E card with hairlines between them, inset to the text.
struct FieldCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    if index > 0 {
                        Rectangle()
                            .fill(Color(white: 0.33).opacity(0.65))
                            .frame(height: 1 / 3)
                            .padding(.leading, 52)
                    }
                    row
                }
            }
        }
        .background(Color(red: 0.11, green: 0.11, blue: 0.118), in: .rect(cornerRadius: 16, style: .continuous))
    }
}

/// One field row: a symbol in a fixed column, then the field (52 pt tall, a large target).
struct FieldRow<Field: View>: View {
    let symbol: String
    @ViewBuilder let field: Field

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(.white.opacity(0.55))
                .frame(width: 22)
                .accessibilityHidden(true)
            field
                .font(.body)
                .foregroundStyle(.white)
                .tint(.accentColor)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 54)
    }
}

/// A message on the sign-in and plan screens (wrong password, signed out, unreachable).
struct NoticeCard: View {
    let text: String
    var symbol = "exclamationmark.circle.fill"
    var color: Color = .orange

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .accessibilityHidden(true)
            Text(text)
                .font(.callout.weight(.medium))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .background(color.opacity(0.14), in: .rect(cornerRadius: 14, style: .continuous))
    }
}

/// The shared scaffold: scrolling content on black, the buttons pinned at the bottom on a
/// soft fade so long text (large Dynamic Type) scrolls under them.
struct OnboardingScreen<Content: View, Actions: View>: View {
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .padding(.horizontal, 24)
            .padding(.top, 36)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollBounceBehavior(.basedOnSize)
        .background(Color.black.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 6) {
                actions
            }
            .padding(.horizontal, 24)
            .padding(.top, 16)
            .padding(.bottom, 8)
            .background {
                LinearGradient(colors: [.black.opacity(0), .black], startPoint: .top, endPoint: .init(x: 0.5, y: 0.3))
                    .ignoresSafeArea()
            }
        }
    }
}
