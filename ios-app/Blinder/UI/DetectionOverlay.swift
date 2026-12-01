import SwiftUI

/// The phone's own item detections over the camera picture: a thin outline per box with the
/// item's name in the app's language (a sign: the words it says), and the whole-scene names
/// (items without a box) along the bottom. Purely visual: the camera card is hidden from VoiceOver.
struct DetectionOverlay: View {
    let result: DetectionResult
    let language: AppLanguage
    var vocabulary: Vocabulary = .bundled
    /// The main screen shows whole-scene names in its own chip (SceneChip), not over the picture.
    var showsSceneNames = true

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
                    // The name sits just above the box, and always on screen, even when the box
                    // is wider than the view (a shop sign seen up close).
                    label(entry.0)
                        .fixedSize()
                        .alignmentGuide(.leading) { _ in -Self.labelX(rect, in: geometry.size) }
                        .alignmentGuide(.top) { _ in -Self.labelY(rect, in: geometry.size) }
                }
                if showsSceneNames, !scene.isEmpty {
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

    /// A rounded outline with a thin dark edge, so it reads on bright and dark scenes alike.
    private func box(_ item: DetectionPacket.Item) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return shape
            .stroke(.black.opacity(0.35), lineWidth: 4)
            .overlay(shape.stroke(color(item), lineWidth: 2))
    }

    private func label(_ item: DetectionPacket.Item) -> some View {
        // A sign shows what it says ("EXIT"); everything else its name.
        Text(verbatim: item.text.map { "“\($0)”" } ?? vocabulary.name(item.id, language))
            .font(.caption.weight(.semibold))
            .foregroundStyle(.black)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color(item), in: .capsule)
            .environment(\.layoutDirection, language.layoutDirection)
    }

    /// Left edge of a box's name: the box's left edge, kept 8 pt inside the view.
    static func labelX(_ rect: CGRect, in size: CGSize) -> CGFloat {
        min(max(rect.minX, 8), max(8, size.width - 140))
    }

    /// Top of a box's name: just above the box, or inside its top edge when there is no room.
    static func labelY(_ rect: CGRect, in size: CGSize) -> CGFloat {
        let above = rect.minY - 24
        return above >= 8 ? above : min(max(rect.minY + 6, 8), max(8, size.height - 30))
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
