import Foundation

/// Every sentence and label of sound awareness, in English, French and Arabic, following the app's
/// language (like `WatchText`: a table in code, so this feature does not touch the shared string
/// catalog). None of them may contain a word from shared/safety_terms.json
/// (BlinderTests/SoundAwarenessTests checks it), and the phone's voice filters them again.
nonisolated enum SoundText {
    enum Key: String, CaseIterable, Sendable {
        case heardNothing, notSureMaybe, heardFirst, heardBefore, featureOff
        case justNow, aboutAMinute, aboutMinutes, aboutTwoMinutes
        case sectionTitle, mainToggle, mainFooter, dangerHeader, everydayHeader
        case microphone, statusListening, statusPaused, statusWaiting, statusOff
    }

    static func string(_ key: Key, _ language: AppLanguage) -> String {
        pick(table[key] ?? Row("", "", ""), language)
    }

    /// A sentence with `%@` / `%d` slots filled in. No locale on purpose: with Arabic's, Foundation
    /// wraps each argument in invisible bidi isolates, which have no place in a spoken sentence.
    static func format(_ key: Key, _ language: AppLanguage, _ arguments: any CVarArg...) -> String {
        String(format: string(key, language), arguments: arguments)
    }

    /// The spoken alert: "Siren."
    static func alert(_ kind: SoundKind, _ language: AppLanguage) -> String {
        name(kind, language) + "."
    }

    /// The name in Settings and on the watch: "Siren".
    static func name(_ kind: SoundKind, _ language: AppLanguage) -> String {
        pick(names[kind] ?? Row("", "", ""), language)
    }

    /// The sound inside a sentence: "I heard *a siren*, just now."
    static func phrase(_ kind: SoundKind, _ language: AppLanguage) -> String {
        pick(phrases[kind] ?? Row("", "", ""), language)
    }

    /// "just now", "about a minute ago", "about 4 minutes ago".
    static func ago(_ seconds: TimeInterval, _ language: AppLanguage) -> String {
        if seconds < 45 { return string(.justNow, language) }
        if seconds < 90 { return string(.aboutAMinute, language) }
        let minutes = max(2, Int((seconds / 60).rounded()))
        if minutes == 2 { return string(.aboutTwoMinutes, language) }
        return format(.aboutMinutes, language, minutes)
    }

    private struct Row {
        let en: String
        let fr: String
        let ar: String

        init(_ en: String, _ fr: String, _ ar: String) {
            self.en = en
            self.fr = fr
            self.ar = ar
        }
    }

    private static func pick(_ row: Row, _ language: AppLanguage) -> String {
        switch language {
        case .english: row.en
        case .french: row.fr
        case .arabic: row.ar
        }
    }

    // swiftlint:disable line_length
    private static let table: [Key: Row] = [
        .heardNothing: Row("I didn't hear anything I recognise.", "Je n'ai rien entendu que je reconnaisse.", "لم أسمع شيئًا أعرفه."),
        .notSureMaybe: Row("I'm not sure. It may have been %@, %@.", "Je ne suis pas certain. C'était peut-être %@, %@.", "لست متأكدًا. ربما كان ذلك %@، %@."),
        .heardFirst: Row("I heard %@, %@.", "J'ai entendu %@, %@.", "سمعتُ %@، %@."),
        .heardBefore: Row("Before that, %@, %@.", "Avant cela, %@, %@.", "وقبل ذلك، %@، %@."),
        .featureOff: Row("Sound alerts are off. You can turn them on in Settings.", "Les alertes sonores sont désactivées. Vous pouvez les activer dans Réglages.", "تنبيهات الأصوات متوقفة. يمكنك تفعيلها من الإعدادات."),
        .justNow: Row("just now", "à l'instant", "قبل لحظات"),
        .aboutAMinute: Row("about a minute ago", "il y a environ une minute", "قبل دقيقة تقريبًا"),
        .aboutTwoMinutes: Row("about 2 minutes ago", "il y a environ 2 minutes", "قبل دقيقتين تقريبًا"),
        .aboutMinutes: Row("about %d minutes ago", "il y a environ %d minutes", "قبل %d دقائق تقريبًا"),
        .sectionTitle: Row("Sound alerts", "Alertes sonores", "تنبيهات الأصوات"),
        .mainToggle: Row("Listen for sounds", "Écouter les sons", "الاستماع إلى الأصوات"),
        .mainFooter: Row("While the camera runs, Blinder listens for the sounds below and says their name. Sounds are recognised on the phone: no audio is recorded or sent, only the names of the last 10 minutes of sounds are kept. Ask \"What did I just hear?\" to hear them.", "Pendant que la caméra tourne, Blinder écoute les sons ci-dessous et dit leur nom. Les sons sont reconnus sur le téléphone : aucun son n'est enregistré ni envoyé, seuls les noms des sons des 10 dernières minutes sont gardés. Demandez « Qu'est-ce que je viens d'entendre ? » pour les entendre.", "أثناء عمل الكاميرا، يستمع بليندر إلى الأصوات أدناه ويقول اسمها. يتم التعرف على الأصوات على الهاتف: لا يُسجَّل أي صوت ولا يُرسل، ويُحتفظ فقط بأسماء أصوات آخر 10 دقائق. اسأل «ماذا سمعت للتو؟» لتسمعها."),
        .dangerHeader: Row("Warning sounds", "Sons d'alerte", "أصوات التحذير"),
        .everydayHeader: Row("Everyday sounds", "Sons du quotidien", "أصوات يومية"),
        .microphone: Row("Sound alerts", "Alertes sonores", "تنبيهات الأصوات"),
        .statusListening: Row("Listening", "À l'écoute", "يستمع"),
        .statusPaused: Row("Paused while you speak", "En pause pendant que vous parlez", "متوقف مؤقتًا أثناء حديثك"),
        .statusWaiting: Row("Starts with the camera", "Démarre avec la caméra", "يبدأ مع الكاميرا"),
        .statusOff: Row("Off", "Désactivées", "متوقفة"),
    ]

    private static let names: [SoundKind: Row] = [
        .siren: Row("Siren", "Sirène", "صفارة إنذار"),
        .carHorn: Row("Car horn", "Klaxon", "بوق سيارة"),
        .smokeAlarm: Row("Smoke alarm", "Détecteur de fumée", "إنذار دخان"),
        .reversing: Row("Vehicle reversing", "Véhicule qui recule", "مركبة ترجع إلى الخلف"),
        .glassBreaking: Row("Glass breaking", "Verre brisé", "زجاج يتكسر"),
        .bicycleBell: Row("Bicycle bell", "Sonnette de vélo", "جرس دراجة"),
        .knocking: Row("Someone knocking", "Quelqu'un frappe", "أحدهم يطرق"),
        .doorbell: Row("Doorbell", "Sonnette", "جرس الباب"),
        .dogBarking: Row("Dog barking", "Chien qui aboie", "كلب ينبح"),
        .babyCrying: Row("Baby crying", "Bébé qui pleure", "طفل يبكي"),
    ]

    private static let phrases: [SoundKind: Row] = [
        .siren: Row("a siren", "une sirène", "صفارة إنذار"),
        .carHorn: Row("a car horn", "un klaxon", "بوق سيارة"),
        .smokeAlarm: Row("a smoke alarm", "un détecteur de fumée", "إنذار دخان"),
        .reversing: Row("a vehicle reversing", "un véhicule qui recule", "مركبة ترجع إلى الخلف"),
        .glassBreaking: Row("glass breaking", "du verre qui se brise", "زجاجًا يتكسر"),
        .bicycleBell: Row("a bicycle bell", "une sonnette de vélo", "جرس دراجة"),
        .knocking: Row("someone knocking", "quelqu'un qui frappe", "أحدًا يطرق"),
        .doorbell: Row("the doorbell", "la sonnette", "جرس الباب"),
        .dogBarking: Row("a dog barking", "un chien qui aboie", "كلبًا ينبح"),
        .babyCrying: Row("a baby crying", "un bébé qui pleure", "طفلًا يبكي"),
    ]
    // swiftlint:enable line_length

    /// Every string, for the tests (each key and kind in each language).
    static var everyString: [String] {
        AppLanguage.allCases.flatMap { language in
            Key.allCases.map { string($0, language) }
                + SoundKind.allCases.flatMap { [name($0, language), phrase($0, language)] }
        }
    }
}
