import Foundation

/// One line on the Family messages screen: a message from the family, or the person's reply.
nonisolated struct FamilyHistoryEntry: Codable, Sendable, Equatable, Identifiable {
    enum Direction: String, Codable, Sendable {
        case fromFamily, toFamily
    }

    var id: String
    var direction: Direction
    var text: String
    /// Who wrote it (family messages only).
    var fromName: String?
    var at: Date
    /// A family message read aloud to the end.
    var spoken = false
}

/// The family messages waiting to be read aloud, oldest first, each once.
nonisolated struct FamilyMessageQueue {
    private(set) var pending: [FamilyMessage] = []
    /// Ids already queued (a message the server sends twice is read once). The last 200.
    private var seen: [String] = []

    var isEmpty: Bool { pending.isEmpty }
    var first: FamilyMessage? { pending.first }

    /// Adds the messages not seen before; returns them.
    @discardableResult
    mutating func add(_ messages: [FamilyMessage]) -> [FamilyMessage] {
        var added: [FamilyMessage] = []
        for message in messages where !seen.contains(message.id) {
            seen.append(message.id)
            pending.append(message)
            added.append(message)
        }
        if seen.count > 200 { seen.removeFirst(seen.count - 200) }
        return added
    }

    mutating func popFirst() -> FamilyMessage? {
        pending.isEmpty ? nil : pending.removeFirst()
    }

    /// Interrupted before the end: read it again first, when it is quiet again.
    mutating func putBack(_ message: FamilyMessage) {
        pending.insert(message, at: 0)
    }

    mutating func removeAll() { pending.removeAll() }
}

/// Blinder's speech has an order: a danger warning, an SOS and an answer always come first. A family
/// message starts only after everything else has been quiet for `quietSeconds`, so it never starts
/// over a warning or in the half-second gap between two of them.
nonisolated struct QuietGate {
    var quietSeconds: Double
    private var lastBusy = -Double.infinity

    init(quietSeconds: Double = 1.5) {
        self.quietSeconds = quietSeconds
    }

    /// Feed it what is happening now; true when a message may start.
    mutating func mayStart(busy: Bool, at time: Double) -> Bool {
        if busy {
            lastBusy = time
            return false
        }
        return time - lastBusy >= quietSeconds
    }
}

/// How messages are spoken: a chime, then sentences (the real one is `FamilyVoice`; tests use a fake).
protocol FamilyMessageSpeaking: AnyObject {
    func chime() async
    /// Speaks the text after the "safe" filter; returns how many sentences the filter removed.
    @discardableResult
    func say(_ text: String, language: AppLanguage) async -> Int
    /// Stops at once (a warning, an answer or an SOS needs the speaker).
    func stop()
}

/// The family link's own voice: the phone's voice (AVSpeechSynthesizer, the same voice and speed as
/// Blinder's, the "safe" filter included) in an instance of its own, so a warning on the main voice is
/// never queued behind a message: the message stops instead. The chime is a WAV made on the phone.
final class FamilyVoice: FamilyMessageSpeaking {
    private let voice = LocalVoice()
    private let clips = ClipPlayer()
    private let chimeClip = Chime.wav()
    var rate: () -> Double = { 1.0 }

    func chime() async {
        _ = await clips.play(chimeClip)
    }

    @discardableResult
    func say(_ text: String, language: AppLanguage) async -> Int {
        voice.rateMultiplier = rate()
        return await voice.speak(text, language: language)
    }

    func stop() {
        voice.stop()
        clips.stop()
    }
}

/// A short two-note chime ("ding-ding", 0.4 s), 16-bit mono WAV, made in code: no audio file to ship.
nonisolated enum Chime {
    static let sampleRate = 44_100

    static func wav() -> Data {
        // E6 then A6, each with a soft attack and a bell-like decay.
        let notes: [(frequency: Double, seconds: Double)] = [(1318.5, 0.16), (1760.0, 0.24)]
        var samples: [Int16] = []
        for note in notes {
            let count = Int(note.seconds * Double(sampleRate))
            for index in 0..<count {
                let t = Double(index) / Double(sampleRate)
                let attack = min(1, t / 0.008)
                let decay = exp(-t * 9)
                let tone = sin(2 * .pi * note.frequency * t) + 0.25 * sin(4 * .pi * note.frequency * t)
                samples.append(Int16((0.32 * attack * decay * tone / 1.25 * Double(Int16.max)).rounded()))
            }
        }
        return pcm16WAV(samples, sampleRate: sampleRate)
    }

    static func pcm16WAV(_ samples: [Int16], sampleRate: Int) -> Data {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let byteCount = samples.count * 2
        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36 + byteCount))
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16)) // fmt chunk size
        append(UInt16(1)) // PCM
        append(UInt16(1)) // mono
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * 2)) // bytes per second
        append(UInt16(2)) // block align
        append(UInt16(16)) // bits per sample
        data.append(contentsOf: Array("data".utf8))
        append(UInt32(byteCount))
        for sample in samples { append(sample) }
        return data
    }
}

/// Reads family messages aloud, one after another, without ever talking over Blinder's warnings,
/// answers or an SOS: a message waits until everything else has been quiet for 1.5 s, and stops at
/// once (to be read again from the start later) if something more important needs the voice.
///
/// Each message: a chime, "Message from Nadia:" in Blinder's language, the text in the voice of the
/// language it was written in, then POST /api/device/messages/{id}/spoken. After the last one:
/// "To answer, tap Ask and say: reply, then your message."
final class FamilyMessenger {
    /// A warning, an answer, an SOS or "Are you OK?" is being spoken (or listened for).
    var othersBusy: () -> Bool = { false }
    /// The reply flow or the location question has the voice: wait.
    var isPaused: () -> Bool = { false }
    var language: () -> AppLanguage = { .english }
    var transport: () -> (any FamilyTransport)? = { nil }
    /// A message was read aloud to the end.
    var onSpoken: (FamilyMessage) -> Void = { _ in }

    private let speaker: any FamilyMessageSpeaking
    private let now: () -> Double
    private let poll: Duration
    private var queue = FamilyMessageQueue()
    private var gate: QuietGate
    private var pump: Task<Void, Never>?
    private var pumpID = 0
    /// True while a message is being read (the screen and the tests read it).
    private(set) var isSpeaking = false

    init(speaker: any FamilyMessageSpeaking, quietSeconds: Double = 1.5, poll: Duration = .milliseconds(100),
         now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.speaker = speaker
        self.poll = poll
        self.now = now
        gate = QuietGate(quietSeconds: quietSeconds)
    }

    var pendingCount: Int { queue.pending.count }

    /// New messages from the server (already marked delivered there).
    func receive(_ messages: [FamilyMessage]) {
        guard !queue.add(messages).isEmpty else { return }
        startPump()
    }

    /// Blinder left the foreground: stop speaking; what is left is read when it comes back.
    func pause() {
        pump?.cancel()
        pump = nil
        speaker.stop()
        isSpeaking = false
    }

    /// Resumes after `pause()`.
    func resume() {
        if !queue.isEmpty { startPump() }
    }

    /// Messages switched off, or signed out: nothing more is read.
    func clear() {
        pause()
        queue.removeAll()
    }

    private func startPump() {
        guard pump == nil else { return }
        pumpID += 1
        let id = pumpID
        pump = Task { [weak self] in
            await self?.run()
            // A pump cancelled by `pause()` must not forget a newer one.
            if let self, self.pumpID == id { self.pump = nil }
        }
    }

    private func run() async {
        var spokeAny = false
        while !Task.isCancelled {
            if let message = queue.first {
                guard await waitForQuiet() else { return }
                _ = queue.popFirst()
                if await read(message) {
                    spokeAny = true
                    onSpoken(message)
                    markSpoken(message)
                } else {
                    queue.putBack(message) // something more important came first
                }
            } else if spokeAny {
                spokeAny = false
                guard !othersBusy(), !isPaused() else { continue }
                let language = self.language()
                await speaker.say(FamilyText.string("To answer, tap Ask and say: reply, then your message.", language),
                                  language: language)
            } else {
                return // the queue is empty: a new message starts a new pump
            }
        }
    }

    /// Waits until it has been quiet for `quietSeconds`; false when cancelled.
    private func waitForQuiet() async -> Bool {
        while !Task.isCancelled {
            if gate.mayStart(busy: othersBusy() || isPaused(), at: now()) { return true }
            try? await Task.sleep(for: poll)
        }
        return false
    }

    /// Chime, "Message from Nadia:", the text. False when it was cut off before the end.
    private func read(_ message: FamilyMessage) async -> Bool {
        let cut = Flag()
        isSpeaking = true
        defer { isSpeaking = false }
        // Something more important starts: stop at once, read the message again later.
        let watchdog = Task { [weak self, poll] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.othersBusy() {
                    cut.value = true
                    self.speaker.stop()
                    return
                }
                try? await Task.sleep(for: poll)
            }
        }
        defer { watchdog.cancel() }

        let language = self.language()
        await speaker.chime()
        guard !cut.value, !Task.isCancelled else { return false }
        await speaker.say(Self.introduction(message, language: language), language: language)
        guard !cut.value, !Task.isCancelled else { return false }
        let removed = await speaker.say(message.text, language: Self.voiceLanguage(message, fallback: language))
        guard !cut.value, !Task.isCancelled else { return false }
        if removed > 0 {
            await speaker.say(FamilyText.string("Some words were left out. The whole message is on the Family messages screen.",
                                                language), language: language)
        }
        return !cut.value && !Task.isCancelled
    }

    /// POST …/spoken, tried 3 times (the family panel shows "read aloud").
    private func markSpoken(_ message: FamilyMessage) {
        guard let transport = transport() else { return }
        Task.detached {
            for attempt in 1...3 {
                do {
                    try await transport.markMessageSpoken(id: message.id)
                    return
                } catch let error where FamilyCallFailure(error) == .retry && attempt < 3 {
                    try? await Task.sleep(for: .seconds(2 * attempt))
                } catch {
                    return
                }
            }
        }
    }

    /// "Message from Nadia:" (or "Message from your family:").
    nonisolated static func introduction(_ message: FamilyMessage, language: AppLanguage) -> String {
        let name = message.fromName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if name.isEmpty {
            return FamilyText.string("Message from your family:", language)
        }
        return FamilyText.string("Message from \(name):", language)
    }

    /// The message is read in the voice of the language it was written in (one of Blinder's three),
    /// otherwise in Blinder's language.
    nonisolated static func voiceLanguage(_ message: FamilyMessage, fallback: AppLanguage) -> AppLanguage {
        guard let code = message.language?.lowercased().prefix(2) else { return fallback }
        return AppLanguage(rawValue: String(code)) ?? fallback
    }
}

/// A mutable flag shared by a message and its watchdog (both on the main actor).
private final class Flag {
    var value = false
}
