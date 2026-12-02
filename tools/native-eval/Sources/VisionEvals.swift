import CoreGraphics
import Foundation
import Vision

func box(_ value: JSONValue?) -> CGRect? {
    guard let numbers = value?.numbers, numbers.count == 4 else { return nil }
    return CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
}

// MARK: - Colours

enum ColorEval {
    struct Row: Encodable {
        let file: String
        let light: String
        let expected: String
        let acceptable: [String]
        let said: String
        let primary: String
        let secondary: String?
        let poorLight: Bool
        let castCorrected: Bool
        /// Exact name or one of the acceptable ones.
        let correct: Bool
        /// Same colour family once "light"/"dark" is dropped (dark red for red).
        let family: Bool
        let centreOnly: String
    }

    static func run(media: URL) -> [Row] {
        Manifest.entries(media, feature: "color").compactMap { entry in
            let url = Manifest.url(media, entry)
            guard let image = Images.load(url), let whole = PixelImage(cgImage: image) else { print("cannot load \(entry.file)"); return nil }
            // The person aims the phone at the thing: the frame is centred on the object's box.
            let (pixels, objectBox) = aimed(whole, at: box(entry.label["box"]))
            let aspect = Double(pixels.width) / Double(pixels.height)
            let boxes: [(id: String, box: CGRect)] = objectBox.map { [("object", $0)] } ?? []
            let region = ColorAnalyzer.region(boxes: boxes, frameAspect: aspect)
            let sceneEV = Images.exif(url).flatMap(CameraExposure.init(exif:)).flatMap { exposure in
                LightMeter.sceneEV(LightMeter.sample(pixels, exposure: exposure))
            }
            let reading = ColorAnalyzer.analyze(pixels, region: region, sceneEV: sceneEV)
            let centre = ColorAnalyzer.analyze(pixels, region: ColorAnalyzer.region(boxes: [], frameAspect: aspect), sceneEV: sceneEV)
            let primary = reading.primary?.color.text(.english) ?? "-"
            let expected = entry.label["expected"]?.string ?? "?"
            let acceptable = entry.label["acceptable"]?.strings ?? []
            let base = reading.primary.map { $0.color.name.base.map { ColorNames.entry($0).en } ?? $0.color.name.en } ?? "-"
            let family = [expected] + acceptable
            return Row(file: entry.file, light: entry.label["light"]?.string ?? "normal", expected: expected, acceptable: acceptable,
                       said: NativeVisionText.colors(reading, language: .english, notSure: "I'm not sure."),
                       primary: primary, secondary: reading.secondary?.color.text(.english), poorLight: reading.poorLight,
                       castCorrected: reading.castCorrected, correct: family.contains(primary),
                       family: family.contains(base) || family.contains { $0.hasSuffix(base) || base.hasSuffix($0) },
                       centreOnly: centre.primary?.color.text(.english) ?? "-")
        }
    }

    /// The largest part of the photo centred on the box (as if the camera were aimed at it), and the box in it.
    static func aimed(_ image: PixelImage, at target: CGRect?) -> (PixelImage, CGRect?) {
        guard let target else { return (image, nil) }
        let halfWidth = min(target.midX, 1 - target.midX), halfHeight = min(target.midY, 1 - target.midY)
        let crop = CGRect(x: target.midX - halfWidth, y: target.midY - halfHeight, width: 2 * halfWidth, height: 2 * halfHeight)
        guard crop.width > 0.05, crop.height > 0.05, let part = image.cropped(crop) else { return (image, target) }
        let inside = target.intersection(crop)
        let moved = CGRect(x: (inside.minX - crop.minX) / crop.width, y: (inside.minY - crop.minY) / crop.height,
                           width: inside.width / crop.width, height: inside.height / crop.height)
        return (part, moved)
    }

    static func report(_ rows: [Row]) -> String {
        var lines = ["| light | n | correct (exact or acceptable) | right family (light/dark off) | wrong | “not sure” (poor light) | cast corrected |",
                     "|---|---|---|---|---|---|---|"]
        for light in ["normal", "dim", "cast", "all"] {
            let set = light == "all" ? rows : rows.filter { $0.light == light }
            guard !set.isEmpty else { continue }
            lines.append("| \(light) | \(set.count) | \(set.filter(\.correct).count) | \(set.filter { $0.correct || $0.family }.count) | \(set.filter { !$0.correct && !$0.family }.count) | \(set.filter(\.poorLight).count) | \(set.filter(\.castCorrected).count) |")
        }
        lines += ["", "| file | light | expected (acceptable) | said | ok | cast | centre square only |", "|---|---|---|---|---|---|---|"]
        for row in rows {
            let ok = row.correct ? "yes" : row.family ? "family" : "NO"
            lines.append("| \(row.file) | \(row.light) | \(row.expected) (\(row.acceptable.joined(separator: ", "))) | \(cell(row.said)) | \(ok) | \(row.castCorrected ? "yes" : "") | \(row.centreOnly) |")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Light

enum LightEval {
    struct Row: Encodable {
        let file: String
        let expected: String
        let scene: String
        let ev: Double?
        let level: String
        let said: String
        let iso: Double?
        let seconds: Double?
        let fNumber: Double?
        let meanLuma: Double
    }

    static func run(media: URL) -> [Row] {
        Manifest.entries(media, feature: "light").compactMap { entry in
            let url = Manifest.url(media, entry)
            guard let image = Images.load(url), let pixels = PixelImage(cgImage: image) else { print("cannot load \(entry.file)"); return nil }
            var exposure = Images.exif(url).flatMap(CameraExposure.init(exif:))
            if exposure == nil, let iso = entry.label["iso"]?.number, let seconds = entry.label["exposure_s"]?.number,
               let fNumber = entry.label["fnumber"]?.number {
                exposure = CameraExposure(iso: iso, seconds: seconds, fNumber: fNumber)
            }
            let sample = LightMeter.sample(pixels, exposure: exposure)
            let reading = LightMeter.reading(sample)
            let level = reading.level.map { "\($0)" } ?? "unknown"
            return Row(file: entry.file, expected: entry.label["expected"]?.string ?? "?", scene: entry.label["scene"]?.string ?? "",
                       ev: reading.sceneEV.map { ($0 * 10).rounded() / 10 }, level: level,
                       said: LightMeter.sentence(reading, language: .english), iso: exposure?.iso, seconds: exposure?.seconds,
                       fNumber: exposure?.fNumber, meanLuma: (sample.meanLuma * 100).rounded() / 100)
        }
    }

    static func matches(_ row: Row) -> Bool {
        row.level == row.expected || (row.expected == "dark" && row.level == "veryDark")
    }

    static func report(_ rows: [Row]) -> String {
        var lines = ["| expected | n | said bright | said dim | said dark / very dark | unknown | correct |", "|---|---|---|---|---|---|---|"]
        for expected in ["bright", "dim", "dark"] {
            let set = rows.filter { $0.expected == expected }
            guard !set.isEmpty else { continue }
            lines.append("| \(expected) | \(set.count) | \(set.filter { $0.level == "bright" }.count) | \(set.filter { $0.level == "dim" }.count) | \(set.filter { $0.level == "dark" || $0.level == "veryDark" }.count) | \(set.filter { $0.level == "unknown" }.count) | \(set.filter(matches).count) |")
        }
        lines += ["", "| file | scene | expected | scene EV | level | ISO | shutter | f | mean luma |", "|---|---|---|---|---|---|---|---|---|"]
        for row in rows.sorted(by: { ($0.ev ?? -99) > ($1.ev ?? -99) }) {
            lines.append("| \(row.file) | \(cell(row.scene, max: 40)) | \(row.expected) | \(row.ev.map { String(format: "%.1f", $0) } ?? "-") | \(matches(row) ? row.level : "**\(row.level)**") | \(row.iso.map { String(Int($0)) } ?? "-") | \(row.seconds.map { $0 >= 1 ? String(format: "%.1f s", $0) : "1/\(Int((1 / $0).rounded()))" } ?? "-") | \(row.fNumber.map { String($0) } ?? "-") | \(row.meanLuma) |")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Traffic lights

enum TrafficEval {
    struct Row: Encodable {
        let file: String
        let kind: String
        let country: String
        let expectedColor: String?
        let expectedShape: String
        let readings: [String]
        let status: String
        let said: String
        let verdict: String
    }

    /// Three "frames": the labelled box and two slightly shifted / resized ones (a detector's box moves a
    /// little from frame to frame), each read by the app's TrafficLightReader, then its 3-in-a-row tracker.
    static let jitters: [(dx: Double, dy: Double, scale: Double)] = [(0, 0, 1), (0.04, -0.03, 1.06), (-0.03, 0.04, 0.95)]

    static func run(media: URL) -> [Row] {
        Manifest.entries(media, feature: "traffic").compactMap { entry in
            let url = Manifest.url(media, entry)
            guard let image = Images.load(url), let pixels = PixelImage(cgImage: image), let housing = box(entry.label["box"])
            else { print("cannot load \(entry.file)"); return nil }
            var tracker = TrafficLightTracker()
            var readings: [String] = []
            for (index, jitter) in jitters.enumerated() {
                let width = housing.width * jitter.scale, height = housing.height * jitter.scale
                let crop = CGRect(x: housing.midX - width / 2 + jitter.dx * housing.width,
                                  y: housing.midY - height / 2 + jitter.dy * housing.height, width: width, height: height)
                guard let part = pixels.cropped(crop) else { continue }
                let reading = TrafficLightReader.read(part)
                readings.append("\(reading.color?.rawValue ?? "unclear")/\(reading.shape.rawValue)")
                _ = tracker.add(reading, at: Double(index) * 0.2)
            }
            let status = tracker.status(now: 0.4)
            let said = TrafficLightTracker.sentence(status, language: .english)
            let expected = entry.label["color"]?.string
            let verdict: String
            switch status {
            case let .stable(color, _):
                if expected == color.rawValue { verdict = "correct" }
                else if expected == nil { verdict = "false light" }
                else if color == .green { verdict = "DANGEROUS (said green)" }
                else { verdict = "wrong colour" }
            case .unsure, .notSeen:
                verdict = expected == nil ? "correct (unsure)" : "unsure"
            }
            let statusText: String = switch status {
            case .notSeen: "notSeen"
            case .unsure: "unsure"
            case let .stable(color, shape): "\(color.rawValue)/\(shape.rawValue)"
            }
            return Row(file: entry.file, kind: entry.label["kind"]?.string ?? "", country: entry.label["country"]?.string ?? "",
                       expectedColor: expected, expectedShape: entry.label["shape"]?.string ?? "", readings: readings,
                       status: statusText, said: said, verdict: verdict)
        }
    }

    static func report(_ rows: [Row]) -> String {
        var lines = ["| set | n | correct colour | “not sure” | wrong colour | said green when not green | shape right (of correct colour) |",
                     "|---|---|---|---|---|---|---|"]
        for (name, set) in [("red", rows.filter { $0.expectedColor == "red" }), ("amber", rows.filter { $0.expectedColor == "amber" }),
                            ("green", rows.filter { $0.expectedColor == "green" }), ("pedestrian figures", rows.filter { $0.kind == "pedestrian" }),
                            ("road (round)", rows.filter { $0.kind == "road" }), ("negatives (unlit / not a light)", rows.filter { $0.expectedColor == nil }),
                            ("all", rows)] where !set.isEmpty {
            let correct = set.filter { $0.verdict.hasPrefix("correct") }
            let wrong = set.filter { $0.verdict == "wrong colour" || $0.verdict == "false light" || $0.verdict.hasPrefix("DANGEROUS") }
            let dangerous = set.filter { $0.verdict.hasPrefix("DANGEROUS") || ($0.verdict == "false light" && $0.status.hasPrefix("green")) }
            let shapeRight = correct.filter { row in
                guard row.expectedColor != nil, let shape = row.status.split(separator: "/").last else { return false }
                return shape == row.expectedShape || (row.expectedShape == "arrow" || row.expectedShape == "other")
            }
            lines.append("| \(name) | \(set.count) | \(correct.count) | \(set.filter { $0.verdict == "unsure" }.count) | \(wrong.count) | \(dangerous.count) | \(shapeRight.count)/\(correct.filter { $0.expectedColor != nil }.count) |")
        }
        lines += ["", "| file | kind | country | expected | 3 frames | answer | verdict |", "|---|---|---|---|---|---|---|"]
        for row in rows {
            lines.append("| \(row.file) | \(row.kind) | \(row.country) | \(row.expectedColor ?? "none")/\(row.expectedShape) | \(row.readings.joined(separator: " ")) | \(row.status) | \(row.verdict) |")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Barcodes

enum BarcodeEval {
    struct Row: Encodable {
        let file: String
        let kind: String
        let expected: String?
        let found: [String]
        let verdict: String
        let lookup: String?
    }

    static func same(_ lhs: String, _ rhs: String) -> Bool {
        lhs.drop { $0 == "0" } == rhs.drop { $0 == "0" }
    }

    static func run(media: URL, lookups: Int) async -> [Row] {
        var rows: [Row] = []
        var lookupsLeft = lookups
        for entry in Manifest.entries(media, feature: "barcode") {
            let url = Manifest.url(media, entry)
            guard let image = Images.load(url), let buffer = Images.pixelBuffer(image) else { print("cannot load \(entry.file)"); continue }
            let found = await DocumentRecognizer.barcodes(in: SharpFrame(buffer: buffer, sharpness: 100, brightness: 0.5))
            let expected = entry.label["digits"]?.string
            let verdict: String
            if let first = found.first {
                verdict = expected.map { same($0, first) ? "correct" : "WRONG" } ?? "read (no label)"
            } else {
                verdict = "none found"
            }
            var lookup: String?
            if verdict == "correct", entry.label["kind"]?.string == "package_photo", lookupsLeft > 0, let code = found.first {
                lookupsLeft -= 1
                let product = await ProductLookup().product(for: code, language: .english)
                lookup = ProductLookup.sentence(product, language: .english)
            }
            rows.append(Row(file: entry.file, kind: entry.label["kind"]?.string ?? "", expected: expected, found: found,
                            verdict: verdict, lookup: lookup))
        }
        return rows
    }

    static func report(_ rows: [Row]) -> String {
        var lines = ["| set | n | read correctly | none found | wrong digits |", "|---|---|---|---|---|"]
        for (name, set) in [("package photos", rows.filter { $0.kind == "package_photo" }), ("generated", rows.filter { $0.kind == "generated" }), ("all", rows)] where !set.isEmpty {
            lines.append("| \(name) | \(set.count) | \(set.filter { $0.verdict == "correct" }.count) | \(set.filter { $0.verdict == "none found" }.count) | \(set.filter { $0.verdict == "WRONG" }.count) |")
        }
        lines += ["", "| file | kind | expected | found | verdict | Open Food Facts (spoken) |", "|---|---|---|---|---|---|"]
        for row in rows {
            lines.append("| \(row.file) | \(row.kind) | \(row.expected ?? "-") | \(row.found.joined(separator: ", ")) | \(row.verdict) | \(row.lookup ?? "") |")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Pointing

enum PointingEval {
    struct Row: Encodable {
        let file: String
        let expectedKind: String
        let target: String?
        let hands: Int
        let pointer: String
        let finding: String
        let said: String
        let verdict: String
    }

    static func run(media: URL) async -> [Row] {
        var rows: [Row] = []
        for entry in Manifest.entries(media, feature: "pointing") {
            let url = Manifest.url(media, entry)
            guard let image = Images.load(url), let buffer = Images.pixelBuffer(image) else { print("cannot load \(entry.file)"); continue }
            let size = CGSize(width: image.width, height: image.height)
            var request = DetectHumanHandPoseRequest()
            request.maximumHandCount = 2
            nonisolated(unsafe) let pixels = buffer
            let hands = (try? await request.perform(on: pixels, orientation: .up)) ?? []
            let pointer = await PointingFinder.pointer(in: buffer, size: size)
            let finding = await PointingFinder.find(in: SharpFrame(buffer: buffer, sharpness: 100, brightness: 0.5), items: [], language: .english)
            let said = PointingFinder.sentence(finding, language: .english, vocabulary: Vocabulary(items: [], defaultFocus: [])) ?? "(no hand: the question goes to the server)"
            let pointing = entry.label["pointing"]?.bool ?? false
            let kind = entry.label["target_kind"]?.string ?? "none"
            let target = entry.label["target"]?.string
            let near = (entry.label["nearby_words"]?.strings ?? []).map(TextMatch.normalise)
            let verdict: String
            switch finding {
            case .noHand:
                verdict = pointing ? "missed the finger" : "correct (no pointing hand)"
            case let .word(word, _):
                if !pointing { verdict = "FALSE pointer" }
                else if kind == "word", let target, TextMatch.normalise(word) == TextMatch.normalise(target) { verdict = "correct word" }
                else if kind == "word", near.contains(TextMatch.normalise(word)) { verdict = "near miss" }
                else { verdict = "wrong word" }
            case .object:
                verdict = pointing ? "object" : "FALSE pointer"
            case .nothing:
                verdict = !pointing ? "FALSE pointer (said not sure)" : kind == "word" ? "not sure (word missed)" : "not sure (no detections given)"
            }
            let pointerText = pointer.map { String(format: "tip %.0f,%.0f dir %.2f,%.2f len %.0f", $0.tip.x, $0.tip.y, $0.direction.dx, $0.direction.dy, $0.length) } ?? "none"
            let findingText: String = switch finding {
            case .noHand: "noHand"
            case let .word(word, line): "word \(word) | \(line)"
            case let .object(id): "object \(id)"
            case .nothing: "nothing"
            }
            rows.append(Row(file: entry.file, expectedKind: pointing ? kind : "not pointing", target: target, hands: hands.count,
                            pointer: pointerText, finding: findingText, said: said, verdict: verdict))
        }
        return rows
    }

    static func report(_ rows: [Row]) -> String {
        var counts: [String: Int] = [:]
        for row in rows { counts[row.verdict, default: 0] += 1 }
        var lines = ["| verdict | photos |", "|---|---|"]
        for (verdict, count) in counts.sorted(by: { $0.value > $1.value }) { lines.append("| \(verdict) | \(count) |") }
        lines += ["", "| file | expected | target | hands | pointer | finding | verdict |", "|---|---|---|---|---|---|---|"]
        for row in rows {
            lines.append("| \(row.file) | \(row.expectedKind) | \(row.target ?? "-") | \(row.hands) | \(row.pointer) | \(cell(row.finding, max: 70)) | \(row.verdict) |")
        }
        return lines.joined(separator: "\n")
    }
}
