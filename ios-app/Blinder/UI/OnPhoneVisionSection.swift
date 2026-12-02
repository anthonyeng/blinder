import SwiftUI

/// Settings → On-phone vision: the three features that look with the phone's own camera and models.
/// Each switch is the UserDefaults Bool `feature.<key>` (NativeVision/VisionFeatures.swift), which the
/// feature reads at the moment it is used, so turning one off works at once.
struct OnPhoneVisionSection: View {
    @Environment(AppModel.self) private var model
    @AppStorage(VisionFeature.documents.key) private var documents = VisionFeature.documents.defaultValue
    @AppStorage(VisionFeature.pointing.key) private var pointing = VisionFeature.pointing.defaultValue
    @AppStorage(VisionFeature.depth.key) private var depth = VisionFeature.depth.defaultValue

    var body: some View {
        Section {
            Toggle(isOn: $documents) {
                Text("Read documents and barcodes")
            }
            .frame(minHeight: 60)
            .accessibilityHint(Text("Say: Read this."))
            Toggle(isOn: $pointing) {
                Text("What am I pointing at?")
            }
            .frame(minHeight: 60)
            .accessibilityHint(Text("Point with your index finger and ask: What am I pointing at?"))
            Toggle(isOn: $depth) {
                Text("Step down and head height warnings")
            }
            .frame(minHeight: 60)
            if depth, !model.stream.depthStatus.isEmpty {
                LabeledContent {
                    Text(verbatim: model.stream.depthStatus)
                } label: {
                    Text("Depth")
                }
            }
        } header: {
            Text("On-phone vision")
        } footer: {
            // swiftlint:disable:next line_length
            Text("These work on the phone, without the server. Only a barcode's digits are sent to Open Food Facts to find the product's name. Step and head height warnings are new: they are only hints, keep using your cane.")
        }
    }
}
