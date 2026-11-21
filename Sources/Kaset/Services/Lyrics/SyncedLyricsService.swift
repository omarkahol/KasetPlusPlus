import Foundation
import Observation

// MARK: - LyricsOfflineCacheProviding

/// Abstraction over offline `.lrc` sidecar storage for `SyncedLyricsService`.
@MainActor
protocol LyricsOfflineCacheProviding: AnyObject {
    func cachedLyrics(for videoId: String) -> LyricResult?
    func isDownloaded(videoId: String) -> Bool
    func saveLyrics(_ lyrics: LyricResult, for videoId: String)
}

// MARK: - DownloadManager + LyricsOfflineCacheProviding

extension DownloadManager: LyricsOfflineCacheProviding {}

// MARK: - SyncedLyricsService

@MainActor
@Observable
final class SyncedLyricsService {
    private struct CacheEntry {
        let result: LyricResult
        let insertedAt: Date
        var lastAccessedSequence: UInt64
    }

    private struct ResolvedLyrics {
        let result: LyricResult
        let activeProvider: String?
    }

    private struct ProviderResult {
        let provider: String
        let providerIndex: Int
        let result: LyricResult
    }

    /// Current lyrics result.
    var currentLyrics: LyricResult = .unavailable

    /// Which provider supplied the current lyrics.
    var activeProvider: String?

    /// Loading state.
    var isLoading = false

    /// All registered providers, ordered by priority.
    private let providers: [LyricsProvider]

    /// Romanization service for transliterating non-Latin lyrics.
    private let romanizationService = RomanizationService()

    /// In-memory LRU + TTL cache keyed by videoId.
    private var cache: [String: CacheEntry] = [:]
    private var cacheAccessSequence: UInt64 = 0
    private let maxCacheSize: Int
    private let cacheTTL: TimeInterval
    private let now: () -> Date

    /// Number of entries currently in the in-memory cache (for diagnostics and tests).
    var cacheCount: Int {
        self.pruneExpiredCacheEntries()
        return self.cache.count
    }

    /// Base synced lyrics before romanization is applied for display.
    private var currentBaseSyncedLyrics: SyncedLyrics?

    /// Monotonic identifier used to ignore stale in-flight searches.
    private var fetchGeneration = 0

    /// Plain-text providers queried only after YouTube Music returns no lyrics (e.g. Lyrics.ovh).
    private let plainFallbackProviders: [LyricsProvider]

    /// Whether to read/write `.lrc` sidecar files for downloaded tracks.
    private let usesOfflineSidecarCache: Bool

    /// Offline sidecar cache provider (defaults to `DownloadManager.shared`).
    private let downloadManager: any LyricsOfflineCacheProviding

    init(
        providers: [LyricsProvider] = [LRCLibProvider()],
        plainFallbackProviders: [LyricsProvider] = [],
        usesOfflineSidecarCache: Bool = false,
        downloadManager: any LyricsOfflineCacheProviding = DownloadManager.shared,
        maxCacheSize: Int = 100,
        cacheTTL: TimeInterval = 3600,
        now: @escaping () -> Date = Date.init
    ) {
        self.providers = providers
        self.plainFallbackProviders = plainFallbackProviders
        self.usesOfflineSidecarCache = usesOfflineSidecarCache
        self.downloadManager = downloadManager
        self.maxCacheSize = max(0, maxCacheSize)
        self.cacheTTL = max(0, cacheTTL)
        self.now = now
        self.observeRomanizationSetting()
    }

    func fetchLyrics(for info: LyricsSearchInfo) async {
        self.fetchGeneration += 1
        let requestID = self.fetchGeneration

        // Offline sidecar first: zero-latency, works without network.
        if self.usesOfflineSidecarCache,
           self.cachedResult(for: info.videoId) == nil,
           let sidecar = self.downloadManager.cachedLyrics(for: info.videoId)
        {
            self.storeInCache(sidecar, for: info.videoId)
        }

        let cached = self.cachedResult(for: info.videoId)

        if let cached, case .synced = cached {
            self.applyResolvedLyrics(
                .init(
                    result: cached,
                    activeProvider: Self.cachedProviderName(for: cached)
                ),
                requestID: requestID
            )
            return
        }

        if let cached {
            self.currentBaseSyncedLyrics = nil
            self.currentLyrics = cached
            self.activeProvider = Self.cachedProviderName(for: cached)
        }

        self.isLoading = true

        // Don't clear currentLyrics immediately to prevent flicker, but reset state when done
        var allResults: [ProviderResult] = []

        // Fetch concurrently
        await withTaskGroup(of: ProviderResult?.self) { group in
            for (providerIndex, provider) in self.providers.enumerated() {
                group.addTask {
                    let result = await provider.search(info: info)
                    return ProviderResult(
                        provider: provider.name,
                        providerIndex: providerIndex,
                        result: result
                    )
                }
            }

            for await res in group {
                if let res {
                    allResults.append(res)
                }
            }
        }

        var best: ProviderResult?
        for candidate in allResults {
            guard let currentBest = best else {
                best = candidate
                continue
            }

            if self.isBetter(candidate, than: currentBest) {
                best = candidate
            }
        }

        let resolved = self.resolveLyrics(best: best, cached: cached, videoId: info.videoId)
        self.applyResolvedLyrics(resolved, requestID: requestID)
        self.persistSidecarIfNeeded(resolved.result, videoId: info.videoId)
    }

    /// Resolves plain lyrics after synced providers came back empty.
    ///
    /// Uses the YouTube Music result when available; otherwise queries the free
    /// plain-text fallback providers (Lyrics.ovh) with sanitized metadata.
    func resolvePlainFallback(youTubeMusicLyrics: Lyrics?, info: LyricsSearchInfo) async {
        if case .synced = self.currentLyrics {
            return
        }

        if let youTubeMusicLyrics, youTubeMusicLyrics.isAvailable {
            self.fallbackToPlainLyrics(youTubeMusicLyrics, videoId: info.videoId)
            self.persistSidecarIfNeeded(.plain(youTubeMusicLyrics), videoId: info.videoId)
            return
        }

        let requestID = self.fetchGeneration
        for provider in self.plainFallbackProviders {
            let result = await provider.search(info: info)
            guard requestID == self.fetchGeneration else { return }
            if case let .plain(lyrics) = result, lyrics.isAvailable {
                self.fallbackToPlainLyrics(lyrics, videoId: info.videoId)
                self.persistSidecarIfNeeded(result, videoId: info.videoId)
                return
            }
        }

        self.fallbackToPlainLyrics(youTubeMusicLyrics ?? .unavailable, videoId: info.videoId)
    }

    /// Writes a `.lrc` sidecar next to downloaded tracks so lyrics work offline.
    private func persistSidecarIfNeeded(_ result: LyricResult, videoId: String) {
        guard self.usesOfflineSidecarCache,
              self.downloadManager.isDownloaded(videoId: videoId)
        else { return }
        switch result {
        case let .synced(lyrics) where lyrics.source == "Offline Cache":
            return
        case let .plain(lyrics) where lyrics.source == "Offline Cache":
            return
        case .unavailable:
            return
        default:
            self.downloadManager.saveLyrics(result, for: videoId)
        }
    }

    /// Fallback logic
    func fallbackToPlainLyrics(_ lyrics: Lyrics, videoId: String) {
        if case .synced = self.currentLyrics {
            // Already synced, don't overwrite with plain
            return
        }

        self.currentBaseSyncedLyrics = nil

        if lyrics.isAvailable {
            self.currentLyrics = .plain(lyrics)
            self.activeProvider = lyrics.source
            self.storeInCache(.plain(lyrics), for: videoId)
        } else {
            self.currentLyrics = .unavailable
            self.activeProvider = nil
            self.storeInCache(.unavailable, for: videoId)
        }
    }

    private func observeRomanizationSetting() {
        withObservationTracking {
            _ = SettingsManager.shared.romanizationEnabled
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshCurrentRomanization()
                self?.observeRomanizationSetting()
            }
        }
    }

    private func refreshCurrentRomanization() {
        guard let baseLyrics = self.currentBaseSyncedLyrics else { return }
        self.currentLyrics = .synced(self.displayLyrics(from: baseLyrics))
    }

    private func displayLyrics(from synced: SyncedLyrics) -> SyncedLyrics {
        guard self.romanizationService.isEnabled else {
            return synced
        }

        let romanized = self.romanizationService.romanizeAll(synced)
        guard !romanized.isEmpty else {
            return synced
        }

        var updatedLines = synced.lines
        for index in updatedLines.indices {
            updatedLines[index].romanizedText = romanized[updatedLines[index].id]
        }

        return SyncedLyrics(lines: updatedLines, source: synced.source)
    }

    private func resultRank(_ result: LyricResult) -> Int {
        switch result {
        case .synced:
            2
        case .plain:
            1
        case .unavailable:
            0
        }
    }

    private func isBetter(_ candidate: ProviderResult, than currentBest: ProviderResult) -> Bool {
        let candidateRank = self.resultRank(candidate.result)
        let currentRank = self.resultRank(currentBest.result)
        if candidateRank != currentRank {
            return candidateRank > currentRank
        }

        if case .plain = candidate.result,
           case .plain = currentBest.result
        {
            let candidateIsYTMusic = candidate.provider == "YTMusic"
            let currentIsYTMusic = currentBest.provider == "YTMusic"
            if candidateIsYTMusic != currentIsYTMusic {
                return candidateIsYTMusic
            }
        }

        return candidate.providerIndex < currentBest.providerIndex
    }

    private func resolveLyrics(
        best: ProviderResult?,
        cached: LyricResult?,
        videoId: String
    ) -> ResolvedLyrics {
        if let best {
            switch best.result {
            case .synced:
                self.storeInCache(best.result, for: videoId)
                return .init(result: best.result, activeProvider: best.provider)
            case .plain:
                if case let .plain(cachedPlain)? = cached {
                    return .init(result: .plain(cachedPlain), activeProvider: cachedPlain.source)
                }

                self.storeInCache(best.result, for: videoId)
                return .init(result: best.result, activeProvider: best.provider)
            case .unavailable:
                break
            }
        }

        if case let .plain(cachedPlain)? = cached {
            return .init(result: .plain(cachedPlain), activeProvider: cachedPlain.source)
        }

        self.storeInCache(.unavailable, for: videoId)
        return .init(result: .unavailable, activeProvider: nil)
    }

    // MARK: - LRU + TTL Cache

    private func cachedResult(for videoId: String) -> LyricResult? {
        self.pruneExpiredCacheEntries()
        guard var entry = self.cache[videoId] else {
            return nil
        }
        self.cacheAccessSequence &+= 1
        entry.lastAccessedSequence = self.cacheAccessSequence
        self.cache[videoId] = entry
        return entry.result
    }

    private func storeInCache(_ result: LyricResult, for videoId: String) {
        guard self.maxCacheSize > 0 else { return }
        self.pruneExpiredCacheEntries()
        self.cacheAccessSequence &+= 1
        self.cache[videoId] = CacheEntry(
            result: result,
            insertedAt: self.now(),
            lastAccessedSequence: self.cacheAccessSequence
        )
        while self.cache.count > self.maxCacheSize {
            guard let lruKey = self.cache.min(by: { $0.value.lastAccessedSequence < $1.value.lastAccessedSequence })?.key else {
                break
            }
            self.cache.removeValue(forKey: lruKey)
        }
    }

    private func pruneExpiredCacheEntries() {
        let currentNow = self.now()
        self.cache = self.cache.filter { _, entry in
            currentNow.timeIntervalSince(entry.insertedAt) < self.cacheTTL
        }
    }

    private func applyResolvedLyrics(_ resolved: ResolvedLyrics, requestID: Int) {
        guard requestID == self.fetchGeneration else { return }

        if case let .synced(synced) = resolved.result {
            self.currentBaseSyncedLyrics = synced
            self.currentLyrics = .synced(self.displayLyrics(from: synced))
        } else {
            self.currentBaseSyncedLyrics = nil
            self.currentLyrics = resolved.result
        }

        self.activeProvider = resolved.activeProvider
        self.isLoading = false
    }

    private static func cachedProviderName(for result: LyricResult) -> String? {
        switch result {
        case let .synced(lyrics):
            lyrics.source
        case let .plain(lyrics):
            lyrics.source
        case .unavailable:
            nil
        }
    }
}
