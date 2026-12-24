import Foundation

/// Offline fallback romanizer for Arabic script.
/// Online vocalized transliteration (`dt=rm`) is preferred when available for unvocalized lyrics.
enum ArabicRomanizer {
    private static let letterMap: [Unicode.Scalar: String] = [
        "\u{0621}": "'", // Hamza ء
        "\u{0622}": "aa", // Alef Madda آ
        "\u{0623}": "a", // Alef Hamza Above أ
        "\u{0624}": "w", // Waw Hamza ؤ
        "\u{0625}": "i", // Alef Hamza Below إ
        "\u{0626}": "y", // Yeh Hamza ئ
        "\u{0627}": "a", // Alef ا
        "\u{0628}": "b", // Beh ب
        "\u{0629}": "a", // Teh Marbuta ة
        "\u{062A}": "t", // Teh ت
        "\u{062B}": "th", // Theh ث
        "\u{062C}": "j", // Jeem ج
        "\u{062D}": "h", // Hah ح
        "\u{062E}": "kh", // Khah خ
        "\u{062F}": "d", // Dal د
        "\u{0630}": "dh", // Thal ذ
        "\u{0631}": "r", // Reh ر
        "\u{0632}": "z", // Zain ز
        "\u{0633}": "s", // Seen س
        "\u{0634}": "sh", // Sheen ش
        "\u{0635}": "s", // Sad ص
        "\u{0636}": "d", // Dad ض
        "\u{0637}": "t", // Tah ط
        "\u{0638}": "z", // Zah ظ
        "\u{0639}": "a", // Ain ع
        "\u{063A}": "gh", // Ghain غ
        "\u{0641}": "f", // Feh ف
        "\u{0642}": "q", // Qaf ق
        "\u{0643}": "k", // Kaf ك
        "\u{0644}": "l", // Lam ل
        "\u{0645}": "m", // Meem م
        "\u{0646}": "n", // Noon ن
        "\u{0647}": "h", // Heh ه
        "\u{0648}": "w", // Waw و
        "\u{0649}": "a", // Alef Maksura ى
        "\u{064A}": "y", // Yeh ي
        // Persian / Urdu common extensions
        "\u{067E}": "p", "\u{0686}": "ch", "\u{0698}": "zh", "\u{06A9}": "k", "\u{06AF}": "g", "\u{06CC}": "y",
    ]

    private static let vowelMap: [Unicode.Scalar: String] = [
        "\u{064B}": "an", // Fathatan
        "\u{064C}": "un", // Dammatan
        "\u{064D}": "in", // Kasratan
        "\u{064E}": "a", // Fatha
        "\u{064F}": "u", // Damma
        "\u{0650}": "i", // Kasra
    ]

    private static let shadda: Unicode.Scalar = "\u{0651}"
    private static let tatweel: Unicode.Scalar = "\u{0640}"

    static func romanize(_ text: String) -> String? {
        guard !text.isEmpty else { return nil }

        var result = ""
        result.reserveCapacity(text.count * 2)
        var lastEmitted = ""

        for scalar in text.unicodeScalars {
            if scalar == Self.tatweel {
                continue
            }
            if scalar == Self.shadda {
                result.append(lastEmitted)
                continue
            }
            if let vowel = Self.vowelMap[scalar] {
                result.append(vowel)
                lastEmitted = ""
                continue
            }
            // Skip other Arabic diacritics (sukun, maddah, etc.)
            if scalar.value >= 0x064B, scalar.value <= 0x065F {
                continue
            }
            if let mapped = Self.letterMap[scalar] {
                result.append(mapped)
                lastEmitted = mapped
            } else {
                result.unicodeScalars.append(scalar)
                lastEmitted = ""
            }
        }

        let trimmed = result.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }
}
