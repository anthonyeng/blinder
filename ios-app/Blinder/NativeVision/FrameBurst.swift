import CoreMedia
import CoreVideo

/// A processed camera frame (faces already blurred) with its Metal scores. The pipeline renders every
/// frame into a fresh pool buffer and never writes to it again, so it can be read on any queue.
nonisolated struct SharpFrame: @unchecked Sendable {
    let buffer: CVPixelBuffer
    let sharpness: Double
    let brightness: Double
}

/// "Read this" and "What am I pointing at?" look at the sharpest frame of a short burst: the pipeline
/// offers every freshly scored frame (up to 15 a second, Filters/QuickFilter.metal's Laplacian
/// variance) for `seconds`, and only the sharpest so far is kept (one 8 MB buffer, not the burst).
nonisolated struct FrameBurst: Sendable {
    let id: Int
    /// Host-clock time (the camera's) the burst ends at.
    let until: Double
    private(set) var best: SharpFrame?
    private(set) var offered = 0

    init(id: Int, until: Double) {
        self.id = id
        self.until = until
    }

    /// Offers one frame; returns true once the burst is over (this frame came after its end).
    mutating func offer(_ frame: SharpFrame, at time: Double) -> Bool {
        guard time <= until else { return true }
        offered += 1
        if best.map({ frame.sharpness > $0.sharpness }) ?? true { best = frame }
        return false
    }
}

extension FramePipeline {
    /// The sharpest processed frame of the next `seconds` (nil when the camera sends nothing). A new
    /// burst ends the one before it.
    func sharpestFrame(within seconds: Double) async -> SharpFrame? {
        finishBurst()
        burstCounter += 1
        let id = burstCounter
        let now = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        return await withCheckedContinuation { continuation in
            burst = FrameBurst(id: id, until: now + seconds)
            burstWaiter = continuation
            Task {
                // The camera stopped (or never started): answer with what there is.
                try? await Task.sleep(for: .seconds(seconds + 0.6))
                if burst?.id == id { finishBurst() }
            }
        }
    }

    /// Called by `process` for every freshly scored frame while a burst runs.
    func offerToBurst(_ buffer: CVPixelBuffer, scores: FrameScores, at time: Double) {
        guard var current = burst else { return }
        let done = current.offer(SharpFrame(buffer: buffer, sharpness: scores.sharpness, brightness: scores.brightness), at: time)
        burst = current
        if done { finishBurst() }
    }

    func finishBurst() {
        let waiter = burstWaiter
        let best = burst?.best
        burst = nil
        burstWaiter = nil
        waiter?.resume(returning: best)
    }
}
