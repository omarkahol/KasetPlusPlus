import Foundation

// MARK: - PlaylistMembershipSnapshot

private struct PlaylistMembershipSnapshot {
    let id: String
    let title: String
    let artworkPath: String?
    let videoIds: Set<String>
    let isComplete: Bool
}

// MARK: - DownloadManager + PlaylistMembership

extension DownloadManager {
    /// Adds a playlist membership to an already-downloaded song. Returns `true` if the song is already downloaded.
    @discardableResult
    func addPlaylistMembership(videoId: String, playlistId: String, playlistTitle: String) -> Bool {
        self.addPlaylistMembership(
            videoId: videoId,
            playlistId: playlistId,
            playlistTitle: playlistTitle,
            artworkPath: nil
        )
    }

    /// Adds a playlist membership (and optional cover artwork path) to an already-downloaded song.
    /// Returns `true` if the song is already downloaded.
    @discardableResult
    func addPlaylistMembership(
        videoId: String,
        playlistId: String,
        playlistTitle: String,
        artworkPath: String?
    ) -> Bool {
        let canonicalId = DownloadedSong.canonicalPlaylistId(playlistId)
        guard self.isDownloaded(videoId: videoId),
              let index = self.downloadedSongs.firstIndex(where: { $0.videoId == videoId })
        else { return false }

        let resolvedArtwork = artworkPath ?? self.existingPlaylistArtworkPath(for: canonicalId)
        if self.downloadedSongs[index].addPlaylistMembership(
            id: canonicalId,
            title: playlistTitle,
            artworkPath: resolvedArtwork
        ) {
            self.saveIndex()
        }
        return true
    }

    /// Removes a specific playlist membership from a downloaded song (e.g. when removed from a playlist).
    func removePlaylistMembership(videoId: String, playlistId: String) {
        let canonicalId = DownloadedSong.canonicalPlaylistId(playlistId)
        guard !canonicalId.isEmpty,
              let index = self.downloadedSongs.firstIndex(where: { $0.videoId == videoId })
        else { return }

        if self.downloadedSongs[index].removePlaylistMembership(id: canonicalId) {
            self.saveIndex()
        }
    }

    /// Reconciles downloaded songs' playlist memberships against the latest tracks in a playlist.
    /// - Parameters:
    ///   - playlistId: The playlist identifier.
    ///   - playlistTitle: Current display title of the playlist.
    ///   - artworkPath: Optional cached local playlist cover artwork path.
    ///   - currentTrackVideoIds: Video IDs currently present in the playlist.
    ///   - isComplete: Pass `true` when all pages of the playlist have been loaded so removals are also pruned.
    func reconcilePlaylistMembership(
        playlistId: String,
        playlistTitle: String,
        artworkPath: String? = nil,
        currentTrackVideoIds: Set<String>,
        isComplete: Bool
    ) {
        var updatedSongs = self.downloadedSongs
        let snapshot = PlaylistMembershipSnapshot(
            id: playlistId,
            title: playlistTitle,
            artworkPath: artworkPath,
            videoIds: currentTrackVideoIds,
            isComplete: isComplete
        )
        let didMutate = Self.applyPlaylistReconciliation(to: &updatedSongs, snapshot: snapshot)
        if didMutate {
            self.downloadedSongs = updatedSongs
            self.saveIndex()
        }
    }

    private static func applyPlaylistReconciliation(
        to songs: inout [DownloadedSong],
        snapshot: PlaylistMembershipSnapshot
    ) -> Bool {
        guard !snapshot.id.isEmpty else { return false }
        let canonicalId = DownloadedSong.canonicalPlaylistId(snapshot.id)
        var didMutate = false

        for index in songs.indices {
            guard songs[index].mediaType == .audio else { continue }
            let videoId = songs[index].videoId
            if snapshot.videoIds.contains(videoId) {
                if songs[index].addPlaylistMembership(
                    id: canonicalId,
                    title: snapshot.title,
                    artworkPath: snapshot.artworkPath
                ) {
                    didMutate = true
                }
            } else if snapshot.isComplete, songs[index].removePlaylistMembership(id: canonicalId) {
                didMutate = true
            }
        }
        return didMutate
    }

    /// Syncs a single downloaded playlist's title, cover thumbnail, and track memberships.
    func syncPlaylist(id playlistId: String, using client: any YTMusicClientProtocol) async {
        let canonicalId = DownloadedSong.canonicalPlaylistId(playlistId)
        guard !canonicalId.isEmpty, !self.isSyncingPlaylists else { return }

        self.isSyncingPlaylists = true
        defer { self.isSyncingPlaylists = false }

        do {
            let snapshot = try await self.fetchPlaylistSnapshot(
                playlistId: canonicalId,
                fallbackTitle: nil,
                fallbackThumbnailURL: nil,
                using: client
            )
            var updatedSongs = self.downloadedSongs
            if Self.applyPlaylistReconciliation(to: &updatedSongs, snapshot: snapshot) {
                self.downloadedSongs = updatedSongs
                self.saveIndex()
            }
        } catch {
            self.logger.debug("Failed to sync playlist \(canonicalId): \(error.localizedDescription)")
        }
    }

    /// Syncs playlist memberships, titles, and cover thumbnails for all downloaded audio tracks.
    func syncPlaylistMemberships(using client: any YTMusicClientProtocol) async {
        let hasAudioDownloads = self.downloadedSongs.contains { $0.mediaType == .audio }
        guard hasAudioDownloads, !self.isSyncingPlaylists else { return }

        self.isSyncingPlaylists = true
        defer { self.isSyncingPlaylists = false }

        do {
            let library = try await client.getLibraryContent()
            var snapshots: [PlaylistMembershipSnapshot] = []
            var syncedCanonicalIds: Set<String> = []

            for playlist in library.playlists {
                guard !Task.isCancelled else { return }
                do {
                    let snapshot = try await self.fetchPlaylistSnapshot(
                        playlistId: playlist.id,
                        fallbackTitle: playlist.title,
                        fallbackThumbnailURL: playlist.thumbnailURL,
                        using: client
                    )
                    snapshots.append(snapshot)
                    syncedCanonicalIds.insert(snapshot.id)
                } catch {
                    self.logger.debug("Skipping playlist \(playlist.id) during membership sync: \(error.localizedDescription)")
                }
            }

            // Also sync any downloaded playlists not present in library.playlists (e.g., unpinned/public playlists).
            let extraPlaylistIds = Set(
                self.downloadedSongs.flatMap { song in
                    song.playlists.map { DownloadedSong.canonicalPlaylistId($0.id) }
                }
            )
            .subtracting(syncedCanonicalIds)
            .filter { !$0.isEmpty }

            for extraId in extraPlaylistIds {
                guard !Task.isCancelled else { return }
                do {
                    let snapshot = try await self.fetchPlaylistSnapshot(
                        playlistId: extraId,
                        fallbackTitle: nil,
                        fallbackThumbnailURL: nil,
                        using: client
                    )
                    snapshots.append(snapshot)
                } catch {
                    self.logger.debug("Skipping extra playlist \(extraId) during membership sync: \(error.localizedDescription)")
                }
            }

            var updatedSongs = self.downloadedSongs
            var didMutate = false
            for snapshot in snapshots where Self.applyPlaylistReconciliation(to: &updatedSongs, snapshot: snapshot) {
                didMutate = true
            }
            if didMutate {
                self.downloadedSongs = updatedSongs
                self.saveIndex()
            }
        } catch {
            self.logger.debug("Failed to fetch library playlists for membership sync: \(error.localizedDescription)")
        }
    }

    private func fetchPlaylistSnapshot(
        playlistId: String,
        fallbackTitle: String?,
        fallbackThumbnailURL: URL?,
        using client: any YTMusicClientProtocol
    ) async throws -> PlaylistMembershipSnapshot {
        let response = try await client.getPlaylist(id: playlistId)
        let detail = response.detail
        var allTracks = detail.tracks
        var continuationToken = response.continuationToken
        while let token = continuationToken, !Task.isCancelled {
            let page = try await client.getPlaylistContinuation(token: token)
            allTracks.append(contentsOf: page.tracks)
            continuationToken = page.continuationToken
        }

        let canonicalId = DownloadedSong.canonicalPlaylistId(detail.id.isEmpty ? playlistId : detail.id)
        let trimmedDetailTitle = detail.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle: String = if !trimmedDetailTitle.isEmpty, trimmedDetailTitle != "Unknown Playlist" {
            trimmedDetailTitle
        } else if let fallbackTitle, !fallbackTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fallbackTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            detail.title
        }

        let resolvedThumbnailURL = detail.thumbnailURL ?? fallbackThumbnailURL
        let cachedArtworkPath = await self.cachePlaylistArtwork(
            playlistId: canonicalId,
            thumbnailURL: resolvedThumbnailURL,
            forceRefresh: true
        )

        // Backfill missing artwork and lyrics for already-downloaded tracks in this playlist
        let downloadedIds = Set(self.downloadedSongs.map(\.videoId))
        for track in allTracks where downloadedIds.contains(track.videoId) {
            self.backfillMetadataIfNeeded(for: track)
        }

        return PlaylistMembershipSnapshot(
            id: canonicalId,
            title: resolvedTitle,
            artworkPath: cachedArtworkPath,
            videoIds: Set(allTracks.map(\.videoId)),
            isComplete: continuationToken == nil
        )
    }
}
