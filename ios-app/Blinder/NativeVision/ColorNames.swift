import Foundation

/// One entry of the named-colour table: a reference colour and its names in English, French and Arabic.
nonisolated struct ColorName: Sendable, Equatable {
    let id: String
    /// The reference colour, converted to Lab once.
    let lab: Lab
    let en: String
    let fr: String
    /// The Arabic name without the article ("أزرق"); `arDefinite` adds it ("الأزرق").
    let ar: String
    /// Whether "light" / "dark" may be put on it ("dark green"); names that already say how light
    /// they are (cream, beige, light blue, dark blue, lavender, burgundy) take none.
    let takesModifier: Bool
    let isGrey: Bool
    /// For a name that says its lightness ("light blue"): the plain name to use instead when the colour is
    /// far lighter or darker than that (a mid denim blue is "blue", not "light blue").
    let base: String?

    /// `rgb`: the reference colour as 0xRRGGBB.
    init(_ id: String, _ rgb: Int, en: String, fr: String, ar: String, modifier: Bool = true,
         grey: Bool = false, base: String? = nil) {
        self.id = id
        lab = ColorScience.lab(RGB8(hex: rgb))
        self.en = en
        self.fr = fr
        self.ar = ar
        takesModifier = modifier
        isGrey = grey
        self.base = base
    }
}

/// Lighter or darker than the table's reference colour.
nonisolated enum ColorModifier: Sendable, Equatable {
    case light, dark
}

/// A colour as Blinder says it: a table name and maybe "light" / "dark".
nonisolated struct NamedColor: Sendable, Equatable {
    let name: ColorName
    let modifier: ColorModifier?

    var id: String {
        switch modifier {
        case .light: "light " + name.id
        case .dark: "dark " + name.id
        case nil: name.id
        }
    }

    /// "dark blue" / "bleu foncé" / "أزرق داكن"; `definite` gives the Arabic with the article,
    /// for "with some …" ("مع قليل من الأزرق الداكن").
    func text(_ language: AppLanguage, definite: Bool = false) -> String {
        switch language {
        case .english:
            switch modifier {
            case .light: return "light " + name.en
            case .dark: return "dark " + name.en
            case nil: return name.en
            }
        case .french:
            switch modifier {
            case .light: return name.fr + " clair"
            case .dark: return name.fr + " foncé"
            case nil: return name.fr
            }
        case .arabic:
            var words = name.ar
            switch modifier {
            case .light: words += " فاتح"
            case .dark: words += " داكن"
            case nil: break
            }
            guard definite else { return words }
            return words.split(separator: " ").map { "ال" + $0 }.joined(separator: " ")
        }
    }
}

/// The named-colour table (25 names in EN/FR/AR) and how a Lab colour gets its name:
///
/// 1. Grey colours (chroma below 9) are named by lightness alone: black, dark grey, grey, light grey, white.
/// 2. Other colours take the nearest reference colour, with a distance that weighs the hue fully and the
///    lightness and chroma by half: hue is what separates "blue" from "green"; lightness is said with a
///    modifier instead ("dark green").
/// 3. "light" / "dark" when the colour is 14 L* lighter or darker than its reference.
nonisolated enum ColorNames {
    static let table: [ColorName] = [
        ColorName("black", 0x000000, en: "black", fr: "noir", ar: "أسود", modifier: false, grey: true),
        ColorName("white", 0xFFFFFF, en: "white", fr: "blanc", ar: "أبيض", modifier: false, grey: true),
        ColorName("grey", 0x808080, en: "grey", fr: "gris", ar: "رمادي", grey: true),
        ColorName("red", 0xD71920, en: "red", fr: "rouge", ar: "أحمر"),
        ColorName("burgundy", 0x780A23, en: "burgundy", fr: "bordeaux", ar: "خمري", modifier: false, base: "red"),
        ColorName("pink", 0xF5A0B9, en: "pink", fr: "rose", ar: "وردي"),
        ColorName("magenta", 0xF014DC, en: "magenta", fr: "magenta", ar: "فوشيا"),
        ColorName("coral", 0xFA785A, en: "coral", fr: "corail", ar: "مرجاني"),
        ColorName("orange", 0xF58214, en: "orange", fr: "orange", ar: "برتقالي"),
        ColorName("yellow", 0xFAD71E, en: "yellow", fr: "jaune", ar: "أصفر"),
        ColorName("cream", 0xF5EBC8, en: "cream", fr: "crème", ar: "كريمي", modifier: false),
        ColorName("beige", 0xD7C3A0, en: "beige", fr: "beige", ar: "بيج", modifier: false),
        ColorName("tan", 0xBE915F, en: "tan", fr: "camel", ar: "جملي"),
        ColorName("brown", 0x73411E, en: "brown", fr: "marron", ar: "بني"),
        ColorName("khaki", 0xB9AF78, en: "khaki", fr: "kaki", ar: "كاكي", modifier: false),
        ColorName("olive", 0x6E6E23, en: "olive", fr: "olive", ar: "زيتي"),
        ColorName("green", 0x238C37, en: "green", fr: "vert", ar: "أخضر"),
        ColorName("lime", 0x9BD732, en: "lime green", fr: "vert citron", ar: "أخضر ليموني", modifier: false),
        ColorName("teal", 0x00787D, en: "teal", fr: "bleu canard", ar: "بترولي"),
        ColorName("turquoise", 0x3CC8C3, en: "turquoise", fr: "turquoise", ar: "فيروزي"),
        ColorName("lightBlue", 0x8CBEEB, en: "light blue", fr: "bleu clair", ar: "أزرق فاتح", modifier: false,
                  base: "blue"),
        ColorName("blue", 0x1E46D7, en: "blue", fr: "bleu", ar: "أزرق"),
        ColorName("darkBlue", 0x141E5A, en: "dark blue", fr: "bleu foncé", ar: "أزرق داكن", modifier: false,
                  base: "blue"),
        ColorName("purple", 0x800080, en: "purple", fr: "violet", ar: "بنفسجي"),
        ColorName("lavender", 0xBEAAE6, en: "lavender", fr: "lavande", ar: "خزامي", modifier: false,
                  base: "purple"),
    ]

    static func entry(_ id: String) -> ColorName {
        table.first { $0.id == id } ?? table[2]
    }

    /// Below this chroma a colour is a grey (black … white).
    static let greyChroma = 9.0
    /// Lightness difference from the reference that earns "light" / "dark".
    static let modifierStep = 14.0
    /// How far from its reference a name that says its lightness may be before its `base` is used.
    static let baseStep = 22.0

    static func name(for lab: Lab) -> NamedColor {
        if lab.chroma < greyChroma || lab.l < 12 {
            return grey(lightness: lab.l)
        }
        var best = table[3]
        var bestDistance = Double.infinity
        for entry in table where !entry.isGrey {
            let distance = weightedDistance(lab, entry.lab)
            if distance < bestDistance {
                bestDistance = distance
                best = entry
            }
        }
        if let base = best.base, abs(lab.l - best.lab.l) > baseStep {
            best = entry(base)
        }
        guard best.takesModifier else { return NamedColor(name: best, modifier: nil) }
        let step = lab.l - best.lab.l
        if step >= modifierStep { return NamedColor(name: best, modifier: .light) }
        if step <= -modifierStep { return NamedColor(name: best, modifier: .dark) }
        return NamedColor(name: best, modifier: nil)
    }

    /// Black, dark grey, grey, light grey or white, from L*.
    static func grey(lightness: Double) -> NamedColor {
        switch lightness {
        case ..<22: NamedColor(name: entry("black"), modifier: nil)
        case ..<40: NamedColor(name: entry("grey"), modifier: .dark)
        case ..<62: NamedColor(name: entry("grey"), modifier: nil)
        case ..<84: NamedColor(name: entry("grey"), modifier: .light)
        default: NamedColor(name: entry("white"), modifier: nil)
        }
    }

    /// Hue difference counted fully, lightness and chroma by half (CIE ΔH from the two chromas and
    /// the angle between them).
    static func weightedDistance(_ lhs: Lab, _ rhs: Lab) -> Double {
        let dl = 0.5 * (lhs.l - rhs.l)
        let dc = 0.5 * (lhs.chroma - rhs.chroma)
        var angle = abs(lhs.hue - rhs.hue)
        if angle > 180 { angle = 360 - angle }
        let dh = 2 * (lhs.chroma * rhs.chroma).squareRoot() * sin(angle * .pi / 360)
        return (dl * dl + dc * dc + dh * dh).squareRoot()
    }
}
