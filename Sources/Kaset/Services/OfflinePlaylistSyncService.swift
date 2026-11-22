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
        self.syncedPlaylists.contains { $0.playlistId == playlistId }
    }

    /// Enables "Keep Downloaded" for a playlist and immediately syncs its current tracks if online.
    func enableKeepDownloaded(playlistId: String, title: String, songs: [Song]) {
        if let index = self.syncedPlaylists.firstIndex(where: { $0.playlistId == playlistId }) {
            self.syncedPlaylists[index].title = title
        } else {
            self.syncedPlaylists.append(
                SyncedOfflinePlaylist(
                    playlistId: playlistId,
                    title: title,
                    lastSyncedAt: nil,
                    trackCount: songs.count
                )
            )
        }
        self.save()
        self.syncPlaylist(playlistId: playlistId, title: title, currentSongs: songs)
    }

    /// Disables "Keep Downloaded" for a playlist, optionally removing its downloaded tracks.
    func disableKeepDownloaded(playlistId: String, removeDownloads: Bool = false) {
        self.syncedPlaylists.removeAll { $0.playlistId == playlistId }
        self.save()

        if removeDownloads {
            let matchingSongs = self.downloadManager.downloadedSongs.filter { $0.playlistId == playlistId }
            for song in matchingSongs {
                self.downloadManager.removeDownload(videoId: song.videoId)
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
        currentSongs: [Song],
        allowEmptyPrune: Bool = false
    ) -> (added: Int, pruned: Int) {
        guard self.isOnline(), self.isPlaylistKeptDownloaded(playlistId) else {
            return (0, 0)
        }

        let currentVideoIds = Set(currentSongs.map(\.videoId))
        var addedCount = 0

        for song in currentSongs where !self.downloadManager.isDownloaded(videoId: song.videoId) {
            self.downloadManager.download(
                song: song,
                mediaType: .audio,
                playlistId: playlistId,
                playlistTitle: title
            )
            addedCount += 1
        }

        var prunedCount = 0
        if !currentSongs.isEmpty || allowEmptyPrune {
            let staleSongs = self.downloadManager.downloadedSongs.filter {
                $0.playlistId == playlistId && !currentVideoIds.contains($0.videoId)
            }
            for stale in staleSongs {
                self.downloadManager.removeDownload(videoId: stale.videoId)
                prunedCount += 1
            }
        }

        if let index = self.syncedPlaylists.firstIndex(where: { $0.playlistId == playlistId }) {
            self.syncedPlaylists[index].title = title
            self.syncedPlaylists[index].lastSyncedAt = self.now()
            self.syncedPlaylists[index].trackCount = currentSongs.count
            self.save()
        }

        self.logger.info("Synced offline playlist \(playlistId): added=\(addedCount), pruned=\(prunedCount)")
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
            self.syncedPlaylists = try JSONDecoder().decode([SyncedOfflinePlaylist].self, from: data)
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
