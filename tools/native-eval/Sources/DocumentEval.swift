import CoreGraphics
import Foundation

/// "Read this" on real pages: the app's DocumentRecognizer (Vision RecognizeDocumentsRequest) on the photo
/// as a camera frame, then the app's DocumentScript order. Measured against phrases copied from each page.
enum DocumentEval {
    struct Row: Encodable {
        let file: String
        let language: String
        let kind: String
        let phrases: Int
        let found: Int
        /// Found phrases said in the page's order (pairs in order / pairs).
        let order: Double
        let titleOK: Bool?
        let spokenLanguage: String
        let advice: String
        let duplicateUnits: Int
        let words: Int
        let parts: Int
        let firstPart: String
        let missing: [String]
        let seconds: Double
    }

    static func run(media: URL, appLanguage override: AppLanguage? = nil) async -> [Row] {
        var rows: [Row] = []
        for entry in Manifest.entries(media, feature: "document") {
            let url = Manifest.url(media, entry)
            guard let image = Images.load(url), let buffer = Images.pixelBuffer(image), let pixels = PixelImage(cgImage: image)
            else { print("cannot load \(entry.file)"); continue }
            let languageCode = entry.label["language"]?.string ?? "en"
            let pageLanguage = AppLanguage(rawValue: languageCode) ?? .english
            let language = override ?? pageLanguage
            let started = Date()
            let reading: DocumentRecognizer.Reading
            do {
                reading = try await DocumentRecognizer.read(buffer, language: language)
            } catch {
                print("\(entry.file): \(error)")
                continue
            }
            let seconds = Date().timeIntervalSince(started)
            let content = reading.content
            let voice = DocumentScript.spokenLanguage(for: content.allText, fallback: language)
            let units = DocumentScript.units(content, language: voice)
            let parts = DocumentScript.parts(units)
            let spoken = units.joined(separator: " ")
            let advice = FramingAdvice.advice(lineBoxes: content.lineBoxes, sharpness: 100, brightness: Images.meanLuma(pixels))
            let phrases = entry.label["phrases"]?.strings ?? []
            let haystack = TextMatch.normalise(spoken)
            var positions: [Int] = []
            var missing: [String] = []
            for phrase in phrases {
                if let position = TextMatch.find(TextMatch.normalise(phrase), in: haystack) {
                    positions.append(position)
                } else {
                    missing.append(phrase)
                }
            }
            var inOrder = 0, pairs = 0
            for i in positions.indices {
                for j in positions.indices where j > i {
                    pairs += 1
                    if positions[i] <= positions[j] { inOrder += 1 }
                }
            }
            var titleOK: Bool?
            if let title = entry.label["title"]?.string, !title.isEmpty {
                let first = TextMatch.normalise(units.prefix(2).joined(separator: " "))
                titleOK = TextMatch.find(TextMatch.normalise(title), in: first) != nil
            }
            let normalisedUnits = units.map(TextMatch.normalise).filter { $0.count >= 8 }
            let duplicates = normalisedUnits.count - Set(normalisedUnits).count
            rows.append(Row(file: entry.file, language: languageCode, kind: entry.label["kind"]?.string ?? "",
                            phrases: phrases.count, found: phrases.count - missing.count,
                            order: pairs > 0 ? Double(inOrder) / Double(pairs) : 1, titleOK: titleOK,
                            spokenLanguage: voice.rawValue, advice: "\(advice)", duplicateUnits: duplicates,
                            words: DocumentScript.words(spoken), parts: parts.count, firstPart: parts.first ?? "",
                            missing: missing, seconds: seconds))
        }
        return rows
    }

    static func report(_ rows: [Row]) -> String {
        var lines: [String] = []
        lines.append("| language | pages | phrases found | phrase recall | order (pairs in order) | title first | voice = page language | duplicate sentences | “cut off” advice |")
        lines.append("|---|---|---|---|---|---|---|---|---|")
        for language in ["en", "fr", "ar", "all"] {
            let set = language == "all" ? rows : rows.filter { $0.language == language }
            guard !set.isEmpty else { continue }
            let phrases = set.reduce(0) { $0 + $1.phrases }, found = set.reduce(0) { $0 + $1.found }
            let order = set.map(\.order).reduce(0, +) / Double(set.count)
            let titled = set.compactMap(\.titleOK)
            let voice = set.filter { $0.spokenLanguage == $0.language }.count
            let duplicates = set.reduce(0) { $0 + $1.duplicateUnits }
            let cut = set.filter { $0.advice == "moveBack" }.count
            lines.append("| \(language) | \(set.count) | \(found)/\(phrases) | \(String(format: "%.0f %%", 100 * Double(found) / Double(max(phrases, 1)))) | \(String(format: "%.2f", order)) | \(titled.filter { $0 }.count)/\(titled.count) | \(voice)/\(set.count) | \(duplicates) | \(cut) |")
        }
        lines.append("")
        lines.append("| file | lang | kind | found | order | title | voice | advice | dup | words | s | missing phrases | first part (start) |")
        lines.append("|---|---|---|---|---|---|---|---|---|---|---|---|---|")
        for row in rows {
            lines.append("| \(row.file) | \(row.language) | \(row.kind) | \(row.found)/\(row.phrases) | \(String(format: "%.2f", row.order)) | \(row.titleOK.map { $0 ? "yes" : "NO" } ?? "-") | \(row.spokenLanguage) | \(row.advice) | \(row.duplicateUnits) | \(row.words) | \(String(format: "%.1f", row.seconds)) | \(cell(row.missing.joined(separator: " · "), max: 120)) | \(cell(row.firstPart, max: 110)) |")
        }
        return lines.joined(separator: "\n")
    }
}

/// Phrase matching that forgives OCR's small slips (one wrong letter in five).
enum TextMatch {
    static func normalise(_ text: String) -> String {
        var text = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        // Arabic: tashkeel and tatweel out, alef / yeh / teh marbuta forms unified.
        text = String(text.unicodeScalars.filter { !(0x064B...0x065F).contains($0.value) && $0.value != 0x0640 && $0.value != 0x0670 }
            .map(Character.init))
        let map: [Character: Character] = ["أ": "ا", "إ": "ا", "آ": "ا", "ٱ": "ا", "ى": "ي", "ة": "ه", "ؤ": "و", "ئ": "ي",
                                           "’": "'", "‘": "'", "œ": "o"]
        text = String(text.map { map[$0] ?? $0 })
        let kept = text.map { $0.isLetter || $0.isNumber ? $0 : " " }
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    /// Start index (in characters) of the best match of `needle` in `haystack` when its edit distance is at
    /// most a fifth of the needle's length.
    static func find(_ needle: String, in haystack: String) -> Int? {
        guard !needle.isEmpty else { return nil }
        if let range = haystack.range(of: needle) { return haystack.distance(from: haystack.startIndex, to: range.lowerBound) }
        let pattern = Array(needle), text = Array(haystack)
        let allowed = max(1, pattern.count / 5)
        guard !text.isEmpty else { return nil }
        // Approximate substring matching (Sellers): previous[j] = cost of matching pattern prefix ending at text j.
        var previous = [Int](repeating: 0, count: text.count + 1)
        var starts = Array(0...text.count)
        for i in 1...pattern.count {
            var current = [Int](repeating: i, count: text.count + 1)
            var currentStarts = [Int](repeating: 0, count: text.count + 1)
            for j in 1...text.count {
                let substitute = previous[j - 1] + (pattern[i - 1] == text[j - 1] ? 0 : 1)
                let delete = previous[j] + 1
                let insert = current[j - 1] + 1
                if substitute <= delete, substitute <= insert {
                    current[j] = substitute; currentStarts[j] = starts[j - 1]
                } else if delete <= insert {
                    current[j] = delete; currentStarts[j] = starts[j]
                } else {
                    current[j] = insert; currentStarts[j] = currentStarts[j - 1]
                }
            }
            previous = current
            starts = currentStarts
        }
        guard let best = previous.indices.dropFirst().min(by: { previous[$0] < previous[$1] }), previous[best] <= allowed else { return nil }
        return starts[best]
    }
}
