import Foundation

/// What the person hears and feels for a depth warning: the same way as "Door ahead" and "Stairs
/// ahead" (three strong taps, then the phone's voice; an answer being spoken is not interrupted, unlike
/// a car coming), and the watch taps through its existing categories, so the watch app is unchanged:
/// head height → "Obstacle ahead", a step down → "Step or stairs ahead" (down taps).
nonisolated enum DepthWarnings {
    static func sentence(_ warning: DepthWarning, language: AppLanguage) -> String {
        switch warning {
        case let .headHeight(metres):
            guard let metres else { return L10n.string("Obstacle at head height.", language) }
            let distance = Steps.about(metres: metres, language) // in steps, not metres (12-02)
            return switch language {
            case .english: "Obstacle at head height, \(distance)."
            case .french: "Obstacle à hauteur de tête, \(distance)."
            case .arabic: "عائق على مستوى الرأس، \(distance)."
            }
        case let .stepDown(metres):
            guard let metres else { return L10n.string("Step down ahead.", language) }
            let distance = Steps.about(metres: metres, language)
            return switch language {
            case .english: "Step down ahead, \(distance)."
            case .french: "Marche descendante devant vous, \(distance)."
            case .arabic: "درجة نازلة أمامك، \(distance)."
            }
        }
    }

    static func watchObject(for warning: DepthWarning) -> WatchObject {
        switch warning {
        case .headHeight: .obstacle
        case .stepDown: .stairs
        }
    }
}

extension AppModel {
    /// A depth warning from the pipeline (StreamController.onDepthWarning).
    func handleDepthWarning(_ warning: DepthWarning) {
        guard VisionFeature.depth.isOn() else { return } // switched off (here or remotely) since it ran
        feedback.doorAhead()
        let language = settings.language
        let line = DepthWarnings.sentence(warning, language: language)
        Task { await voice.speak(line, language: language) }
    }
}
