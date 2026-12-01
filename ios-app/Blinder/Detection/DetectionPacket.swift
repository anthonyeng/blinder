import CoreGraphics
import Foundation

/// The LiveKit data packet on topic "detections" (docs/API.md → Item detection), exactly:
/// `{"t": <capture ms>, "lang": "fr", "items": [{"id", "conf", "box": [x1,y1,x2,y2] | null,
/// "src": "yolo"|"open"|"clip"|"vision", "text"?: "EXIT"}]}` (`text` only on signs Apple Vision read).
nonisolated struct DetectionPacket: Encodable, Sendable, Equatable {
    struct Item: Encodable, Sendable, Equatable {
        enum Source: String, Encodable, Sendable {
            /// YOLO11's and Everyday's boxes (ItemDetector; the packet does not say which).
            case yolo
            /// YOLOE-Blinder, the open-vocabulary detector (1,360 names): boxes for the classes it
            /// owns (detector_routing.json) and for what the other two cannot name.
            case open
            case clip
            /// Apple's built-in Vision models: scene labels (no box) and signs read as text.
            case vision
        }

        let id: String
        let conf: Double
        /// Normalized, top-left origin, on the portrait frame the phone publishes; nil for a
        /// whole-frame MobileCLIP match (encoded as `null`, not left out).
        let box: CGRect?
        let src: Source
        /// What a sign says (Apple Vision text recognition); nil for everything else.
        let text: String?

        init(id: String, conf: Double, box: CGRect?, src: Source, text: String? = nil) {
            self.id = id
            self.conf = conf
            self.box = box
            self.src = src
            self.text = text
        }

        private enum CodingKeys: String, CodingKey {
            case id, conf, box, src, text
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(Self.rounded(conf, 3), forKey: .conf)
            let corners = box.map { [$0.minX, $0.minY, $0.maxX, $0.maxY].map { Self.rounded(Double($0), 4) } }
            try container.encode(corners, forKey: .box)
            try container.encode(src, forKey: .src)
            try container.encodeIfPresent(text, forKey: .text)
        }

        private static func rounded(_ value: Double, _ places: Double) -> Double {
            let factor = pow(10, places)
            return (value * factor).rounded() / factor
        }
    }

    /// Capture time of the frame, milliseconds since 1970 (the dashboard syncs boxes with video).
    let t: Int64
    let lang: String
    let items: [Item]

    init(capturedAt: Date, language: AppLanguage, items: [Item]) {
        t = Int64((capturedAt.timeIntervalSince1970 * 1000).rounded())
        lang = language.rawValue
        self.items = items
    }

    func json() throws -> Data {
        try JSONEncoder().encode(self)
    }
}

/// One item-detection result: the packet, plus what the phone's own screen and status need.
nonisolated struct DetectionResult: Sendable, Equatable {
    let packet: DetectionPacket
    /// Pixel size of the frame the boxes are relative to (portrait, e.g. 720 × 1280).
    let frameSize: CGSize
    /// Whether MobileCLIP ran on this frame (it runs on fewer frames than YOLO).
    let ranClip: Bool
    let milliseconds: Double
    /// Apple Vision's lens smudge score (0 clean … 1 smudged) when it was checked on this frame
    /// (about every 10 s; see LensCheckPolicy).
    var lensSmudge: Float?
}

/// Where a frame box lands on a view showing the frame with aspect fill (the camera card).
nonisolated enum OverlayGeometry {
    static func viewRect(for box: CGRect, imageSize: CGSize, in viewSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        let scale = max(viewSize.width / imageSize.width, viewSize.height / imageSize.height)
        let shown = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        let origin = CGPoint(x: (viewSize.width - shown.width) / 2, y: (viewSize.height - shown.height) / 2)
        return CGRect(x: origin.x + box.minX * shown.width, y: origin.y + box.minY * shown.height,
                      width: box.width * shown.width, height: box.height * shown.height)
    }
}
