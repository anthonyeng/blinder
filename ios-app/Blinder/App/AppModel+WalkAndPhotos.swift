import Foundation

/// feat/native-narration: how live narration (Narration/) and "Describe a photo" (Photos/) plug into
/// the app. Kept out of AppModel.swift so the branches that add other local commands merge cleanly.
extension AppModel {
    /// Called once from `init`, after the services exist.
    func wireWalkAndPhotos() {
        narrator.isCameraRunning = { [weak self] in self?.stream.isRunning ?? false }
        // Narration waits for everything else: listening, an answer, a danger flow, a photo.
        narrator.othersBusy = { [weak self] in
            guard let self else { return false }
            return ask.phase != .idle || danger.phase != .idle || photos.isBusy
        }
        photos.transport = { [weak self] in self?.api }
        photos.offline = offline
        photos.interruptOthers = { [weak self] in self?.ask.interrupt() }
        // A new question silences a photo being described.
        ask.onInterrupt = { [weak self] in self?.photos.cancel() }
        #if BLINDER_SHARE_EXTENSION
        startShareBridge() // "Share → Blinder", share build only (project-share.tmp.yml)
        #endif
    }

    /// Whole-utterance commands, after the SOS words: "start narrating" / "commence à décrire" /
    /// "ابدأ الوصف", "stop" (only while narrating), "describe my last photo" / "décris ma dernière
    /// photo" / "صف آخر صورة", "describe what I copied". Returns true when it took the utterance (then
    /// the server is not asked). With a feature switched off, it says so instead of asking Claude.
    func handleWalkAndPhotoCommand(_ text: String) -> Bool {
        if let command = NarrationCommands.parse(text) {
            switch command {
            case .start:
                narrator.start() // says "switched off in Settings" when it is
                return true
            case .stop:
                guard narrator.isOn else { return false } // "stop" means nothing to Blinder otherwise
                narrator.stop()
                return true
            }
        }
        if let command = PhotoCommands.parse(text) {
            Task {
                switch command {
                case .lastPhoto: await photos.describeLatestPhoto()
                case .copiedImage: await photos.describeCopiedImage()
                }
            }
            return true
        }
        return false
    }

    /// The magic tap (two-finger double tap): ends live narration when it runs, else asks.
    func magicTap() {
        if narrator.isOn {
            narrator.stop()
        } else {
            ask.toggle()
        }
    }
}
