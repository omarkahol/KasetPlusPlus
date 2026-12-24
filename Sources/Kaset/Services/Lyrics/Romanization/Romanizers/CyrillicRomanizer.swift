import Foundation

/// Romanizes Cyrillic text (Russian, Ukrainian, Belarusian, Serbian, Bulgarian, Macedonian)
/// into readable phonetic Latin script.
enum CyrillicRomanizer {
    private static let lowerMap: [Character: String] = [
        "а": "a", "б": "b", "в": "v", "г": "g", "д": "d",
        "е": "e", "ё": "yo", "ж": "zh", "з": "z", "и": "i",
        "й": "y", "к": "k", "л": "l", "м": "m", "н": "n",
        "о": "o", "п": "p", "р": "r", "с": "s", "т": "t",
        "у": "u", "ф": "f", "х": "kh", "ц": "ts", "ч": "ch",
        "ш": "sh", "щ": "shch", "ъ": "", "ы": "y", "ь": "",
        "э": "e", "ю": "yu", "я": "ya",
        // Ukrainian / Belarusian / South Slavic extensions
        "є": "ye", "і": "i", "ї": "yi", "ґ": "g", "ў": "u",
        "ђ": "dj", "ј": "j", "љ": "lj", "њ": "nj", "ћ": "c",
        "џ": "dz", "ѓ": "gj", "ѕ": "dz", "ќ": "kj",
    ]

    private static let cyrillicVowelsAndSigns: Set<Character> = [
        "а", "е", "ё", "и", "о", "у", "ы", "э", "ю", "я",
        "є", "і", "ї", "ъ", "ь",
    ]

    static func romanize(_ text: String) -> String? {
        guard !text.isEmpty else { return nil }

        let chars = Array(text)
        var result = ""
        result.reserveCapacity(text.count * 2)

        for index in chars.indices {
            let ch = chars[index]
            let lowerString = ch.lowercased()
            guard lowerString.count == 1, let lowerChar = lowerString.first,
                  var mapped = Self.lowerMap[lowerChar]
            else {
                result.append(ch)
                continue
            }

            // Use "ye" for Cyrillic "е" word-initially or after a vowel / soft or hard sign.
            if lowerChar == "е" {
                let isWordStart = index == 0 || !chars[index - 1].isLetter
                let prevLower = index > 0 ? chars[index - 1].lowercased().first : nil
                let afterVowelOrSign = prevLower.map { Self.cyrillicVowelsAndSigns.contains($0) } ?? false
                if isWordStart || afterVowelOrSign {
                    mapped = "ye"
                }
            }

            if ch.isUppercase, !mapped.isEmpty {
                let nextIsUpper = index + 1 < chars.count && chars[index + 1].isUppercase
                if nextIsUpper {
                    mapped = mapped.uppercased()
                } else {
                    mapped = mapped.prefix(1).uppercased() + mapped.dropFirst()
                }
            }

            result.append(mapped)
        }

        let trimmed = result.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }
}
