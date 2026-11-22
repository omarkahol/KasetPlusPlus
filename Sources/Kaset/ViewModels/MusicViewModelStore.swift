import Foundation
import Observation

/// Owns the Music experience's view models so they persist across
/// source toggles and sidebar navigation (mirroring `YouTubeViewModelStore`
/// to keep `MainWindow` lean).
@MainActor
@Observable
final class MusicViewModelStore {
    let client: any YTMusicClientProtocol

    private(set) var home: HomeViewModel
    private(set) var explore: ExploreViewModel
    private(set) var search: SearchViewModel
    private(set) var charts: ChartsViewModel
    private(set) var moodsAndGenres: MoodsAndGenresViewModel
    private(set) var newReleases: NewReleasesViewModel
    private(set) var podcasts: PodcastsViewModel
    private(set) var likedMusic: PlaylistDetailViewModel
    private(set) var library: LibraryViewModel
    private(set) var history: HistoryViewModel

    init(client: any YTMusicClientProtocol) {
        self.client = client
        self.home = HomeViewModel(client: client)
        self.explore = ExploreViewModel(client: client)
        self.search = SearchViewModel(client: client)
        self.charts = ChartsViewModel(client: client)
        self.moodsAndGenres = MoodsAndGenresViewModel(client: client)
        self.newReleases = NewReleasesViewModel(client: client)
        self.podcasts = PodcastsViewModel(client: client)
        self.likedMusic = PlaylistDetailViewModel(
            playlist: LikedMusicPlaylist.playlist,
            client: client
        )
        self.library = LibraryViewModel(client: client)
        self.history = HistoryViewModel(client: client)
    }

    /// Rebuilds all Music view models for an account switch or sign-out.
    func resetForAccountChange(
        podcastsAvailability: PodcastsAvailabilityService,
        accountId: String?,
        scopeID: String?,
        isPrimary: Bool
    ) {
        LibraryMutationActions.cancelAllPendingLibraryMutations()
        self.home = HomeViewModel(client: self.client)
        self.explore = ExploreViewModel(client: self.client)
        self.search = SearchViewModel(client: self.client)
        self.charts = ChartsViewModel(client: self.client)
        self.moodsAndGenres = MoodsAndGenresViewModel(client: self.client)
        self.newReleases = NewReleasesViewModel(client: self.client)

        let podcastsViewModel = PodcastsViewModel(client: self.client)
        podcastsViewModel.configure(availabilityService: podcastsAvailability, accountId: accountId)
        self.podcasts = podcastsViewModel

        self.likedMusic = PlaylistDetailViewModel(
            playlist: LikedMusicPlaylist.playlist,
            client: self.client
        )

        let libraryViewModel = LibraryViewModel(client: self.client)
        libraryViewModel.activateAccountScope(scopeID, isPrimary: isPrimary)
        self.library = libraryViewModel

        self.history = HistoryViewModel(client: self.client)
    }

    /// Parallel initial data fetch for authenticated launch.
    func refreshAuthenticatedContent() async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.home.refresh() }
            group.addTask { await self.explore.refresh() }
            group.addTask { await self.library.load() }
        }
    }

    /// Refreshes only public guest-safe surfaces after sign-out.
    func refreshGuestContent(podcastsAvailability: PodcastsAvailabilityService) async {
        await self.home.refresh()
        await self.explore.refresh()
        await self.charts.refresh()
        await self.moodsAndGenres.refresh()
        await self.newReleases.refresh()
        podcastsAvailability.activateAccount(nil)
        if podcastsAvailability.availability != .unavailable {
            await self.podcasts.refresh()
        }
    }

    /// Parallel refresh of all content views when switching accounts.
    func refreshAllContent(podcastsAvailability: PodcastsAvailabilityService) async {
        let podcastsAvailable = podcastsAvailability.availability != .unavailable
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.home.refresh() }
            group.addTask { await self.explore.refresh() }
            group.addTask { await self.charts.refresh() }
            group.addTask { await self.moodsAndGenres.refresh() }
            group.addTask { await self.newReleases.refresh() }
            if podcastsAvailable {
                group.addTask { await self.podcasts.refresh() }
            }
            group.addTask { await self.likedMusic.refresh() }
            group.addTask { await self.history.load() }
            group.addTask { await self.library.refresh() }
        }
    }
}
