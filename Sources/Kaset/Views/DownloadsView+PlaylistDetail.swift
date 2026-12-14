import SwiftUI

// MARK: - DownloadsView + PlaylistDetail

extension DownloadsView {
    func playlistDetailView(for group: DownloadedPlaylistGroup) -> some View {
        // Re-resolve live songs, title, and cover from downloadManager so removals and syncs update immediately.
        let liveSongs = self.liveSongs(for: group)
        let liveTitle = self.liveTitle(for: group, liveSongs: liveSongs)
        let liveArtworkPath = self.liveArtworkPath(for: group, liveSongs: liveSongs)

        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                self.playlistDetailHeader(
                    for: group,
                    liveSongs: liveSongs,
                    liveTitle: liveTitle,
                    liveArtworkPath: liveArtworkPath
                )

                if liveSongs.isEmpty {
                    Text(String(localized: "No downloaded tracks remaining in this playlist."))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 32)
                } else {
                    ForEach(Array(liveSongs.enumerated()), id: \.element.id) { index, item in
                        self.downloadRow(item, index: index, allItems: liveSongs)
                            .id(item.id)

                        if index < liveSongs.count - 1 {
                            Divider()
                                .padding(.leading, 72)
                        }
                    }
                }
            }
            .padding(.vertical, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(liveTitle)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            PlayerBar()
                .playerBarMusicNavigation(path: self.$navigationPath)
        }
    }

    private func playlistDetailHeader(
        for group: DownloadedPlaylistGroup,
        liveSongs: [DownloadedSong],
        liveTitle: String,
        liveArtworkPath: String?
    ) -> some View {
        let isKeptDownloaded = group.playlistId.map { self.playlistSyncService.isPlaylistKeptDownloaded($0) } ?? false

        return HStack(spacing: 20) {
            self.playlistArtwork(for: group, artworkPath: liveArtworkPath, size: 96)

            VStack(alignment: .leading, spacing: 6) {
                Text(liveTitle)
                    .font(.title.bold())
                    .lineLimit(2)

                let count = liveSongs.count
                Text(String(localized: "\(count) tracks • Available Offline"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    Button {
                        self.playSongs(liveSongs, shuffled: false)
                    } label: {
                        Label(String(localized: "Play All"), systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(liveSongs.isEmpty)

                    Button {
                        self.playSongs(liveSongs, shuffled: true)
                    } label: {
                        Label(String(localized: "Shuffle"), systemImage: "shuffle")
                    }
                    .buttonStyle(.bordered)
                    .disabled(liveSongs.isEmpty)

                    if let playlistId = group.playlistId {
                        Toggle(
                            String(localized: "Keep Downloaded"),
                            isOn: Binding(
                                get: { self.playlistSyncService.isPlaylistKeptDownloaded(playlistId) },
                                set: { enabled in
                                    if enabled {
                                        let songs = liveSongs.map {
                                            $0.toSong(baseDirectory: self.downloadManager.downloadsDirectory)
                                        }
                                        self.playlistSyncService.enableKeepDownloaded(
                                            playlistId: playlistId,
                                            title: liveTitle,
                                            songs: songs
                                        )
                                    } else {
                                        self.playlistSyncService.disableKeepDownloaded(
                                            playlistId: playlistId,
                                            removeDownloads: false
                                        )
                                    }
                                }
                            )
                        )
                        .toggleStyle(.button)
                        .help(String(localized: "Automatically download new tracks and remove deleted ones when online"))

                        if let client = self.playerService.ytMusicClient,
                           NetworkMonitor.shared.isConnected,
                           !SettingsManager.shared.isOfflineModeEnabled
                        {
                            Button {
                                Task {
                                    await self.downloadManager.syncPlaylist(id: playlistId, using: client)
                                }
                            } label: {
                                if self.downloadManager.isSyncingPlaylists {
                                    Label(String(localized: "Syncing…"), systemImage: "arrow.triangle.2.circlepath")
                                } else {
                                    Label(String(localized: "Sync"), systemImage: "arrow.triangle.2.circlepath")
                                }
                            }
                            .buttonStyle(.bordered)
                            .disabled(self.downloadManager.isSyncingPlaylists)
                            .help(String(localized: "Sync playlist title, cover, and tracks"))
                        }
                    }
                }
                .padding(.top, 4)

                if isKeptDownloaded {
                    Text(String(localized: "Auto-sync enabled when online"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 20)
    }

    func liveTitle(for group: DownloadedPlaylistGroup, liveSongs: [DownloadedSong]) -> String {
        guard !group.isOtherGroup, let playlistId = group.playlistId else { return group.title }
        let canonicalId = DownloadedSong.canonicalPlaylistId(playlistId)
        for song in liveSongs {
            if let ref = song.playlists.first(where: { DownloadedSong.canonicalPlaylistId($0.id) == canonicalId }) {
                let trimmed = ref.title.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, trimmed != "Unknown Playlist" {
                    return trimmed
                }
            }
        }
        return group.title
    }

    func liveArtworkPath(for group: DownloadedPlaylistGroup, liveSongs: [DownloadedSong]) -> String? {
        guard !group.isOtherGroup else { return group.primaryArtworkPath }
        if let playlistId = group.playlistId {
            let canonicalId = DownloadedSong.canonicalPlaylistId(playlistId)
            for song in liveSongs {
                if let ref = song.playlists.first(where: { DownloadedSong.canonicalPlaylistId($0.id) == canonicalId }),
                   let artworkPath = ref.artworkPath, !artworkPath.isEmpty
                {
                    return artworkPath
                }
            }
            if let existing = self.downloadManager.existingPlaylistArtworkPath(for: canonicalId) {
                return existing
            }
        }
        return liveSongs.compactMap(\.artworkPath).first ?? group.primaryArtworkPath
    }

    func liveSongs(for group: DownloadedPlaylistGroup) -> [DownloadedSong] {
        if group.isOtherGroup {
            return self.scopedSongs.filter {
                $0.playlists.isEmpty && $0.playlistId == nil && ($0.playlistTitle?.isEmpty ?? true)
            }
        }
        if let playlistId = group.playlistId {
            return self.scopedSongs.filter { $0.belongsToPlaylist(id: playlistId) }
        }
        return self.scopedSongs.filter { song in
            song.playlists.contains(where: { $0.title == group.title }) || song.playlistTitle == group.title
        }
    }

    @ViewBuilder
    func playlistArtwork(
        for group: DownloadedPlaylistGroup,
        artworkPath: String? = nil,
        size: CGFloat
    ) -> some View {
        let resolvedArtworkPath = artworkPath ?? group.primaryArtworkPath
        if let resolvedArtworkPath {
            let artworkURL = self.downloadManager.downloadsDirectory.appendingPathComponent(resolvedArtworkPath)
            let revision = group.playlistId
                .map { DownloadedSong.canonicalPlaylistId($0) }
                .flatMap { self.downloadManager.playlistArtworkRevisions[$0] } ?? 0
            CachedAsyncImage(url: artworkURL, targetSize: CGSize(width: size, height: size)) { img in
                img.resizable().scaledToFill()
            } placeholder: {
                self.playlistArtworkPlaceholder(isOther: group.isOtherGroup, size: size)
            }
            .id("\(artworkURL.path)#\(revision)")
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: 8))
        } else {
            self.playlistArtworkPlaceholder(isOther: group.isOtherGroup, size: size)
        }
    }

    func playlistArtworkPlaceholder(isOther: Bool, size: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.secondary.opacity(0.15))
                .frame(width: size, height: size)
            Image(systemName: isOther ? "music.note" : "music.note.list")
                .font(.system(size: size * 0.4))
                .foregroundStyle(.secondary)
        }
    }

    func playSongs(_ items: [DownloadedSong], shuffled: Bool) {
        let audioItems = items.filter { $0.mediaType == .audio }
        guard !audioItems.isEmpty else { return }
        var songs = audioItems.map { $0.toSong(baseDirectory: self.downloadManager.downloadsDirectory) }
        if shuffled {
            songs.shuffle()
        }
        Task {
            await self.playerService.playQueue(songs, startingAt: 0)
        }
    }
}
