import CoreGraphics
import Foundation
import NaturalLanguage

/// What Vision's document reader found on a page (Documents/DocumentRecognizer.swift), as plain values,
/// so the reading order can be unit-tested without a camera. Boxes are normalised, top-left origin.
nonisolated struct DocumentContent: Sendable, Equatable {
    enum Block: Sendable, Equatable {
        case paragraph(String)
        case list([String])
        /// Rows of cells, top to bottom, left to right.
        case table([[String]])
    }

    struct Placed: Sendable, Equatable {
        let block: Block
        let box: CGRect
    }

    enum DataKind: Int, Sendable, Equatable, CaseIterable {
        case date, phone, price, address, email, link
    }

    struct DataItem: Sendable, Equatable {
        let kind: DataKind
        /// The words on the page ("until 14 December 2026", "+1 415 555 0132", "$2.50").
        let text: String
    }

    var title: String?
    /// The title first is not in here; paragraphs, lists and tables in reading order.
    var blocks: [Placed]
    var data: [DataItem]
    /// Every text line's box, for the framing advice (is the page cut off by the picture's edge?).
    var lineBoxes: [CGRect]

    var isEmpty: Bool { (title ?? "").isEmpty && blocks.isEmpty }

    var hasTable: Bool {
        blocks.contains { if case .table = $0.block { true } else { false } }
    }

    /// All the words, for the language guess.
    var allText: String {
        ([title ?? ""] + blocks.map { placed in
            switch placed.block {
            case let .paragraph(text): text
            case let .list(items): items.joined(separator: " ")
            case let .table(rows): rows.flatMap(\.self).joined(separator: " ")
            }
        }).joined(separator: " ")
    }

    /// Vision lists the title, every list item and every table cell AGAIN as paragraphs (measured on a
    /// menu, 2026-12-02: 19 "paragraphs" for 1 title, 1 paragraph, 1 heading, a 3-item list and a 4x3
    /// table). In Vision's paragraph order: a paragraph inside a list or table brings that list or table
    /// in (once), the title's own paragraph is dropped, the rest stay; lists and tables no paragraph
    /// pointed to come last, top to bottom.
    static func assemble(title: (text: String, box: CGRect)?, paragraphs: [(text: String, box: CGRect)], // swiftlint:disable:this function_parameter_count
                         lists: [(items: [String], box: CGRect)], tables: [(rows: [[String]], box: CGRect)],
                         data: [DataItem], lineBoxes: [CGRect]) -> DocumentContent {
        let containers: [Placed] = lists.map { Placed(block: .list($0.items), box: $0.box) }
            + tables.map { Placed(block: .table($0.rows), box: $0.box) }
        var emitted = Set<Int>()
        var blocks: [Placed] = []
        let titleText = title.map { normalised($0.text) }
        for paragraph in paragraphs {
            var text = paragraph.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if let titleText, normalised(text) == titleText, title.map({ contains($0.box, paragraph.box) }) ?? false {
                continue
            }
            // The title can also be the first line of a longer paragraph (measured on a real receipt): said once.
            if let title, contains(paragraph.box, title.box), let rest = withoutTitle(text, title: title.text) {
                text = rest
            }
            if let index = containers.indices.first(where: { contains(containers[$0].box, paragraph.box) }) {
                if emitted.insert(index).inserted { blocks.append(containers[index]) }
                continue
            }
            blocks.append(Placed(block: .paragraph(text), box: paragraph.box))
        }
        let rest = containers.indices.filter { !emitted.contains($0) }.map { containers[$0] }
            .sorted { $0.box.minY < $1.box.minY }
        let cleanTitle = title?.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return DocumentContent(title: cleanTitle?.isEmpty == false ? cleanTitle : nil, blocks: blocks + rest,
                               data: data, lineBoxes: lineBoxes)
    }

    /// The paragraph without the title at its start, or nil when it does not start with it (or is only the title).
    static func withoutTitle(_ text: String, title: String) -> String? {
        let words = text.split(whereSeparator: \.isWhitespace)
        let titleWords = title.split(whereSeparator: \.isWhitespace).count
        guard titleWords > 0, words.count > titleWords,
              normalised(words.prefix(titleWords).joined(separator: " ")) == normalised(title) else { return nil }
        return words.dropFirst(titleWords).joined(separator: " ")
    }

    /// Whether the centre of `inner` lies in `outer` (grown by 1 % for rounding).
    static func contains(_ outer: CGRect, _ inner: CGRect) -> Bool {
        outer.insetBy(dx: -0.01, dy: -0.01).contains(CGPoint(x: inner.midX, y: inner.midY))
    }

    private static func normalised(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}

/// Turns a page into what Blinder says, in a sensible order: the title, then the paragraphs, lists and
/// tables as they come on the page (tables row by row, with their column names when the first row is a
/// header), then the dates, phone numbers and prices it found. Long texts are cut into parts: the first
/// is read, then "Say continue to hear more."
nonisolated enum DocumentScript {
    /// About 30 s of speech per part.
    static let wordsPerPart = 70
    /// Prices read out in the summary at most (a menu's table already read them all).
    static let maxDataItems = 6

    /// The units to say, in order (each ends like a sentence, so the voice pauses).
    static func units(_ content: DocumentContent, language: AppLanguage) -> [String] {
        var units: [String] = []
        if let title = content.title { units.append(sentence(title)) }
        for placed in content.blocks {
            switch placed.block {
            case let .paragraph(text):
                units.append(sentence(text))
            case let .list(items):
                let clean = items.map(trimmed).filter { !$0.isEmpty }
                guard !clean.isEmpty else { continue }
                let count = String(clean.count)
                units.append(L10n.string("A list of \(count) items:", language))
                units += clean.map(sentence)
            case let .table(rows):
                units += tableUnits(rows, language: language)
            }
        }
        units += dataUnits(content.data, skipPrices: content.hasTable, language: language)
        return units
    }

    /// A table row by row. With a header row (words only, as long as the other rows), each row is read
    /// with its column names: "Espresso: Small $2.50, Large $3.20."
    static func tableUnits(_ rows: [[String]], language: AppLanguage) -> [String] {
        let rows = rows.map { $0.map(trimmed) }.filter { $0.contains { !$0.isEmpty } }
        guard !rows.isEmpty else { return [] }
        let rowCount = String(rows.count)
        var units = [L10n.string("A table with \(rowCount) rows.", language)]
        let header = rows[0]
        let hasHeader = rows.count >= 2 && header.count >= 2 && header.allSatisfy { !$0.isEmpty }
            && !header.joined().contains(where: \.isNumber) && rows.dropFirst().allSatisfy { $0.count == header.count }
        if hasHeader {
            units.append(sentence(header.joined(separator: ", ")))
            for row in rows.dropFirst() {
                let cells = zip(header.dropFirst(), row.dropFirst()).compactMap { name, value in
                    value.isEmpty ? nil : "\(name) \(value)"
                }
                let lead = row[0].isEmpty ? "" : row[0] + ": "
                units.append(sentence(lead + cells.joined(separator: ", ")))
            }
        } else {
            for (index, row) in rows.enumerated() {
                let cells = row.filter { !$0.isEmpty }.joined(separator: ", ")
                let number = String(index + 1)
                units.append(L10n.string("Row \(number):", language) + " " + sentence(cells))
            }
        }
        return units
    }

    /// Dates, phone numbers, prices (not when a table already read them), addresses, emails, links:
    /// each kind once, in that order, at most `maxDataItems` values each. A "date" without a digit
    /// ("Today's specials") is not one.
    static func dataUnits(_ data: [DocumentContent.DataItem], skipPrices: Bool, language: AppLanguage) -> [String] {
        var units: [String] = []
        for kind in DocumentContent.DataKind.allCases {
            if kind == .price, skipPrices { continue }
            var seen = Set<String>()
            let values = data.filter { $0.kind == kind }.map { trimmed($0.text) }
                .filter { !$0.isEmpty && (kind != .date || $0.contains(where: \.isNumber)) }
                .filter { seen.insert($0.lowercased()).inserted }
            guard !values.isEmpty else { continue }
            var list = values.prefix(maxDataItems).joined(separator: ", ")
            if values.count > maxDataItems {
                let more = String(values.count - maxDataItems)
                list += " " + L10n.string("and \(more) more", language)
            }
            let line = switch kind {
            case .date: L10n.string("Dates: \(list).", language)
            case .phone: L10n.string("Phone numbers: \(list).", language)
            case .price: L10n.string("Prices: \(list).", language)
            case .address: L10n.string("Addresses: \(list).", language)
            case .email: L10n.string("Emails: \(list).", language)
            case .link: L10n.string("Links: \(list).", language)
            }
            units.append(line)
        }
        return units
    }

    /// The units cut into parts of about `wordsPerPart` words, at unit (sentence) boundaries; a unit
    /// longer than a part is cut between its sentences, then between words.
    static func parts(_ units: [String], wordsPerPart: Int = wordsPerPart) -> [String] {
        var pieces: [String] = []
        for unit in units {
            if words(unit) <= wordsPerPart {
                pieces.append(unit)
                continue
            }
            for sentence in SafetyFilter.splitSentences(unit) {
                if words(sentence) <= wordsPerPart {
                    pieces.append(sentence)
                } else {
                    let all = sentence.split(separator: " ").map(String.init)
                    pieces += stride(from: 0, to: all.count, by: wordsPerPart).map {
                        all[$0..<min($0 + wordsPerPart, all.count)].joined(separator: " ")
                    }
                }
            }
        }
        var parts: [String] = []
        var current: [String] = []
        var count = 0
        for piece in pieces {
            let size = words(piece)
            if count + size > wordsPerPart, !current.isEmpty {
                parts.append(current.joined(separator: " "))
                current = []
                count = 0
            }
            current.append(piece)
            count += size
        }
        if !current.isEmpty { parts.append(current.joined(separator: " ")) }
        return parts
    }

    /// The language to read the page in: the page's own when it is one of ours (a French menu in a
    /// French voice), else the app's. A page at least 40 % in Arabic letters is read in Arabic: an English or
    /// French voice cannot say Arabic letters at all, an Arabic voice can read the Latin words (a real bilingual
    /// "Information استعلامات" sign was read in French, tools/native-eval).
    static func spokenLanguage(for text: String, fallback: AppLanguage) -> AppLanguage {
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        let arabic = letters.filter { (0x0600...0x06FF).contains($0.value) || (0xFB50...0xFEFF).contains($0.value) }
        if letters.count >= 4, Double(arabic.count) >= 0.4 * Double(letters.count) { return .arabic }
        guard text.count >= 12, let guess = NLLanguageRecognizer.dominantLanguage(for: text) else { return fallback }
        return switch guess {
        case .english: .english
        case .french: .french
        case .arabic: .arabic
        default: fallback
        }
    }

    static func words(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }

    static func trimmed(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Ends with . ! ? : (or the Arabic question mark) so the voice pauses after it.
    static func sentence(_ text: String) -> String {
        let clean = trimmed(text)
        guard let last = clean.last else { return clean }
        return ".!?:;؟…".contains(last) ? clean : clean + "."
    }
}

/// How to hold the page better, from the picture the reader got (Documents/).
nonisolated enum FramingAdvice: Equatable, Sendable {
    case none
    /// Text runs off the picture's edge: "Move the phone back a little."
    case moveBack
    /// Nothing readable and the burst's sharpest frame is still blurry: "Hold still."
    case holdStill
    case tooDark
    /// Sharp, bright, and still no text.
    case noText

    /// A text line this close to the picture's edge (normalised) runs off it.
    static let edgeMargin: CGFloat = 0.015
    /// Same scale as the keep filter (Laplacian variance): below this a page is too blurry to read.
    static let minSharpness = 60.0
    static let minBrightness = 0.12

    static func advice(lineBoxes: [CGRect], sharpness: Double, brightness: Double) -> FramingAdvice {
        guard !lineBoxes.isEmpty else {
            if brightness < minBrightness { return .tooDark }
            if sharpness < minSharpness { return .holdStill }
            return .noText
        }
        let cut = lineBoxes.contains { box in
            box.minX <= edgeMargin || box.minY <= edgeMargin || box.maxX >= 1 - edgeMargin || box.maxY >= 1 - edgeMargin
        }
        return cut ? .moveBack : .none
    }

    func sentence(_ language: AppLanguage) -> String? {
        switch self {
        case .none: nil
        case .moveBack: L10n.string("Part of the page is cut off. Move the phone back a little.", language)
        case .holdStill: L10n.string("The picture is blurry. Hold still and ask again.", language)
        case .tooDark: L10n.string("It is too dark to read. Turn on a light and ask again.", language)
        case .noText: L10n.string("I can't find any text. Hold the page about 30 centimetres in front of the camera.", language)
        }
    }
}
