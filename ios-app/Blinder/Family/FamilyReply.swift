import Foundation
import Observation

/// "Reply …" / "Réponds …" / "رد …": a question that starts with one of these words, said through the
/// Ask button after a family message, is an answer to the family, not a question for Claude. Like an
/// SOS it is decided on the whole utterance: the reply word must come first ("how do I reply to this
/// email?" still goes to Claude), and it only counts after a family message (FamilyLink).
nonisolated enum ReplyIntent {
    enum Command: Equatable {
        /// Only the reply word: record the reply next.
        case record
        /// The reply word and the reply itself.
        case send(String)
    }

    /// The first word(s) of a reply. Case, accents and Arabic marks are ignored ("ردّ" = "رد").
    static let keywords: [String] = [
        "reply", "respond", "send a reply",
        "réponds", "répondre", "répond",
        "رد", "ردي", "جاوب", "أجب",
    ]
    /// "to" before the name: "reply to Nadia, …", "réponds à Nadia …", "رد على نادية …".
    static let joiners: [String] = ["to", "à", "a", "على", "الى", "إلى"]
    /// Said instead of the name: "reply to her …", "réponds-lui …", "رد عليها …".
    static let pronouns: [String] = [
        "her", "him", "them", "my family", "lui", "leur", "elle", "ma famille", "عليها", "عليه", "عليهم", "عائلتي",
    ]

    /// Nil when the utterance is not a reply. `senderNames`: who wrote the recent messages, so
    /// "reply to Nadia, …" sends only what comes after the name.
    static func parse(_ text: String, senderNames: [String] = []) -> Command? {
        let start = Substring(text).drop(while: isSeparator)
        guard let afterKeyword = dropWords(from: start, anyOf: keywords) else { return nil }
        var rest = afterKeyword.drop(while: isSeparator)
        let names = senderNames.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } + pronouns
        if let afterJoiner = dropWords(from: rest, anyOf: joiners),
           let afterName = dropWords(from: afterJoiner.drop(while: isSeparator), anyOf: names) {
            rest = afterName.drop(while: isSeparator)
        } else if let afterName = dropWords(from: rest, anyOf: names) {
            rest = afterName.drop(while: isSeparator)
        }
        let body = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        return body.isEmpty ? .record : .send(body)
    }

    /// `text` after its first word(s) when they are one of `words` (whole words only); else nil.
    static func dropWords(from text: Substring, anyOf words: [String]) -> Substring? {
        for word in words.sorted(by: { $0.count > $1.count }) where !word.isEmpty {
            guard let range = text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive, .anchored])
            else { continue }
            // A mark left on the last letter ("ردّ": the shadda) still belongs to the word.
            let after = text[range.upperBound...].drop { character in
                character.unicodeScalars.allSatisfy { $0.properties.generalCategory == .nonspacingMark }
            }
            if let next = after.first, next.isLetter || next.isNumber { continue } // "replying", "ردة"
            return after
        }
        return nil
    }

    static func isSeparator(_ character: Character) -> Bool {
        character.isWhitespace || character.isPunctuation
    }
}

/// Answering the family by voice: "Say your reply." → the phone's own speech-to-text (the Ask
/// button's engines) → "Sending: …" → POST /api/device/messages/reply with `in_reply_to`.
///
/// Recording ends 2 s after the words stop, with the Send button, or after 30 s; nothing heard in 8 s
/// ends it with "I didn't hear a reply."
@Observable
final class FamilyReplyFlow {
    enum State: Equatable {
        case idle
        case listening(heard: String)
        case sending(String)
        case sent
        case failed
    }

    /// How long recording waits (the tests shorten it).
    nonisolated struct Timing: Sendable {
        /// The words stopped changing this long ago: the reply is finished.
        var silence = 2.0
        /// Nothing heard in this long: "I didn't hear a reply."
        var nothingHeard = 8.0
        var max = 30.0
        /// The server's speech-to-text (a language the phone can't transcribe) gives no words while
        /// listening: it records this long, or until Send.
        var serverSTT = 10.0
        var tick = Duration.milliseconds(200)
    }

    private(set) var state: State = .idle

    var isBusy: Bool {
        switch state {
        case .listening, .sending: true
        case .idle, .sent, .failed: false
        }
    }

    @ObservationIgnored var transport: () -> (any FamilyTransport)? = { nil }
    @ObservationIgnored var language: () -> AppLanguage = { .english }
    @ObservationIgnored var makeInput: (AppLanguage) async -> (any SpeechInput)? = { _ in nil }
    /// Stops the Ask flow and any family message before Blinder talks and listens.
    @ObservationIgnored var interruptOthers: () -> Void = {}
    /// The Ask button or a danger flow took over: the recording stops.
    @ObservationIgnored var conflicts: () -> Bool = { false }
    /// The reply reached the family: (what was sent, the server's id).
    @ObservationIgnored var onSent: (FamilyReplyRequest, String?) -> Void = { _, _ in }
    /// The flow ended, sent or not: family messages may be read again.
    @ObservationIgnored var onFinished: () -> Void = {}

    @ObservationIgnored private let speaker: any FamilyMessageSpeaking
    @ObservationIgnored private let now: () -> Double
    @ObservationIgnored private let retryDelays: [Double]
    @ObservationIgnored private let timing: Timing
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var input: (any SpeechInput)?
    @ObservationIgnored private var finishRequested = false
    @ObservationIgnored private var heardAt = 0.0

    init(speaker: any FamilyMessageSpeaking, retryDelays: [Double] = [1, 3], timing: Timing = Timing(),
         now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.speaker = speaker
        self.retryDelays = retryDelays
        self.timing = timing
        self.now = now
    }

    /// The Reply button, or "reply" said alone: record the reply, then send it.
    func record(inReplyTo messageID: String?) {
        guard !isBusy else { return }
        start { [self] in await recordAndSend(inReplyTo: messageID) }
    }

    /// "Reply, I'm coming": send it straight away.
    func send(_ text: String, inReplyTo messageID: String?) {
        guard !isBusy else { return }
        start { [self] in
            guard let request = FamilyReplyRequest.make(text: text, language: language(), inReplyTo: messageID) else {
                state = .idle
                return
            }
            await deliver(request)
        }
    }

    /// The Send button while recording: stop listening and send what was heard.
    func finishNow() {
        finishRequested = true
    }

    func cancel() {
        guard task != nil || isBusy else { return }
        task?.cancel()
        task = nil
        input?.cancel()
        input = nil
        speaker.stop()
        state = .idle
        onFinished()
    }

    private func start(_ body: @escaping () async -> Void) {
        interruptOthers()
        finishRequested = false
        task = Task { [weak self] in
            await body()
            guard let self, !Task.isCancelled else { return }
            self.task = nil
            self.onFinished()
        }
    }

    private func recordAndSend(inReplyTo messageID: String?) async {
        let language = self.language()
        state = .listening(heard: "")
        await speaker.say(FamilyText.string("Say your reply.", language), language: language)
        guard !Task.isCancelled, let input = await makeInput(language), !Task.isCancelled else {
            state = .idle
            return
        }
        self.input = input
        let started = now()
        heardAt = started
        do {
            try await input.start { [weak self] partial in
                guard let self, case let .listening(previous) = self.state, partial != previous else { return }
                self.state = .listening(heard: partial)
                self.heardAt = self.now()
            }
        } catch {
            self.input = nil
            state = .failed
            await speaker.say(error.localizedDescription, language: language)
            return
        }
        let ending = await waitForEnd(startedAt: started, partials: !(input is ServerSpeechInput))
        guard ending != .cancelled, !Task.isCancelled else {
            input.cancel()
            self.input = nil
            if !Task.isCancelled { state = .idle } // the Ask button or an alert took over
            return
        }
        let partial = if case let .listening(heard) = state { heard } else { "" }
        var text = ending == .nothingHeard ? "" : ((try? await input.finish()) ?? "")
        if ending == .nothingHeard { input.cancel() }
        self.input = nil
        if text.isEmpty { text = partial }
        guard !Task.isCancelled else { return }
        guard let request = FamilyReplyRequest.make(text: text, language: language, inReplyTo: messageID) else {
            state = .idle
            await speaker.say(FamilyText.string("I didn't hear a reply.", language), language: language)
            return
        }
        await deliver(request)
    }

    private enum Ending {
        case done, nothingHeard, cancelled
    }

    private func waitForEnd(startedAt: Double, partials: Bool) async -> Ending {
        while !Task.isCancelled {
            if conflicts() { return .cancelled }
            let time = now()
            if !partials {
                if finishRequested || time - startedAt >= timing.serverSTT { return .done }
                try? await Task.sleep(for: timing.tick)
                continue
            }
            let heard = if case let .listening(text) = state { text } else { "" }
            if finishRequested || time - startedAt >= timing.max { return heard.isEmpty ? .nothingHeard : .done }
            if heard.isEmpty, time - startedAt >= timing.nothingHeard { return .nothingHeard }
            if !heard.isEmpty, time - heardAt >= timing.silence { return .done }
            try? await Task.sleep(for: timing.tick)
        }
        return .cancelled
    }

    /// "Sending: …", then POST (retried on a lost connection), then "Reply sent." or why not.
    private func deliver(_ request: FamilyReplyRequest) async {
        let language = AppLanguage(rawValue: request.language) ?? self.language()
        state = .sending(request.text)
        // The person's own words are sent as they are; only the read-back passes the "safe" filter.
        let removed = await speaker.say(FamilyText.string("Sending: \(request.text)", language), language: language)
        if removed > 0 {
            await speaker.say(FamilyText.string("Sending your reply.", language), language: language)
        }
        guard !Task.isCancelled else { return }
        var attempt = 0
        while !Task.isCancelled {
            do {
                guard let transport = transport() else { throw APIError.signedOut }
                let response = try await transport.replyToFamily(request)
                await sent(request, id: response.id, language: language)
                return
            } catch is DecodingError {
                await sent(request, id: nil, language: language) // a 2xx the phone could not read: it got there
                return
            } catch {
                Log.network.notice("Reply not sent (attempt \(attempt + 1)): \(error.localizedDescription, privacy: .public)")
                guard FamilyCallFailure(error) == .retry, attempt < retryDelays.count else { break }
                try? await Task.sleep(for: .seconds(retryDelays[attempt]))
                attempt += 1
            }
        }
        guard !Task.isCancelled else { return }
        state = .failed
        await speaker.say(FamilyText.string("Your reply could not be sent. Check the internet connection and try again.", language),
                          language: language)
    }

    private func sent(_ request: FamilyReplyRequest, id: String?, language: AppLanguage) async {
        state = .sent
        onSent(request, id)
        await speaker.say(FamilyText.string("Reply sent.", language), language: language)
    }
}
