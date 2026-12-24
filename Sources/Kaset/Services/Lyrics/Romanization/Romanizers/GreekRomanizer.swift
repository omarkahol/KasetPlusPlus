import Foundation

/// Romanizes modern Greek text into readable phonetic Latin script.
enum GreekRomanizer {
    private static let digraphs: [String: String] = [
        "ου": "ou", "αι": "ai", "ει": "ei", "οι": "oi",
        "αυ": "av", "ευ": "ev", "γγ": "ng", "γκ": "g",
        "τσ": "ts", "τζ": "tz", "ντ": "nt", "μπ": "mp",
    ]

    private static let singleMap: [Character: String] = [
        "α": "a", "β": "v", "γ": "g", "δ": "d", "ε": "e",
        "ζ": "z", "η": "i", "θ": "th", "ι": "i", "κ": "k",
        "λ": "l", "μ": "m", "ν": "n", "ξ": "x", "ο": "o",
        "π": "p", "ρ": "r", "σ": "s", "ς": "s", "τ": "t",
        "υ": "y", "φ": "f", "χ": "ch", "ψ": "ps", "ω": "o",
    ]

    static func romanize(_ text: String) -> String? {
        guard !text.isEmpty else { return nil }

        let chars = Array(text)
        var result = ""
        result.reserveCapacity(text.count * 2)

        var index = 0
        while index < chars.count {
            let current = chars[index]
            let currentBase = Self.stripGreekAccent(current)

            if index + 1 < chars.count {
                let nextBase = Self.stripGreekAccent(chars[index + 1])
                let pair = String([currentBase, nextBase])
                if var mapped = Self.digraphs[pair] {
                    let isWordStart = index == 0 || !chars[index - 1].isLetter
                    if isWordStart, pair == "μπ" {
                        mapped = "b"
                    } else if isWordStart, pair == "ντ" {
                        mapped = "d"
                    }
                    result.append(Self.applyCase(mapped, from: current, next: chars[index + 1]))
                    index += 2
                    continue
                }
            }

            if let mapped = Self.singleMap[currentBase] {
                let nextChar = index + 1 < chars.count ? chars[index + 1] : nil
                result.append(Self.applyCase(mapped, from: current, next: nextChar))
            } else {
                result.append(current)
            }
            index += 1
        }

        let trimmed = result.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func stripGreekAccent(_ ch: Character) -> Character {
        let folded = String(ch)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "el"))
        return folded.first ?? ch
    }

    private static func applyCase(_ mapped: String, from first: Character, next: Character?) -> String {
        guard first.isUppercase, !mapped.isEmpty else { return mapped }
        if let next, next.isUppercase {
            return mapped.uppercased()
        }
        return mapped.prefix(1).uppercased() + mapped.dropFirst()
    }
}
