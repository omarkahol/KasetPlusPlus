import Foundation
import Observation

/// Service that romanizes non-Latin lyrics text (e.g., Japanese → romaji, Korean → romanized,
/// Chinese → pinyin, Russian/Cyrillic, Hebrew, Arabic, Greek, and other Unicode scripts → Latin).
@MainActor
@Observable
final class RomanizationService {
    /// Whether romanization is enabled (reads from SettingsManager).
    var isEnabled: Bool {
        SettingsManager.shared.romanizationEnabled
    }

    /// In-memory cache: original line text → romanized text (nil if same or not applicable).
    private var cache: [String: String?] = [:]

    /// Romanizes a single line of text. Returns nil if the text is already Latin or romanization produced no change.
    func romanize(_ text: String) -> String? {
        if ScriptDetector.isLatinOnly(text) {
            return nil
        }
        if let cached = self.cache[text] {
            return cached
        }

        let result: String? = switch ScriptDetector.dominantScript(text) {
        case .japanese: JapaneseRomanizer.romanize(text)
        case .korean: KoreanRomanizer.romanize(text)
        case .chinese: ChineseRomanizer.romanize(text)
        case .thai: ThaiRomanizer.romanize(text)
        case .bengali: BengaliRomanizer.romanize(text)
        case .hindi: HindiRomanizer.romanize(text)
        case .cyrillic: CyrillicRomanizer.romanize(text)
        case .hebrew: HebrewRomanizer.romanize(text)
        case .arabic: ArabicRomanizer.romanize(text)
        case .greek: GreekRomanizer.romanize(text)
        case .unknown:
            ScriptDetector.containsNonLatinLetters(text) ? Self.icuFallbackRomanize(text) : nil
        case .latin: nil
        }

        // Canonicalize and only cache if result differs from original
        let canonicalized = result.map { TextCanonicalizer.canonicalize($0) }
        let finalResult = (canonicalized != nil && canonicalized != text) ? canonicalized : nil
        self.cache[text] = finalResult
        return finalResult
    }

    /// Romanizes a single line, preferring a vocalized online override when provided.
    func romanize(_ text: String, onlineOverride: String?) -> String? {
        if let onlineOverride {
            let cleaned = TextCanonicalizer.canonicalize(onlineOverride)
            if !cleaned.isEmpty, cleaned != text {
                return cleaned
            }
        }
        return self.romanize(text)
    }

    /// Batch-romanize all lines in a SyncedLyrics. Returns a dictionary mapping line ID → romanized text.
    func romanizeAll(_ lyrics: SyncedLyrics) -> [UUID: String] {
        var results: [UUID: String] = [:]
        for line in lyrics.lines {
            if let romanized = self.romanize(line.text) {
                results[line.id] = romanized
            }
        }
        return results
    }

    /// Clears the romanization cache.
    func clearCache() {
        self.cache.removeAll()
    }

    // MARK: - Private Helpers

    /// Universal ICU fallback for remaining non-Latin scripts (e.g., Georgian, Armenian, Ethiopic).
    private static func icuFallbackRomanize(_ text: String) -> String? {
        guard let latin = text.applyingTransform(.toLatin, reverse: false) else {
            return nil
        }
        let stripped = latin.applyingTransform(.stripDiacritics, reverse: false) ?? latin
        let cleaned = stripped
            .replacingOccurrences(of: "[\u{02B9}-\u{02BF}]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? nil : cleaned
    }
}
