import CoreHaptics
import UIKit

/// The vibration patterns Blinder uses (Core Haptics).
final class WarningFeedback {
    private var engine: CHHapticEngine?

    init() {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        engine = try? CHHapticEngine()
        engine?.isAutoShutdownEnabled = true
        engine?.resetHandler = { [weak self] in
            Task { @MainActor in try? self?.engine?.start() }
        }
    }

    /// Three strong, sharp taps: "pay attention, door ahead".
    func doorAhead() {
        play(Self.pattern(taps: [0, 0.18, 0.36], intensity: 1.0, sharpness: 0.9))
    }

    /// One soft tap: "I'm listening".
    func listening() {
        play(Self.pattern(taps: [0], intensity: 0.6, sharpness: 0.4))
    }

    /// Two gentle taps: "answer coming".
    func answerReady() {
        play(Self.pattern(taps: [0, 0.12], intensity: 0.5, sharpness: 0.3))
    }

    private func play(_ pattern: CHHapticPattern?) {
        guard let engine, let pattern else {
            // No Core Haptics (simulator, old phones): fall back to a system notification tap.
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            return
        }
        do {
            try engine.start()
            try engine.makePlayer(with: pattern).start(atTime: CHHapticTimeImmediate)
        } catch {
            Log.warnings.error("Haptics failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    static func pattern(taps: [TimeInterval], intensity: Float, sharpness: Float) -> CHHapticPattern? {
        let events = taps.map { time in
            CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
                ],
                relativeTime: time
            )
        }
        return try? CHHapticPattern(events: events, parameters: [])
    }
}
