import Foundation

/// Wiring for the answers the phone gives from its own camera, kept out of `AppModel.init` (its length limit):
/// native-color (colours, light, traffic lights: `NativeVision/NativeVision.swift`) and native-vision
/// (pointing, reading, barcodes: `NativeVision/NativeVisionAnswers.swift`).
extension AppModel {
    func wireOnPhoneAnswers() {
        // native-color: told whether the camera runs and whether Ask is busy; shows its answers in the card.
        nativeVision.isCameraRunning = { [weak stream] in stream?.isRunning ?? false }
        nativeVision.isAskBusy = { [weak self] in self?.ask.isBusy ?? false }
        nativeVision.showAnswer = { [weak self] question, answer in self?.ask.showLocalAnswer(answer, for: question) }
        // native-vision: pointing, reading and barcodes on the phone (after every intercept); anything else
        // goes to the server.
        onPhoneVision.detections = { [weak stream] in stream?.detections }
        onPhoneVision.isCameraRunning = { [weak stream] in stream?.isRunning ?? false }
        onPhoneVision.apiProvider = { [weak self] in self?.api }
        ask.localAnswer = { [weak self] question, language in self?.onPhoneVision.answer(for: question, language: language) }
        // Each detection packet: the danger monitor (vehicle coming), then live narration (feat/native-narration).
        // native-audio wraps this hand-off later in NativeAudio.attach.
        stream.onDetections = { [weak self] result in
            self?.danger.handle(detections: result)
            self?.narrator.handle(result)
        }
    }
}

extension AppModel {
    /// Continue on the start screen, from the phone's button or the watch's Start button.
    func acceptDisclaimer() {
        guard !disclaimerAccepted else { return }
        voice.stop()
        disclaimerAccepted = true
        Task { await startSession() }
    }
}
