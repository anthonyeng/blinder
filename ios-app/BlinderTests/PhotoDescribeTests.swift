import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Blinder

/// "Describe a photo someone sent" (Photos/): the spoken commands in EN/FR/AR, the photo made ready
/// (shrunk, metadata gone), and the whole path with the library, the clipboard, the server and the
/// phone's own model replaced by fakes.
@MainActor
final class PhotoDescribeTests: XCTestCase {
    // MARK: - Commands

    func testLastPhotoCommands() {
        for text in ["Describe my last photo", "describe my last photo please", "Can you describe the last picture?",
                     "Décris ma dernière photo", "Décris-moi ma dernière photo", "décrivez ma dernière photo",
                     "صف آخر صورة", "صف لي آخر صورة من فضلك", "صِف آخر صورة"] {
            XCTAssertEqual(PhotoCommands.parse(text), .lastPhoto, text)
        }
    }

    func testCopiedImageCommands() {
        for text in ["Describe what I copied", "describe the copied image", "Décris ce que j'ai copié",
                     "décris l'image copiée", "صف ما نسخته", "صف الصورة المنسوخة"] {
            XCTAssertEqual(PhotoCommands.parse(text), .copiedImage, text)
        }
    }

    func testQuestionsAboutPhotosStillGoToTheServer() {
        for text in ["Describe the street", "What is in front of me?", "Describe my last photo of the beach to me",
                     "Décris la photo sur le mur", "ما هذه الصورة على الحائط", "photo"] {
            XCTAssertNil(PhotoCommands.parse(text), text)
        }
    }

    // MARK: - The photo made ready

    func testAPhotoIsShrunkReencodedAndStrippedOfItsLocation() throws {
        let original = try Self.jpegWithGPS(width: 3000, height: 2000)
        XCTAssertNotNil(Self.properties(original)?[kCGImagePropertyGPSDictionary], "the test photo carries a GPS position")
        let photo = try XCTUnwrap(PhotoImage(data: original))
        XCTAssertEqual(photo.image.width, 1600)
        XCTAssertEqual(photo.image.height, 1067)
        let sent = try XCTUnwrap(Self.properties(photo.jpeg))
        XCTAssertEqual(sent[kCGImagePropertyPixelWidth] as? Int, 1600)
        XCTAssertNil(sent[kCGImagePropertyGPSDictionary], "the location never leaves the phone")
        XCTAssertLessThan(photo.jpeg.count, 6 * 1024 * 1024)
        XCTAssertNil(PhotoImage(data: Data("not a picture".utf8)))
    }

    func testASmallPhotoIsNotEnlarged() throws {
        let photo = try XCTUnwrap(PhotoImage(data: Self.jpegWithGPS(width: 640, height: 480)))
        XCTAssertEqual(photo.image.width, 640)
    }

    // MARK: - The whole path, with fakes

    private func makeDescriber(defaults: UserDefaults? = nil) throws -> (PhotoDescriber, Fakes) {
        let fakes = Fakes()
        let suite = try XCTUnwrap(UserDefaults(suiteName: "photo-tests-\(UUID().uuidString)"))
        let describer = PhotoDescriber(language: { .english }, phrases: .bundled, voice: fakes.voice, audio: fakes.audio,
                                       library: fakes.library, pasteboard: fakes.pasteboard, defaults: defaults ?? suite)
        describer.transport = { fakes.transport }
        describer.offline = fakes.offline
        return (describer, fakes)
    }

    private static let text = { (phrase: PhotoText.Phrase) in PhotoText.text(phrase, .english) }

    func testDeniedAccessSaysHowToAllowItAndSendsNothing() async throws {
        let (describer, fakes) = try makeDescriber()
        fakes.library.access = .denied
        await describer.describeLatestPhoto()
        XCTAssertEqual(fakes.voice.spoken, [Self.text(.libraryDenied)])
        XCTAssertEqual(fakes.transport.sent.count, 0)
        XCTAssertEqual(describer.phase, .idle)
    }

    func testTheReasonIsSaidBeforeIOSAsks() async throws {
        let (describer, fakes) = try makeDescriber()
        fakes.library.access = .notDetermined
        fakes.library.answer = .full
        fakes.library.data = try Self.jpegWithGPS(width: 1200, height: 900)
        fakes.transport.events = [Self.meta(tts: false), .text("A cat asleep on a sofa."), .done(Self.done)]
        await describer.describeLatestPhoto()
        XCTAssertEqual(fakes.library.spokenBeforeRequest, [Self.text(.askLibraryAccess)])
        XCTAssertEqual(fakes.transport.sent.count, 1)
        XCTAssertEqual(fakes.transport.sent.first?.source, "library")
        XCTAssertTrue(fakes.voice.spoken.contains("A cat asleep on a sofa."))
        XCTAssertEqual(describer.lastDescription, "A cat asleep on a sofa.")
        XCTAssertEqual(describer.phase, .idle)
    }

    func testAnEmptyLimitedLibrarySaysWhy() async throws {
        let (describer, fakes) = try makeDescriber()
        fakes.library.access = .limited
        await describer.describeLatestPhoto()
        XCTAssertEqual(fakes.voice.spoken, [Self.text(.noPhotosLimited)])
        XCTAssertEqual(fakes.transport.sent.count, 0)
    }

    func testAnEmptyClipboardSaysHowToCopyInWhatsApp() async throws {
        let (describer, fakes) = try makeDescriber()
        await describer.describeCopiedImage()
        XCTAssertEqual(fakes.voice.spoken, [Self.text(.clipboardEmpty)])
        XCTAssertEqual(fakes.pasteboard.reads, 0, "no Allow Paste prompt when there is nothing to paste")
    }

    func testACopiedPhotoIsShrunkSentAndSpoken() async throws {
        let (describer, fakes) = try makeDescriber()
        fakes.pasteboard.data = try Self.jpegWithGPS(width: 4000, height: 3000)
        fakes.transport.events = [Self.meta(tts: false), .text("A bus timetable."), .text("It says line 4 leaves at 9."),
                                  .done(Self.done)]
        await describer.describeCopiedImage()
        let sent = try XCTUnwrap(fakes.transport.sent.first)
        XCTAssertEqual(sent.source, "clipboard")
        XCTAssertEqual(sent.language, .english)
        XCTAssertEqual(Self.properties(sent.jpeg)?[kCGImagePropertyPixelWidth] as? Int, 1600)
        XCTAssertTrue(fakes.voice.spoken.contains("A bus timetable."))
        XCTAssertTrue(fakes.voice.spoken.contains("It says line 4 leaves at 9."))
    }

    func testServerUnreachableMeansThePhoneDescribesIt() async throws {
        let (describer, fakes) = try makeDescriber()
        fakes.transport.error = URLError(.cannotConnectToHost)
        let photo = try Self.jpegWithGPS(width: 800, height: 600)
        await describer.describe(imageData: photo, source: .picker)
        XCTAssertEqual(fakes.offline.described, 1)
        XCTAssertTrue(fakes.voice.spoken.contains(Fakes.offlineText))
    }

    func testClaudeDownMeansThePhoneDescribesIt() async throws {
        let (describer, fakes) = try makeDescriber()
        fakes.transport.events = [Self.meta(tts: false), .error(code: "llm_unavailable", text: "Sorry, try again."),
                                  .done(Self.done)]
        let photo = try Self.jpegWithGPS(width: 800, height: 600)
        await describer.describe(imageData: photo, source: .picker)
        XCTAssertEqual(fakes.offline.described, 1)
        XCTAssertFalse(fakes.voice.spoken.contains("Sorry, try again."))
    }

    func testAServerWithoutTheRouteFallsBackToThePhone() async throws {
        let (describer, fakes) = try makeDescriber()
        fakes.transport.error = APIError.http(status: 404, detail: "Not Found") // not merged on that server yet
        let photo = try Self.jpegWithGPS(width: 800, height: 600)
        await describer.describe(imageData: photo, source: .picker)
        XCTAssertEqual(fakes.offline.described, 1)
        XCTAssertTrue(fakes.voice.spoken.contains(Fakes.offlineText))
    }

    func testUnreachableWithoutTheOfflineModelSaysSo() async throws {
        let (describer, fakes) = try makeDescriber()
        fakes.offline.isReady = false
        fakes.transport.error = URLError(.timedOut)
        let photo = try Self.jpegWithGPS(width: 800, height: 600)
        await describer.describe(imageData: photo, source: .picker)
        XCTAssertEqual(fakes.offline.described, 0)
        XCTAssertTrue(fakes.voice.spoken.contains(Self.text(.offlineNotReady)))
    }

    func testNotAPictureIsSaid() async throws {
        let (describer, fakes) = try makeDescriber()
        await describer.describe(imageData: Data("hello".utf8), source: .picker)
        XCTAssertEqual(fakes.voice.spoken, [Self.text(.notAnImage)])
        XCTAssertEqual(fakes.transport.sent.count, 0)
    }

    func testSwitchedOffSaysSoAndReadsNothing() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "photo-tests-off"))
        defaults.set(false, forKey: "feature.photoDescribe")
        let (describer, fakes) = try makeDescriber(defaults: defaults)
        fakes.pasteboard.data = try Self.jpegWithGPS(width: 800, height: 600)
        await describer.describeCopiedImage()
        XCTAssertEqual(fakes.voice.spoken, [Self.text(.switchedOff)])
        XCTAssertEqual(fakes.pasteboard.reads, 0)
        defaults.removePersistentDomain(forName: "photo-tests-off")
    }

    func testEveryPhotoSentenceIsTranslatedAndNeverSaysSafe() throws {
        let safety = try TestSupport.safetyFilter()
        for phrase in PhotoText.Phrase.allCases {
            let english = PhotoText.text(phrase, .english)
            for language in AppLanguage.allCases {
                let text = PhotoText.text(phrase, language)
                XCTAssertFalse(text.isEmpty)
                XCTAssertFalse(safety.isBlocked(text), "blocked: \(text)")
                if language != .english {
                    XCTAssertNotEqual(text, english, "\(phrase) is not translated to \(language)")
                }
            }
        }
    }

    // MARK: - Helpers

    private static let done = AskEvent.Done(answer: "", latencyMs: [:], safetyHits: 0)

    private static func meta(tts: Bool) -> AskEvent {
        .meta(AskEvent.Meta(questionId: "q", language: "en", intent: "describe_photo", confidence: 1, saidNotSure: false,
                            frameIds: [], model: "claude", tts: tts))
    }

    /// A JPEG photo with a GPS position in its metadata, like one straight from a phone camera.
    static func jpegWithGPS(width: Int, height: Int) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 0, alpha: 1))
        context.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        let gps: [CFString: Any] = [kCGImagePropertyGPSLatitude: 33.89, kCGImagePropertyGPSLatitudeRef: "N",
                                    kCGImagePropertyGPSLongitude: 35.50, kCGImagePropertyGPSLongitudeRef: "E"]
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyGPSDictionary: gps] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    static func properties(_ data: Data) -> [CFString: Any]? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    }
}

// MARK: - Fakes

@MainActor
private final class Fakes {
    static let offlineText = "Offline description: a blue square with a yellow one inside."

    let voice = FakeVoice()
    let audio = FakeAudio()
    let library: FakeLibrary
    let pasteboard = FakePasteboard()
    let transport = FakeTransport()
    let offline = FakeOffline()

    init() {
        library = FakeLibrary(voice: voice)
    }
}

@MainActor
private final class FakeVoice: AnswerVoiceOutput {
    var spoken: [String] = []
    func speakSentence(_ text: String, language: AppLanguage) async {
        spoken.append(text)
    }
}

@MainActor
private final class FakeAudio: AnswerAudioOutput {
    var firstAudioAt: ContinuousClock.Instant?
    func enqueue(_ pcm: Data) {}
    func stop() {}
    func waitUntilDrained() async {}
}

@MainActor
private final class FakeLibrary: PhotoLibraryReading {
    var access: PhotoAccess = .full
    var answer: PhotoAccess = .denied
    var data: Data?
    private(set) var spokenBeforeRequest: [String]?
    private let voice: FakeVoice

    init(voice: FakeVoice) {
        self.voice = voice
    }

    func requestAccess() async -> PhotoAccess {
        spokenBeforeRequest = voice.spoken
        access = answer
        return answer
    }

    func latestImageData() async -> Data? { data }
}

@MainActor
private final class FakePasteboard: PasteboardReading {
    var data: Data?
    private(set) var reads = 0
    var hasImage: Bool { data != nil }
    func imageData() -> Data? {
        reads += 1
        return data
    }
}

@MainActor
private final class FakeTransport: PhotoDescribeTransport {
    var events: [AskEvent] = []
    var error: (any Error)?
    struct Sent {
        let jpeg: Data
        let language: AppLanguage
        let source: String
    }

    private(set) var sent: [Sent] = []

    func describePhoto(jpeg: Data, language: AppLanguage, audio: Bool, source: String)
        -> AsyncThrowingStream<AskEvent, any Error> {
        sent.append(Sent(jpeg: jpeg, language: language, source: source))
        let (events, error) = (events, error)
        return AsyncThrowingStream { continuation in
            for event in events { continuation.yield(event) }
            continuation.finish(throwing: error)
        }
    }
}

@MainActor
private final class FakeOffline: PhotoOfflineDescribing {
    var isReady = true
    var skipsServer = false
    private(set) var described = 0
    func describePhoto(_ image: CGImage, language: AppLanguage) async -> String {
        described += 1
        return Fakes.offlineText
    }
}
