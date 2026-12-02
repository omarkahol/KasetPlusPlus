import Foundation

// MARK: - PlaylistMembershipSnapshot

private struct PlaylistMembershipSnapshot {
    let id: String
    let title: String
    let videoIds: Set<String>
    let isComplete: Bool
}

// MARK: - DownloadManager + PlaylistMembership

extension DownloadManager {
    /// Adds a playlist membership to an already-downloaded song. Returns `true` if the song is already downloaded.
    @discardableResult
    func addPlaylistMembership(videoId: String, playlistId: String, playlistTitle: String) -> Bool {
        guard self.isDownloaded(videoId: videoId),
              let index = self.downloadedSongs.firstIndex(where: { $0.videoId == videoId })
        else { return false }

        if self.downloadedSongs[index].addPlaylistMembership(id: playlistId, title: playlistTitle) {
            self.saveIndex()
        }
        return true
    }

    /// Removes a specific playlist membership from a downloaded song (e.g. when removed from a playlist).
    func removePlaylistMembership(videoId: String, playlistId: String) {
        guard !playlistId.isEmpty,
              let index = self.downloadedSongs.firstIndex(where: { $0.videoId == videoId })
        else { return }

        if self.downloadedSongs[index].removePlaylistMembership(id: playlistId) {
            self.saveIndex()
        }
    }

    /// Reconciles downloaded songs' playlist memberships against the latest tracks in a playlist.
    /// - Parameters:
    ///   - playlistId: The playlist identifier.
    ///   - playlistTitle: Current display title of the playlist.
    ///   - currentTrackVideoIds: Video IDs currently present in the playlist.
    ///   - isComplete: Pass `true` when all pages of the playlist have been loaded so removals are also pruned.
    func reconcilePlaylistMembership(
        playlistId: String,
        playlistTitle: String,
        currentTrackVideoIds: Set<String>,
        isComplete: Bool
    ) {
        var updatedSongs = self.downloadedSongs
        let didMutate = Self.applyPlaylistReconciliation(
            to: &updatedSongs,
            playlistId: playlistId,
            playlistTitle: playlistTitle,
            currentTrackVideoIds: currentTrackVideoIds,
            isComplete: isComplete
        )
        if didMutate {
            self.downloadedSongs = updatedSongs
            self.saveIndex()
        }
    }

    private static func applyPlaylistReconciliation(
        to songs: inout [DownloadedSong],
        playlistId: String,
        playlistTitle: String,
        currentTrackVideoIds: Set<String>,
        isComplete: Bool
    ) -> Bool {
        guard !playlistId.isEmpty else { return false }
        var didMutate = false

        for index in songs.indices {
            guard songs[index].mediaType == .audio else { continue }
            let videoId = songs[index].videoId
            if currentTrackVideoIds.contains(videoId) {
                if songs[index].addPlaylistMembership(id: playlistId, title: playlistTitle) {
                    didMutate = true
                }
            } else if isComplete, songs[index].removePlaylistMembership(id: playlistId) {
                didMutate = true
            }
        }
        return didMutate
    }

    /// Syncs playlist memberships for all downloaded audio tracks against the user's library playlists.
    func syncPlaylistMemberships(using client: any YTMusicClientProtocol) async {
        let hasAudioDownloads = self.downloadedSongs.contains { $0.mediaType == .audio }
        guard hasAudioDownloads, !self.isSyncingPlaylists else { return }

        self.isSyncingPlaylists = true
        defer { self.isSyncingPlaylists = false }

        do {
            let library = try await client.getLibraryContent()
            var snapshots: [PlaylistMembershipSnapshot] = []
            for playlist in library.playlists {
                guard !Task.isCancelled else { return }
                do {
                    let response = try await client.getPlaylist(id: playlist.id)
                    let detail = response.detail
                    var allTracks = detail.tracks
                    var continuationToken = response.continuationToken
                    while let token = continuationToken, !Task.isCancelled {
                        let page = try await client.getPlaylistContinuation(token: token)
                        allTracks.append(contentsOf: page.tracks)
                        continuationToken = page.continuationToken
                    }
                    let trimmedDetailTitle = detail.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    let resolvedTitle = (!trimmedDetailTitle.isEmpty && trimmedDetailTitle != "Unknown Playlist")
                        ? trimmedDetailTitle
                        : playlist.title
                    snapshots.append(PlaylistMembershipSnapshot(
                        id: detail.id,
                        title: resolvedTitle,
                        videoIds: Set(allTracks.map(\.videoId)),
                        isComplete: continuationToken == nil
                    ))
                } catch {
                    self.logger.debug("Skipping playlist \(playlist.id) during membership sync: \(error.localizedDescription)")
                }
            }

            var updatedSongs = self.downloadedSongs
            var didMutate = false
            for snapshot in snapshots where Self.applyPlaylistReconciliation(
                to: &updatedSongs,
                playlistId: snapshot.id,
                playlistTitle: snapshot.title,
                currentTrackVideoIds: snapshot.videoIds,
                isComplete: snapshot.isComplete
            ) {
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
}
