import Foundation

/// Offline fallback romanizer for Hebrew text (supports both pointed niqqud and unpointed text).
/// Online vocalized transliteration (`dt=rm`) is preferred when available for unpointed lyrics.
enum HebrewRomanizer {
    private static let consonantMap: [Unicode.Scalar: String] = [
        "\u{05D0}": "", // Alef א
        "\u{05D1}": "v", // Bet/Vet ב (dagesh -> b)
        "\u{05D2}": "g", // Gimel ג
        "\u{05D3}": "d", // Dalet ד
        "\u{05D4}": "h", // He ה
        "\u{05D5}": "v", // Vav ו
        "\u{05D6}": "z", // Zayin ז
        "\u{05D7}": "ch", // Chet ח
        "\u{05D8}": "t", // Tet ט
        "\u{05D9}": "y", // Yod י
        "\u{05DA}": "ch", // Final Kaf ך
        "\u{05DB}": "ch", // Kaf כ (dagesh -> k)
        "\u{05DC}": "l", // Lamed ל
        "\u{05DD}": "m", // Final Mem ם
        "\u{05DE}": "m", // Mem מ
        "\u{05DF}": "n", // Final Nun ן
        "\u{05E0}": "n", // Nun נ
        "\u{05E1}": "s", // Samekh ס
        "\u{05E2}": "", // Ayin ע
        "\u{05E3}": "f", // Final Pe ף
        "\u{05E4}": "f", // Pe פ (dagesh -> p)
        "\u{05E5}": "ts", // Final Tsadi ץ
        "\u{05E6}": "ts", // Tsadi צ
        "\u{05E7}": "k", // Qof ק
        "\u{05E8}": "r", // Resh ר
        "\u{05E9}": "sh", // Shin ש (sin dot -> s)
        "\u{05EA}": "t", // Tav ת
    ]

    private static let dageshScalar: Unicode.Scalar = "\u{05BC}"
    private static let sinDotScalar: Unicode.Scalar = "\u{05C2}"
    private static let holamScalar: Unicode.Scalar = "\u{05B9}"

    private static let vowelMap: [Unicode.Scalar: String] = [
        "\u{05B0}": "e", // Sheva
        "\u{05B1}": "e", // Hataf Segol
        "\u{05B2}": "a", // Hataf Patach
        "\u{05B3}": "o", // Hataf Qamats
        "\u{05B4}": "i", // Hiriq
        "\u{05B5}": "e", // Tsere
        "\u{05B6}": "e", // Segol
        "\u{05B7}": "a", // Patach
        "\u{05B8}": "a", // Qamats
        "\u{05B9}": "o", // Holam
        "\u{05BA}": "o", // Holam Haser
        "\u{05BB}": "u", // Qubuts
    ]

    static func romanize(_ text: String) -> String? {
        guard !text.isEmpty else { return nil }

        let scalars = Array(text.unicodeScalars)
        var result = ""
        result.reserveCapacity(text.count * 2)

        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]

            guard let baseConsonant = Self.consonantMap[scalar] else {
                // Skip standalone Hebrew cantillation / niqqud marks (U+0591–05C7).
                if scalar.value >= 0x0591, scalar.value <= 0x05C7 {
                    index += 1
                    continue
                }
                result.unicodeScalars.append(scalar)
                index += 1
                continue
            }

            // Collect any combining niqqud/cantillation marks attached to this consonant.
            var hasDagesh = false
            var hasSinDot = false
            var hasHolam = false
            var vowel = ""
            var lookahead = index + 1
            while lookahead < scalars.count {
                let mark = scalars[lookahead]
                if mark.value >= 0x0591, mark.value <= 0x05C7 {
                    if mark == Self.dageshScalar {
                        hasDagesh = true
                    } else if mark == Self.sinDotScalar {
                        hasSinDot = true
                    } else if mark == Self.holamScalar {
                        hasHolam = true
                        vowel = "o"
                    } else if let mappedVowel = Self.vowelMap[mark], vowel.isEmpty {
                        vowel = mappedVowel
                    }
                    lookahead += 1
                } else {
                    break
                }
            }

            let nextScalar = lookahead < scalars.count ? scalars[lookahead] : nil
            let isWordEnd = nextScalar.flatMap { Self.consonantMap[$0] } == nil
            let isWordStart = index == 0 || !Self.isHebrewLetterOrMark(scalars[index - 1])

            let consonant = Self.resolveConsonant(
                scalar: scalar,
                base: baseConsonant,
                context: ConsonantContext(
                    hasDagesh: hasDagesh,
                    hasSinDot: hasSinDot,
                    hasHolam: hasHolam,
                    vowel: vowel,
                    isWordStart: isWordStart,
                    isWordEnd: isWordEnd
                )
            )

            result.append(consonant)
            // Vav with shuruq (וּ) or holam (וֹ) already emitted its vowel.
            if scalar == "\u{05D5}", hasDagesh || hasHolam {
                // Vowel already included in `consonant`.
            } else if !vowel.isEmpty, !(isWordEnd && vowel == "e") {
                result.append(vowel)
            }

            index = lookahead
        }

        let trimmed = result.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    private struct ConsonantContext {
        let hasDagesh: Bool
        let hasSinDot: Bool
        let hasHolam: Bool
        let vowel: String
        let isWordStart: Bool
        let isWordEnd: Bool
    }

    private static func resolveConsonant(
        scalar: Unicode.Scalar,
        base: String,
        context: ConsonantContext
    ) -> String {
        switch scalar {
        case "\u{05D1}" where context.hasDagesh:
            return "b"
        case "\u{05DB}" where context.hasDagesh:
            return "k"
        case "\u{05E4}" where context.hasDagesh:
            return "p"
        case "\u{05E9}" where context.hasSinDot:
            return "s"
        case "\u{05D5}": // Vav
            if context.hasDagesh { return "u" }
            if context.hasHolam { return "o" }
            if !context.isWordStart, context.vowel.isEmpty { return "o" }
            return "v"
        case "\u{05D9}": // Yod
            if !context.isWordStart, context.vowel.isEmpty { return "i" }
            return "y"
        case "\u{05D4}": // He
            if context.isWordEnd, context.vowel.isEmpty { return "a" }
            return "h"
        default:
            return base
        }
    }

    private static func isHebrewLetterOrMark(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value >= 0x0590 && scalar.value <= 0x05FF
    }
}
