import AVFoundation
import Synchronization
import VideoToolbox

/// Records a walk for the test set (Settings → Test mode).
///
/// The frames are the *processed* ones — faces already blurred — so recordings respect the
/// same privacy rule as the live stream. Encoding uses VideoToolbox directly: a
/// `VTCompressionSession` turns each frame into HEVC on the phone's hardware encoder, and
/// `AVAssetWriter` stores the compressed samples as-is (passthrough) in a .mov file.
/// A sidecar JSON lists every frame's timestamp and quick-filter scores, which the test-set
/// tools use to line questions up with frames.
///
/// Thread safety: frames are appended from the frame pipeline, while VideoToolbox delivers
/// compressed samples on its own thread. All mutable state lives behind one `Mutex`, which is
/// what makes the `@unchecked Sendable` below true.
nonisolated final class WalkRecorder: @unchecked Sendable {
    struct FrameRecord: Codable, Sendable {
        var pts: Double
        var wallTime: String
        var sharpness: Double
        var brightness: Double
        var novelty: Double
        var facesBlurred: Int
    }

    struct Sidecar: Codable, Sendable {
        var video: String
        var startedAt: String
        var width: Int
        var height: Int
        var codec = "hevc"
        var frames: [FrameRecord]
    }

    private struct State {
        var session: VTCompressionSession?
        var writer: AVAssetWriter?
        var input: AVAssetWriterInput?
        var sessionStarted = false
        var records: [FrameRecord] = []
        var failed = false
    }

    let videoURL: URL
    let width: Int
    let height: Int
    private let startedAt = Date()
    private let state = Mutex(State())

    /// Creates `Documents/Walks/walk-<time>.mov` (visible in the Files app).
    init(width: Int, height: Int, directory: URL = WalkRecorder.walksDirectory) throws {
        self.width = width
        self.height = height
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = Date().formatted(.iso8601.year().month().day().dateSeparator(.dash).time(includingFractionalSeconds: false).timeSeparator(.omitted))
        videoURL = directory.appending(path: "walk-\(stamp).mov")

        let writer = try AVAssetWriter(outputURL: videoURL, fileType: .mov)
        let session = try Self.makeSession(width: width, height: height)
        state.withLock {
            $0.writer = writer
            $0.session = session
        }
    }

    static var walksDirectory: URL {
        URL.documentsDirectory.appending(path: "Walks", directoryHint: .isDirectory)
    }

    /// Encodes one processed frame. Never blocks on the encoder.
    func append(_ pixelBuffer: CVPixelBuffer, pts: CMTime, scores: FrameScores, facesBlurred: Int) {
        let session = state.withLock { state -> VTCompressionSession? in
            guard !state.failed else { return nil }
            state.records.append(FrameRecord(
                pts: pts.seconds, wallTime: APITime.string(from: Date()),
                sharpness: scores.sharpness, brightness: scores.brightness,
                novelty: scores.novelty, facesBlurred: facesBlurred
            ))
            return state.session
        }
        guard let session else { return }

        VTCompressionSessionEncodeFrame(
            session, imageBuffer: pixelBuffer, presentationTimeStamp: pts, duration: .invalid,
            frameProperties: nil, infoFlagsOut: nil
        ) { [weak self] status, _, sampleBuffer in
            guard let self, status == noErr, let sampleBuffer else { return }
            self.write(sampleBuffer)
        }
    }

    /// Flushes the encoder, closes the movie and writes the sidecar JSON.
    func finish() async -> URL? {
        let session = state.withLock { $0.session }
        if let session {
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(session)
        }
        let (writer, input, records) = state.withLock { state in
            state.session = nil
            return (state.writer, state.input, state.records)
        }
        guard let writer, let input, writer.status == .writing else { return nil }
        input.markAsFinished()
        await writer.finishWriting()

        let sidecar = Sidecar(
            video: videoURL.lastPathComponent, startedAt: APITime.string(from: startedAt),
            width: width, height: height, frames: records
        )
        let encoder = JSONEncoder.api
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let json = try? encoder.encode(sidecar) {
            try? json.write(to: videoURL.deletingPathExtension().appendingPathExtension("json"))
        }
        return videoURL
    }

    // MARK: - Private

    /// Called on VideoToolbox's thread with one compressed HEVC sample.
    private func write(_ sampleBuffer: CMSampleBuffer) {
        state.withLock { state in
            guard !state.failed, let writer = state.writer else { return }
            if state.input == nil {
                // The first sample tells the writer the exact HEVC format (passthrough input).
                let input = AVAssetWriterInput(
                    mediaType: .video, outputSettings: nil,
                    sourceFormatHint: CMSampleBufferGetFormatDescription(sampleBuffer)
                )
                input.expectsMediaDataInRealTime = true
                guard writer.canAdd(input) else {
                    state.failed = true
                    return
                }
                writer.add(input)
                state.input = input
            }
            if !state.sessionStarted {
                guard writer.startWriting() else {
                    state.failed = true
                    return
                }
                writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
                state.sessionStarted = true
            }
            if let input = state.input, input.isReadyForMoreMediaData {
                input.append(sampleBuffer)
            }
        }
    }

    private static func makeSession(width: Int, height: Int) throws -> VTCompressionSession {
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: nil, width: Int32(width), height: Int32(height),
            codecType: kCMVideoCodecType_HEVC, encoderSpecification: nil,
            imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &session
        )
        guard status == noErr, let session else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        let properties: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_HEVC_Main_AutoLevel,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_AverageBitRate: 4_000_000,
            kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration: 2,
        ]
        for (key, value) in properties {
            VTSessionSetProperty(session, key: key, value: value as CFTypeRef)
        }
        VTCompressionSessionPrepareToEncodeFrames(session)
        return session
    }
}
