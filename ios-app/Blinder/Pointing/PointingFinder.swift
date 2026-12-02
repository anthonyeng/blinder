import CoreGraphics
import CoreVideo
import VideoToolbox
import Vision

/// "What am I pointing at?" on the phone: Vision's hand pose (`DetectHumanHandPoseRequest`, joints
/// only: no identity) finds the index finger, `PointingGeometry` turns it into a small region just
/// beyond the fingertip, Vision reads the text there (`RecognizeTextRequest`, accurate, EN/FR/AR) and
/// the word under the finger is said; with no text, the item detectors' box the finger points into.
nonisolated enum PointingFinder {
    enum Finding: Equatable, Sendable {
        /// No pointing index finger in view: the question goes to the server like any other.
        case noHand
        case word(String, line: String)
        /// A vocabulary id from the detection packet.
        case object(String)
        /// A finger, but nothing readable or detected where it points ("I'm not sure").
        case nothing
    }

    static func find(in frame: SharpFrame, items: [DetectionPacket.Item], language: AppLanguage) async -> Finding {
        let size = CGSize(width: CVPixelBufferGetWidth(frame.buffer), height: CVPixelBufferGetHeight(frame.buffer))
        guard let pointer = await pointer(in: frame.buffer, size: size) else { return .noHand }
        let region = PointingGeometry.readingRegion(pointer, imageSize: size)
        if let word = await word(in: frame.buffer, region: region, pointer: pointer, size: size, language: language) {
            return word
        }
        if let item = PointingGeometry.pointedObject(items, pointer: pointer, imageSize: size) {
            return .object(item.id)
        }
        return .nothing
    }

    /// The straightest confident index finger of up to two hands, in pixels (top-left origin).
    static func pointer(in buffer: CVPixelBuffer, size: CGSize) async -> PointingGeometry.Pointer? {
        var request = DetectHumanHandPoseRequest()
        request.maximumHandCount = 2
        nonisolated(unsafe) let pixels = buffer // never written after the pipeline rendered it
        guard let hands = try? await request.perform(on: pixels, orientation: .up) else { return nil }
        let pointers: [PointingGeometry.Pointer] = hands.compactMap { hand in
            guard let tip = point(hand.joint(for: .indexTip), size), let pip = point(hand.joint(for: .indexPIP), size),
                  let mcp = point(hand.joint(for: .indexMCP), size)
            else { return nil }
            return PointingGeometry.pointer(tip: tip, pip: pip, mcp: mcp, imageHeight: size.height)
        }
        return pointers.max { $0.length < $1.length }
    }

    /// A confident joint in pixels, top-left origin (Vision's points start at the bottom left).
    private static func point(_ joint: Joint?, _ size: CGSize) -> CGPoint? {
        guard let joint, joint.confidence >= PointingGeometry.minJointConfidence else { return nil }
        return CGPoint(x: joint.location.x * size.width, y: (1 - joint.location.y) * size.height)
    }

    /// Reads the region (cropped at full resolution, so small print stays readable) and picks the word
    /// closest to the point just beyond the fingertip.
    private static func word(in buffer: CVPixelBuffer, region: CGRect, pointer: PointingGeometry.Pointer, size: CGSize,
                             language: AppLanguage) async -> Finding? {
        var whole: CGImage?
        VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &whole)
        let pixels = CGRect(x: region.minX * size.width, y: region.minY * size.height,
                            width: region.width * size.width, height: region.height * size.height).integral
        guard let whole, pixels.width >= 16, pixels.height >= 16, let crop = whole.cropping(to: pixels) else { return nil }
        let cropRegion = CGRect(x: pixels.minX / size.width, y: pixels.minY / size.height,
                                width: pixels.width / size.width, height: pixels.height / size.height)
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        request.recognitionLanguages = DocumentRecognizer.languages(first: language)
        request.minimumTextHeightFraction = 0.02
        guard let lines = try? await request.perform(on: crop, orientation: .up) else { return nil }

        var words: [(text: String, line: String, box: CGRect)] = [] // swiftlint:disable:this large_tuple
        for line in lines {
            guard let candidate = line.topCandidates(1).first else { continue }
            let string = candidate.string
            string.enumerateSubstrings(in: string.startIndex..., options: .byWords) { word, range, _, _ in
                guard let word, let box = candidate.boundingBox(for: range)?.boundingBox.cgRect else { return }
                words.append((word, string, PointingGeometry.fromCrop(box, crop: cropRegion)))
            }
        }
        guard let index = PointingGeometry.closestWord(words.map(\.box), pointer: pointer, imageSize: size) else { return nil }
        return .word(words[index].text, line: words[index].line)
    }

    /// What Blinder says for a finding (nil for `.noHand`: the server answers instead).
    static func sentence(_ finding: Finding, language: AppLanguage, vocabulary: Vocabulary = .bundled) -> String? {
        switch finding {
        case .noHand:
            return nil
        case let .word(word, line):
            let cleanLine = DocumentScript.trimmed(line)
            if DocumentScript.words(cleanLine) <= 1 { return L10n.string("The word is \(word).", language) }
            return L10n.string("The word is \(word). The line reads: \(cleanLine)", language)
        case let .object(id):
            let name = vocabulary.name(id, language)
            return L10n.string("You are pointing at: \(name).", language)
        case .nothing:
            return L10n.string("I'm not sure what you are pointing at. Point at one word or one object, a little closer to the camera.", language)
        }
    }
}
