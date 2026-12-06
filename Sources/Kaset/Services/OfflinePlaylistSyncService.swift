import Foundation
import Observation

// MARK: - SyncedOfflinePlaylist

/// Represents a playlist marked "Keep Downloaded" for automatic offline syncing.
struct SyncedOfflinePlaylist: Codable, Equatable, Identifiable, Sendable {
    let playlistId: String
    var title: String
    var lastSyncedAt: Date?
    var trackCount: Int

    var id: String {
        self.playlistId
    }
}

// MARK: - OfflinePlaylistDownloadManaging

/// Abstraction over `DownloadManager` used by `OfflinePlaylistSyncService` for testability.
@MainActor
protocol OfflinePlaylistDownloadManaging: AnyObject {
    var downloadedSongs: [DownloadedSong] { get }
    func isDownloaded(videoId: String) -> Bool
    func download(song: Song, mediaType: MediaType, playlistId: String?, playlistTitle: String?)
    func removeDownload(videoId: String)
    @discardableResult
    func addPlaylistMembership(videoId: String, playlistId: String, playlistTitle: String) -> Bool
    func removePlaylistMembership(videoId: String, playlistId: String)
    func backfillMetadataIfNeeded(for song: Song)
    @discardableResult
    func cachePlaylistArtwork(playlistId: String, thumbnailURL: URL?, forceRefresh: Bool) async -> String?
}

// MARK: - DownloadManager + OfflinePlaylistDownloadManaging

extension DownloadManager: OfflinePlaylistDownloadManaging {}

// MARK: - OfflinePlaylistSyncService

/// Tracks playlists marked "Keep Downloaded" and auto-downloads new tracks / prunes removed ones when online.
@MainActor
@Observable
final class OfflinePlaylistSyncService {
    static let shared = OfflinePlaylistSyncService()

    /// Playlists currently marked "Keep Downloaded".
    private(set) var syncedPlaylists: [SyncedOfflinePlaylist] = []

    /// Whether a full sync pass is currently running.
    private(set) var isSyncing = false

    private let storageURL: URL
    private let downloadManager: any OfflinePlaylistDownloadManaging
    private let isOnline: @MainActor () -> Bool
    private let now: () -> Date
    private let logger = DiagnosticsLogger.download

    private static var defaultStorageURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return appSupport
            .appendingPathComponent("Kaset", isDirectory: true)
            .appendingPathComponent("offline-synced-playlists.json")
    }

    init(
        storageURL: URL? = nil,
        downloadManager: any OfflinePlaylistDownloadManaging = DownloadManager.shared,
        isOnline: @escaping @MainActor () -> Bool = { NetworkMonitor.shared.isConnected },
        now: @escaping () -> Date = Date.init
    ) {
        self.storageURL = storageURL ?? Self.defaultStorageURL
        self.downloadManager = downloadManager
        self.isOnline = isOnline
        self.now = now
        self.load()
    }

    /// Returns true if the given playlist is marked "Keep Downloaded".
    func isPlaylistKeptDownloaded(_ playlistId: String) -> Bool {
        let canonicalId = DownloadedSong.canonicalPlaylistId(playlistId)
        return self.syncedPlaylists.contains {
            DownloadedSong.canonicalPlaylistId($0.playlistId) == canonicalId
        }
    }

    /// Enables "Keep Downloaded" for a playlist and immediately syncs its current tracks if online.
    func enableKeepDownloaded(
        playlistId: String,
        title: String,
        thumbnailURL: URL? = nil,
        songs: [Song]
    ) {
        let canonicalId = DownloadedSong.canonicalPlaylistId(playlistId)
        if let index = self.syncedPlaylists.firstIndex(where: {
            DownloadedSong.canonicalPlaylistId($0.playlistId) == canonicalId
        }) {
            let existing = self.syncedPlaylists[index]
            self.syncedPlaylists[index] = SyncedOfflinePlaylist(
                playlistId: canonicalId,
                title: title,
                lastSyncedAt: existing.lastSyncedAt,
                trackCount: existing.trackCount
            )
        } else {
            self.syncedPlaylists.append(
                SyncedOfflinePlaylist(
                    playlistId: canonicalId,
                    title: title,
                    lastSyncedAt: nil,
                    trackCount: songs.count
                )
            )
        }
        self.save()
        self.syncPlaylist(
            playlistId: canonicalId,
            title: title,
            thumbnailURL: thumbnailURL,
            currentSongs: songs
        )
    }

    /// Disables "Keep Downloaded" for a playlist, optionally removing its downloaded tracks.
    func disableKeepDownloaded(playlistId: String, removeDownloads: Bool = false) {
        let canonicalId = DownloadedSong.canonicalPlaylistId(playlistId)
        self.syncedPlaylists.removeAll {
            DownloadedSong.canonicalPlaylistId($0.playlistId) == canonicalId
        }
        self.save()

        if removeDownloads {
            let matchingSongs = self.downloadManager.downloadedSongs.filter {
                $0.belongsToPlaylist(id: canonicalId)
            }
            for song in matchingSongs {
                let remainingOtherPlaylists = song.playlists.contains {
                    DownloadedSong.canonicalPlaylistId($0.id) != canonicalId
                }
                if remainingOtherPlaylists {
                    self.downloadManager.removePlaylistMembership(videoId: song.videoId, playlistId: canonicalId)
                } else {
                    self.downloadManager.removeDownload(videoId: song.videoId)
                }
            }
        }
    }

    /// Toggles "Keep Downloaded" for a playlist.
    func toggleKeepDownloaded(playlistId: String, title: String, songs: [Song]) {
        if self.isPlaylistKeptDownloaded(playlistId) {
            self.disableKeepDownloaded(playlistId: playlistId, removeDownloads: false)
        } else {
            self.enableKeepDownloaded(playlistId: playlistId, title: title, songs: songs)
        }
    }

    /// Reconciles a tracked playlist against its latest online track list:
    /// - Enqueues tracks not yet downloaded.
    /// - Prunes downloaded tracks tagged with `playlistId` that were removed from the playlist.
    @discardableResult
    func syncPlaylist(
        playlistId: String,
        title: String,
        thumbnailURL: URL? = nil,
        currentSongs: [Song],
        allowEmptyPrune: Bool = false
    ) -> (added: Int, pruned: Int) {
        let canonicalId = DownloadedSong.canonicalPlaylistId(playlistId)
        guard self.isOnline(), self.isPlaylistKeptDownloaded(canonicalId) else {
            return (0, 0)
        }

        let currentVideoIds = Set(currentSongs.map(\.videoId))
        var addedCount = 0

        for song in currentSongs {
            if self.downloadManager.isDownloaded(videoId: song.videoId) {
                self.downloadManager.addPlaylistMembership(
                    videoId: song.videoId,
                    playlistId: canonicalId,
                    playlistTitle: title
                )
                self.downloadManager.backfillMetadataIfNeeded(for: song)
            } else {
                self.downloadManager.download(
                    song: song,
                    mediaType: .audio,
                    playlistId: canonicalId,
                    playlistTitle: title
                )
                addedCount += 1
            }
        }

        var prunedCount = 0
        if !currentSongs.isEmpty || allowEmptyPrune {
            let staleSongs = self.downloadManager.downloadedSongs.filter {
                $0.belongsToPlaylist(id: canonicalId) && !currentVideoIds.contains($0.videoId)
            }
            for stale in staleSongs {
                let hasOtherPlaylists = stale.playlists.contains {
                    DownloadedSong.canonicalPlaylistId($0.id) != canonicalId
                }
                if hasOtherPlaylists {
                    self.downloadManager.removePlaylistMembership(videoId: stale.videoId, playlistId: canonicalId)
                } else {
                    self.downloadManager.removeDownload(videoId: stale.videoId)
                }
                prunedCount += 1
            }
        }

        if let index = self.syncedPlaylists.firstIndex(where: {
            DownloadedSong.canonicalPlaylistId($0.playlistId) == canonicalId
        }) {
            self.syncedPlaylists[index].title = title
            self.syncedPlaylists[index].lastSyncedAt = self.now()
            self.syncedPlaylists[index].trackCount = currentSongs.count
            self.save()
        }

        self.logger.info("Synced offline playlist \(canonicalId): added=\(addedCount), pruned=\(prunedCount)")
        if let thumbnailURL {
            Task { @MainActor [weak self] in
                _ = await self?.downloadManager.cachePlaylistArtwork(
                    playlistId: canonicalId,
                    thumbnailURL: thumbnailURL,
                    forceRefresh: true
                )
            }
        }
        return (addedCount, prunedCount)
    }

    /// Syncs all playlists marked "Keep Downloaded" using the provided track fetcher when online.
    func syncAll(
        fetchPlaylistTracks: (String) async throws -> (title: String, songs: [Song])
    ) async {
        guard self.isOnline(), !self.isSyncing, !self.syncedPlaylists.isEmpty else {
            return
        }

        self.isSyncing = true
        defer { self.isSyncing = false }

        let tracked = self.syncedPlaylists
        for playlist in tracked {
            do {
                let result = try await fetchPlaylistTracks(playlist.playlistId)
                self.syncPlaylist(
                    playlistId: playlist.playlistId,
                    title: result.title,
                    currentSongs: result.songs
                )
            } catch {
                self.logger.error("Failed to sync offline playlist \(playlist.playlistId): \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Persistence

    private func load() {
        guard FileManager.default.fileExists(atPath: self.storageURL.path) else { return }
        do {
            let data = try Data(contentsOf: self.storageURL)
            let decoded = try JSONDecoder().decode([SyncedOfflinePlaylist].self, from: data)
            var deduped: [SyncedOfflinePlaylist] = []
            var didMutate = false
            for entry in decoded {
                let canonicalId = DownloadedSong.canonicalPlaylistId(entry.playlistId)
                if canonicalId != entry.playlistId {
                    didMutate = true
                }
                if let idx = deduped.firstIndex(where: { $0.playlistId == canonicalId }) {
                    didMutate = true
                    let existing = deduped[idx]
                    let newerDate: Date? = switch (existing.lastSyncedAt, entry.lastSyncedAt) {
                    case let (lhs?, rhs?): max(lhs, rhs)
                    case let (lhs?, nil): lhs
                    case let (nil, rhs?): rhs
                    case (nil, nil): nil
                    }
                    deduped[idx] = SyncedOfflinePlaylist(
                        playlistId: canonicalId,
                        title: entry.title.isEmpty ? existing.title : entry.title,
                        lastSyncedAt: newerDate,
                        trackCount: max(existing.trackCount, entry.trackCount)
                    )
                } else {
                    deduped.append(SyncedOfflinePlaylist(
                        playlistId: canonicalId,
                        title: entry.title,
                        lastSyncedAt: entry.lastSyncedAt,
                        trackCount: entry.trackCount
                    ))
                }
            }
            self.syncedPlaylists = deduped
            if didMutate {
                self.save()
            }
        } catch {
            self.logger.error("Failed to load offline synced playlists: \(error.localizedDescription)")
            self.syncedPlaylists = []
        }
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(
                at: self.storageURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(self.syncedPlaylists)
            try data.write(to: self.storageURL, options: .atomic)
        } catch {
            self.logger.error("Failed to save offline synced playlists: \(error.localizedDescription)")
        }
    }
}
