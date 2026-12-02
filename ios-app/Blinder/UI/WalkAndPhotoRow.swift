import PhotosUI
import SwiftUI

/// feat/native-narration: two buttons above Ask — "Narrate" (live narration, Narration/) and
/// "Describe a photo" (the photo picker, Photos/). Each disappears when its feature is switched off
/// (Settings, or the family's remote switch: the `feature.*` UserDefaults keys). Both are ≥ 60 pt.
struct WalkAndPhotoRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage(NarrationSettings.enabledKey) private var narrationOn = true
    @AppStorage(PhotoDescriber.enabledKey) private var photosOn = true

    var body: some View {
        if narrationOn || photosOn {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
            layout {
                if narrationOn { NarrateButton() }
                if photosOn { DescribePhotoButton() }
            }
        }
    }
}

/// Starts or stops live narration.
struct NarrateButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let language = model.settings.language
        let isOn = model.narrator.isOn
        Button {
            model.narrator.toggle()
        } label: {
            RowLabel(symbol: isOn ? "figure.walk.motion" : "figure.walk",
                     title: NarrationText.text(isOn ? .stopNarrating : .narrate, language))
        }
        .buttonStyle(.plain)
        .glassEffect(isOn ? .regular.tint(.orange.opacity(0.6)).interactive() : .regular.interactive(),
                     in: .rect(cornerRadius: 22, style: .continuous))
        .accessibilityLabel(Text(verbatim: NarrationText.text(isOn ? .stopNarrating : .narrate, language)))
        .accessibilityHint(Text(verbatim: NarrationText.text(isOn ? .stopHint : .narrateHint, language)))
        .accessibilityIdentifier("main.narrate")
    }
}

/// Opens the photo picker; VoiceOver users also get "Describe my last photo" and "Describe what I
/// copied" as actions on it (swipe up or down).
struct DescribePhotoButton: View {
    @Environment(AppModel.self) private var model
    @State private var picked: PhotosPickerItem?

    var body: some View {
        let language = model.settings.language
        let busy = model.photos.isBusy
        PhotosPicker(selection: $picked, matching: .images) {
            RowLabel(symbol: "photo.on.rectangle.angled",
                     title: PhotoText.text(busy ? .describingLabel : .describePhoto, language))
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22, style: .continuous))
        .accessibilityLabel(Text(verbatim: PhotoText.text(.describePhoto, language)))
        .accessibilityHint(Text(verbatim: PhotoText.text(.describeHint, language)))
        .accessibilityAction(named: Text(verbatim: PhotoText.text(.lastPhotoAction, language))) {
            Task { await model.photos.describeLatestPhoto() }
        }
        .accessibilityAction(named: Text(verbatim: PhotoText.text(.copiedAction, language))) {
            Task { await model.photos.describeCopiedImage() }
        }
        .accessibilityIdentifier("main.describePhoto")
        .onChange(of: picked) { _, item in
            guard let item else { return }
            picked = nil
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self) else { return }
                await model.photos.describe(imageData: data, source: .picker)
            }
        }
    }
}

/// An icon and a title, at least 60 pt tall, filling its half of the row.
private struct RowLabel: View {
    let symbol: String
    let title: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .accessibilityHidden(true)
            Text(verbatim: title)
                .font(.headline)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: 60)
        .contentShape(.rect(cornerRadius: 22, style: .continuous))
    }
}
