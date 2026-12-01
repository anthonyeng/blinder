import AVFoundation

/// Picks the best voice installed on the phone for a language (free, on-device, offline):
/// Premium neural voices first (Ava, Zoe, Evan… — downloaded in Settings → Accessibility →
/// Read & Speak → Voices), then Enhanced, then the default compact voice. Novelty voices
/// (Bells, Bubbles…) and the user's Personal Voice are never picked.
nonisolated enum VoicePicker {
    /// What ranking needs from a voice (a struct, so tests don't need installed voices).
    struct Candidate: Equatable {
        let identifier: String
        let name: String
        let language: String // BCP 47, e.g. "en-US", "fr-FR", "ar-001"
        let quality: Int // AVSpeechSynthesisVoiceQuality raw value: 1 default, 2 enhanced, 3 premium
        let isNovelty: Bool
        let isPersonal: Bool
    }

    /// Voices that sound warm and clear for spoken answers, best first, per language.
    static let preferredNames: [String: [String]] = [
        "en": ["Ava", "Zoe", "Evan", "Nathan", "Joelle", "Noelle", "Samantha"],
        "fr": ["Audrey", "Thomas", "Amélie", "Aurélie", "Marie"],
        "ar": ["Majed", "Laila", "Maged", "Tarik"],
    ]

    /// The best candidate for `language` ("en-US", "fr-FR", "ar"), or nil if none matches.
    /// Order: quality, then the exact region, then the preferred-name list, then the name.
    static func best(of candidates: [Candidate], for language: String) -> Candidate? {
        let base = baseLanguage(language)
        let names = preferredNames[base] ?? []
        func nameRank(_ candidate: Candidate) -> Int {
            names.firstIndex { candidate.name.hasPrefix($0) } ?? names.count
        }
        return candidates
            .filter { baseLanguage($0.language) == base && !$0.isNovelty && !$0.isPersonal }
            .min { lhs, rhs in
                if lhs.quality != rhs.quality { return lhs.quality > rhs.quality }
                let lhsRegion = lhs.language.caseInsensitiveCompare(language) == .orderedSame
                let rhsRegion = rhs.language.caseInsensitiveCompare(language) == .orderedSame
                if lhsRegion != rhsRegion { return lhsRegion }
                if nameRank(lhs) != nameRank(rhs) { return nameRank(lhs) < nameRank(rhs) }
                return lhs.name < rhs.name
            }
    }

    static func baseLanguage(_ tag: String) -> String {
        String(tag.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? "")
    }

    /// The installed voice to use for `language`, cached (the voice list is slow to read).
    @MainActor
    static func voice(for language: String) -> AVSpeechSynthesisVoice? {
        if let cached = cache[language] { return cached }
        let installed = AVSpeechSynthesisVoice.speechVoices()
        let candidates = installed.map { voice in
            Candidate(identifier: voice.identifier, name: voice.name, language: voice.language,
                      quality: voice.quality.rawValue,
                      isNovelty: voice.voiceTraits.contains(.isNoveltyVoice),
                      isPersonal: voice.voiceTraits.contains(.isPersonalVoice))
        }
        let chosen = best(of: candidates, for: language)
            .flatMap { AVSpeechSynthesisVoice(identifier: $0.identifier) }
            ?? AVSpeechSynthesisVoice(language: language)
        cache[language] = chosen
        return chosen
    }

    /// Forget the choice, e.g. after the user downloads a Premium voice.
    @MainActor
    static func reset() {
        cache.removeAll()
    }

    @MainActor private static var cache: [String: AVSpeechSynthesisVoice?] = [:]
}
