import SwiftUI

// MARK: - HomeSectionItemContextMenu

/// Shared context menu items for `HomeSectionItem` cards across Home, Charts,
/// New Releases, Explore, and Moods & Genres.
struct HomeSectionItemContextMenu: View {
    let item: HomeSectionItem
    let client: any YTMusicClientProtocol
    let playerService: PlayerService
    let favoritesManager: FavoritesManager
    let likeStatusManager: SongLikeStatusManager
    let openPlaylist: (Playlist) -> Void
    let openArtist: (Artist) -> Void

    var body: some View {
        switch self.item {
        case let .song(song):
            Button {
                Task { await self.playerService.play(song: song) }
            } label: {
                Label(String(localized: "Play"), systemImage: "play.fill")
            }

            Divider()

            FavoritesContextMenu.menuItem(for: song, manager: self.favoritesManager)

            Divider()

            LikeDislikeContextMenu(song: song, likeStatusManager: self.likeStatusManager)

            Divider()

            StartRadioContextMenu.menuItem(for: song, playerService: self.playerService)

            Divider()

            ShareContextMenu.menuItem(for: song)

            Divider()

            AddToQueueContextMenu(song: song, playerService: self.playerService)

            Divider()

            DownloadSongContextMenu(song: song)

            Divider()

            AddToPlaylistContextMenu(song: song, client: self.client)

            Divider()

            if let artist = song.artists.first(where: { $0.hasNavigableId }) {
                NavigationLink(value: artist) {
                    Label(String(localized: "Go to Artist"), systemImage: "person")
                }
            }

            if let album = song.album, album.hasNavigableId {
                let playlist = Playlist(
                    id: album.id,
                    title: album.title,
                    description: nil,
                    thumbnailURL: album.thumbnailURL ?? song.thumbnailURL,
                    trackCount: album.trackCount,
                    author: Artist.inline(name: album.artistsDisplay, namespace: "album-artist")
                )
                NavigationLink(value: playlist) {
                    Label(String(localized: "Go to Album"), systemImage: "square.stack")
                }
            }

        case let .album(album):
            Button {
                let playlist = Playlist(
                    id: album.id,
                    title: album.title,
                    description: nil,
                    thumbnailURL: album.thumbnailURL,
                    trackCount: album.trackCount,
                    author: Artist.inline(name: album.artistsDisplay, namespace: "album-artist")
                )
                self.openPlaylist(playlist)
            } label: {
                Label(String(localized: "View Album"), systemImage: "square.stack")
            }

            Divider()

            Button {
                SongActionsHelper.playAlbum(
                    album,
                    client: self.client,
                    playerService: self.playerService
                )
            } label: {
                Label(String(localized: "Play"), systemImage: "play.fill")
            }

            Button {
                SongActionsHelper.addAlbumToQueueNext(
                    album,
                    client: self.client,
                    playerService: self.playerService
                )
            } label: {
                Label(String(localized: "Play Next"), systemImage: "text.insert")
            }

            Button {
                SongActionsHelper.addAlbumToQueueLast(
                    album,
                    client: self.client,
                    playerService: self.playerService
                )
            } label: {
                Label(String(localized: "Add to Queue"), systemImage: "text.append")
            }

            Divider()

            FavoritesContextMenu.menuItem(for: album, manager: self.favoritesManager)

            Divider()

            ShareContextMenu.menuItem(for: album)

        case let .playlist(playlist):
            Button {
                self.openPlaylist(playlist)
            } label: {
                Label(String(localized: "View Playlist"), systemImage: "music.note.list")
            }

            Divider()

            FavoritesContextMenu.menuItem(for: playlist, manager: self.favoritesManager)

            Divider()

            ShareContextMenu.menuItem(for: playlist)

        case let .artist(artist):
            Button {
                self.openArtist(artist)
            } label: {
                Label(String(localized: "View Artist"), systemImage: "person")
            }

            Divider()

            FavoritesContextMenu.menuItem(for: artist, manager: self.favoritesManager)

            ShareContextMenu.menuItem(for: artist)
        }
    }
}

// MARK: - SectionFeedView

/// Shared view for paginated Music section feeds (Charts, New Releases, Explore, Moods & Genres).
struct SectionFeedView: View {
    @State var viewModel: PaginatedSectionFeedViewModel
    let navigationTitle: String
    let loadingMessage: String
    let emptyTitle: LocalizedStringKey
    let emptySystemImage: String
    let emptyDescription: String
    let sidebarItem: NavigationItem
    var scrollViewAccessibilityID: String?
    var showsChartRanks = false

    @Environment(PlayerService.self) private var playerService
    @Environment(FavoritesManager.self) private var favoritesManager
    @Environment(SongLikeStatusManager.self) private var likeStatusManager
    @State private var navigationPath = NavigationPath()

    private static let thumbnailDisplaySize = CGSize(width: 160, height: 160)

    var body: some View {
        NavigationStack(path: self.$navigationPath) {
            OfflineGatedContent(
                hasContent: !self.viewModel.sections.isEmpty,
                offlineModeMessage: String(localized: "Turn off Offline Mode to browse music.")
            ) {
                Task { await self.viewModel.refresh() }
            } content: {
                if !self.viewModel.sections.isEmpty {
                    self.contentView
                } else {
                    switch self.viewModel.loadingState {
                    case .idle, .loading:
                        LoadingView(self.loadingMessage)
                    case .loaded, .loadingMore:
                        self.contentView
                    case let .error(error):
                        ErrorView(error: error) {
                            Task { await self.viewModel.refresh() }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .localizedNavigationTitle(self.navigationTitle)
            .navigationDestinations(
                client: self.viewModel.client,
                playerBarNavigationAction: self.playerBarNavigationAction
            )
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            PlayerBar()
        }
        .playerBarMusicNavigation(path: self.$navigationPath)
        .task(id: ObjectIdentifier(self.viewModel)) {
            if self.viewModel.loadingState == .idle {
                await self.viewModel.load()
            }
        }
        .refreshable {
            await self.viewModel.refresh()
        }
        .popsNavigationStackOnSidebarReselect(path: self.$navigationPath, for: self.sidebarItem)
    }

    private var playerBarNavigationAction: PlayerBarNavigationAction {
        PlayerBarNavigationAction(
            openArtist: { self.navigationPath.append($0) },
            openAlbum: { self.navigationPath.append($0) }
        )
    }

    // MARK: - Views

    @ViewBuilder private var contentView: some View {
        if self.viewModel.sections.isEmpty {
            VStack(spacing: 16) {
                ContentUnavailableView(
                    self.emptyTitle,
                    systemImage: self.emptySystemImage,
                    description: Text(self.emptyDescription)
                )
                if self.viewModel.hasMoreSections || self.viewModel.loadingState == .loadingMore {
                    self.loadMoreFooter
                }
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 32) {
                    ForEach(self.viewModel.sections) { section in
                        self.sectionView(section)
                            .task {
                                await self.prefetchImagesAsync(for: section)
                            }
                    }

                    if self.viewModel.hasMoreSections || self.viewModel.loadingState == .loadingMore {
                        self.loadMoreFooter
                    }
                }
                // Edge-to-edge so shelves slide under the glass sidebar; resting
                // inset is restored per-shelf via contentInset.
                .padding(.vertical, 20)
            }
            .modifier(OptionalAccessibilityIDModifier(identifier: self.scrollViewAccessibilityID))
        }
    }

    private var loadMoreFooter: some View {
        LoadMoreFooter(
            isLoading: self.viewModel.loadingState == .loadingMore,
            title: "Load More",
            loadingTitle: "Loading more...",
            autoLoad: true,
            autoLoadTrigger: self.viewModel.sections.count
        ) {
            await self.viewModel.loadMore()
        }
    }

    private func sectionView(_ section: HomeSection) -> some View {
        CarouselShelfSection(
            accessibilityLabel: section.title,
            items: Array(section.items.enumerated()),
            id: \.element.id,
            itemAlignment: .top,
            contentInset: DetailContentLayout.horizontalInset
        ) {
            Text(section.title)
                .font(.title2)
                .fontWeight(.semibold)
        } itemContent: { index, item in
            HomeSectionItemCard(
                item: item,
                rank: self.showsChartRanks && section.isChart ? index + 1 : nil,
                playAction: self.playlistPlayAction(for: item)
            ) {
                self.playItem(item)
            }
            .equatable()
            .contextMenu {
                HomeSectionItemContextMenu(
                    item: item,
                    client: self.viewModel.client,
                    playerService: self.playerService,
                    favoritesManager: self.favoritesManager,
                    likeStatusManager: self.likeStatusManager,
                    openPlaylist: { self.navigationPath.append($0) },
                    openArtist: { self.navigationPath.append($0) }
                )
            }
        }
    }

    // MARK: - Image Prefetching

    private func prefetchImagesAsync(for section: HomeSection) async {
        guard !Task.isCancelled else { return }

        let urls = section.items.prefix(6).compactMap { $0.thumbnailURL?.highQualityThumbnailURL }
        guard !urls.isEmpty else { return }

        await ImageCache.shared.prefetch(
            urls: urls,
            targetSize: Self.thumbnailDisplaySize,
            maxConcurrent: 2
        )
    }

    // MARK: - Actions

    private func playlistPlayAction(for item: HomeSectionItem) -> (() -> Void)? {
        guard case let .playlist(playlist) = item,
              SongActionsHelper.canQuickPlayPlaylist(playlist)
        else {
            return nil
        }

        return {
            SongActionsHelper.playPlaylist(
                playlist,
                client: self.viewModel.client,
                playerService: self.playerService
            )
        }
    }

    private func playItem(_ item: HomeSectionItem) {
        switch item {
        case let .song(song):
            Task {
                await self.playerService.playWithRadio(song: song)
            }
        case let .playlist(playlist):
            self.navigationPath.append(playlist)
        case let .album(album):
            let playlist = Playlist(
                id: album.id,
                title: album.title,
                description: nil,
                thumbnailURL: album.thumbnailURL,
                trackCount: album.trackCount,
                author: Artist.inline(name: album.artistsDisplay, namespace: "album-artist")
            )
            self.navigationPath.append(playlist)
        case let .artist(artist):
            self.navigationPath.append(artist)
        }
    }
}

// MARK: - OptionalAccessibilityIDModifier

private struct OptionalAccessibilityIDModifier: ViewModifier {
    let identifier: String?

    func body(content: Content) -> some View {
        if let identifier {
            content.accessibilityIdentifier(identifier)
        } else {
            content
        }
    }
}
