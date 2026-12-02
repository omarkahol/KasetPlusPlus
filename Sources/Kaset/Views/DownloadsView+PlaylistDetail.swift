import SwiftUI

// MARK: - DownloadsView + PlaylistDetail

extension DownloadsView {
    func playlistDetailView(for group: DownloadedPlaylistGroup) -> some View {
        // Re-resolve live songs from downloadManager so removals update the detail view immediately.
        let liveSongs = self.liveSongs(for: group)
        let isKeptDownloaded = group.playlistId.map { self.playlistSyncService.isPlaylistKeptDownloaded($0) } ?? false

        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 20) {
                    self.playlistArtwork(for: group, size: 96)

                    VStack(alignment: .leading, spacing: 6) {
                        Text(group.title)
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
                                                    title: group.title,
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
        .navigationTitle(group.title)
    }

    func liveSongs(for group: DownloadedPlaylistGroup) -> [DownloadedSong] {
        if group.isOtherGroup {
            return self.scopedSongs.filter {
                $0.playlists.isEmpty && $0.playlistId == nil && ($0.playlistTitle?.isEmpty ?? true)
            }
        }
        if let playlistId = group.playlistId {
            return self.scopedSongs.filter { song in
                song.playlists.contains(where: { $0.id == playlistId }) || song.playlistId == playlistId
            }
        }
        return self.scopedSongs.filter { song in
            song.playlists.contains(where: { $0.title == group.title }) || song.playlistTitle == group.title
        }
    }

    @ViewBuilder
    func playlistArtwork(for group: DownloadedPlaylistGroup, size: CGFloat) -> some View {
        if let artworkPath = group.primaryArtworkPath {
            let artworkURL = self.downloadManager.downloadsDirectory.appendingPathComponent(artworkPath)
            CachedAsyncImage(url: artworkURL, targetSize: CGSize(width: size, height: size)) { img in
                img.resizable().scaledToFill()
            } placeholder: {
                self.playlistArtworkPlaceholder(isOther: group.isOtherGroup, size: size)
            }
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
