import SwiftUI

/// The phone's own item detections over the camera picture: a thin outline per box with the
/// item's name in the app's language (a sign: the words it says), and the whole-scene names
/// (items without a box) along the bottom. Purely visual: the camera card is hidden from VoiceOver.
struct DetectionOverlay: View {
    let result: DetectionResult
    let language: AppLanguage
    var vocabulary: Vocabulary = .bundled

    /// Enough for a busy street without hiding the picture.
    private static let maxBoxes = 12

    var body: some View {
        GeometryReader { geometry in
            let boxed = result.packet.items.compactMap { item in item.box.map { (item, $0) } }.prefix(Self.maxBoxes)
            let scene = result.packet.items.filter { $0.box == nil }
            ZStack(alignment: .topLeading) {
                ForEach(Array(boxed.enumerated()), id: \.offset) { _, entry in
                    let rect = OverlayGeometry.viewRect(for: entry.1, imageSize: result.frameSize, in: geometry.size)
                    box(entry.0)
                        .frame(width: max(rect.width, 1), height: max(rect.height, 1))
                        .position(x: rect.midX, y: rect.midY)
                }
                if !scene.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(scene, id: \.id) { item in
                            label(item)
                        }
                    }
                    .padding(10)
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .bottomLeading)
                }
            }
        }
        // Boxes follow the picture, which is never mirrored, even in Arabic.
        .environment(\.layoutDirection, .leftToRight)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .allowsHitTesting(false)
    }

    private func box(_ item: DetectionPacket.Item) -> some View {
        ZStack(alignment: .topLeading) {
            Rectangle()
                .stroke(color(item), lineWidth: 2)
            label(item)
                .fixedSize()
        }
    }

    private func label(_ item: DetectionPacket.Item) -> some View {
        // A sign shows what it says ("EXIT"); everything else its name.
        Text(verbatim: item.text.map { "“\($0)”" } ?? vocabulary.name(item.id, language))
            .font(.caption2.bold())
            .foregroundStyle(.black)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(color(item), in: .rect(cornerRadius: 4))
            .environment(\.layoutDirection, language.layoutDirection)
    }

    /// YOLO boxes in yellow, YOLOE-Blinder's open-vocabulary boxes in orange, MobileCLIP names in
    /// cyan, Apple Vision (scene, signs) in mint: all readable on dark and light scenes.
    private func color(_ item: DetectionPacket.Item) -> Color {
        switch item.src {
        case .yolo: .yellow
        case .open: .orange
        case .clip: .cyan
        case .vision: .mint
        }
    }
}
