import Foundation

/// What the GPU quick filter measured for one frame.
nonisolated struct FrameScores: Sendable, Equatable {
    /// Variance of the Laplacian on a 0–255 grey scale. Higher = sharper.
    /// Rough guide at 640x360: < 40 blurred, 100–1000 a normal in-focus scene.
    var sharpness: Double
    /// Mean brightness, 0 (black) ... 1 (white).
    var brightness: Double
    /// Mean absolute grey-level difference vs the last frame we sent, 0 ... 1.
    /// 1 when there is no previous frame yet.
    var novelty: Double
}

/// Decides which camera frames are worth analysing on the phone (decision D2): uploaded in
/// lite mode, recorded on test walks, checked for doors and items. The live video does not ask
/// it: every frame goes there (FramePipeline), so the family's view stays fluid.
///
/// - Never more than `maxFPS` (battery, heat).
/// - Blurry frames and repeats of the last kept frame are skipped ...
/// - ... but at least `minFPS` frames per second are always kept, so doors and items are
///   checked even while the camera shakes.
///
/// A pure value type: it only looks at the scores and the clock, so it is fully unit-tested.
nonisolated struct KeepPolicy: Sendable {
    struct Configuration: Sendable, Equatable {
        var minSharpness: Double = 40
        var minNovelty: Double = 0.03
        var minFPS: Double = 5
        var maxFPS: Double = 15
    }

    enum Decision: Sendable, Equatable {
        case send(SendReason)
        case drop(DropReason)

        var shouldSend: Bool {
            if case .send = self { return true }
            return false
        }
    }

    enum SendReason: Sendable, Equatable {
        case first        // nothing sent yet
        case informative  // sharp and new
        case keepAlive    // the minimum frame rate requires a frame now
    }

    enum DropReason: Sendable, Equatable {
        case tooSoon   // over the maximum frame rate
        case blurry
        case repeated
    }

    var configuration: Configuration
    private(set) var lastSentAt: Double?

    init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    /// - Parameter time: seconds on any monotonic clock (the frame's presentation time).
    mutating func decide(_ scores: FrameScores, at time: Double) -> Decision {
        let decision = evaluate(scores, at: time)
        if decision.shouldSend {
            lastSentAt = time
        }
        return decision
    }

    private func evaluate(_ scores: FrameScores, at time: Double) -> Decision {
        guard let lastSentAt else { return .send(.first) }
        let elapsed = time - lastSentAt
        // Small tolerance so a 30 fps camera can actually reach the 15 / 5 fps targets.
        let tolerance = 0.004
        if elapsed + tolerance < 1 / configuration.maxFPS {
            return .drop(.tooSoon)
        }
        if elapsed + tolerance >= 1 / configuration.minFPS {
            return .send(.keepAlive)
        }
        if scores.sharpness < configuration.minSharpness {
            return .drop(.blurry)
        }
        if scores.novelty < configuration.minNovelty {
            return .drop(.repeated)
        }
        return .send(.informative)
    }
}
