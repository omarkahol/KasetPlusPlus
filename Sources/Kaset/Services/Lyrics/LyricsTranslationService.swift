import Foundation
import NaturalLanguage
import Observation
#if canImport(Translation)
    import Translation
#endif

// MARK: - LyricsTranslationService

/// Translates synced and plain lyrics lines into the user's preferred target language,
/// using a batched online endpoint as primary with automatic fallback to Apple's on-device
/// `Translation` framework on macOS 15+ when offline or rate-limited.
@MainActor
@Observable
final class LyricsTranslationService {
    /// Result of an online translation attempt, indicating whether the caller should
    /// fall back to Apple's on-device `Translation` framework.
    enum OnlineTranslationOutcome: Equatable {
        case succeeded
        case fallbackToOnDevice
        case cancelled
    }

    /// Parsed payload from Google Translate's `translate_a/single` endpoint.
    struct GoogleTranslatePayload: Equatable, Sendable {
        let translatedText: String
        let sourceTransliteration: String?
    }

    /// Errors specific to online translation requests.
    enum OnlineTranslationError: LocalizedError, Equatable {
        case rateLimited(retryAfterSeconds: TimeInterval?)

        var errorDescription: String? {
            switch self {
            case .rateLimited:
                String(localized: "Translation is temporarily rate-limited. Please try again in a moment.")
            }
        }
    }

    static let shared = LyricsTranslationService()

    private static let googleTranslateEndpoint = "https://translate.googleapis.com/translate_a/single"
    private static let browserUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    private static let maxChunkLines = 80
    private static let maxChunkCharacters = 4000
    private static let maxRequestsPerBatch = 8
    private static let maxSplitDepth = 3
    private static let maxLanguageGroups = 4
    private static let latinLanguageConfidenceThreshold = 0.5
    private static let defaultRateLimitCooldown: TimeInterval = 60
    private static let defaultRetryDelaySeconds: TimeInterval = 1.5
    private static let maxRetryDelaySeconds: TimeInterval = 5.0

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

    /// Cached online vocalized transliterations keyed by trimmed source line text.
    private var transliterationCache: [String: String] = [:]

    /// Active translation generation to discard stale results on track/language switch.
    private var translationGeneration = 0

    /// Cooldown deadline after receiving HTTP 429 from the online endpoint.
    private var onlineRateLimitedUntil: Date?

    private let now: () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void

    init(
        maxCacheEntries: Int = 50,
        now: @escaping () -> Date = Date.init,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { duration in
            try await Task.sleep(for: duration)
        }
    ) {
        self.maxCacheEntries = max(1, maxCacheEntries)
        self.now = now
        self.sleep = sleep
    }

    /// Whether the online endpoint is currently in a 429 rate-limit cooldown window.
    var isOnlineRateLimited: Bool {
        guard let until = self.onlineRateLimitedUntil else { return false }
        return self.now() < until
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

    /// Returns a cached online vocalized transliteration for a lyric line, if available.
    func cachedTransliteration(for line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return self.transliterationCache[trimmed]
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
            let deduplicated = Self.deduplicateLines(lines)
            guard !deduplicated.uniqueTexts.isEmpty else {
                self.isTranslating = false
                self.isTranslationVisible = true
                return
            }

            let translatedUnique = try await translator(deduplicated.uniqueTexts, targetLanguage)
            guard generation == self.translationGeneration else { return }

            let mapping = Self.mapTranslatedUniqueLines(
                translatedUnique,
                deduplicated: deduplicated,
                originalLines: lines
            )

            self.storeInCache(mapping, forKey: key)
            self.isTranslating = false
            self.isTranslationVisible = true
        } catch is CancellationError {
            guard generation == self.translationGeneration else { return }
            self.isTranslating = false
        } catch let urlError as URLError where urlError.code == .cancelled {
            guard generation == self.translationGeneration else { return }
            self.isTranslating = false
        } catch {
            guard generation == self.translationGeneration else { return }
            self.isTranslating = false
            self.translationError = error.localizedDescription
        }
    }

    /// Translates lyric lines using Google Translate's public `POST` endpoint (`dj=1`),
    /// deduplicating repeated lines, batching into a single request for typical songs,
    /// and signaling fallback to on-device `Translation` if rate-limited (`HTTP 429`) or unreachable.
    @discardableResult
    func translateLinesOnline(
        _ lines: [String],
        videoId: String,
        targetLanguage: String,
        session: URLSession = .shared,
        allowOnDeviceFallback: Bool = false
    ) async -> OnlineTranslationOutcome {
        let key = Self.cacheKey(videoId: videoId, targetLanguage: targetLanguage)
        if self.cache[key] != nil {
            self.translationError = nil
            self.isTranslationVisible = true
            return .succeeded
        }

        if self.isOnlineRateLimited {
            if allowOnDeviceFallback {
                return .fallbackToOnDevice
            }
            self.translationError = OnlineTranslationError.rateLimited(retryAfterSeconds: nil).localizedDescription
            return .fallbackToOnDevice
        }

        self.translationGeneration += 1
        let generation = self.translationGeneration
        self.isTranslating = true
        self.translationError = nil

        do {
            let deduplicated = Self.deduplicateLines(lines)
            guard !deduplicated.uniqueTexts.isEmpty else {
                self.isTranslating = false
                self.isTranslationVisible = true
                return .succeeded
            }

            let batchResult = try await Self.fetchGoogleTranslations(
                sourceTexts: deduplicated.uniqueTexts,
                targetLanguage: targetLanguage,
                session: session,
                sleep: self.sleep
            )
            guard generation == self.translationGeneration else { return .cancelled }

            // Cache any vocalized transliterations returned alongside translation.
            for (source, translit) in batchResult.transliterations {
                self.transliterationCache[source] = translit
            }

            let mapping = Self.mapTranslatedUniqueLines(
                batchResult.translations,
                deduplicated: deduplicated,
                originalLines: lines
            )

            self.storeInCache(mapping, forKey: key)
            self.isTranslating = false
            self.isTranslationVisible = true
            return .succeeded
        } catch {
            return self.handleOnlineTranslationError(
                error,
                generation: generation,
                allowOnDeviceFallback: allowOnDeviceFallback
            )
        }
    }

    private func handleOnlineTranslationError(
        _ error: Error,
        generation: Int,
        allowOnDeviceFallback: Bool
    ) -> OnlineTranslationOutcome {
        guard generation == self.translationGeneration else { return .cancelled }
        if error is CancellationError {
            self.isTranslating = false
            return .cancelled
        }
        if let urlError = error as? URLError, urlError.code == .cancelled {
            self.isTranslating = false
            return .cancelled
        }
        if case let .rateLimited(retryAfter) = error as? OnlineTranslationError {
            let cooldown = max(Self.defaultRateLimitCooldown, retryAfter ?? Self.defaultRateLimitCooldown)
            self.onlineRateLimitedUntil = self.now().addingTimeInterval(cooldown)
        }
        self.isTranslating = false
        if !allowOnDeviceFallback {
            self.translationError = error.localizedDescription
        }
        return .fallbackToOnDevice
    }

    /// Fetches vocalized Latin transliteration (`dt=rm`) for non-Latin lines (especially
    /// unpointed abjads like Hebrew and Arabic) in a single batched `POST` request.
    /// Returns a mapping from trimmed source line -> transliterated Latin text.
    func fetchOnlineTransliterations(
        for lines: [String],
        session: URLSession = .shared
    ) async -> [String: String] {
        let deduplicated = Self.deduplicateLines(lines)
        guard !deduplicated.uniqueTexts.isEmpty else { return [:] }

        var resolved: [String: String] = [:]
        var missing: [String] = []
        for text in deduplicated.uniqueTexts {
            if let cached = self.transliterationCache[text] {
                resolved[text] = cached
            } else {
                missing.append(text)
            }
        }

        guard !missing.isEmpty, !self.isOnlineRateLimited else {
            return resolved
        }

        do {
            let chunks = Self.chunkLines(
                missing,
                maxLines: Self.maxChunkLines,
                maxCharacters: Self.maxChunkCharacters
            )
            var requestCount = 0
            for chunk in chunks {
                guard requestCount < Self.maxRequestsPerBatch else { break }
                requestCount += 1
                let payload = try await Self.requestGoogleTranslate(
                    text: chunk.joined(separator: "\n"),
                    targetLanguage: "en",
                    includeTranslation: false,
                    session: session,
                    sleep: self.sleep
                )
                guard let translit = payload.sourceTransliteration else { continue }
                let split = Self.splitTranslatedLines(translit)
                guard split.count == chunk.count else { continue }
                for (source, latin) in zip(chunk, split) {
                    let cleaned = TextCanonicalizer.canonicalize(latin)
                    if !cleaned.isEmpty, cleaned != source {
                        self.transliterationCache[source] = cleaned
                        resolved[source] = cleaned
                    }
                }
            }
        } catch let error as OnlineTranslationError {
            if case let .rateLimited(retryAfter) = error {
                let cooldown = max(Self.defaultRateLimitCooldown, retryAfter ?? Self.defaultRateLimitCooldown)
                self.onlineRateLimitedUntil = self.now().addingTimeInterval(cooldown)
            }
        } catch {
            // Silently fall back to on-device transliteration.
        }

        return resolved
    }

    /// Parses the JSON returned by `translate.googleapis.com/translate_a/single`
    /// in either `dj=1` dictionary format or the legacy nested-array format.
    static func parseGoogleTranslatePayload(_ data: Data) throws -> GoogleTranslatePayload {
        let json = try JSONSerialization.jsonObject(with: data)

        // Modern `dj=1` dictionary format: {"sentences": [{"trans": ...}, ..., {"src_translit": ...}]}
        if let dict = json as? [String: Any],
           let sentences = dict["sentences"] as? [[String: Any]]
        {
            var translated = ""
            var translitParts: [String] = []
            for sentence in sentences {
                if let segment = sentence["trans"] as? String {
                    translated += segment
                }
                if let srcTranslit = sentence["src_translit"] as? String, !srcTranslit.isEmpty {
                    translitParts.append(srcTranslit)
                }
            }
            let translit = translitParts.isEmpty ? nil : translitParts.joined(separator: "\n")
            return GoogleTranslatePayload(translatedText: translated, sourceTransliteration: translit)
        }

        // Legacy nested array format: [[["trans", "orig", ...], ..., [null, null, null, "src_translit"]], ...]
        if let root = json as? [Any],
           let sentences = root.first as? [Any]
        {
            var translated = ""
            var translitParts: [String] = []
            for entry in sentences {
                if let tuple = entry as? [Any] {
                    if let segment = tuple.first as? String {
                        translated += segment
                    }
                    if tuple.count > 3, let srcTranslit = tuple[3] as? String, !srcTranslit.isEmpty {
                        translitParts.append(srcTranslit)
                    }
                }
            }
            let translit = translitParts.isEmpty ? nil : translitParts.joined(separator: "\n")
            return GoogleTranslatePayload(translatedText: translated, sourceTransliteration: translit)
        }

        throw YTMusicError.parseError(message: "Invalid translation response format")
    }

    /// Parses only the translated text from `translate.googleapis.com/translate_a/single`.
    static func parseGoogleTranslateResponse(_ data: Data) throws -> String {
        try self.parseGoogleTranslatePayload(data).translatedText
    }

    // MARK: - Private Batching & Network Helpers

    private struct DeduplicatedLines {
        let uniqueTexts: [String]
        let indexMapping: [(originalIndex: Int, uniqueIndex: Int)]
    }

    private struct BatchTranslationResult {
        let translations: [String]
        let transliterations: [String: String]
    }

    private struct GoogleTranslateRequestContext: Sendable {
        let targetLanguage: String
        let session: URLSession
        let sleep: @Sendable (Duration) async throws -> Void
    }

    private static func deduplicateLines(_ lines: [String]) -> DeduplicatedLines {
        var uniqueTexts: [String] = []
        var uniqueLookup: [String: Int] = [:]
        var indexMapping: [(originalIndex: Int, uniqueIndex: Int)] = []

        for (index, rawLine) in lines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let existingIndex = uniqueLookup[trimmed] {
                indexMapping.append((originalIndex: index, uniqueIndex: existingIndex))
            } else {
                let newIndex = uniqueTexts.count
                uniqueTexts.append(trimmed)
                uniqueLookup[trimmed] = newIndex
                indexMapping.append((originalIndex: index, uniqueIndex: newIndex))
            }
        }

        return DeduplicatedLines(uniqueTexts: uniqueTexts, indexMapping: indexMapping)
    }

    private static func mapTranslatedUniqueLines(
        _ translatedUnique: [String],
        deduplicated: DeduplicatedLines,
        originalLines: [String]
    ) -> [Int: String] {
        var mapping: [Int: String] = [:]
        for pair in deduplicated.indexMapping where translatedUnique.indices.contains(pair.uniqueIndex) {
            let translated = translatedUnique[pair.uniqueIndex].trimmingCharacters(in: .whitespacesAndNewlines)
            let originalTrimmed = originalLines[pair.originalIndex].trimmingCharacters(in: .whitespacesAndNewlines)
            if !translated.isEmpty, translated != originalTrimmed {
                mapping[pair.originalIndex] = translated
            }
        }
        return mapping
    }

    /// Groups deduplicated lyric lines by script/language so multilingual songs
    /// (e.g., Hebrew + Spanish, Russian + French, Japanese + English) translate
    /// every language instead of letting `sl=auto` pick only one dominant language.
    static func groupLinesByLanguage(_ sourceTexts: [String]) -> [[(index: Int, text: String)]] {
        guard !sourceTexts.isEmpty else { return [] }

        var buckets: [String: [(index: Int, text: String)]] = [:]
        var bucketOrder: [String] = []
        let recognizer = NLLanguageRecognizer()

        for (index, text) in sourceTexts.enumerated() {
            let key = Self.languageBucketKey(for: text, using: recognizer)
            if buckets[key] == nil {
                bucketOrder.append(key)
            }
            buckets[key, default: []].append((index: index, text: text))
        }

        // Merge short/ambiguous Latin lines into the largest confident Latin bucket if one exists.
        if let ambiguous = buckets.removeValue(forKey: "latin:ambiguous") {
            bucketOrder.removeAll { $0 == "latin:ambiguous" }
            let dominantLatinKey = bucketOrder
                .filter { $0.hasPrefix("latin:") }
                .max { (buckets[$0]?.count ?? 0) < (buckets[$1]?.count ?? 0) }
            if let dominantLatinKey {
                buckets[dominantLatinKey, default: []].append(contentsOf: ambiguous)
            } else {
                bucketOrder.append("latin:ambiguous")
                buckets["latin:ambiguous"] = ambiguous
            }
        }

        // Cap distinct groups to avoid fragmenting noisy lines into too many requests.
        if bucketOrder.count > Self.maxLanguageGroups {
            let sortedBySize = bucketOrder.sorted { (buckets[$0]?.count ?? 0) > (buckets[$1]?.count ?? 0) }
            let keptKeys = Set(sortedBySize.prefix(Self.maxLanguageGroups))
            let overflowTarget = sortedBySize.first { $0.hasPrefix("latin:") } ?? sortedBySize[0]
            for key in bucketOrder where !keptKeys.contains(key) {
                if let dropped = buckets.removeValue(forKey: key) {
                    buckets[overflowTarget, default: []].append(contentsOf: dropped)
                }
            }
            bucketOrder.removeAll { !keptKeys.contains($0) }
        }

        return bucketOrder.compactMap { key in
            buckets[key]?.sorted { $0.index < $1.index }
        }
    }

    private static func languageBucketKey(for text: String, using recognizer: NLLanguageRecognizer) -> String {
        let script = ScriptDetector.dominantScript(text)
        if script != .latin {
            return "script:\(script)"
        }

        recognizer.reset()
        recognizer.processString(text)
        let topHypothesis = recognizer.languageHypotheses(withMaximum: 1).first
        if let topHypothesis, topHypothesis.value >= Self.latinLanguageConfidenceThreshold {
            return "latin:\(topHypothesis.key.rawValue)"
        }
        return "latin:ambiguous"
    }

    private static func fetchGoogleTranslations(
        sourceTexts: [String],
        targetLanguage: String,
        session: URLSession,
        sleep: @escaping @Sendable (Duration) async throws -> Void
    ) async throws -> BatchTranslationResult {
        let languageGroups = Self.groupLinesByLanguage(sourceTexts)
        var results = Array(repeating: "", count: sourceTexts.count)
        var transliterations: [String: String] = [:]
        var remainingBudget = Self.maxRequestsPerBatch
        let context = GoogleTranslateRequestContext(
            targetLanguage: targetLanguage,
            session: session,
            sleep: sleep
        )

        for group in languageGroups {
            let groupTexts = group.map(\.text)
            let chunks = Self.chunkLines(
                groupTexts,
                maxLines: Self.maxChunkLines,
                maxCharacters: Self.maxChunkCharacters
            )
            var groupOffset = 0
            for chunk in chunks {
                let chunkSlice = group[groupOffset ..< (groupOffset + chunk.count)]
                groupOffset += chunk.count

                guard remainingBudget > 0 else { continue }
                remainingBudget -= 1
                let chunkResult = try await Self.translateChunkWithBoundedSplit(
                    chunk,
                    context: context,
                    depth: 0,
                    remainingBudget: &remainingBudget
                )
                for (entry, translated) in zip(chunkSlice, chunkResult.translations) {
                    results[entry.index] = translated
                }
                for (source, latin) in chunkResult.transliterations {
                    transliterations[source] = latin
                }
            }
        }

        return BatchTranslationResult(translations: results, transliterations: transliterations)
    }

    /// Translates a chunk in a single POST request. If Google merges or splits newlines,
    /// performs a bounded binary split (never N per-line requests) and falls back to
    /// graceful alignment if the request budget or split depth is reached.
    private static func translateChunkWithBoundedSplit(
        _ chunk: [String],
        context: GoogleTranslateRequestContext,
        depth: Int,
        remainingBudget: inout Int
    ) async throws -> BatchTranslationResult {
        try Task.checkCancellation()

        let payload = try await Self.requestGoogleTranslate(
            text: chunk.joined(separator: "\n"),
            targetLanguage: context.targetLanguage,
            includeTranslation: true,
            session: context.session,
            sleep: context.sleep
        )

        let split = Self.splitTranslatedLines(payload.translatedText)
        var transliterations: [String: String] = [:]
        if let rawTranslit = payload.sourceTransliteration {
            let translitLines = Self.splitTranslatedLines(rawTranslit)
            if translitLines.count == chunk.count {
                for (source, latin) in zip(chunk, translitLines) {
                    let cleaned = TextCanonicalizer.canonicalize(latin)
                    if !cleaned.isEmpty, cleaned != source {
                        transliterations[source] = cleaned
                    }
                }
            }
        }

        if split.count == chunk.count {
            return BatchTranslationResult(translations: split, transliterations: transliterations)
        }

        if chunk.count == 1 {
            let collapsed = payload.translatedText
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return BatchTranslationResult(translations: [collapsed], transliterations: transliterations)
        }

        // Binary-split only when we have budget and depth remaining; reserve both child slots upfront.
        if depth < Self.maxSplitDepth, remainingBudget >= 2 {
            remainingBudget -= 2
            let mid = chunk.count / 2
            let left = Array(chunk[..<mid])
            let right = Array(chunk[mid...])

            let leftResult = try await Self.translateChunkWithBoundedSplit(
                left,
                context: context,
                depth: depth + 1,
                remainingBudget: &remainingBudget
            )
            let rightResult = try await Self.translateChunkWithBoundedSplit(
                right,
                context: context,
                depth: depth + 1,
                remainingBudget: &remainingBudget
            )
            var mergedTranslit = leftResult.transliterations
            for (source, latin) in rightResult.transliterations {
                mergedTranslit[source] = latin
            }
            return BatchTranslationResult(
                translations: leftResult.translations + rightResult.translations,
                transliterations: mergedTranslit
            )
        }

        // Graceful alignment when split budget is exhausted: preserve order without hammering the API.
        let aligned = Self.alignLines(split, expectedCount: chunk.count)
        return BatchTranslationResult(translations: aligned, transliterations: transliterations)
    }

    private static func splitTranslatedLines(_ text: String) -> [String] {
        var normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        if normalized.hasSuffix("\n") {
            normalized.removeLast()
        }
        return normalized.components(separatedBy: "\n")
    }

    private static func alignLines(_ lines: [String], expectedCount: Int) -> [String] {
        if lines.count == expectedCount {
            return lines
        }
        if lines.count > expectedCount {
            let head = Array(lines.prefix(expectedCount - 1))
            let tail = lines.dropFirst(expectedCount - 1).joined(separator: " ")
            return head + [tail]
        }
        return lines + Array(repeating: "", count: expectedCount - lines.count)
    }

    private static func requestGoogleTranslate(
        text: String,
        targetLanguage: String,
        includeTranslation: Bool,
        session: URLSession,
        sleep: @Sendable (Duration) async throws -> Void
    ) async throws -> GoogleTranslatePayload {
        var components = URLComponents(string: Self.googleTranslateEndpoint)
        var queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: "auto"),
            URLQueryItem(name: "tl", value: targetLanguage),
            URLQueryItem(name: "dj", value: "1"),
        ]
        if includeTranslation {
            queryItems.append(URLQueryItem(name: "dt", value: "t"))
        }
        queryItems.append(URLQueryItem(name: "dt", value: "rm"))
        components?.queryItems = queryItems

        guard let url = components?.url else {
            throw YTMusicError.unknown(message: "Invalid translation URL")
        }

        let encodedBody = "q=\(Self.formURLEncode(text))"
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data(encodedBody.utf8)
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15

        // Attempt once, plus at most one short backoff retry on HTTP 429 / 503.
        for attempt in 0 ... 1 {
            try Task.checkCancellation()
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw YTMusicError.apiError(message: "Translation failed (invalid response)", code: -1)
            }

            if (200 ... 299).contains(http.statusCode) {
                return try Self.parseGoogleTranslatePayload(data)
            }

            if http.statusCode == 429 || http.statusCode == 503 {
                let retryAfter = Self.parseRetryAfter(from: http)
                if attempt == 0 {
                    let delay = min(
                        Self.maxRetryDelaySeconds,
                        max(0.25, retryAfter ?? Self.defaultRetryDelaySeconds)
                    )
                    try await sleep(.seconds(delay))
                    continue
                }
                throw OnlineTranslationError.rateLimited(retryAfterSeconds: retryAfter)
            }

            throw YTMusicError.apiError(
                message: "Translation failed (HTTP \(http.statusCode))",
                code: http.statusCode
            )
        }

        throw OnlineTranslationError.rateLimited(retryAfterSeconds: nil)
    }

    private static func parseRetryAfter(from response: HTTPURLResponse) -> TimeInterval? {
        guard let rawValue = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces),
              let seconds = TimeInterval(rawValue),
              seconds > 0
        else { return nil }
        return seconds
    }

    private static func formURLEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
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
