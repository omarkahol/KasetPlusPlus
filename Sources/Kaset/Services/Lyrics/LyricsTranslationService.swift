import Foundation
import Observation
#if canImport(Translation)
    import Translation
#endif

// MARK: - LyricsTranslationService

/// Translates synced and plain lyrics lines into the user's preferred target language
/// using Apple's on-device `Translation` framework on macOS 15+.
@MainActor
@Observable
final class LyricsTranslationService {
    static let shared = LyricsTranslationService()

    /// Whether translated lyrics are currently displayed below each line.
    var isTranslationVisible = false

    /// Whether a translation batch is currently in flight.
    var isTranslating = false

    /// User-facing error message if the last translation attempt failed.
    var translationError: String?

    /// Cached translations keyed by `"\(videoId)::\(targetLanguage)"` -> `[lineIndex: translatedText]`.
    private var cache: [String: [Int: String]] = [:]
    private var cacheOrder: [String] = []
    private let maxCacheEntries: Int

    /// Active translation generation to discard stale results on track/language switch.
    private var translationGeneration = 0

    init(maxCacheEntries: Int = 50) {
        self.maxCacheEntries = max(1, maxCacheEntries)
    }

    /// Returns the cached translated text for a specific line index, if available and visible.
    func translatedLine(for videoId: String, lineIndex: Int, targetLanguage: String) -> String? {
        guard self.isTranslationVisible else { return nil }
        let key = Self.cacheKey(videoId: videoId, targetLanguage: targetLanguage)
        return self.cache[key]?[lineIndex]
    }

    /// Returns whether translations are already cached for the given track and target language.
    func hasCachedTranslation(for videoId: String, targetLanguage: String) -> Bool {
        let key = Self.cacheKey(videoId: videoId, targetLanguage: targetLanguage)
        return self.cache[key] != nil
    }

    /// Resets transient UI state when switching tracks.
    func resetForTrackChange() {
        self.translationGeneration += 1
        self.isTranslating = false
        self.translationError = nil
    }

    /// Toggles translation visibility off, or clears error state.
    func hideTranslation() {
        self.isTranslationVisible = false
        self.translationError = nil
    }

    /// Translates lyric lines using a custom async translator closure (used in tests and fallback paths).
    func translateLines(
        _ lines: [String],
        videoId: String,
        targetLanguage: String,
        translator: ([String], String) async throws -> [String]
    ) async {
        let key = Self.cacheKey(videoId: videoId, targetLanguage: targetLanguage)
        if self.cache[key] != nil {
            self.translationError = nil
            self.isTranslationVisible = true
            return
        }

        self.translationGeneration += 1
        let generation = self.translationGeneration
        self.isTranslating = true
        self.translationError = nil

        do {
            let nonEmptyIndices = lines.indices.filter {
                !lines[$0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            let sourceTexts = nonEmptyIndices.map { lines[$0] }
            guard !sourceTexts.isEmpty else {
                self.isTranslating = false
                self.isTranslationVisible = true
                return
            }

            let translatedTexts = try await translator(sourceTexts, targetLanguage)
            guard generation == self.translationGeneration else { return }

            var mapping: [Int: String] = [:]
            for (offset, lineIndex) in nonEmptyIndices.enumerated() where translatedTexts.indices.contains(offset) {
                let translated = translatedTexts[offset].trimmingCharacters(in: .whitespacesAndNewlines)
                if !translated.isEmpty, translated != lines[lineIndex] {
                    mapping[lineIndex] = translated
                }
            }

            self.storeInCache(mapping, forKey: key)
            self.isTranslating = false
            self.isTranslationVisible = true
        } catch {
            guard generation == self.translationGeneration else { return }
            self.isTranslating = false
            self.translationError = error.localizedDescription
        }
    }

    /// Translates lyric lines using Google Translate's public web endpoint (`translate.googleapis.com`),
    /// supporting 100+ languages (including Hebrew, Arabic, CJK, etc.) with auto-detected source language
    /// and no API key or on-device language pack required.
    func translateLinesOnline(
        _ lines: [String],
        videoId: String,
        targetLanguage: String,
        session: URLSession = .shared
    ) async {
        await self.translateLines(lines, videoId: videoId, targetLanguage: targetLanguage) { sourceTexts, target in
            try await Self.fetchGoogleTranslations(
                sourceTexts: sourceTexts,
                targetLanguage: target,
                session: session
            )
        }
    }

    /// Parses the JSON array returned by `translate.googleapis.com/translate_a/single`.
    static func parseGoogleTranslateResponse(_ data: Data) throws -> String {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [Any],
              let sentences = root.first as? [Any]
        else {
            throw YTMusicError.parseError(message: "Invalid translation response format")
        }
        var output = ""
        for entry in sentences {
            if let pair = entry as? [Any], let segment = pair.first as? String {
                output += segment
            }
        }
        return output
    }

    private static func fetchGoogleTranslations(
        sourceTexts: [String],
        targetLanguage: String,
        session: URLSession
    ) async throws -> [String] {
        // Chunk lines so each GET request stays well within URL length limits while minimizing round-trips.
        let chunks = Self.chunkLines(sourceTexts, maxLines: 20, maxCharacters: 1500)
        var results: [String] = []
        results.reserveCapacity(sourceTexts.count)

        for chunk in chunks {
            let joined = chunk.joined(separator: "\n")
            let translatedJoined = try await Self.requestGoogleTranslate(
                text: joined,
                targetLanguage: targetLanguage,
                session: session
            )
            let split = translatedJoined.components(separatedBy: "\n")
            if split.count == chunk.count {
                results.append(contentsOf: split)
            } else {
                // Fallback to per-line requests if the translator merged/split newlines.
                for line in chunk {
                    let single = try await Self.requestGoogleTranslate(
                        text: line,
                        targetLanguage: targetLanguage,
                        session: session
                    )
                    results.append(single.replacingOccurrences(of: "\n", with: " "))
                }
            }
        }
        return results
    }

    private static func requestGoogleTranslate(
        text: String,
        targetLanguage: String,
        session: URLSession
    ) async throws -> String {
        var components = URLComponents(string: "https://translate.googleapis.com/translate_a/single")
        components?.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: "auto"),
            URLQueryItem(name: "tl", value: targetLanguage),
            URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "q", value: text),
        ]
        guard let url = components?.url else {
            throw YTMusicError.unknown(message: "Invalid translation URL")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200 ... 299).contains(http.statusCode) else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw YTMusicError.apiError(message: "Translation failed (HTTP \(status))", code: status)
        }
        return try Self.parseGoogleTranslateResponse(data)
    }

    private static func chunkLines(
        _ lines: [String],
        maxLines: Int,
        maxCharacters: Int
    ) -> [[String]] {
        var chunks: [[String]] = []
        var current: [String] = []
        var currentChars = 0

        for line in lines {
            let lineCost = line.count + 1
            if !current.isEmpty, current.count >= maxLines || currentChars + lineCost > maxCharacters {
                chunks.append(current)
                current = []
                currentChars = 0
            }
            current.append(line)
            currentChars += lineCost
        }
        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks
    }

    #if canImport(Translation)
        /// Builds a `TranslationSession.Configuration` for SwiftUI's `.translationTask` modifier.
        @available(macOS 15.0, *)
        static func makeConfiguration(targetLanguage: String) -> TranslationSession.Configuration {
            TranslationSession.Configuration(
                source: nil,
                target: Locale.Language(identifier: targetLanguage)
            )
        }

        /// Translates lyric lines using Apple's `TranslationSession`.
        @available(macOS 15.0, *)
        func translateLines(
            _ lines: [String],
            videoId: String,
            targetLanguage: String,
            using session: sending TranslationSession
        ) async {
            let box = UncheckedSendableSessionBox(session: session)
            await self.translateLines(lines, videoId: videoId, targetLanguage: targetLanguage) { sourceTexts, _ in
                try await TranslationSessionRunner.run(box.session, sourceTexts: sourceTexts)
            }
        }

        @available(macOS 15.0, *)
        private enum TranslationSessionRunner {
            nonisolated static func run(
                _ session: TranslationSession,
                sourceTexts: [String]
            ) async throws -> [String] {
                let requests = sourceTexts.enumerated().map { index, text in
                    TranslationSession.Request(sourceText: text, clientIdentifier: "\(index)")
                }
                let responses = try await session.translations(from: requests)
                var ordered = Array(repeating: "", count: sourceTexts.count)
                for response in responses {
                    if let idString = response.clientIdentifier,
                       let idx = Int(idString),
                       ordered.indices.contains(idx)
                    {
                        ordered[idx] = response.targetText
                    }
                }
                return ordered
            }
        }
    #endif

    // MARK: - Private Helpers

    private static func cacheKey(videoId: String, targetLanguage: String) -> String {
        "\(videoId)::\(targetLanguage)"
    }

    private func storeInCache(_ mapping: [Int: String], forKey key: String) {
        self.cache[key] = mapping
        self.cacheOrder.removeAll { $0 == key }
        self.cacheOrder.append(key)
        while self.cacheOrder.count > self.maxCacheEntries {
            let evicted = self.cacheOrder.removeFirst()
            self.cache.removeValue(forKey: evicted)
        }
    }
}

#if canImport(Translation)
    @available(macOS 15.0, *)
    private struct UncheckedSendableSessionBox: @unchecked Sendable {
        let session: TranslationSession
    }
#endif
