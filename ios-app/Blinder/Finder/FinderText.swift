import Foundation

/// What the finder says, in English, French and Arabic (a table in code like `SoundText`, so this
/// feature does not touch the shared string catalog). Never "safe"; checked against
/// shared/safety_terms.json by BlinderTests/ObjectFinderTests, and filtered again by the phone's voice.
nonisolated enum FinderText {
    /// A spoken line about `id` (the vocabulary id), in `language`.
    static func line(_ line: FinderStateMachine.Line, id: String, _ language: AppLanguage,
                     vocabulary: Vocabulary = .bundled) -> String {
        let name = vocabulary.name(id, language)
        return switch language {
        case .english: english(line, name)
        case .french: french(line, name)
        case .arabic: arabic(line, name)
        }
    }

    private static func english(_ line: FinderStateMachine.Line, _ name: String) -> String {
        switch line {
        case .start: "Looking for the \(name). Follow the sound."
        case .notSeenYet: "I don't see \(withArticle(name)) yet. Turn slowly."
        case .lostIt: "I don't see the \(name) now. Turn slowly."
        case .found: "\(capitalised(name)), in front of you, close."
        case .stopped: "Finder stopped."
        case .timedOut: "I stopped looking for the \(name)."
        }
    }

    private static func french(_ line: FinderStateMachine.Line, _ name: String) -> String {
        switch line {
        case .start: "Je cherche : \(name). Suivez le son."
        case .notSeenYet: "Je ne vois pas encore \(frenchDe(name)). Tournez lentement."
        case .lostIt: "Je ne vois plus \(frenchDe(name)). Tournez lentement."
        case .found: "\(capitalised(name)), devant vous, proche."
        case .stopped: "Recherche arrêtée."
        case .timedOut: "J'arrête de chercher : \(name)."
        }
    }

    private static func arabic(_ line: FinderStateMachine.Line, _ name: String) -> String {
        switch line {
        case .start: "أبحث عن \(name). اتبع الصوت."
        case .notSeenYet: "لا أرى \(name) بعد. استدر ببطء."
        case .lostIt: "لم أعد أرى \(name). استدر ببطء."
        case .found: "\(name)، أمامك، قريب."
        case .stopped: "توقف البحث."
        case .timedOut: "توقفت عن البحث عن \(name)."
        }
    }

    /// Said before the server answers the memory question.
    static func checkingEarlier(_ language: AppLanguage) -> String {
        switch language {
        case .english: "Still not in view. Checking what the camera saw earlier."
        case .french: "Toujours pas en vue. Je regarde ce que la caméra a vu plus tôt."
        case .arabic: "ما زال غير ظاهر. سأبحث فيما رأته الكاميرا سابقًا."
        }
    }

    /// The memory question the server answers when the thing is not in view: worded so the server's
    /// rules read a "find" question over the last 10 minutes ("have you seen" / "plus tôt" / "سابقا").
    static func memoryQuestion(id: String, _ language: AppLanguage, vocabulary: Vocabulary = .bundled) -> String {
        let name = vocabulary.name(id, language)
        return switch language {
        case .english: "Have you seen the \(name) earlier? Where was it?"
        case .french: "As-tu vu cet objet plus tôt : \(name) ? Où était-il ?"
        case .arabic: "هل رأيت \(name) سابقا؟ أين كان؟"
        }
    }

    // MARK: - Settings

    static func settingsTitle(_ language: AppLanguage) -> String {
        switch language {
        case .english: "Find an object"
        case .french: "Trouver un objet"
        case .arabic: "العثور على غرض"
        }
    }

    static func settingsToggle(_ language: AppLanguage) -> String {
        switch language {
        case .english: "Guide me with 3D sound"
        case .french: "Me guider avec un son 3D"
        case .arabic: "أرشدني بصوت ثلاثي الأبعاد"
        }
    }

    // swiftlint:disable line_length
    static func settingsFooter(_ language: AppLanguage) -> String {
        switch language {
        case .english:
            "Say \"Find my cup\": a tone plays where the camera sees it, faster as you get closer, with a tap when it is straight ahead. Best with headphones; AirPods that track your head keep the sound in place when you turn your head. Say \"Stop\" or use the two-finger double tap to end it."
        case .french:
            "Dites « Trouve ma tasse » : un son joue là où la caméra la voit, plus vite quand vous vous rapprochez, avec une vibration quand elle est droit devant. Mieux avec des écouteurs ; les AirPods qui suivent la tête gardent le son en place quand vous tournez la tête. Dites « Arrête » ou touchez deux fois avec deux doigts pour finir."
        case .arabic:
            "قل «أين الكوب»: يُسمع صوت من الجهة التي تراه فيها الكاميرا، ويتسارع كلما اقتربت، مع اهتزاز عندما يكون أمامك مباشرة. الأفضل مع سماعات؛ سماعات AirPods التي تتبّع حركة الرأس تُبقي الصوت في مكانه عندما تدير رأسك. قل «توقف» أو انقر مرتين بإصبعين للإنهاء."
        }
    }
    // swiftlint:enable line_length

    static func statusRunning(_ id: String, _ language: AppLanguage, vocabulary: Vocabulary = .bundled) -> String {
        let name = vocabulary.name(id, language)
        return switch language {
        case .english: "Looking for: \(name)"
        case .french: "Recherche : \(name)"
        case .arabic: "البحث عن: \(name)"
        }
    }

    static func stopButton(_ language: AppLanguage) -> String {
        switch language {
        case .english: "Stop finding"
        case .french: "Arrêter la recherche"
        case .arabic: "إيقاف البحث"
        }
    }

    // MARK: - Grammar

    /// "a cup", "an apple", "keys" (plural names take no article), as lexicon.py's `with_article`.
    static func withArticle(_ name: String) -> String {
        let lower = name.lowercased()
        if lower.hasSuffix("s"), !lower.hasSuffix("ss"), !lower.hasSuffix("us") { return name }
        return (lower.first.map { "aeiou".contains($0) } == true ? "an " : "a ") + name
    }

    /// "de tasse", "d'ordinateur portable".
    static func frenchDe(_ name: String) -> String {
        let first = name.lowercased().folding(options: .diacriticInsensitive, locale: nil).first
        return first.map { "aeiouyh".contains($0) } == true ? "d'\(name)" : "de \(name)"
    }

    static func capitalised(_ name: String) -> String {
        name.prefix(1).uppercased() + name.dropFirst()
    }
}
