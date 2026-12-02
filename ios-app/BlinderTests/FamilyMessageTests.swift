import XCTest
@testable import Blinder

// Family messages read aloud (Family/FamilyMessages.swift), the reply by voice (Family/FamilyReply.swift),
// the "Reply …" intercept, and the Family string catalog (EN/FR/AR, never "safe").

/// Records what would be said; `say` takes `sayTime` unless stopped.
@MainActor
final class FakeFamilySpeaker: FamilyMessageSpeaking {
    var log: [String] = []
    var stops = 0
    var sayTime: Duration = .zero
    /// Texts the "safe" filter would cut (say returns 1 for them).
    var filtered: Set<String> = []
    private var stopped = false

    func chime() async {
        log.append("chime")
    }

    func say(_ text: String, language: AppLanguage) async -> Int {
        log.append("\(language.rawValue): \(text)")
        stopped = false
        let end = ContinuousClock.now + sayTime
        while ContinuousClock.now < end, !stopped {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return filtered.contains(text) ? 1 : 0
    }

    func stop() {
        stops += 1
        stopped = true
    }
}

/// A speech-to-text engine that "hears" a script of partial results.
@MainActor
final class FakeSpeechInput: SpeechInput {
    let engineName = "fake"
    var partials: [(after: Duration, text: String)]
    var finalText: String
    private(set) var cancelled = false

    init(partials: [(after: Duration, text: String)], final: String) {
        self.partials = partials
        finalText = final
    }

    func start(onPartial: @escaping @MainActor (String) -> Void) async throws {
        let script = partials
        Task {
            for step in script {
                try? await Task.sleep(for: step.after)
                onPartial(step.text)
            }
        }
    }

    func finish() async throws -> String { finalText }

    func cancel() { cancelled = true }
}

/// Without the Unicode isolates Foundation puts around a name written in the other direction
/// ("Message de ⁨نادية⁩ :"): right for display and silent when spoken, noise in a comparison.
func plain(_ text: String) -> String {
    text.replacingOccurrences(of: "\u{2068}", with: "").replacingOccurrences(of: "\u{2069}", with: "")
}

/// Waits (polling the main actor) until `condition` holds, up to `seconds`.
@MainActor
func familyWaitUntil(_ seconds: Double = 3, _ condition: () -> Bool) async {
    let end = ContinuousClock.now + .seconds(seconds)
    while !condition(), ContinuousClock.now < end {
        try? await Task.sleep(for: .milliseconds(10))
    }
}

// MARK: - The queue and the quiet gate

final class FamilyMessageQueueTests: XCTestCase {
    private func message(_ id: String, _ text: String = "Hi", from: String? = "Nadia", language: String? = "en") -> FamilyMessage {
        FamilyMessage(id: id, text: text, fromName: from, language: language, createdAt: nil)
    }

    func testEachMessageIsQueuedOnceInOrder() {
        var queue = FamilyMessageQueue()
        XCTAssertEqual(queue.add([message("a"), message("b")]).map(\.id), ["a", "b"])
        XCTAssertEqual(queue.add([message("b"), message("c")]).map(\.id), ["c"], "b came twice")
        XCTAssertEqual(queue.popFirst()?.id, "a")
        queue.putBack(message("a"))
        XCTAssertEqual(queue.pending.map(\.id), ["a", "b", "c"], "an interrupted message is read first")
        XCTAssertEqual(queue.add([message("a")]).count, 0, "already read or queued")
    }

    func testAMessageWaitsForOneAndAHalfSecondsOfQuiet() {
        var gate = QuietGate()
        XCTAssertTrue(gate.mayStart(busy: false, at: 0), "nothing was said")
        XCTAssertFalse(gate.mayStart(busy: true, at: 10), "a warning is being spoken")
        XCTAssertFalse(gate.mayStart(busy: false, at: 10.5), "the gap between two warnings")
        XCTAssertFalse(gate.mayStart(busy: false, at: 11.4))
        XCTAssertTrue(gate.mayStart(busy: false, at: 11.5))
    }

    func testIntroductionAndVoice() {
        XCTAssertEqual(FamilyMessenger.introduction(message("a"), language: .english), "Message from Nadia:")
        XCTAssertEqual(FamilyMessenger.introduction(message("a"), language: .french), "Message de Nadia :")
        XCTAssertEqual(plain(FamilyMessenger.introduction(message("a"), language: .arabic)), "رسالة من Nadia:")
        XCTAssertEqual(FamilyMessenger.introduction(message("a", from: " "), language: .english), "Message from your family:")
        XCTAssertEqual(FamilyMessenger.introduction(message("a", from: nil), language: .french), "Message de votre famille :")
        XCTAssertEqual(FamilyMessenger.voiceLanguage(message("a", language: "ar"), fallback: .english), .arabic)
        XCTAssertEqual(FamilyMessenger.voiceLanguage(message("a", language: "fr-FR"), fallback: .english), .french)
        XCTAssertEqual(FamilyMessenger.voiceLanguage(message("a", language: "de"), fallback: .arabic), .arabic)
        XCTAssertEqual(FamilyMessenger.voiceLanguage(message("a", language: nil), fallback: .french), .french)
    }
}

// MARK: - Reading messages aloud

@MainActor
final class FamilyMessengerTests: XCTestCase {
    private var speaker: FakeFamilySpeaker!
    private var transport: FakeFamilyTransport!
    private var busy = false
    private var spoken: [String] = []

    private func messenger(language: AppLanguage = .english) -> FamilyMessenger {
        speaker = FakeFamilySpeaker()
        transport = FakeFamilyTransport()
        spoken = []
        let messenger = FamilyMessenger(speaker: speaker, quietSeconds: 0.05, poll: .milliseconds(5))
        messenger.othersBusy = { [unowned self] in busy }
        messenger.language = { language }
        messenger.transport = { [transport] in transport }
        messenger.onSpoken = { [unowned self] message in spoken.append(message.id) }
        return messenger
    }

    private let nadia = FamilyMessage(id: "m1", text: "Coming in two minutes.", fromName: "Nadia", language: "en",
                                      createdAt: nil)
    private let hint = "To answer, tap Ask and say: reply, then your message."

    func testAChimeTheNameTheTextThenHowToAnswer() async {
        let messenger = messenger()
        messenger.receive([nadia])
        await familyWaitUntil { self.speaker.log.count >= 4 && !self.transport.spoken.isEmpty }
        XCTAssertEqual(speaker.log, ["chime", "en: Message from Nadia:", "en: Coming in two minutes.", "en: \(hint)"])
        XCTAssertEqual(spoken, ["m1"])
        XCTAssertEqual(transport.spoken, ["m1"], "POST …/m1/spoken after it was read")
    }

    func testItNeverStartsOverAWarningAnAnswerOrAnSOS() async {
        let messenger = messenger()
        busy = true
        messenger.receive([nadia])
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(speaker.log, [], "queued while Blinder is talking")
        busy = false
        await familyWaitUntil { self.spoken == ["m1"] }
        XCTAssertEqual(speaker.log.first, "chime")
        XCTAssertEqual(spoken, ["m1"])
    }

    func testSomethingMoreImportantCutsItOffAndItIsReadAgainFromTheStart() async {
        let messenger = messenger()
        speaker.sayTime = .milliseconds(300)
        messenger.receive([nadia])
        await familyWaitUntil { self.speaker.log.count == 2 } // reading "Message from Nadia:"
        busy = true // a door warning
        await familyWaitUntil { self.speaker.stops > 0 }
        XCTAssertEqual(speaker.stops, 1, "stopped at once")
        XCTAssertTrue(spoken.isEmpty, "not read to the end")
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(speaker.log.count, 2, "nothing more while the warning plays")
        busy = false
        speaker.sayTime = .zero
        await familyWaitUntil { self.spoken == ["m1"] }
        XCTAssertEqual(Array(speaker.log.suffix(from: 2).prefix(3)), ["chime", "en: Message from Nadia:", "en: Coming in two minutes."])
        await familyWaitUntil { !self.transport.spoken.isEmpty }
        XCTAssertEqual(transport.spoken, ["m1"], "marked spoken once")
    }

    func testEachInTheVoiceOfItsLanguageAndTheHintOnceAtTheEnd() async {
        let messenger = messenger(language: .french)
        let arabic = FamilyMessage(id: "m2", text: "أنا قادمة", fromName: "نادية", language: "ar", createdAt: nil)
        messenger.receive([nadia, arabic, nadia])
        await familyWaitUntil { self.speaker.log.count >= 7 }
        XCTAssertEqual(speaker.log.map(plain), [
            "chime", "fr: Message de Nadia :", "en: Coming in two minutes.",
            "chime", "fr: Message de نادية :", "ar: أنا قادمة",
            "fr: Pour répondre, touchez Demander et dites : réponds, puis votre message.",
        ])
        XCTAssertEqual(spoken, ["m1", "m2"], "the duplicate is read once")
    }

    func testWordsTheSafeFilterRemovedAreMentioned() async {
        let messenger = messenger()
        speaker.filtered = ["You will be safe."]
        messenger.receive([FamilyMessage(id: "m3", text: "You will be safe.", fromName: "Omar", language: "en", createdAt: nil)])
        await familyWaitUntil { self.speaker.log.count >= 5 }
        XCTAssertEqual(speaker.log[3], "en: Some words were left out. The whole message is on the Family messages screen.")
    }

    func testClearDropsWhatWasNotReadYet() async {
        let messenger = messenger()
        busy = true
        messenger.receive([nadia])
        XCTAssertEqual(messenger.pendingCount, 1)
        messenger.clear()
        busy = false
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(messenger.pendingCount, 0)
        XCTAssertEqual(speaker.log, [])
    }
}

// MARK: - "Reply …"

final class ReplyIntentTests: XCTestCase {
    func testRepliesInEnglish() {
        XCTAssertEqual(ReplyIntent.parse("Reply I'm coming in two minutes"), .send("I'm coming in two minutes"))
        XCTAssertEqual(ReplyIntent.parse("reply: on my way."), .send("on my way."))
        XCTAssertEqual(ReplyIntent.parse("Reply to Nadia, I'm at the bus stop", senderNames: ["Nadia"]), .send("I'm at the bus stop"))
        XCTAssertEqual(ReplyIntent.parse("Reply to her that I'm fine"), .send("that I'm fine"))
        XCTAssertEqual(ReplyIntent.parse("Respond, I'm at home."), .send("I'm at home."))
        XCTAssertEqual(ReplyIntent.parse("Reply"), .record)
        XCTAssertEqual(ReplyIntent.parse("Reply."), .record)
        XCTAssertEqual(ReplyIntent.parse("reply to Nadia", senderNames: ["Nadia"]), .record)
    }

    func testRepliesInFrench() {
        XCTAssertEqual(ReplyIntent.parse("Réponds j'arrive"), .send("j'arrive"))
        XCTAssertEqual(ReplyIntent.parse("Réponds-lui : j'arrive dans cinq minutes"), .send("j'arrive dans cinq minutes"))
        XCTAssertEqual(ReplyIntent.parse("réponds à Nadia je suis au café", senderNames: ["Nadia"]), .send("je suis au café"))
        XCTAssertEqual(ReplyIntent.parse("Répondre je suis à la maison"), .send("je suis à la maison"))
        XCTAssertEqual(ReplyIntent.parse("REPONDS oui"), .send("oui"), "accents and case don't matter")
        XCTAssertEqual(ReplyIntent.parse("Réponds"), .record)
    }

    func testRepliesInArabic() {
        XCTAssertEqual(ReplyIntent.parse("رد أنا في الطريق"), .send("أنا في الطريق"))
        XCTAssertEqual(ReplyIntent.parse("ردّ على نادية أنا بخير", senderNames: ["نادية"]), .send("أنا بخير"))
        XCTAssertEqual(ReplyIntent.parse("رد عليها سأصل بعد قليل"), .send("سأصل بعد قليل"))
        XCTAssertEqual(ReplyIntent.parse("أجب نعم"), .send("نعم"))
        XCTAssertEqual(ReplyIntent.parse("رد"), .record)
    }

    func testQuestionsAboutRepliesStillGoToClaude() {
        for text in ["What does the reply say?", "How do I reply?", "Replying to emails is hard", "Read the reply",
                     "Qu'est-ce que je réponds ?", "Quelle est la réponse ?", "ردة فعل", "ما هو الرد؟", "", "   "] {
            XCTAssertNil(ReplyIntent.parse(text), text)
        }
    }
}

// MARK: - The reply flow

@MainActor
final class FamilyReplyFlowTests: XCTestCase {
    private var speaker: FakeFamilySpeaker!
    private var transport: FakeFamilyTransport!
    private var sent: [(FamilyReplyRequest, String?)] = []
    private var finished = 0

    private func flow(language: AppLanguage = .english, input: FakeSpeechInput? = nil) -> FamilyReplyFlow {
        speaker = FakeFamilySpeaker()
        transport = FakeFamilyTransport()
        sent = []
        finished = 0
        let timing = FamilyReplyFlow.Timing(silence: 0.15, nothingHeard: 0.3, max: 2, serverSTT: 0.3, tick: .milliseconds(10))
        let flow = FamilyReplyFlow(speaker: speaker, retryDelays: [0.01, 0.01], timing: timing)
        flow.transport = { [transport] in transport }
        flow.language = { language }
        flow.makeInput = { _ in input }
        flow.onSent = { [unowned self] request, id in sent.append((request, id)) }
        flow.onFinished = { [unowned self] in finished += 1 }
        return flow
    }

    func testASpokenReplyIsReadBackThenSentWithWhatItAnswers() async {
        let flow = flow()
        flow.send("On my way.", inReplyTo: "m1")
        await familyWaitUntil { flow.state == .sent && self.finished == 1 }
        XCTAssertEqual(transport.replies, [FamilyReplyRequest(text: "On my way.", language: "en", inReplyTo: "m1")])
        XCTAssertEqual(speaker.log, ["en: Sending: On my way.", "en: Reply sent."])
        XCTAssertEqual(sent.first?.1, "r1")
    }

    func testTheReplyButtonRecordsUntilTheWordsStop() async {
        let input = FakeSpeechInput(partials: [(.milliseconds(20), "Je"), (.milliseconds(40), "Je suis au café")],
                                    final: "Je suis au café.")
        let flow = flow(language: .french, input: input)
        flow.record(inReplyTo: "m7")
        await familyWaitUntil { flow.state == .sent }
        XCTAssertEqual(transport.replies, [FamilyReplyRequest(text: "Je suis au café.", language: "fr", inReplyTo: "m7")])
        XCTAssertEqual(speaker.log, ["fr: Dites votre réponse.", "fr: Envoi : Je suis au café.", "fr: Réponse envoyée."])
    }

    func testSendNowStopsListeningAtOnce() async {
        let input = FakeSpeechInput(partials: [(.milliseconds(10), "Coming")], final: "")
        let flow = flow(input: input)
        flow.record(inReplyTo: nil)
        await familyWaitUntil { flow.state == .listening(heard: "Coming") }
        flow.finishNow()
        await familyWaitUntil { flow.state == .sent }
        XCTAssertEqual(transport.replies.first?.text, "Coming", "what was heard, when the engine's final text is empty")
        XCTAssertNil(transport.replies.first?.inReplyTo)
    }

    func testNothingHeardSaysSoAndSendsNothing() async {
        let input = FakeSpeechInput(partials: [], final: "")
        let flow = flow(input: input)
        flow.record(inReplyTo: "m1")
        await familyWaitUntil { self.finished == 1 }
        XCTAssertEqual(flow.state, .idle)
        XCTAssertTrue(input.cancelled)
        XCTAssertEqual(transport.replies, [])
        XCTAssertEqual(speaker.log, ["en: Say your reply.", "en: I didn't hear a reply."])
    }

    func testALostConnectionIsTriedAgainThenThePersonIsTold() async {
        let flow = flow(language: .arabic)
        transport.failNext([URLError(.notConnectedToInternet), URLError(.timedOut), URLError(.timedOut)])
        flow.send("أنا بخير", inReplyTo: "m1")
        await familyWaitUntil { flow.state == .failed && self.finished == 1 }
        XCTAssertEqual(transport.replies.count, 3)
        XCTAssertEqual(speaker.log.last, "ar: تعذّر إرسال ردّك. تحقّق من الاتصال بالإنترنت وحاول مرة أخرى.")
        XCTAssertTrue(sent.isEmpty)
    }

    func testARefusedReplyIsNotTriedAgain() async {
        let flow = flow()
        transport.failNext([APIError.http(status: 422, detail: "too long")])
        flow.send("Hello", inReplyTo: nil)
        await familyWaitUntil { flow.state == .failed }
        XCTAssertEqual(transport.replies.count, 1)
    }

    func testThePersonsWordsAreSentAsSaidOnlyTheReadBackIsFiltered() async {
        let flow = flow()
        speaker.filtered = ["Sending: I'm safe, don't worry."]
        flow.send("I'm safe, don't worry.", inReplyTo: "m1")
        await familyWaitUntil { flow.state == .sent }
        XCTAssertEqual(transport.replies.first?.text, "I'm safe, don't worry.")
        XCTAssertEqual(speaker.log, ["en: Sending: I'm safe, don't worry.", "en: Sending your reply.", "en: Reply sent."])
    }

    func testCancelStopsEverything() async {
        let input = FakeSpeechInput(partials: [(.milliseconds(10), "Wait")], final: "Wait")
        let flow = flow(input: input)
        flow.record(inReplyTo: nil)
        await familyWaitUntil { flow.state == .listening(heard: "Wait") }
        flow.cancel()
        XCTAssertEqual(flow.state, .idle)
        XCTAssertTrue(input.cancelled)
        XCTAssertEqual(finished, 1)
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(transport.replies, [])
    }
}

// MARK: - "Reply …" through the Ask button

@MainActor
final class FamilyLinkReplyTests: XCTestCase {
    /// Read by the (nonisolated) tearDown; the tests run one at a time.
    nonisolated(unsafe) private var suiteName = ""

    private func link() -> FamilyLink {
        suiteName = "blinder-family-link-tests-\(UUID().uuidString)"
        let link = FamilyLink(defaults: UserDefaults(suiteName: suiteName)!)
        link.switches.set(.familyMessages, on: false) // the real voice stays quiet in these tests
        return link
    }

    override func tearDown() {
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testReplyOnlyCountsShortlyAfterAFamilyMessage() {
        let link = link()
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        link.date = { now }
        XCTAssertFalse(link.handleSpokenQuestion("Reply I'm coming"), "no message yet: a question for Claude")
        link.received([FamilyMessage(id: "m1", text: "Where are you?", fromName: "Nadia", language: "en", createdAt: nil)])
        XCTAssertEqual(link.unread, 1)
        XCTAssertEqual(link.latestFromFamily?.id, "m1")
        XCTAssertFalse(link.handleSpokenQuestion("What is in front of me?"))
        XCTAssertTrue(link.handleSpokenQuestion("Reply to Nadia, at the bakery"))
        link.reply.cancel()
        now += 2 * 60 * 60
        XCTAssertFalse(link.handleSpokenQuestion("Reply I'm coming"), "two hours later it is a question again")
    }

    func testTheHistoryIsKeptOnThePhoneAndForgottenAtSignOut() {
        let link = link()
        link.received([FamilyMessage(id: "m1", text: "Hi", fromName: "Omar", language: "en", createdAt: nil),
                       FamilyMessage(id: "m1", text: "Hi", fromName: "Omar", language: "en", createdAt: nil)])
        XCTAssertEqual(link.history.map(\.id), ["m1"])
        let reloaded = FamilyLink(defaults: UserDefaults(suiteName: suiteName)!)
        XCTAssertEqual(reloaded.history.map(\.text), ["Hi"], "still there after a restart")
        link.markAllRead()
        XCTAssertEqual(link.unread, 0)
        link.signedOut()
        XCTAssertEqual(link.history, [])
        XCTAssertEqual(FamilyLink(defaults: UserDefaults(suiteName: suiteName)!).history, [])
    }
}

// MARK: - The Family string catalog

final class FamilyLocalizationTests: XCTestCase {
    private func catalog() throws -> [String: [String: Any]] {
        guard let folder = TestSupport.iosAppFolder else { throw XCTSkip("Sources are not readable on this device") }
        let url = folder.appending(path: "Blinder/Family/Family.xcstrings")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        return try XCTUnwrap(json?["strings"] as? [String: [String: Any]])
    }

    private func value(_ entry: [String: Any]?, _ language: String) -> String? {
        let localizations = entry?["localizations"] as? [String: [String: [String: String]]]
        return localizations?[language]?["stringUnit"]?["value"]
    }

    func testEveryEntryHasFrenchAndArabicAndNeverSaysSafe() throws {
        let filter = try TestSupport.safetyFilter()
        let strings = try catalog()
        XCTAssertGreaterThan(strings.count, 40)
        for (key, entry) in strings {
            for language in ["fr", "ar"] {
                XCTAssertFalse((value(entry, language) ?? "").isEmpty, "\"\(key)\" has no \(language) translation")
            }
            for text in [key, value(entry, "fr") ?? "", value(entry, "ar") ?? ""] {
                XCTAssertEqual(filter.filter(text).hits, 0, "the safety filter would drop: \(text)")
            }
        }
    }

    /// Every literal the family link shows or says is in Family.xcstrings.
    func testEveryFamilyLiteralIsInTheCatalog() throws {
        guard let folder = TestSupport.iosAppFolder else { throw XCTSkip("Sources are not readable on this device") }
        let strings = try catalog()
        let patterns = [#"Text\("((?:[^"\\]|\\.)+)", tableName: "Family""#,
                        #"FamilyText\.string\("((?:[^"\\]|\\.)+)""#,
                        #"Text\(\s*"((?:[^"\\]|\\.)+)",\s*tableName: "Family""#]
        let regexes = try patterns.map { try NSRegularExpression(pattern: $0) }
        var missing: [String] = []
        var checked = 0
        let files = try FileManager.default.contentsOfDirectory(at: folder.appending(path: "Blinder/Family"),
                                                                includingPropertiesForKeys: nil)
        for file in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            for regex in regexes {
                for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                    guard let range = Range(match.range(at: 1), in: text) else { continue }
                    let key = String(text[range])
                        .replacingOccurrences(of: #"\\\(link\.unread\)"#, with: "%lld", options: .regularExpression)
                        .replacingOccurrences(of: #"\\\([^)]*\)"#, with: "%@", options: .regularExpression)
                    checked += 1
                    if strings[key] == nil { missing.append("\(file.lastPathComponent): \(key)") }
                }
            }
        }
        XCTAssertGreaterThan(checked, 40)
        XCTAssertEqual(missing, [])
    }

    func testRuntimeLookupFollowsBlindersLanguage() {
        XCTAssertEqual(FamilyText.string("Reply sent.", .english), "Reply sent.")
        XCTAssertEqual(FamilyText.string("Reply sent.", .french), "Réponse envoyée.")
        XCTAssertEqual(FamilyText.string("Reply sent.", .arabic), "أُرسل الرد.")
        XCTAssertEqual(FamilyText.string("Sending: \("J'arrive")", .french), "Envoi : J'arrive")
        XCTAssertEqual(FeatureKey.pedestrianLight.name(.french), "Feux pour piétons")
    }

    func testTheLocationPermissionTextMentionsSharingInAllThreeLanguages() throws {
        guard let folder = TestSupport.iosAppFolder else { throw XCTSkip("Sources are not readable on this device") }
        let url = folder.appending(path: "Blinder/Resources/InfoPlist.xcstrings")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let entry = (json["strings"] as? [String: [String: Any]])?["NSLocationWhenInUseUsageDescription"]
        XCTAssertTrue(value(entry, "en")?.contains("location sharing") == true)
        XCTAssertTrue(value(entry, "fr")?.contains("partage de position") == true)
        XCTAssertTrue(value(entry, "ar")?.contains("مشاركة الموقع") == true)
        let plist = try String(contentsOf: folder.appending(path: "Blinder/Info.plist"), encoding: .utf8)
        XCTAssertTrue(plist.contains("if you turn on location sharing, while Blinder is open"))
        XCTAssertFalse(plist.contains("UIBackgroundModes</key>\n\t<array>\n\t\t<string>location"), "never in the background")
    }
}
