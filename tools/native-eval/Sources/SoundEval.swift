import AVFoundation
import Foundation
import SoundAnalysis

/// Sound alerts on real recordings: Apple's `.version1` classifier on each file with the app's window
/// (SoundListener: 1.5 s, 50 % overlap, classes ≥ 0.05 kept), then the app's own `SoundAlertPolicy`.
enum SoundEval {
    struct Clip: Decodable {
        let file: String
        let kind: String
        let title: String
    }

    static func knownClasses() -> [String] {
        (try? SNClassifySoundRequest(classifierIdentifier: .version1).knownClassifications) ?? []
    }

    /// Silence before and after each clip: the phone's microphone runs all the time, so a sound at a clip's
    /// very start or end is still inside two half-overlapping windows (a cut clip would hide it in one).
    static let padSeconds = 2.0

    /// The classifier's windows for one file (in time order), streamed like the app's microphone tap
    /// (SNAudioStreamAnalyzer, 8192-frame buffers); times are seconds into the clip itself.
    static func windows(_ url: URL, overlap: Double) throws -> [(time: Double, window: SoundWindow)] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let analyzer = SNAudioStreamAnalyzer(format: format)
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        request.windowDuration = CMTime(seconds: 1.5, preferredTimescale: 48_000)
        request.overlapFactor = overlap
        let observer = Collector()
        try analyzer.add(request, withObserver: observer)
        let chunk: AVAudioFrameCount = 8192
        var position: AVAudioFramePosition = 0
        func feedSilence(_ seconds: Double) {
            var left = AVAudioFrameCount(seconds * format.sampleRate)
            while left > 0 {
                let count = min(chunk, left)
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { return }
                buffer.frameLength = count // zero-filled
                analyzer.analyze(buffer, atAudioFramePosition: position)
                position += AVAudioFramePosition(count)
                left -= count
            }
        }
        feedSilence(padSeconds)
        while file.framePosition < file.length {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { break }
            try file.read(into: buffer, frameCount: chunk)
            if buffer.frameLength == 0 { break }
            analyzer.analyze(buffer, atAudioFramePosition: position)
            position += AVAudioFramePosition(buffer.frameLength)
        }
        feedSilence(padSeconds)
        analyzer.completeAnalysis()
        return observer.windows.map { ($0.time - padSeconds, $0.window) }.sorted { $0.time < $1.time }
    }

    final class Collector: NSObject, SNResultsObserving, @unchecked Sendable {
        var windows: [(time: Double, window: SoundWindow)] = []
        func request(_ request: any SNRequest, didProduce result: any SNResult) {
            guard let result = result as? SNClassificationResult else { return }
            var confidences: [String: Double] = [:]
            for classification in result.classifications where classification.confidence >= 0.05 {
                confidences[classification.identifier] = classification.confidence
            }
            windows.append((result.timeRange.start.seconds, SoundWindow(confidences: confidences)))
        }
    }

    struct FileResult: Encodable {
        let file: String
        let kind: String
        /// Kinds the policy alerted (confident, first of a cooldown).
        let alerts: [String]
        /// Kinds only logged as weak hints ("I'm not sure").
        let hints: [String]
        /// Seconds into the clip of the first alert of the expected kind.
        let firstAlert: Double?
        /// Highest window confidence of each kind that reached 0.2.
        let peaks: [String: Double]
        /// The classifier's top 3 classes over the clip (by peak confidence), to see what it heard.
        let top: [String]
        let windows: Int
    }

    static func run(media: URL, overlapping: Bool) throws -> [FileResult] {
        let dir = media.appendingPathComponent("audio")
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("manifest") && $0.hasSuffix(".json") }.sorted()
        let clips = try names.flatMap { try JSONDecoder().decode([Clip].self, from: Data(contentsOf: dir.appendingPathComponent($0))) }
        var results: [FileResult] = []
        for clip in clips {
            let all = try windows(dir.appendingPathComponent(clip.file), overlap: overlapping ? 0.5 : 0)
            var policy = SoundAlertPolicy()
            var alerts: [String] = [], hints: [String] = []
            var firstAlert: Double?
            var peaks: [String: Double] = [:]
            var classPeaks: [String: Double] = [:]
            for (time, window) in all {
                for (id, value) in window.confidences where !SoundKind.isSpeechOrMusic(id) || true {
                    classPeaks[id] = max(classPeaks[id] ?? 0, value)
                }
                for kind in SoundKind.allCases {
                    let value = window.confidence(of: kind)
                    if value >= 0.2 { peaks[kind.rawValue] = max(peaks[kind.rawValue] ?? 0, (value * 100).rounded() / 100) }
                }
                for event in policy.update(window, at: time, overlapping: overlapping) {
                    if event.alert {
                        alerts.append(event.kind.rawValue)
                        if event.kind.rawValue == clip.kind, firstAlert == nil { firstAlert = time + 1.5 }
                    } else if !event.confident, !hints.contains(event.kind.rawValue) {
                        hints.append(event.kind.rawValue)
                    }
                }
            }
            let top = classPeaks.sorted { $0.value > $1.value }.prefix(3).map { "\($0.key) \(String(format: "%.2f", $0.value))" }
            results.append(FileResult(file: clip.file, kind: clip.kind, alerts: Array(Set(alerts)).sorted(), hints: hints,
                                      firstAlert: firstAlert, peaks: peaks, top: top, windows: all.count))
        }
        return results
    }

    /// Every (threshold, windows-in-a-row) rule for every kind against all clips: hits on that kind's
    /// clips, and clips of anything else (negatives and other kinds) that the rule would alert on.
    static func sweep(media: URL) throws -> String {
        let dir = media.appendingPathComponent("audio")
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("manifest") && $0.hasSuffix(".json") }.sorted()
        let clips = try names.flatMap { try JSONDecoder().decode([Clip].self, from: Data(contentsOf: dir.appendingPathComponent($0))) }
        let traces = try clips.map { clip in (clip, try windows(dir.appendingPathComponent(clip.file), overlap: 0.5)) }
        var lines = ["| kind | current rule | threshold | windows | hits | false alerts (files) | which |", "|---|---|---|---|---|---|---|"]
        for kind in SoundKind.allCases {
            let positives = traces.filter { $0.0.kind == kind.rawValue }
            for threshold in [0.4, 0.5, 0.6, 0.7] {
                for needed in 1...3 {
                    func fires(_ trace: [(time: Double, window: SoundWindow)]) -> Bool {
                        var streak = 0
                        for item in trace {
                            streak = item.window.confidence(of: kind) >= threshold ? streak + 1 : 0
                            if streak >= needed { return true }
                        }
                        return false
                    }
                    let hits = positives.filter { fires($0.1) }.count
                    let falses = traces.filter { $0.0.kind != kind.rawValue && fires($0.1) }
                    let current = kind.rule.threshold == threshold && kind.rule.windows == needed ? "◀ now" : ""
                    lines.append("| \(kind.rawValue) | \(current) | \(threshold) | \(needed) | \(hits)/\(positives.count) | \(falses.count) | \(cell(falses.map { $0.0.kind + ":" + $0.0.file.prefix(28) }.joined(separator: ", "), max: 160)) |")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Per-window confidences of one kind (debugging a miss).
    static func trace(_ url: URL, kind: SoundKind) throws -> String {
        try windows(url, overlap: 0.5).map { String(format: "%.2f:%.2f", $0.time, $0.window.confidence(of: kind)) }.joined(separator: " ")
    }

    static func report(_ results: [FileResult]) -> String {
        var lines: [String] = []
        let kinds = SoundKind.allCases.map(\.rawValue)
        lines.append("| kind | n | alerted (hit) | weak hint only | missed | wrong-kind alerts | median time to alert |")
        lines.append("|---|---|---|---|---|---|---|")
        for kind in kinds {
            let rows = results.filter { $0.kind == kind }
            guard !rows.isEmpty else { continue }
            let hits = rows.filter { $0.alerts.contains(kind) }
            let hintOnly = rows.filter { !$0.alerts.contains(kind) && $0.hints.contains(kind) }
            let wrong = rows.reduce(0) { $0 + $1.alerts.filter { $0 != kind }.count }
            let times = hits.compactMap(\.firstAlert).sorted()
            let median = times.isEmpty ? "-" : String(format: "%.1f s", times[times.count / 2])
            lines.append("| \(kind) | \(rows.count) | \(hits.count) | \(hintOnly.count) | \(rows.count - hits.count - hintOnly.count) | \(wrong) | \(median) |")
        }
        let negatives = results.filter { $0.kind.hasPrefix("negative") }
        let negativeAlerts = negatives.filter { !$0.alerts.isEmpty }
        let minutes = Double(negatives.reduce(0) { $0 + $1.windows }) * 0.75 / 60
        lines.append("| negatives (speech, music, street…) | \(negatives.count) | — | \(negatives.filter { !$0.hints.isEmpty }.count) files with a hint | — | \(negatives.reduce(0) { $0 + $1.alerts.count }) alerts in \(negativeAlerts.count) files (\(String(format: "%.1f", minutes)) min) | — |")
        lines.append("")
        lines.append("Per file:")
        lines.append("")
        lines.append("| file | expected | alerts | hints | first alert | peaks (kinds ≥ 0.2) | classifier top 3 |")
        lines.append("|---|---|---|---|---|---|---|")
        for row in results {
            let peaks = row.peaks.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
            lines.append("| \(row.file) | \(row.kind) | \(row.alerts.joined(separator: ", ")) | \(row.hints.joined(separator: ", ")) | \(row.firstAlert.map { String(format: "%.1f s", $0) } ?? "") | \(peaks) | \(row.top.joined(separator: ", ")) |")
        }
        return lines.joined(separator: "\n")
    }
}
