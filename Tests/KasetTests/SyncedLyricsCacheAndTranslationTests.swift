import Foundation
import Testing
@testable import KasetPlus

// MARK: - MockLyricsOfflineCache

@MainActor
private final class MockLyricsOfflineCache: LyricsOfflineCacheProviding {
    var cachedByVideoId: [String: LyricResult] = [:]
    var downloadedVideoIds: Set<String> = []
    var savedCalls: [(videoId: String, result: LyricResult)] = []

    func cachedLyrics(for videoId: String) -> LyricResult? {
        self.cachedByVideoId[videoId]
    }

    func isDownloaded(videoId: String) -> Bool {
        self.downloadedVideoIds.contains(videoId)
    }

    func saveLyrics(_ lyrics: LyricResult, for videoId: String) {
        self.savedCalls.append((videoId: videoId, result: lyrics))
        self.cachedByVideoId[videoId] = lyrics
    }
}

// MARK: - StubLyricsProvider

private struct StubLyricsProvider: LyricsProvider {
    let name: String
    let handler: @Sendable (LyricsSearchInfo) async -> LyricResult

    func search(info: LyricsSearchInfo) async -> LyricResult {
        await self.handler(info)
    }
}

// MARK: - SyncedLyricsCacheAndTranslationTests

@MainActor
@Suite("SyncedLyrics Cache & Translation")
struct SyncedLyricsCacheAndTranslationTests {
    private func makeInfo(videoId: String) -> LyricsSearchInfo {
        LyricsSearchInfo(
            title: "Song \(videoId)",
            artist: "Artist",
            album: nil,
            duration: 180,
            videoId: videoId
        )
    }

    private func makeSynced(text: String) -> LyricResult {
        .synced(SyncedLyrics(
            lines: [SyncedLyricLine(timeInMs: 1000, duration: 2000, text: text, words: nil)],
            source: "Stub"
        ))
    }

    @Test("LRU eviction drops least recently accessed entry when maxCacheSize is exceeded")
    func lruEviction() async {
        let offlineCache = MockLyricsOfflineCache()
        let provider = StubLyricsProvider(name: "Stub") { info in
            .synced(SyncedLyrics(
                lines: [SyncedLyricLine(timeInMs: 1000, duration: 2000, text: "Line \(info.videoId)", words: nil)],
                source: "Stub"
            ))
        }

        let fetchCounter = LockedCounter()
        let countingProvider = StubLyricsProvider(name: "Counting") { info in
            fetchCounter.increment()
            return await provider.search(info: info)
        }

        let service = SyncedLyricsService(
            providers: [countingProvider],
            downloadManager: offlineCache,
            maxCacheSize: 2,
            cacheTTL: 3600
        )

        await service.fetchLyrics(for: self.makeInfo(videoId: "v1"))
        await service.fetchLyrics(for: self.makeInfo(videoId: "v2"))
        #expect(service.cacheCount == 2)

        // Access v1 again so v2 becomes LRU
        await service.fetchLyrics(for: self.makeInfo(videoId: "v1"))
        #expect(fetchCounter.count == 2)

        // Insert v3 -> evicts v2, keeps v1 and v3
        await service.fetchLyrics(for: self.makeInfo(videoId: "v3"))
        #expect(service.cacheCount == 2)
        #expect(fetchCounter.count == 3)

        // v1 should still be cached (no new fetch)
        await service.fetchLyrics(for: self.makeInfo(videoId: "v1"))
        #expect(fetchCounter.count == 3)

        // v2 was evicted, so fetching v2 hits provider again
        await service.fetchLyrics(for: self.makeInfo(videoId: "v2"))
        #expect(fetchCounter.count == 4)
    }

    @Test("TTL expiration evicts stale cache entries")
    func ttlExpiration() async {
        var currentDate = Date(timeIntervalSince1970: 1_000_000)
        let fetchCounter = LockedCounter()
        let provider = StubLyricsProvider(name: "Stub") { info in
            fetchCounter.increment()
            return .synced(SyncedLyrics(
                lines: [SyncedLyricLine(timeInMs: 1000, duration: 2000, text: "Line \(info.videoId)", words: nil)],
                source: "Stub"
            ))
        }

        let service = SyncedLyricsService(
            providers: [provider],
            downloadManager: MockLyricsOfflineCache(),
            maxCacheSize: 10,
            cacheTTL: 60,
            now: { currentDate }
        )

        await service.fetchLyrics(for: self.makeInfo(videoId: "v1"))
        #expect(fetchCounter.count == 1)

        // Within TTL -> cache hit
        currentDate = currentDate.addingTimeInterval(30)
        await service.fetchLyrics(for: self.makeInfo(videoId: "v1"))
        #expect(fetchCounter.count == 1)

        // Past TTL -> expired and re-fetched
        currentDate = currentDate.addingTimeInterval(61)
        await service.fetchLyrics(for: self.makeInfo(videoId: "v1"))
        #expect(fetchCounter.count == 2)
    }

    @Test("Injected offline sidecar cache is read before network and written when downloaded")
    func injectedOfflineCache() async {
        let offlineCache = MockLyricsOfflineCache()
        offlineCache.cachedByVideoId["offline1"] = self.makeSynced(text: "Cached offline line")
        offlineCache.downloadedVideoIds.insert("onlineDownloaded")

        let networkCounter = LockedCounter()
        let provider = StubLyricsProvider(name: "Stub") { _ in
            networkCounter.increment()
            return .synced(SyncedLyrics(
                lines: [SyncedLyricLine(timeInMs: 1000, duration: 2000, text: "Fetched line", words: nil)],
                source: "Stub"
            ))
        }

        let service = SyncedLyricsService(
            providers: [provider],
            usesOfflineSidecarCache: true,
            downloadManager: offlineCache
        )

        // Sidecar hit skips network
        await service.fetchLyrics(for: self.makeInfo(videoId: "offline1"))
        #expect(networkCounter.isEmpty)
        if case let .synced(synced) = service.currentLyrics {
            #expect(synced.lines.first?.text == "Cached offline line")
        } else {
            Issue.record("Expected synced lyrics from offline sidecar")
        }

        // Downloaded track persists fetched lyrics to sidecar
        await service.fetchLyrics(for: self.makeInfo(videoId: "onlineDownloaded"))
        #expect(networkCounter.count == 1)
        #expect(offlineCache.savedCalls.count == 1)
        #expect(offlineCache.savedCalls.first?.videoId == "onlineDownloaded")
    }

    @Test("LyricsTranslationService caches translations, preserves empty lines, and handles errors")
    func lyricsTranslationServiceBehavior() async {
        let service = LyricsTranslationService(maxCacheEntries: 2)
        var translatorCalls = 0

        await service.translateLines(
            ["Hola mundo", "", "Buenos días"],
            videoId: "track1",
            targetLanguage: "en"
        ) { lines, target in
            translatorCalls += 1
            #expect(target == "en")
            #expect(lines == ["Hola mundo", "Buenos días"])
            return ["Hello world", "Good morning"]
        }

        #expect(translatorCalls == 1)
        #expect(service.isTranslationVisible == true)
        #expect(service.translationError == nil)
        #expect(service.translatedLine(for: "track1", lineIndex: 0, targetLanguage: "en") == "Hello world")
        #expect(service.translatedLine(for: "track1", lineIndex: 1, targetLanguage: "en") == nil)
        #expect(service.translatedLine(for: "track1", lineIndex: 2, targetLanguage: "en") == "Good morning")

        // Cached hit does not invoke translator again
        service.hideTranslation()
        #expect(service.translatedLine(for: "track1", lineIndex: 0, targetLanguage: "en") == nil)

        await service.translateLines(
            ["Hola mundo", "", "Buenos días"],
            videoId: "track1",
            targetLanguage: "en"
        ) { _, _ in
            translatorCalls += 1
            return []
        }
        #expect(translatorCalls == 1)
        #expect(service.isTranslationVisible == true)

        // Error case sets translationError
        enum TestError: LocalizedError {
            case failed
            var errorDescription: String? {
                "Translation failed"
            }
        }
        await service.translateLines(
            ["Bonjour"],
            videoId: "track2",
            targetLanguage: "en"
        ) { _, _ in
            throw TestError.failed
        }
        #expect(service.translationError == "Translation failed")
        #expect(service.isTranslating == false)
    }

    @Test("Deduplicates repeated lines before calling translator and maps back to all indices")
    func deduplicatesRepeatedLines() async {
        let service = LyricsTranslationService(maxCacheEntries: 5)
        var receivedInput: [String] = []

        await service.translateLines(
            ["Chorus", "Verse 1", "", "Chorus", "Chorus"],
            videoId: "dedup1",
            targetLanguage: "en"
        ) { lines, _ in
            receivedInput = lines
            return lines.map { "[\($0)]" }
        }

        #expect(receivedInput == ["Chorus", "Verse 1"])
        #expect(service.translatedLine(for: "dedup1", lineIndex: 0, targetLanguage: "en") == "[Chorus]")
        #expect(service.translatedLine(for: "dedup1", lineIndex: 1, targetLanguage: "en") == "[Verse 1]")
        #expect(service.translatedLine(for: "dedup1", lineIndex: 2, targetLanguage: "en") == nil)
        #expect(service.translatedLine(for: "dedup1", lineIndex: 3, targetLanguage: "en") == "[Chorus]")
        #expect(service.translatedLine(for: "dedup1", lineIndex: 4, targetLanguage: "en") == "[Chorus]")
    }

    @Test("Parses both dj=1 dictionary and legacy array Google Translate responses including transliteration")
    func parsesGoogleTranslatePayloads() throws {
        let dj1JSON = Data(
            """
            {
              "sentences": [
                {"trans": "Hello world\\n", "orig": "שלום עולם\\n"},
                {"trans": "I love music", "orig": "אני אוהב מוזיקה"},
                {"src_translit": "shalom olam\\nani ohev muzika"}
              ]
            }
            """.utf8
        )
        let dj1Payload = try LyricsTranslationService.parseGoogleTranslatePayload(dj1JSON)
        #expect(dj1Payload.translatedText == "Hello world\nI love music")
        #expect(dj1Payload.sourceTransliteration == "shalom olam\nani ohev muzika")

        let legacyJSON = Data(
            """
            [[["Hello world\\n","שלום עולם\\n"],["I love music","אני אוהב מוזיקה"],[null,null,null,"shalom olam\\nani ohev muzika"]]]
            """.utf8
        )
        let legacyPayload = try LyricsTranslationService.parseGoogleTranslatePayload(legacyJSON)
        #expect(legacyPayload.translatedText == "Hello world\nI love music")
        #expect(legacyPayload.sourceTransliteration == "shalom olam\nani ohev muzika")
        #expect(try LyricsTranslationService.parseGoogleTranslateResponse(legacyJSON) == "Hello world\nI love music")
    }

    @Test("Online translation uses single POST request with dj=1, deduplicates lines, and caches transliteration")
    func onlineTranslationSinglePostBatch() async {
        let requests = LockedRequestBox()
        let session = Self.makeMockSession { request in
            requests.append(request)
            let body = Data(
                """
                {
                  "sentences": [
                    {"trans": "Hello world\\n", "orig": "שלום עולם\\n"},
                    {"trans": "I love music", "orig": "אני אוהב מוזיקה"},
                    {"src_translit": "shalom olam\\nani ohev muzika"}
                  ]
                }
                """.utf8
            )
            let response = try Self.makeHTTPResponse(for: request, statusCode: 200)
            return (response, body)
        }

        let service = LyricsTranslationService(maxCacheEntries: 5, sleep: { _ in })
        let outcome = await service.translateLinesOnline(
            ["שלום עולם", "אני אוהב מוזיקה", "שלום עולם"],
            videoId: "hebrew1",
            targetLanguage: "en",
            session: session
        )

        #expect(outcome == .succeeded)
        #expect(requests.count == 1)
        let first = requests.first
        #expect(first?.httpMethod == "POST")
        #expect(first?.url?.query?.contains("dj=1") == true)
        #expect(service.translatedLine(for: "hebrew1", lineIndex: 0, targetLanguage: "en") == "Hello world")
        #expect(service.translatedLine(for: "hebrew1", lineIndex: 1, targetLanguage: "en") == "I love music")
        #expect(service.translatedLine(for: "hebrew1", lineIndex: 2, targetLanguage: "en") == "Hello world")
        #expect(service.cachedTransliteration(for: "שלום עולם") == "shalom olam")
        #expect(service.cachedTransliteration(for: "אני אוהב מוזיקה") == "ani ohev muzika")
    }

    @Test("Online translation bounds requests on newline mismatch instead of per-line request storm")
    func onlineTranslationBoundedSplitOnMismatch() async {
        let requests = LockedRequestBox()
        let session = Self.makeMockSession { request in
            requests.append(request)
            // Always return a single line regardless of input count to simulate newline merging.
            let body = Data(#"{"sentences":[{"trans":"merged line"}]}"#.utf8)
            let response = try Self.makeHTTPResponse(for: request, statusCode: 200)
            return (response, body)
        }

        let service = LyricsTranslationService(maxCacheEntries: 5, sleep: { _ in })
        let twentyLines = (1 ... 20).map { "Line \($0)" }
        let outcome = await service.translateLinesOnline(
            twentyLines,
            videoId: "mismatch1",
            targetLanguage: "en",
            session: session
        )

        #expect(outcome == .succeeded)
        // Must never explode to 21 per-line requests; bounded by maxRequestsPerBatch (8).
        #expect(requests.count <= 8)
    }

    @Test("HTTP 429 retries once with backoff, enters cooldown, and signals on-device fallback")
    func onlineTranslationRateLimitAndCooldown() async {
        let requests = LockedRequestBox()
        let sleepCalls = LockedCounter()
        let currentDate = Date(timeIntervalSince1970: 2_000_000)

        let session = Self.makeMockSession { request in
            requests.append(request)
            let response = try Self.makeHTTPResponse(for: request, statusCode: 429, headers: ["Retry-After": "1"])
            return (response, Data())
        }

        let service = LyricsTranslationService(
            maxCacheEntries: 5,
            now: { currentDate },
            sleep: { _ in sleepCalls.increment() }
        )

        let firstOutcome = await service.translateLinesOnline(
            ["Привет мир"],
            videoId: "ru1",
            targetLanguage: "en",
            session: session,
            allowOnDeviceFallback: true
        )

        #expect(firstOutcome == .fallbackToOnDevice)
        #expect(requests.count == 2) // initial attempt + 1 backoff retry
        #expect(sleepCalls.count == 1)
        #expect(service.isOnlineRateLimited == true)
        #expect(service.translationError == nil) // suppressed when falling back to on-device

        // Subsequent call during cooldown skips network immediately.
        let secondOutcome = await service.translateLinesOnline(
            ["Другая строка"],
            videoId: "ru2",
            targetLanguage: "en",
            session: session,
            allowOnDeviceFallback: true
        )
        #expect(secondOutcome == .fallbackToOnDevice)
        #expect(requests.count == 2)
    }

    @Test("fetchOnlineTransliterations fetches vocalized Latin in a single POST and caches results")
    func fetchOnlineTransliterationsBatched() async {
        let requests = LockedRequestBox()
        let session = Self.makeMockSession { request in
            requests.append(request)
            let body = Data(
                """
                {
                  "sentences": [
                    {"src_translit": "shalom olam\\nani ohev muzika"}
                  ]
                }
                """.utf8
            )
            let response = try Self.makeHTTPResponse(for: request, statusCode: 200)
            return (response, body)
        }

        let service = LyricsTranslationService(maxCacheEntries: 5, sleep: { _ in })
        let first = await service.fetchOnlineTransliterations(
            for: ["שלום עולם", "אני אוהב מוזיקה", "שלום עולם"],
            session: session
        )
        #expect(requests.count == 1)
        #expect(first["שלום עולם"] == "shalom olam")
        #expect(first["אני אוהב מוזיקה"] == "ani ohev muzika")

        // Second call uses cache without hitting network.
        let second = await service.fetchOnlineTransliterations(
            for: ["שלום עולם"],
            session: session
        )
        #expect(requests.count == 1)
        #expect(second["שלום עולם"] == "shalom olam")
    }

    @Test("Multilingual lyrics are grouped by language/script so every language translates independently")
    func multilingualLyricsGroupAndTranslateAllLanguages() async {
        let lines = [
            "שלום עולם",
            "Привет мир",
            "Hola mundo, me encanta la música",
            "אני אוהב מוזיקה",
        ]
        let groups = LyricsTranslationService.groupLinesByLanguage(lines)
        #expect(groups.count == 3)
        // Hebrew lines stay grouped together with their original indices [0, 3]
        #expect(groups.contains { $0.map(\.index) == [0, 3] })
        // Cyrillic line in its own group [1]
        #expect(groups.contains { $0.map(\.index) == [1] })
        // Spanish line in its own group [2]
        #expect(groups.contains { $0.map(\.index) == [2] })

        let requests = LockedRequestBox()
        let session = Self.makeMockSession { request in
            requests.append(request)
            let bodyText = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let responseJSON = if bodyText.contains("%D7%A9%D7%9C%D7%95%D7%9D") {
                #"{"sentences":[{"trans":"Hello world\n"},{"trans":"I love music"}]}"#
            } else if bodyText.contains("%D0%9F%D1%80%D0%B8%D0%B2%D0%B5%D1%82") {
                #"{"sentences":[{"trans":"Hi world"}]}"#
            } else {
                #"{"sentences":[{"trans":"Hello world, I love music"}]}"#
            }
            let response = try Self.makeHTTPResponse(for: request, statusCode: 200)
            return (response, Data(responseJSON.utf8))
        }

        let service = LyricsTranslationService(maxCacheEntries: 5, sleep: { _ in })
        let outcome = await service.translateLinesOnline(
            lines,
            videoId: "multi1",
            targetLanguage: "en",
            session: session
        )

        #expect(outcome == .succeeded)
        #expect(requests.count == 3)
        #expect(service.translatedLine(for: "multi1", lineIndex: 0, targetLanguage: "en") == "Hello world")
        #expect(service.translatedLine(for: "multi1", lineIndex: 1, targetLanguage: "en") == "Hi world")
        #expect(service.translatedLine(for: "multi1", lineIndex: 2, targetLanguage: "en") == "Hello world, I love music")
        #expect(service.translatedLine(for: "multi1", lineIndex: 3, targetLanguage: "en") == "I love music")
    }

    private static func makeHTTPResponse(
        for request: URLRequest,
        statusCode: Int,
        headers: [String: String]? = nil
    ) throws -> HTTPURLResponse {
        guard let url = request.url ?? URL(string: "https://translate.googleapis.com"),
              let response = HTTPURLResponse(
                  url: url,
                  statusCode: statusCode,
                  httpVersion: nil,
                  headerFields: headers
              )
        else {
            throw URLError(.badServerResponse)
        }
        return response
    }

    private static func makeMockSession(
        handler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    ) -> URLSession {
        let token = UUID().uuidString
        TranslationMockURLProtocol.register(token: token, handler: handler)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TranslationMockURLProtocol.self]
        config.httpAdditionalHeaders = ["X-Test-Token": token]
        return URLSession(configuration: config)
    }
}

// MARK: - LockedRequestBox

private final class LockedRequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []

    var count: Int {
        self.lock.withLock { self.requests.count }
    }

    var first: URLRequest? {
        self.lock.withLock { self.requests.first }
    }

    func append(_ request: URLRequest) {
        self.lock.withLock { self.requests.append(request) }
    }
}

// MARK: - TranslationMockURLProtocol

private final class TranslationMockURLProtocol: URLProtocol {
    private final class HandlerStore: @unchecked Sendable {
        private let lock = NSLock()
        private var handlers: [String: @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)] = [:]

        func set(_ handler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data), for token: String) {
            self.lock.withLock { self.handlers[token] = handler }
        }

        func get(for token: String) -> (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))? {
            self.lock.withLock { self.handlers[token] }
        }
    }

    private static let store = HandlerStore()

    static func register(
        token: String,
        handler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    ) {
        self.store.set(handler, for: token)
    }

    override static func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: "X-Test-Token") != nil
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let token = self.request.value(forHTTPHeaderField: "X-Test-Token"),
              let handler = Self.store.get(for: token)
        else {
            self.client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let (response, data) = try handler(self.request)
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: data)
            self.client?.urlProtocolDidFinishLoading(self)
        } catch {
            self.client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
