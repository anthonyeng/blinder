import Foundation

/// The FastVLM-0.5B weights for offline descriptions: where they come from and where they live.
///
/// Not bundled in the app: 1.25 GB would make every install and TestFlight upload that big, for
/// a fallback. They are downloaded once, on Wi-Fi, from Settings → Offline descriptions, into
/// Application Support (kept out of iCloud backups), and can be deleted there again.
///
/// Source: mlx-community/FastVLM-0.5B-bf16 on Hugging Face, the MLX conversion of
/// apple/FastVLM-0.5B that mlx-swift-lm itself registers (`VLMRegistry.fastvlm`), pinned to
/// one revision. Licence: Apple AMLR (research use), like MobileCLIP — fine for the course.
nonisolated enum OfflineModel {
    static let repository = "mlx-community/FastVLM-0.5B-bf16"
    static let revision = "81ffe929046666c43de53691147b1669ba0f3a4c"

    /// Every file the model needs, with its exact size: the size check is how a finished
    /// download is told apart from an interrupted one.
    static let files: [(name: String, bytes: Int64)] = [
        ("config.json", 4_885),
        ("added_tokens.json", 80),
        ("chat_template.jinja", 1_027),
        ("merges.txt", 1_670_344),
        ("preprocessor_config.json", 788),
        ("processor_config.json", 124),
        ("special_tokens_map.json", 367),
        ("tokenizer.json", 11_413_100),
        ("tokenizer_config.json", 1_120),
        ("vocab.json", 2_776_833),
        ("model.safetensors", 1_245_513_874),
    ]

    static var totalBytes: Int64 { files.reduce(0) { $0 + $1.bytes } }

    static func url(of file: String) -> URL {
        // swiftlint:disable:next force_unwrapping
        URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(file)")!
    }

    /// Application Support/OfflineModels/FastVLM-0.5B
    static var directory: URL {
        URL.applicationSupportDirectory.appending(path: "OfflineModels/FastVLM-0.5B", directoryHint: .isDirectory)
    }

    static func isInstalled(in directory: URL = directory) -> Bool {
        files.allSatisfy { file in
            let path = directory.appending(path: file.name).path
            let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) ?? -1
            return size == file.bytes
        }
    }

    static func delete() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    /// Downloads the missing files one after another. `progress` gets 0...1 over all bytes.
    static func download(progress: @escaping @Sendable (Double) -> Void) async throws {
        var folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)

        let total = Double(totalBytes)
        var done: Int64 = 0
        for file in files {
            let target = folder.appending(path: file.name)
            if isComplete(target, bytes: file.bytes) {
                done += file.bytes
                progress(Double(done) / total)
                continue
            }
            let before = done
            let delegate = DownloadProgress { written in progress(Double(before + written) / total) }
            let (temporary, response) = try await URLSession.shared.download(from: url(of: file.name), delegate: delegate)
            guard (response as? HTTPURLResponse)?.statusCode == 200, isComplete(temporary, bytes: file.bytes) else {
                try? FileManager.default.removeItem(at: temporary)
                throw URLError(.badServerResponse)
            }
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: temporary, to: target)
            done += file.bytes
            progress(Double(done) / total)
        }
    }

    private static func isComplete(_ url: URL, bytes: Int64) -> Bool {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? -1
        return size == bytes
    }
}

/// Reports the bytes written so far for one file.
nonisolated private final class DownloadProgress: NSObject, URLSessionDownloadDelegate, Sendable {
    let onBytes: @Sendable (Int64) -> Void

    init(onBytes: @escaping @Sendable (Int64) -> Void) {
        self.onBytes = onBytes
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        onBytes(totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The async `download(from:delegate:)` call hands the file back itself.
    }
}
