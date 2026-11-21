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
        #expect(networkCounter.count == 0)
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
}
