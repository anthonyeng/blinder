import CoreVideo
import DataDetection
import Vision

/// Reads a page or a package on the phone with iOS 26's Vision document reader
/// (`RecognizeDocumentsRequest`: title, paragraphs, lists, tables, and the dates, phone numbers and
/// prices it detects), and finds retail barcodes (`DetectBarcodesRequest`, EAN-13 / EAN-8 / UPC-E;
/// UPC-A comes out as EAN-13 with a leading 0).
///
/// Languages: Vision's document and text readers both list English, French and Arabic (ar-Arab-SA)
/// among their `supportedRecognitionLanguages` on iOS/macOS 26 (checked on macOS 26.6, 2026-12-02);
/// `supportsArabic` asks the phone itself, and Arabic goes to the server's PaddleOCR when it says no.
nonisolated enum DocumentRecognizer {
    /// What one look at the page found.
    struct Reading: Sendable {
        let content: DocumentContent
        /// Retail barcodes' digits, best first.
        let barcodes: [String]
    }

    static var supportsArabic: Bool {
        RecognizeDocumentsRequest().supportedRecognitionLanguages.contains { $0.languageCode?.identifier == "ar" }
    }

    /// The app's language first, then the other two, as far as this phone reads them.
    static func languages(first: AppLanguage) -> [Locale.Language] {
        let supported = Set(RecognizeDocumentsRequest().supportedRecognitionLanguages.compactMap { $0.languageCode?.identifier })
        let order = [first] + AppLanguage.allCases.filter { $0 != first }
        return order.filter { supported.contains($0.rawValue) }.map { Locale.Language(identifier: $0.rawValue) }
    }

    static func read(_ buffer: CVPixelBuffer, language: AppLanguage) async throws -> Reading {
        var request = RecognizeDocumentsRequest()
        request.textRecognitionOptions.recognitionLanguages = languages(first: language)
        request.textRecognitionOptions.automaticallyDetectLanguage = true
        request.textRecognitionOptions.useLanguageCorrection = true
        request.barcodeDetectionOptions.enabled = false // the barcode request below looks at the whole picture
        // The pipeline never writes to a frame after rendering it (FramePipeline), so two requests may
        // read it at once; the compiler can't see that through CVPixelBuffer.
        nonisolated(unsafe) let pixels = buffer
        async let documents = request.perform(on: pixels, orientation: .up)
        let frame = SharpFrame(buffer: pixels, sharpness: 0, brightness: 0)
        async let codes = barcodes(in: frame)
        let observations = try await documents
        let content = observations.first.map(content(of:)) ?? DocumentContent(title: nil, blocks: [], data: [], lineBoxes: [])
        return Reading(content: content, barcodes: await codes)
    }

    /// EAN / UPC barcodes anywhere in the picture (a failure just means none).
    static func barcodes(in frame: SharpFrame) async -> [String] {
        var request = DetectBarcodesRequest()
        request.symbologies = [.ean13, .ean8, .upce]
        nonisolated(unsafe) let pixels = frame.buffer // read-only, see `read`
        let found = (try? await request.perform(on: pixels, orientation: .up)) ?? []
        return found.sorted { $0.confidence > $1.confidence }
            .compactMap { $0.payloadString.flatMap(ProductLookup.retailCode) }
    }

    /// Vision's document as plain values (boxes flipped to the app's top-left origin).
    static func content(of observation: DocumentObservation) -> DocumentContent {
        let document = observation.document
        let title = document.title.map { (text: $0.transcript, box: topLeft($0.boundingRegion.boundingBox.cgRect)) }
        let paragraphs = document.paragraphs.map { (text: $0.transcript, box: topLeft($0.boundingRegion.boundingBox.cgRect)) }
        let lists = document.lists.map { list in
            (items: list.items.map(\.itemString), box: topLeft(list.boundingRegion.boundingBox.cgRect))
        }
        let tables = document.tables.map { table in
            (rows: table.rows.map { row in row.map { $0.content.text.transcript } },
             box: topLeft(table.boundingRegion.boundingBox.cgRect))
        }
        let text = document.text
        let data: [DocumentContent.DataItem] = text.detectedData.compactMap { found in
            guard let range = found.match.range, let kind = kind(of: found.match.details) else { return nil }
            return DocumentContent.DataItem(kind: kind, text: String(text.transcript[range]))
        }
        let lines = text.lines.map { topLeft($0.boundingBox.cgRect) }
        return DocumentContent.assemble(title: title, paragraphs: paragraphs, lists: lists, tables: tables,
                                        data: data, lineBoxes: lines)
    }

    static func kind(of details: DataDetector.Match.SemanticDetails) -> DocumentContent.DataKind? {
        switch details {
        case .calendarEvent: .date
        case .phoneNumber: .phone
        case .moneyAmount: .price
        case .postalAddress: .address
        case .emailAddress: .email
        case .link: .link
        default: nil
        }
    }

    /// Vision's normalised rectangles start at the bottom left; the app's at the top left.
    static func topLeft(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: 1 - rect.maxY, width: rect.width, height: rect.height)
    }
}
