#if DEBUG
import Foundation
import UIKit

/// Screenshots and design work in the simulator, which has no camera (debug builds only).
///
/// Launch with `-uiDemo`: the phone counts as signed in, skips the disclaimer and the network,
/// and shows a fixed supermarket scene (Resources/DemoScene.jpg, a test-set frame) with fixed
/// detections. Optional: `-demoState live|connecting|off|unreachable`,
/// `-demoPhase idle|listening|thinking|speaking|failed`, `-demoAnswer` to show a question and answer.
enum DemoMode {
    static var isOn: Bool { arguments.contains("-uiDemo") }

    static var image: UIImage? { UIImage(named: "DemoScene.jpg") }

    /// `-demoScreen disclaimer|account|settings`: open on that screen instead of the main one.
    static var screen: String? { value(after: "-demoScreen") }

    static func apply(to model: AppModel) {
        let state: StreamController.State = switch value(after: "-demoState") {
        case "connecting": .starting
        case "off": .stopped
        case "unreachable": .failed("Server unreachable")
        default: .running(.liveKit(room: "blinder"))
        }
        model.stream.showDemo(state: state, detections: state == .running(.liveKit(room: "blinder")) ? detections : nil)

        let phase: AskCoordinator.Phase = switch value(after: "-demoPhase") {
        case "listening": .listening
        case "thinking": .thinking
        case "speaking": .speaking
        case "failed": .failed("Sorry, I can't answer right now. Please try again.")
        default: .idle
        }
        let showAnswer = arguments.contains("-demoAnswer")
        model.ask.showDemo(
            phase: phase,
            heard: showAnswer ? "What does the sign say?" : "",
            answer: showAnswer ? "The sign ahead of you says “Wait here”." : ""
        )
    }

    /// What the phone found in DemoScene.jpg (540 × 720, portrait): the sign, a person, the place.
    private static var detections: DetectionResult {
        let items: [DetectionPacket.Item] = [
            .init(id: "shop_sign", conf: 0.71, box: CGRect(x: 0.06, y: 0.37, width: 0.84, height: 0.16), src: .clip),
            .init(id: "person", conf: 0.88, box: CGRect(x: 0.50, y: 0.28, width: 0.11, height: 0.13), src: .yolo),
            .init(id: "supermarket", conf: 0.64, box: nil, src: .clip),
        ]
        return DetectionResult(
            packet: DetectionPacket(capturedAt: Date(), language: .english, items: items),
            frameSize: CGSize(width: 540, height: 720),
            ranClip: true,
            milliseconds: 20
        )
    }

    private static var arguments: [String] { ProcessInfo.processInfo.arguments }

    static func value(after flag: String) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }
}
#endif
