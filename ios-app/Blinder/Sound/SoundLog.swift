import Foundation

/// What Blinder heard in the last 10 minutes, for "What did I just hear?": the kind of sound, when,
/// and how sure the classifier was. Never audio, never words: the microphone's buffers go to the
/// classifier and are dropped; only these labels are kept, in memory, and nothing older than
/// `keep` seconds (the same 10 minutes the server keeps frames).
///
/// Pure value type, fully unit-tested.
nonisolated struct SoundLog: Sendable, Equatable {
    nonisolated struct Entry: Sendable, Equatable {
        let kind: SoundKind
        var firstHeard: Date
        var lastHeard: Date
        /// The best confidence while it lasted.
        var confidence: Double
        /// At least one window reached the kind's threshold for long enough (`SoundAlertPolicy`).
        var confident: Bool
    }

    static let keep: TimeInterval = 600
    /// The same kind heard again within this long is the same sound going on.
    static let mergeWithin: TimeInterval = 20

    private(set) var entries: [Entry] = []

    mutating func record(_ event: SoundEvent, at date: Date) {
        prune(now: date)
        if let index = entries.lastIndex(where: { $0.kind == event.kind }),
           date.timeIntervalSince(entries[index].lastHeard) <= Self.mergeWithin {
            entries[index].lastHeard = date
            entries[index].confidence = max(entries[index].confidence, event.confidence)
            entries[index].confident = entries[index].confident || event.confident
            return
        }
        entries.append(Entry(kind: event.kind, firstHeard: date, lastHeard: date, confidence: event.confidence,
                             confident: event.confident))
    }

    mutating func prune(now: Date) {
        entries.removeAll { now.timeIntervalSince($0.lastHeard) > Self.keep }
    }

    /// The last 10 minutes, newest first.
    func recent(now: Date) -> [Entry] {
        entries.filter { now.timeIntervalSince($0.lastHeard) <= Self.keep }
            .sorted { $0.lastHeard > $1.lastHeard }
    }

    mutating func clear() {
        entries.removeAll()
    }
}

/// The spoken answer to "What did I just hear?", from the log.
///
/// - Nothing in the last 10 minutes: "I didn't hear anything I recognise."
/// - Only weak hints: "I'm not sure. It may have been a dog barking, about 2 minutes ago."
/// - Otherwise the confident sounds, newest first, at most three: "I heard a siren, just now.
///   Before that, someone knocking, about 4 minutes ago."
nonisolated enum SoundAnswer {
    static let maxSounds = 3

    static func text(_ entries: [SoundLog.Entry], now: Date, language: AppLanguage) -> String {
        let confident = entries.filter(\.confident)
        guard !confident.isEmpty else {
            guard let hint = entries.max(by: { $0.lastHeard < $1.lastHeard }) else {
                return SoundText.string(.heardNothing, language)
            }
            return SoundText.format(.notSureMaybe, language, SoundText.phrase(hint.kind, language),
                                    SoundText.ago(now.timeIntervalSince(hint.lastHeard), language))
        }
        var seen = Set<SoundKind>()
        let newest = confident.sorted { $0.lastHeard > $1.lastHeard }.filter { seen.insert($0.kind).inserted }
        return newest.prefix(maxSounds).enumerated().map { index, entry in
            SoundText.format(index == 0 ? .heardFirst : .heardBefore, language, SoundText.phrase(entry.kind, language),
                             SoundText.ago(now.timeIntervalSince(entry.lastHeard), language))
        }.joined(separator: " ")
    }
}
