// swiftlint:disable file_length
import CryptoKit
import Foundation

/// What POST /api/tts/say answered (docs/API.md "Any line in the server's voice").
nonisolated enum SayAudio: Sendable, Equatable {
    /// A WAV clip, and the server's voice tag (`X-Blinder-Voice`: voice, model and style).
    case audio(Data, voice: String?)
    /// No clip: 503 `voice_off` / `voice_paused` / `voice_budget` / `voice_failed`, 422 `filtered`,
    /// `not_found` (a server without the route), `rate_limited` (429), or `http_<status>`.
    case refused(code: String, retryAfter: Double?)
}

/// Where clips come from (the real one is `APIClient`; tests use a fake).
nonisolated protocol ServerSpeechSource: Sendable {
    func sayAudio(_ text: String, language: String) async throws -> SayAudio
}

/// Every line the phone says, in the server's ElevenLabs voice (the same voice as the answers).
///
/// `LocalVoice` hands every line here; the phone's own voice (AVSpeechSynthesizer) is only the
/// emergency backup, logged as `voice.device_fallback` with the reason:
/// 1. A clip already on the phone (`VoiceClipCache`, Application Support, ~20 MB, least recently
///    used out first) plays at once, offline too.
/// 2. Urgent lines (warnings, sound alerts, SOS and "Are you OK?" lines, `prefetchLines`) are
///    recorded in advance, so they come from the cache. One that is not cached yet never waits for
///    the network: the phone's voice says it at once and the clip is fetched for next time.
/// 3. Other lines wait for POST /api/tts/say (up to `waitLimit`, 8 s). Without a clip by then, or
///    when the server has no voice (503, `tts: device`, offline), the phone's voice says the line
///    and the rest of that utterance.
/// 4. Long texts go sentence by sentence, the next one fetched while the current one plays.
/// 5. Settings → "Natural voice for everything" (`feature.naturalVoice`, on by default) turns it off.
final class ServerVoice {
    static let enabledKey = "feature.naturalVoice"
    static let voiceTagKey = "naturalVoice.voiceTag"
    static let prefetchedKey = "naturalVoice.prefetched"
    /// The one the app uses: `AppModel` connects it to the account and the server's config.
    static let shared = ServerVoice()

    /// Lines up to this long are one request; longer texts are cut into sentences.
    nonisolated static let wholeLineLimit = 200
    /// The server takes at most 500 characters; graphemes are fewer than code points, so less.
    nonisolated static let chunkLimit = 400

    /// The client for this phone's account; nil when signed out (then only cached clips play).
    var sourceProvider: () -> (any ServerSpeechSource)? = { nil }
    /// False when the server's config says `"tts": "device"`: /api/tts/say is never called.
    var serverHasVoice: () -> Bool = { true }
    /// The server's voice or style changed (a new `X-Blinder-Voice`): the fixed lines are recorded again.
    var voiceChanged: () -> Void = {}
    var now: () -> Date = Date.init

    let cache: VoiceClipCache
    let defaults: UserDefaults
    let phrases: Phrases
    let waitLimit: Duration
    /// How long an urgent line that is not cached waits for its ElevenLabs clip (12-02).
    let urgentWait: Duration = .milliseconds(2500)
    /// No /api/tts/say call before this (the server said its voice is paused, off or over budget,
    /// or the phone is offline).
    private(set) var pausedUntil: Date = .distantPast
    private var inflight: [String: Task<Data?, Never>] = [:]
    private var waits: [ClipWait] = []
    private var urgent: [AppLanguage: Set<String>] = [:]
    private var prefetching = false

    init(cache: VoiceClipCache = VoiceClipCache(), defaults: UserDefaults = .standard, phrases: Phrases = .bundled,
         waitLimit: Duration = .seconds(8)) {
        self.cache = cache
        self.defaults = defaults
        self.phrases = phrases
        self.waitLimit = waitLimit
    }

    /// Settings → "Natural voice for everything".
    var isEnabled: Bool { defaults.object(forKey: Self.enabledKey) as? Bool ?? true }

    /// Whether a new clip may be asked for right now.
    var canFetch: Bool { isEnabled && serverHasVoice() && now() >= pausedUntil && sourceProvider() != nil }

    /// Names the server's voice and style; part of every cache key, so a new voice re-records.
    var voiceTag: String { defaults.string(forKey: Self.voiceTagKey) ?? "default" }

    func cacheKey(_ text: String, _ language: AppLanguage) -> String {
        VoiceClipCache.key(text, language: language, voice: voiceTag)
    }

    func cachedClip(_ text: String, _ language: AppLanguage) -> Data? {
        isEnabled ? cache.clip(cacheKey(text, language)) : nil
    }

    func isUrgent(_ text: String, _ language: AppLanguage) -> Bool {
        if let lines = urgent[language] { return lines.contains(text) }
        let lines = Set(Self.prefetchLines(language, phrases: phrases))
        urgent[language] = lines
        return lines.contains(text)
    }

    // MARK: - Saying a line

    /// Says `text`: clips where it can, `device` (the phone's voice) where it cannot. `stillWanted`
    /// turns false when the line was stopped or cut off: nothing more is said then.
    func say(_ text: String, language: AppLanguage, urgent isUrgentLine: Bool, clips: any ClipOutput, // swiftlint:disable:this function_parameter_count
             device: (String) async -> Void, stillWanted: () -> Bool) async {
        guard isEnabled else {
            await device(text)
            return
        }
        let parts = Self.chunks(text)
        let urgentLine = isUrgentLine || isUrgent(text.trimmingCharacters(in: .whitespacesAndNewlines), language)
        var phoneFromHere = false
        for (index, part) in parts.enumerated() {
            guard stillWanted() else { return }
            if phoneFromHere {
                await device(part)
                continue
            }
            if let clip = cachedClip(part, language) {
                fetchNext(parts, after: index, language: language)
                if await clips.play(clip) { continue }
                guard stillWanted() else { return }
                Self.logFallback("clip_unplayable", part)
                await device(part)
                continue
            }
            guard canFetch else {
                Self.logFallback(reasonNoFetch, part)
                phoneFromHere = true
                await device(part)
                continue
            }
            if urgentLine {
                await sayUrgentNotCached(part, language: language, clips: clips, device: device, stillWanted: stillWanted)
                continue
            }
            fetchNext(parts, after: index, language: language)
            if let clip = await clip(part, language: language, within: waitLimit) {
                guard stillWanted() else { return }
                if await clips.play(clip) { continue }
            }
            guard stillWanted() else { return }
            Self.logFallback(canFetch ? "no_clip_in_time" : reasonNoFetch, part)
            phoneFromHere = true
            await device(part)
        }
    }

    /// 12-02 (user: "never the iOS voice"): a warning that is not recorded yet waits a short moment for
    /// its ElevenLabs clip (the haptic and the watch tap already went out at once); only without a clip
    /// by then does the phone's own voice say it.
    private func sayUrgentNotCached(_ part: String, language: AppLanguage, clips: any ClipOutput,
                                    device: (String) async -> Void, stillWanted: () -> Bool) async {
        if let clip = await clip(part, language: language, within: urgentWait) {
            guard stillWanted() else { return }
            if await clips.play(clip) { return }
        }
        guard stillWanted() else { return }
        Self.logFallback("urgent_no_clip_in_time", part)
        await device(part)
    }

    private var reasonNoFetch: String {
        if !serverHasVoice() { return "server_tts_device" }
        if sourceProvider() == nil { return "signed_out" }
        if now() < pausedUntil { return "server_voice_paused" }
        return "unknown"
    }

    private static func logFallback(_ reason: String, _ text: String) {
        Log.speech.notice("voice.device_fallback reason=\(reason, privacy: .public) chars=\(text.count, privacy: .public)")
    }

    /// Long texts: the next sentence is fetched while this one plays.
    private func fetchNext(_ parts: [String], after index: Int, language: AppLanguage) {
        let next = index + 1
        guard next < parts.count, cachedClip(parts[next], language) == nil else { return }
        fetch(parts[next], language: language)
    }

    /// Stop: nobody waits for a clip any more (a fetch still running keeps its clip for next time).
    func endWaits() {
        let pending = waits
        waits.removeAll()
        pending.forEach { $0.resume(nil) }
    }

    // MARK: - The network

    /// Asks the server for one line (once, however many wait for it) and keeps the clip.
    @discardableResult
    func fetch(_ text: String, language: AppLanguage) -> Task<Data?, Never>? {
        let key = cacheKey(text, language)
        if let running = inflight[key] { return running }
        guard canFetch, let source = sourceProvider() else { return nil }
        let task = Task { [weak self] () -> Data? in
            let result: SayAudio
            do {
                result = try await source.sayAudio(text, language: language.rawValue)
            } catch {
                self?.inflight[key] = nil
                self?.pause(code: "network", retryAfter: nil)
                return nil
            }
            guard let self else { return nil }
            inflight[key] = nil
            return received(result, text: text, language: language)
        }
        inflight[key] = task
        return task
    }

    /// The clip for `text` if it arrives within `limit` (or before `endWaits`), else nil.
    func clip(_ text: String, language: AppLanguage, within limit: Duration) async -> Data? {
        guard let task = fetch(text, language: language) else { return nil }
        let wait = ClipWait()
        waits.append(wait)
        defer { waits.removeAll { $0 === wait } }
        return await withCheckedContinuation { continuation in
            wait.continuation = continuation
            Task {
                let clip = await task.value
                wait.resume(clip)
            }
            Task {
                try? await Task.sleep(for: limit)
                wait.resume(nil)
            }
        }
    }

    private func received(_ result: SayAudio, text: String, language: AppLanguage) -> Data? {
        switch result {
        case let .audio(data, voice):
            var changed = false
            if let voice, !voice.isEmpty, voice != voiceTag {
                defaults.set(voice, forKey: Self.voiceTagKey) // a new voice or style: new keys from now on
                changed = true
            }
            cache.store(data, for: cacheKey(text, language))
            if changed, !prefetching { voiceChanged() }
            return data
        case let .refused(code, retryAfter):
            pause(code: code, retryAfter: retryAfter)
            return nil
        }
    }

    /// No call for a while after a refusal, so lines go straight to the phone's voice.
    func pause(code: String, retryAfter: Double?) {
        let seconds: Double = switch code {
        case "filtered": 0 // that line only: the phone's filter drops it too
        case "voice_off", "not_found": max(retryAfter ?? 0, 600)
        case "voice_budget": retryAfter ?? 600
        case "voice_paused", "rate_limited": retryAfter ?? 60
        case "network": 20
        default: retryAfter ?? 20
        }
        guard seconds > 0 else { return }
        pausedUntil = max(pausedUntil, now().addingTimeInterval(seconds))
        Log.speech.notice("voice.server_paused code=\(code, privacy: .public) seconds=\(Int(seconds), privacy: .public)")
    }

    // MARK: - Prefetch

    /// Records every fixed line of `language` in the server's voice, once per app version + language
    /// + voice (lines already on the phone cost nothing). Returns the characters sent.
    @discardableResult
    func prefetchIfNeeded(language: AppLanguage) async -> Int {
        guard canFetch, !prefetching else { return 0 }
        // The build number stays "1": the list's fingerprint makes a build with new fixed lines record them.
        let lines = Self.prefetchLines(language, phrases: phrases)
        let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0") + "|" + Self.fingerprint(lines)
        let marker = "\(version)|\(language.rawValue)|\(voiceTag)"
        guard defaults.string(forKey: Self.prefetchedKey) != marker else { return 0 }
        prefetching = true
        defer { prefetching = false }
        let total = lines.reduce(0) { $0 + $1.count }
        var sent = 0
        var missing = 0
        for line in lines where cachedClip(line, language) == nil {
            guard canFetch, let task = fetch(line, language: language) else {
                missing += 1
                break
            }
            sent += line.count
            if await task.value == nil { missing += 1 }
        }
        Log.speech.notice("""
            voice.prefetch language=\(language.rawValue, privacy: .public) lines=\(lines.count, privacy: .public) \
            chars=\(total, privacy: .public) sent=\(sent, privacy: .public) missing=\(missing, privacy: .public)
            """)
        if missing == 0 {
            // The tag may have changed with the first clip: the marker names the voice now in use.
            defaults.set("\(version)|\(language.rawValue)|\(voiceTag)", forKey: Self.prefetchedKey)
        }
        return sent
    }

    /// Every fixed line the phone says in `language` that must never wait: the door warning, cars
    /// coming, stairs, depth warnings, the ten sound alerts, the SOS and "Are you OK?" lines, and the
    /// short fixed sentences (ready, listening, not sure, error). Nothing it never says.
    nonisolated static func prefetchLines(_ language: AppLanguage, phrases: Phrases) -> [String] {
        var lines: [String] = [
            phrases.text(.doorClose, language), phrases.text(.doorTakeCare, language), // the scene-label door
            phrases.text(.ready, language), phrases.text(.listening, language),
            phrases.text(.notSure, language), phrases.text(.error, language),
            L10n.string("I didn't hear a question. Please try again.", language),
        ]
        for object in CameraDangerPolicy.vehicleIDs.sorted() {
            for direction in [CameraDangerPolicy.Direction.ahead, .left, .right] {
                lines.append(DangerMonitor.vehicleLine(object, direction, language))
            }
        }
        lines.append(L10n.string("Stairs ahead.", language))
        lines.append(ObstacleWarningText.sentence(language)) // "something right in front of you" (Warnings/ObstacleAhead.swift)
        // The door warning in steps (feat/phone-door-watch): one, two, three, four, a few steps, and no distance.
        for metres in [nil, 0.7, 1.4, 2.1, 2.8, 4.0] as [Double?] {
            lines.append(DoorWarningText.close(metres: metres, language, phrases: phrases))
        }
        let depth: [DepthWarning] = [
            .headHeight(metres: nil), .headHeight(metres: 1), .headHeight(metres: 2),
            .stepDown(metres: nil), .stepDown(metres: 1), .stepDown(metres: 2), .stepDown(metres: 3),
        ]
        lines += depth.map { DepthWarnings.sentence($0, language: language) }
        lines += SoundKind.allCases.map { SoundText.alert($0, language) }
        lines += DangerMonitor.fixedLines(language)
        var seen = Set<String>()
        return lines.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// A stable fingerprint of the fixed lines (FNV-1a), part of the prefetch marker.
    nonisolated static func fingerprint(_ lines: [String]) -> String {
        var hash: UInt32 = 2_166_136_261
        for byte in lines.joined(separator: "\n").utf8 {
            hash = (hash ^ UInt32(byte)) &* 16_777_619
        }
        return String(hash, radix: 16)
    }

    // MARK: - Cutting long texts

    /// One request for a short line; sentence by sentence (each ≤ `chunkLimit`) for a long one.
    nonisolated static func chunks(_ text: String) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if trimmed.count <= wholeLineLimit { return [trimmed] }
        var parts: [String] = []
        trimmed.enumerateSubstrings(in: trimmed.startIndex..., options: [.bySentences, .localized]) { sentence, _, _, _ in
            guard let sentence = sentence?.trimmingCharacters(in: .whitespacesAndNewlines), !sentence.isEmpty else {
                return
            }
            parts += split(sentence, limit: chunkLimit)
        }
        return parts.isEmpty ? split(trimmed, limit: chunkLimit) : parts
    }

    /// A sentence over `limit` characters is cut at the last space before the limit.
    nonisolated static func split(_ sentence: String, limit: Int) -> [String] {
        var out: [String] = []
        var rest = Substring(sentence)
        while rest.count > limit {
            let end = rest.index(rest.startIndex, offsetBy: limit)
            let cut = rest[..<end].lastIndex(of: " ") ?? end
            let piece = rest[..<cut].trimmingCharacters(in: .whitespaces)
            if !piece.isEmpty { out.append(piece) }
            rest = rest[cut...].drop { $0 == " " }
        }
        if !rest.isEmpty { out.append(String(rest)) }
        return out
    }
}

/// One wait for a clip: whichever comes first (the clip, the time limit, a stop) ends it.
private final class ClipWait {
    var continuation: CheckedContinuation<Data?, Never>?

    func resume(_ clip: Data?) {
        continuation?.resume(returning: clip)
        continuation = nil
    }
}

/// The clips on the phone: Application Support/VoiceClips, one WAV per (text, language, voice),
/// least recently used removed first once over `limitBytes`. Not backed up.
final class VoiceClipCache {
    let directory: URL
    let limitBytes: Int

    init(directory: URL? = nil, limitBytes: Int = 20 * 1024 * 1024) {
        self.directory = directory ?? Self.defaultDirectory
        self.limitBytes = limitBytes
    }

    nonisolated static var defaultDirectory: URL {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("VoiceClips", isDirectory: true)
    }

    nonisolated static func key(_ text: String, language: AppLanguage, voice: String) -> String {
        let digest = SHA256.hash(data: Data("\(voice)|\(language.rawValue)|\(text)".utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private func file(_ key: String) -> URL {
        directory.appendingPathComponent(key + ".wav")
    }

    func clip(_ key: String) -> Data? {
        let url = file(key)
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        // Used now: the least recently used clips go first.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return data
    }

    func store(_ clip: Data, for key: String) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var folder = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
            try clip.write(to: file(key), options: .atomic)
        } catch {
            Log.speech.error("Voice clip not saved: \(error.localizedDescription, privacy: .public)")
            return
        }
        trim()
    }

    private struct ClipFile {
        let url: URL
        let used: Date
        let size: Int
    }

    var totalBytes: Int { entries().reduce(0) { $0 + $1.size } }

    /// Removes the least recently used clips until the folder is under `limitBytes`.
    func trim() {
        var all = entries()
        var total = all.reduce(0) { $0 + $1.size }
        guard total > limitBytes else { return }
        all.sort { $0.used < $1.used }
        for entry in all where total > limitBytes {
            try? FileManager.default.removeItem(at: entry.url)
            total -= entry.size
        }
    }

    private func entries() -> [ClipFile] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return ClipFile(url: url, used: values.contentModificationDate ?? .distantPast, size: values.fileSize ?? 0)
        }
    }
}

// MARK: - The app's connection

extension AppModel {
    /// ServerVoice asks this account's client, and never calls /api/tts/say when the server's config
    /// says `"tts": "device"`; a new server voice records the fixed lines again.
    func connectServerVoice() {
        ServerVoice.shared.sourceProvider = { [weak self] in self?.api }
        ServerVoice.shared.serverHasVoice = { [weak self] in self?.serverConfig?.tts != .device }
        ServerVoice.shared.voiceChanged = { [weak self] in self?.prefetchVoice() }
    }

    /// Records every fixed warning and alert line of the app's language in the server's voice, in
    /// the background, once per app version + language + voice (ServerVoice.prefetchIfNeeded).
    func prefetchVoice() {
        let language = settings.language
        Task { await ServerVoice.shared.prefetchIfNeeded(language: language) }
    }
}
