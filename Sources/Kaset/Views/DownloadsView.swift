import SwiftUI

// MARK: - DownloadsScope

enum DownloadsScope: Sendable {
    case music
    case video
}

// MARK: - DownloadedPlaylistGroup

/// A group of downloaded songs belonging to a playlist (or ungrouped single tracks).
struct DownloadedPlaylistGroup: Identifiable, Hashable {
    let id: String
    let playlistId: String?
    let title: String
    let songs: [DownloadedSong]
    let isOtherGroup: Bool

    var totalDuration: TimeInterval {
        self.songs.compactMap(\.duration).reduce(0, +)
    }

    var primaryArtworkPath: String? {
        self.songs.compactMap(\.artworkPath).first
    }
}

// MARK: - DownloadsView

/// Displays locally downloaded songs for 100% offline playback.
struct DownloadsView: View {
    var scope: DownloadsScope = .music
    @State private var downloadManager = DownloadManager.shared
    @State private var playlistSyncService = OfflinePlaylistSyncService.shared
    @Environment(PlayerService.self) private var playerService
    @State private var searchText = ""
    @State private var sortOption: SortOption = .dateAdded
    @State private var viewMode: ViewMode = .songs
    @State private var navigationPath = NavigationPath()
    @State private var playingVideoItem: DownloadedSong?

    enum ViewMode: String, CaseIterable, Identifiable {
        case songs
        case playlists

        var id: String {
            self.rawValue
        }

        var displayName: String {
            switch self {
            case .songs: String(localized: "Songs")
            case .playlists: String(localized: "Playlists")
            }
        }
    }

    enum SortOption: String, CaseIterable, Identifiable {
        case dateAdded
        case title
        case artist

        var id: String {
            self.rawValue
        }

        var displayName: String {
            switch self {
            case .dateAdded: String(localized: "Recently Downloaded")
            case .title: String(localized: "Title")
            case .artist: String(localized: "Artist")
            }
        }
    }

    var body: some View {
        Group {
            if self.scope == .music {
                NavigationStack(path: self.$navigationPath) {
                    self.mainContent
                        .navigationDestination(for: DownloadedPlaylistGroup.self) { group in
                            self.playlistDetailView(for: group)
                        }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    PlayerBar()
                        .playerBarMusicNavigation(path: self.$navigationPath)
                }
            } else {
                self.mainContent
            }
        }
        .sheet(item: self.$playingVideoItem) { item in
            DownloadedVideoPlayerSheet(
                title: item.title,
                fileURL: self.downloadManager.mediaFileURL(for: item)
            )
        }
    }

    private var mainContent: some View {
        Group {
            if self.scopedSongs.isEmpty {
                self.emptyStateView
            } else {
                self.contentView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .localizedNavigationTitle("Downloads")
        .toolbar {
            if !self.scopedSongs.isEmpty {
                ToolbarItem(placement: .automatic) {
                    Menu {
                        Picker(String(localized: "Sort by"), selection: self.$sortOption) {
                            ForEach(SortOption.allCases) { option in
                                Text(option.displayName).tag(option)
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                    }
                    .help(String(localized: "Sort options"))
                }

                ToolbarItem(placement: .automatic) {
                    Button {
                        NSWorkspace.shared.open(
                            self.scope == .video
                                ? self.downloadManager.videosDirectory
                                : self.downloadManager.downloadsDirectory
                        )
                    } label: {
                        Image(systemName: "folder")
                    }
                    .help(String(localized: "Show in Finder"))
                }
            }
        }
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        VStack(spacing: 16) {
            Image(systemName: self.scope == .music ? "arrow.down.circle" : "video.badge.plus")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)

            Text(String(localized: "No Downloads Yet"))
                .font(.title2.bold())

            Text(self.scope == .music
                ? String(localized: "Click the download button next to any song, album, or playlist to listen completely offline.")
                : String(localized: "Click the download button on any YouTube video to watch completely offline."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    // MARK: - Content View

    private var contentView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                self.headerView
                    .padding(.horizontal, 24)
                    .padding(.bottom, 20)

                if self.scope == .music {
                    Picker(String(localized: "View"), selection: self.$viewMode) {
                        ForEach(ViewMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 260)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 14)
                }

                // Search Bar
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField(String(localized: "Filter downloads…"), text: self.$searchText)
                        .textFieldStyle(.plain)
                    if !self.searchText.isEmpty {
                        Button {
                            self.searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(8)
                .background {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.secondary.opacity(0.1))
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 16)

                if self.scope == .music, self.viewMode == .playlists {
                    let groups = self.playlistGroups
                    if groups.isEmpty {
                        Text(String(localized: "No matching downloads found"))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 32)
                    } else {
                        ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                            self.playlistGroupRow(group)
                                .id(group.id)

                            if index < groups.count - 1 {
                                Divider()
                                    .padding(.leading, 84)
                            }
                        }
                    }
                } else {
                    let songs = self.filteredSongs
                    if songs.isEmpty {
                        Text(String(localized: "No matching downloads found"))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 32)
                    } else {
                        ForEach(Array(songs.enumerated()), id: \.element.id) { index, item in
                            self.downloadRow(item, index: index, allItems: songs)
                                .id(item.id)

                            if index < songs.count - 1 {
                                Divider()
                                    .padding(.leading, 72)
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 20)
        }
    }

    // MARK: - Header

    private var headerView: some View {
        HStack(spacing: 20) {
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(
                        LinearGradient(
                            colors: self.scope == .music ? [.blue, .cyan] : [.red, .orange],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 90, height: 90)

                Image(systemName: self.scope == .music ? "arrow.down.circle.fill" : "play.rectangle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "Downloads"))
                    .font(.largeTitle.bold())

                let count = self.scopedSongs.count
                let countText = self.scope == .music
                    ? String(localized: "\(count) songs • Available Offline")
                    : String(localized: "\(count) videos • Available Offline")
                Text(countText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                HStack(spacing: 12) {
                    if self.scope == .music {
                        Button {
                            self.playAll(shuffled: false)
                        } label: {
                            Label(String(localized: "Play All"), systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                        .disabled(self.filteredSongs.isEmpty)

                        Button {
                            self.playAll(shuffled: true)
                        } label: {
                            Label(String(localized: "Shuffle"), systemImage: "shuffle")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .disabled(self.filteredSongs.isEmpty)
                    } else {
                        Button {
                            if let first = self.filteredSongs.first {
                                self.playingVideoItem = first
                            }
                        } label: {
                            Label(String(localized: "Play All"), systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                        .disabled(self.filteredSongs.isEmpty)

                        Button {
                            if let random = self.filteredSongs.randomElement() {
                                self.playingVideoItem = random
                            }
                        } label: {
                            Label(String(localized: "Shuffle"), systemImage: "shuffle")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .disabled(self.filteredSongs.isEmpty)
                    }
                }
                .padding(.top, 4)
            }

            Spacer()
        }
    }

    // MARK: - Row

    private func downloadRow(_ item: DownloadedSong, index: Int, allItems: [DownloadedSong]) -> some View {
        let isCurrent = self.playerService.currentTrack?.videoId == item.videoId
        let song = item.toSong(baseDirectory: self.downloadManager.downloadsDirectory)

        return HoverObservingRow { isHovered in
            Button {
                self.playSong(at: index, in: allItems)
            } label: {
                HStack(spacing: 12) {
                    // Index or Now Playing Indicator
                    Group {
                        if isCurrent {
                            NowPlayingIndicator(isPlaying: self.playerService.isPlaying, size: 14)
                        } else {
                            Text("\(index + 1)")
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 28, alignment: .trailing)

                    // Artwork
                    ZStack(alignment: .bottomTrailing) {
                        if let artworkURL = song.thumbnailURL {
                            CachedAsyncImage(url: artworkURL, targetSize: CGSize(width: 44, height: 44)) { img in
                                img.resizable().scaledToFill()
                            } placeholder: {
                                Rectangle().fill(.quaternary)
                            }
                            .frame(width: 44, height: 44)
                            .clipShape(.rect(cornerRadius: 6))
                        } else {
                            Rectangle()
                                .fill(.quaternary)
                                .frame(width: 44, height: 44)
                                .clipShape(.rect(cornerRadius: 6))
                        }

                        if item.mediaType == .video {
                            Image(systemName: "video.fill")
                                .font(.system(size: 8))
                                .foregroundStyle(.white)
                                .padding(2)
                                .background(.black.opacity(0.7), in: .rect(cornerRadius: 3))
                                .padding(2)
                        }
                    }

                    // Metadata
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                            .lineLimit(1)

                        Text(item.artistsDisplay)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    // Like Button
                    LikeButton(song: song, isRowHovered: isHovered)

                    // Album / Playlist column
                    Text(item.albumTitle ?? "")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .frame(width: 180, alignment: .leading)

                    // Duration
                    Text(item.duration.map { self.formatDuration($0) } ?? "")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(width: 50, alignment: .trailing)

                    // Context Menu / Delete Button
                    Menu {
                        self.downloadMenuItems(for: item, song: song, index: index, allItems: allItems)
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .frame(width: 28, alignment: .trailing)
                    .opacity(isHovered ? 1 : 0)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .contextMenu {
            self.downloadMenuItems(for: item, song: song, index: index, allItems: allItems)
        }
    }

    @ViewBuilder
    private func downloadMenuItems(
        for item: DownloadedSong,
        song: Song,
        index: Int,
        allItems: [DownloadedSong]
    ) -> some View {
        Button(String(localized: "Play")) {
            self.playSong(at: index, in: allItems)
        }

        if item.mediaType == .audio {
            Button(String(localized: "Play Next")) {
                SongActionsHelper.addToQueueNext(song, playerService: self.playerService)
            }

            Button(String(localized: "Add to Queue")) {
                SongActionsHelper.addToQueueLast(song, playerService: self.playerService)
            }
        } else {
            Button(String(localized: "Open in Default App")) {
                let fileURL = self.downloadManager.mediaFileURL(for: item)
                NSWorkspace.shared.open(fileURL)
            }
        }

        Divider()

        Button(String(localized: "Show in Finder")) {
            let fileURL = self.downloadManager.mediaFileURL(for: item)
            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
        }

        Divider()

        Button(role: .destructive) {
            self.downloadManager.removeDownload(videoId: item.videoId)
        } label: {
            Label(String(localized: "Remove Download"), systemImage: "trash")
        }
    }

    // MARK: - Helpers

    private var scopedSongs: [DownloadedSong] {
        switch self.scope {
        case .music:
            self.downloadManager.downloadedSongs.filter { $0.mediaType == .audio }
        case .video:
            self.downloadManager.downloadedSongs.filter { $0.mediaType == .video }
        }
    }

    private var filteredSongs: [DownloadedSong] {
        var result = self.scopedSongs

        if !self.searchText.isEmpty {
            let query = self.searchText.lowercased()
            result = result.filter {
                $0.title.lowercased().contains(query)
                    || $0.artistsDisplay.lowercased().contains(query)
                    || ($0.albumTitle?.lowercased().contains(query) ?? false)
                    || ($0.playlistTitle?.lowercased().contains(query) ?? false)
            }
        }

        switch self.sortOption {
        case .dateAdded:
            result.sort { $0.downloadDate > $1.downloadDate }
        case .title:
            result.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .artist:
            result.sort { $0.artistsDisplay.localizedCaseInsensitiveCompare($1.artistsDisplay) == .orderedAscending }
        }

        return result
    }

    private func playSong(at index: Int, in items: [DownloadedSong]) {
        let item = items[index]
        if item.mediaType == .video {
            self.playingVideoItem = item
            return
        }

        let audioItems = items.filter { $0.mediaType == .audio }
        let songs = audioItems.map { $0.toSong(baseDirectory: self.downloadManager.downloadsDirectory) }
        let targetIndex = audioItems.firstIndex(where: { $0.id == item.id }) ?? 0
        Task {
            await self.playerService.playQueue(songs, startingAt: targetIndex)
        }
    }

    private func playAll(shuffled: Bool) {
        if self.scope == .video {
            if shuffled {
                if let random = self.filteredSongs.randomElement() {
                    self.playingVideoItem = random
                }
            } else if let first = self.filteredSongs.first {
                self.playingVideoItem = first
            }
            return
        }

        let audioItems = self.filteredSongs.filter { $0.mediaType == .audio }
        var songs = audioItems.map { $0.toSong(baseDirectory: self.downloadManager.downloadsDirectory) }
        if shuffled {
            songs.shuffle()
        }
        Task {
            await self.playerService.playQueue(songs, startingAt: 0)
        }
    }

    private func formatDuration(_ duration: TimeInterval) -> String {
        let minutes = Int(duration) / 60
        let seconds = Int(duration) % 60
        return String(format: "%d:%02d", minutes, seconds)
    }
}

// MARK: - Playlist View

private extension DownloadsView {
    struct PlaylistGroupAccumulator {
        let playlistId: String?
        let title: String
        var songs: [DownloadedSong]
    }

    var playlistGroups: [DownloadedPlaylistGroup] {
        var groupedById: [String: PlaylistGroupAccumulator] = [:]
        var otherSongs: [DownloadedSong] = []

        for song in self.filteredSongs {
            if let playlistId = song.playlistId, !playlistId.isEmpty {
                let title = song.playlistTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
                let displayTitle = (title?.isEmpty == false ? title : nil) ?? String(localized: "Downloaded Playlist")
                var existing = groupedById[playlistId] ?? PlaylistGroupAccumulator(
                    playlistId: playlistId,
                    title: displayTitle,
                    songs: []
                )
                existing.songs.append(song)
                groupedById[playlistId] = existing
            } else if let playlistTitle = song.playlistTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !playlistTitle.isEmpty
            {
                let key = "title:\(playlistTitle)"
                var existing = groupedById[key] ?? PlaylistGroupAccumulator(
                    playlistId: nil,
                    title: playlistTitle,
                    songs: []
                )
                existing.songs.append(song)
                groupedById[key] = existing
            } else {
                otherSongs.append(song)
            }
        }

        var groups = groupedById.map { key, value in
            DownloadedPlaylistGroup(
                id: key,
                playlistId: value.playlistId,
                title: value.title,
                songs: value.songs,
                isOtherGroup: false
            )
        }
        .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }

        if !otherSongs.isEmpty {
            groups.append(
                DownloadedPlaylistGroup(
                    id: "__other__",
                    playlistId: nil,
                    title: String(localized: "Other / Single Tracks"),
                    songs: otherSongs,
                    isOtherGroup: true
                )
            )
        }

        return groups
    }

    private func playlistGroupRow(_ group: DownloadedPlaylistGroup) -> some View {
        let isKeptDownloaded = group.playlistId.map { self.playlistSyncService.isPlaylistKeptDownloaded($0) } ?? false

        return NavigationLink(value: group) {
            HStack(spacing: 14) {
                self.playlistArtwork(for: group, size: 52)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(group.title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        if isKeptDownloaded {
                            Label(String(localized: "Auto-Synced"), systemImage: "arrow.triangle.2.circlepath.circle.fill")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(Color.accentColor)
                                .labelStyle(.titleAndIcon)
                        }
                    }

                    let count = group.songs.count
                    let durationText = group.totalDuration > 0 ? " • \(self.formatDuration(group.totalDuration))" : ""
                    Text(String(localized: "\(count) tracks") + durationText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HStack(spacing: 8) {
                    Button {
                        self.playSongs(group.songs, shuffled: false)
                    } label: {
                        Image(systemName: "play.fill")
                            .font(.system(size: 12))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.bordered)
                    .help(String(localized: "Play All"))

                    Button {
                        self.playSongs(group.songs, shuffled: true)
                    } label: {
                        Image(systemName: "shuffle")
                            .font(.system(size: 12))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.bordered)
                    .help(String(localized: "Shuffle"))

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(String(localized: "Play All")) {
                self.playSongs(group.songs, shuffled: false)
            }
            Button(String(localized: "Shuffle")) {
                self.playSongs(group.songs, shuffled: true)
            }
            if let playlistId = group.playlistId {
                Divider()
                if isKeptDownloaded {
                    Button(String(localized: "Stop Auto-Syncing Playlist")) {
                        self.playlistSyncService.disableKeepDownloaded(playlistId: playlistId, removeDownloads: false)
                    }
                }
            }
        }
    }

    private func playlistDetailView(for group: DownloadedPlaylistGroup) -> some View {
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

    private func liveSongs(for group: DownloadedPlaylistGroup) -> [DownloadedSong] {
        if group.isOtherGroup {
            return self.scopedSongs.filter { $0.playlistId == nil && ($0.playlistTitle?.isEmpty ?? true) }
        }
        if let playlistId = group.playlistId {
            return self.scopedSongs.filter { $0.playlistId == playlistId }
        }
        return self.scopedSongs.filter { $0.playlistTitle == group.title }
    }

    @ViewBuilder
    private func playlistArtwork(for group: DownloadedPlaylistGroup, size: CGFloat) -> some View {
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

    private func playlistArtworkPlaceholder(isOther: Bool, size: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.secondary.opacity(0.15))
                .frame(width: size, height: size)
            Image(systemName: isOther ? "music.note" : "music.note.list")
                .font(.system(size: size * 0.4))
                .foregroundStyle(.secondary)
        }
    }

    private func playSongs(_ items: [DownloadedSong], shuffled: Bool) {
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
