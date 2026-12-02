import AVFoundation
import UIKit
import UniformTypeIdentifiers

/// "Share → Blinder": describes a photo shared from WhatsApp, Photos or any app, right in the share
/// sheet. Same path as the app's "Describe a photo" (Photos/): the photo is shrunk and stripped of its
/// metadata (`PhotoImage`), sent to POST /api/describe with `audio=false` (an extension has about
/// 120 MB of memory: no server audio player, no FastVLM), and each sentence is shown in large text
/// and spoken with the phone's voice after the "safe" filter. It uses the account the Blinder app
/// shares with it (ShareBridge) and keeps nothing.
final class ShareViewController: UIViewController {
    private let label = UILabel()
    private let doneButton = UIButton(type: .system)
    private let synthesizer = AVSpeechSynthesizer()
    private let safety = SafetyFilter.bundled
    private let language = ShareBridge.language()
    private var work: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.semanticContentAttribute = language == .arabic ? .forceRightToLeft : .forceLeftToRight

        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle: .title2)
        label.adjustsFontForContentSizeCategory = true
        label.textAlignment = .natural
        label.text = ShareText.describing.pick(language)

        var configuration = UIButton.Configuration.filled()
        configuration.title = ShareText.done.pick(language)
        configuration.cornerStyle = .large
        doneButton.configuration = configuration
        doneButton.titleLabel?.adjustsFontForContentSizeCategory = true
        doneButton.addAction(UIAction { [weak self] _ in self?.close() }, for: .primaryActionTriggered)

        let stack = UIStackView(arrangedSubviews: [label, doneButton])
        stack.axis = .vertical
        stack.spacing = 24
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            doneButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 60),
        ])
        work = Task { await describe() }
    }

    private func close() {
        work?.cancel()
        synthesizer.stopSpeaking(at: .immediate)
        extensionContext?.completeRequest(returningItems: nil)
    }

    // MARK: - Describing

    private func describe() async {
        guard let data = await sharedImageData() else { return say(ShareText.noImage.pick(language)) }
        guard let photo = await Task.detached(priority: .userInitiated, operation: { PhotoImage(data: data) }).value else {
            return say(ShareText.noImage.pick(language))
        }
        guard let token = ShareBridge.token(), let server = ShareBridge.serverURL() else {
            return say(ShareText.signIn.pick(language))
        }
        var request = URLRequest(url: server.appending(path: "api/describe"), timeoutInterval: 45)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let boundary = "blinder-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.form(boundary: boundary, jpeg: photo.jpeg, language: language)
        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return say(ShareText.failed.pick(language)) }
            var sentences: [String] = []
            for try await line in bytes.lines {
                guard let event = try? AskEvent.decode(line: Data(line.utf8)) else { continue }
                switch event {
                case let .text(text), let .error(_, text):
                    sentences.append(text)
                    say(sentences.joined(separator: " "), speaking: text)
                default:
                    break
                }
            }
            if sentences.isEmpty { say(ShareText.failed.pick(language)) }
        } catch {
            if !Task.isCancelled { say(ShareText.failed.pick(language)) }
        }
    }

    /// The first image among the shared items (a file URL, image data, or a UIImage).
    private func sharedImageData() async -> Data? {
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }) else {
            return nil
        }
        return await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }

    /// Shows the text and speaks `speaking` (default: all of it), after the "safe" filter.
    private func say(_ text: String, speaking: String? = nil) {
        let shown = safety?.filter(text).text ?? text
        label.text = shown
        UIAccessibility.post(notification: .layoutChanged, argument: label)
        guard let spoken = safety.map({ $0.filter(speaking ?? text).text }) ?? (speaking ?? text) else { return }
        let utterance = AVSpeechUtterance(string: spoken)
        utterance.voice = AVSpeechSynthesisVoice(language: language.voiceLanguage)
        utterance.prefersAssistiveTechnologySettings = true
        synthesizer.speak(utterance)
    }

    private static func form(boundary: String, jpeg: Data, language: AppLanguage) -> Data {
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"photo.jpg\"\r\n".utf8))
        body.append(Data("Content-Type: image/jpeg\r\n\r\n".utf8))
        body.append(jpeg)
        body.append(Data("\r\n".utf8))
        field("language", language.rawValue)
        field("audio", "false")
        field("source", "share")
        body.append(Data("--\(boundary)--\r\n".utf8))
        return body
    }
}

/// The extension's own sentences, in English, French and Arabic.
private enum ShareText {
    case describing, done, noImage, signIn, failed

    func pick(_ language: AppLanguage) -> String {
        let (english, french, arabic) = switch self {
        case .describing: ("Describing the photo…", "Je décris la photo…", "أصف الصورة…")
        case .done: ("Done", "Terminé", "تم")
        case .noImage: ("I couldn't open that picture.", "Je n'ai pas pu ouvrir cette image.", "لم أستطع فتح هذه الصورة.")
        case .signIn: ("Open Blinder and sign in first.", "Ouvrez Blinder et connectez-vous d'abord.", "افتح Blinder وسجّل الدخول أولًا.")
        case .failed: ("I couldn't describe the photo. Open Blinder and say: Describe my last photo.",
                       "Je n'ai pas pu décrire la photo. Ouvrez Blinder et dites : Décris ma dernière photo.",
                       "لم أستطع وصف الصورة. افتح Blinder وقل: صف آخر صورة.")
        }
        return language == .french ? french : language == .arabic ? arabic : english
    }
}
