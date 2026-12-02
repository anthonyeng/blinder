import CoreImage
import Foundation

/// One thing Blinder says, in a voice ("Say continue to hear more." in the app's language, a French
/// menu in the French voice).
nonisolated struct LocalSpeech: Sendable, Equatable {
    let text: String
    let language: AppLanguage
}

/// Answers some spoken questions on the phone, with the camera's own frames, instead of the server
/// (`VisionQuestion`): "What am I pointing at?" (Pointing/), "Read this" and barcodes (Documents/), and
/// "Continue" for the rest of a long text. Each is behind its Settings switch (`VisionFeature`), read
/// at the moment of the question. Wired in by AppModel through `AskCoordinator.localAnswer`; what it
/// says goes through the phone's voice and its "safe" filter (LocalVoice), like every answer.
final class NativeVisionAnswers {
    /// A long text waiting for "continue" (forgotten after 5 minutes or a new reading).
    struct PendingText {
        var parts: [String]
        let language: AppLanguage
        let at: Date
    }

    static let pendingLifetime: TimeInterval = 300
    /// The burst "Read this" picks its sharpest frame from (the document must not shake).
    static let readBurst = 1.0
    static let pointBurst = 0.5
    /// A package's label shorter than this (words) is read after its product name.
    static let shortLabelWords = 40

    private let pipeline: FramePipeline
    private let sessionID: String
    private let defaults: UserDefaults
    private let lookup: ProductLookup
    /// The latest detection packet (StreamController.detections), for "pointing at an object".
    var detections: () -> DetectionResult? = { nil }
    var isCameraRunning: () -> Bool = { false }
    var apiProvider: () -> APIClient? = { nil }
    private(set) var pending: PendingText?

    init(pipeline: FramePipeline, sessionID: String, defaults: UserDefaults = .standard, lookup: ProductLookup = ProductLookup()) {
        self.pipeline = pipeline
        self.sessionID = sessionID
        self.defaults = defaults
        self.lookup = lookup
    }

    /// The work that answers `question` on the phone, or nil: ask the server as usual.
    func answer(for question: String, language: AppLanguage) -> ((AskCoordinator) async -> Void)? {
        guard let intent = VisionQuestion.parse(question) else { return nil }
        switch intent {
        case .continueReading:
            guard VisionFeature.documents.isOn(defaults), let pending, !pending.parts.isEmpty,
                  Date().timeIntervalSince(pending.at) < Self.pendingLifetime else { return nil }
            return { [weak self] ask in await self?.continueReading(ask) }
        case .read, .product:
            guard VisionFeature.documents.isOn(defaults), isCameraRunning() else { return nil }
            if language == .arabic, !DocumentRecognizer.supportsArabic {
                // This phone's Vision can't read Arabic: the server's PaddleOCR can (with a sharp frame).
                return { [weak self] ask in await self?.askServerWithSharpFrame(question, ask) }
            }
            return { [weak self] ask in await self?.read(intent, ask) }
        case .pointing:
            guard VisionFeature.pointing.isOn(defaults), isCameraRunning() else { return nil }
            return { [weak self] ask in await self?.point(question, ask) }
        }
    }

    // MARK: - Pointing

    private func point(_ question: String, _ ask: AskCoordinator) async {
        let started = ContinuousClock.now
        guard let frame = await pipeline.sharpestFrame(within: Self.pointBurst) else {
            await ask.ask(question, speakAloud: true)
            return
        }
        let items = freshItems()
        let finding = await PointingFinder.find(in: frame, items: items, language: ask.language)
        Log.pipeline.info("Pointing: \(String(describing: finding), privacy: .private) in \(Self.ms(since: started)) ms")
        guard !Task.isCancelled else { return }
        guard let sentence = PointingFinder.sentence(finding, language: ask.language) else {
            await ask.ask(question, speakAloud: true) // no hand in view: a normal question
            return
        }
        await ask.speakLocal([LocalSpeech(text: sentence, language: ask.language)])
    }

    /// The latest packet's items when it is at most 1.5 s old.
    private func freshItems() -> [DetectionPacket.Item] {
        guard let packet = detections()?.packet,
              Date().timeIntervalSince1970 * 1000 - Double(packet.t) <= 1500 else { return [] }
        return packet.items
    }

    // MARK: - Reading

    private func read(_ intent: VisionQuestion, _ ask: AskCoordinator) async {
        let language = ask.language
        pending = nil
        let started = ContinuousClock.now
        guard var frame = await pipeline.sharpestFrame(within: Self.readBurst) else {
            await ask.speakLocal([LocalSpeech(text: L10n.string("The camera is not sending pictures. Start the camera and ask again.", language),
                                              language: language)])
            return
        }
        if frame.sharpness < FramingAdvice.minSharpness {
            // Blurry: ask to hold still, and look again while it is said.
            await ask.speakLocal([LocalSpeech(text: L10n.string("Hold still.", language), language: language)], final: false)
            if let again = await pipeline.sharpestFrame(within: Self.readBurst), again.sharpness > frame.sharpness {
                frame = again
            }
        }
        guard !Task.isCancelled else { return }
        let reading: DocumentRecognizer.Reading
        do {
            reading = try await DocumentRecognizer.read(frame.buffer, language: language)
        } catch {
            Log.pipeline.error("Document reading failed: \(error.localizedDescription, privacy: .public)")
            reading = DocumentRecognizer.Reading(content: DocumentContent(title: nil, blocks: [], data: [], lineBoxes: []), barcodes: [])
        }
        let blocks = reading.content.blocks.count
        Log.pipeline.info("Read: \(blocks) blocks, \(reading.barcodes.count) barcodes, sharpness \(Int(frame.sharpness)), \(Self.ms(since: started)) ms")
        guard !Task.isCancelled else { return }
        var speech = await productSpeech(intent, reading: reading, language: language)
        if intent == .product {
            await ask.speakLocal(speech)
            return
        }
        speech += textSpeech(reading.content, sharpness: frame.sharpness, brightness: frame.brightness,
                             language: language, saidProduct: !speech.isEmpty)
        await ask.speakLocal(speech)
    }

    /// The product name first: always for "What product is this?", and for "Read this" on a short label.
    private func productSpeech(_ intent: VisionQuestion, reading: DocumentRecognizer.Reading, language: AppLanguage) async -> [LocalSpeech] {
        guard let code = reading.barcodes.first else {
            return intent == .product
                ? [LocalSpeech(text: L10n.string("I can't find a barcode. Turn the package slowly and ask again.", language), language: language)]
                : []
        }
        guard intent == .product || DocumentScript.words(reading.content.allText) < Self.shortLabelWords else { return [] }
        let product = await lookup.product(for: code, language: language)
        return [LocalSpeech(text: ProductLookup.sentence(product, language: language), language: language)]
    }

    /// The framing advice, then the first part (in the page's language), then "Say continue…".
    func textSpeech(_ content: DocumentContent, sharpness: Double, brightness: Double, language: AppLanguage,
                    saidProduct: Bool) -> [LocalSpeech] {
        let advice = FramingAdvice.advice(lineBoxes: content.lineBoxes, sharpness: sharpness, brightness: brightness)
        guard !content.isEmpty else {
            // A product was named: no need to say there is no text.
            guard !saidProduct, let sentence = advice.sentence(language) else { return [] }
            return [LocalSpeech(text: sentence, language: language)]
        }
        var speech: [LocalSpeech] = []
        if let sentence = advice.sentence(language) { speech.append(LocalSpeech(text: sentence, language: language)) }
        let voice = DocumentScript.spokenLanguage(for: content.allText, fallback: language)
        let parts = DocumentScript.parts(DocumentScript.units(content, language: voice))
        guard let first = parts.first else { return speech }
        speech.append(LocalSpeech(text: first, language: voice))
        if parts.count > 1 {
            pending = PendingText(parts: Array(parts.dropFirst()), language: voice, at: Date())
            speech.append(LocalSpeech(text: L10n.string("Say continue to hear more.", language), language: language))
        }
        return speech
    }

    private func continueReading(_ ask: AskCoordinator) async {
        guard var text = pending, !text.parts.isEmpty else { return }
        let part = text.parts.removeFirst()
        var speech = [LocalSpeech(text: part, language: text.language)]
        if text.parts.isEmpty {
            pending = nil
            speech.append(LocalSpeech(text: L10n.string("That is the end of the text.", ask.language), language: ask.language))
        } else {
            pending = PendingText(parts: text.parts, language: text.language, at: Date())
            speech.append(LocalSpeech(text: L10n.string("Say continue to hear more.", ask.language), language: ask.language))
        }
        await ask.speakLocal(speech)
    }

    // MARK: - Arabic without the phone's reader

    /// Sends the sharpest frame of a burst to the server (POST /api/frames, faces already blurred),
    /// then asks the question there as usual: PaddleOCR reads Arabic.
    private func askServerWithSharpFrame(_ question: String, _ ask: AskCoordinator) async {
        if let frame = await pipeline.sharpestFrame(within: Self.readBurst), let api = apiProvider(),
           let jpeg = Self.jpeg(frame.buffer) {
            let scores = FrameScores(sharpness: frame.sharpness, brightness: frame.brightness, novelty: 1)
            _ = try? await api.uploadFrame(jpeg: jpeg, capturedAt: Date(), sessionID: sessionID, scores: scores)
        }
        guard !Task.isCancelled else { return }
        await ask.ask(question, speakAloud: true)
    }

    private static func jpeg(_ buffer: CVPixelBuffer) -> Data? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CIContext().jpegRepresentation(
            of: CIImage(cvPixelBuffer: buffer), colorSpace: colorSpace,
            options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.8]
        )
    }

    private static func ms(since start: ContinuousClock.Instant) -> Int {
        Int((ContinuousClock.now - start) / .milliseconds(1))
    }
}
