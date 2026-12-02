// swiftlint:disable file_length
import Foundation
import os

// MARK: - PaginatedContentType

/// Identifies content types that support pagination via continuation tokens.
/// Used internally by YTMusicClient to manage pagination state generically.
enum PaginatedContentType: String, Hashable {
    case home = "FEmusic_home"
    case explore = "FEmusic_explore"
    case charts = "FEmusic_charts"
    case moodsAndGenres = "FEmusic_moods_and_genres"
    case newReleases = "FEmusic_new_releases"
    case podcasts = "FEmusic_podcasts"
    case history = "FEmusic_history"

    /// Display name for logging.
    var displayName: String {
        switch self {
        case .home: "home"
        case .explore: "explore"
        case .charts: "charts"
        case .moodsAndGenres: "moods and genres"
        case .newReleases: "new releases"
        case .podcasts: "podcasts"
        case .history: "history"
        }
    }
}

// MARK: - YTMusicClient

/// Client for making authenticated requests to YouTube Music's internal API.
@MainActor
// swiftlint:disable:next type_body_length
final class YTMusicClient: YTMusicClientProtocol {
    private let transport: InnerTubeTransport
    private let apiKeyResolver: YTMusicAPIKeyResolver
    private let cache: APICache
    private let logger = DiagnosticsLogger.api

    /// Provider for the current brand account ID.
    /// Set this after initialization to enable brand account API requests.
    /// Returns nil for primary account, brand ID string for brand accounts.
    var brandIdProvider: (() -> String?)?

    /// Provider for the selected account's opaque owner-and-account scope.
    ///
    /// Primary Google accounts all use the literal ID `"primary"`, so brand
    /// identity alone cannot distinguish a different signed-in Google account.
    /// AccountService supplies a collision-resistant scope derived from the
    /// authenticated Google owner and selected YouTube identity.
    var accountScopeProvider: (() -> String?)?

    /// YouTube Music API base URL.
    private static let baseURL = "https://music.youtube.com/youtubei/v1"

    /// Client version for WEB_REMIX.
    private static let clientVersion = "1.20231204.01.00"

    /// Centralized storage for continuation tokens keyed by content type.
    private var continuationTokens: [PaginatedContentType: String] = [:]
    /// Invalidates older initial-page and continuation requests for the same surface.
    private var paginationEpochs: [PaginatedContentType: UInt64] = [:]
    private var continuationGeneration = 0
    /// Separate continuation token for account-backed recommendation surfaces that reuse `FEmusic_home`.
    private var personalizedRecommendationsContinuationToken: String?

    init(
        authService: AuthService,
        webKitManager: WebKitManager = .shared,
        session: URLSession? = nil,
        apiKeyResolver: YTMusicAPIKeyResolver? = nil,
        cache: APICache = .shared
    ) {
        let resolvedSession: URLSession = if let session {
            session
        } else {
            URLSession(configuration: APISessionConfiguration.make())
        }

        let authProvider = InnerTubeAuthProvider(
            authService: authService,
            webKitManager: webKitManager,
            origin: WebKitManager.origin,
            logLabel: "YTMusic"
        )
        let profile = InnerTubeClientProfile(
            clientName: "WEB_REMIX",
            clientVersion: Self.clientVersion,
            origin: WebKitManager.origin,
            baseURL: Self.baseURL,
            includeExperiments: true,
            logLabel: "YTMusic",
            telemetryPrefix: "ytm"
        )
        self.transport = InnerTubeTransport(
            profile: profile,
            authProvider: authProvider,
            session: resolvedSession
        )
        self.apiKeyResolver = apiKeyResolver ?? YTMusicAPIKeyResolver(session: resolvedSession)
        self.cache = cache
    }

    // MARK: - Generic Pagination Methods

    /// Fetches paginated content for the given content type.
    /// Stores the continuation token for subsequent calls to `getContinuation`.
    private func fetchPaginatedContent(
        type: PaginatedContentType,
        ttl: TimeInterval? = APICache.TTL.home,
        bypassCache: Bool = false
    ) async throws -> HomeResponse {
        self.logger.info("Fetching \(type.displayName) page")

        let paginationEpoch = (self.paginationEpochs[type] ?? 0) &+ 1
        self.paginationEpochs[type] = paginationEpoch
        self.continuationTokens[type] = nil

        let body: [String: Any] = [
            "browseId": type.rawValue,
        ]

        let generation = self.continuationGeneration
        let data = try await request("browse", body: body, ttl: ttl, bypassCache: bypassCache)
        let (response, token) = try await InnerTubeTransport.parseOffMain(data) { raw in
            (
                HomeResponseParser.parse(raw),
                HomeResponseParser.extractContinuationToken(from: raw)
            )
        }
        let isCurrentRequest = generation == self.continuationGeneration
            && self.paginationEpochs[type] == paginationEpoch
        if isCurrentRequest {
            self.continuationTokens[type] = token
        }

        let hasMore = isCurrentRequest && token != nil
        self.logger.info("\(type.displayName.capitalized) page loaded: \(response.sections.count) initial sections, hasMore: \(hasMore)")
        return response
    }

    /// Fetches the next batch of sections for the given content type via continuation.
    /// Returns nil if no more sections are available.
    private func fetchContinuation(
        type: PaginatedContentType,
        authPolicy: InnerTubeAuthPolicy? = nil
    ) async throws -> [HomeSection]? {
        let paginationEpoch = self.paginationEpochs[type] ?? 0
        let generation = self.continuationGeneration
        return try await self.fetchContinuation(
            label: type.displayName,
            token: self.continuationTokens[type],
            isCurrent: {
                generation == self.continuationGeneration && self.paginationEpochs[type] == paginationEpoch
            },
            setToken: { self.continuationTokens[type] = $0 },
            authPolicy: authPolicy,
            parse: HomeResponseParser.parseContinuation
        )
    }

    /// Generic continuation fetcher shared across paginated home, history,
    /// personalized recommendations, and podcasts surfaces.
    private func fetchContinuation<Section: Sendable>(
        label: String,
        token: String?,
        isCurrent: () -> Bool,
        setToken: (String?) -> Void,
        authPolicy: InnerTubeAuthPolicy? = nil,
        parse: @Sendable @escaping ([String: Any]) -> [Section]
    ) async throws -> [Section]? {
        guard let token else {
            self.logger.debug("No \(label) continuation token available")
            return nil
        }

        self.logger.info("Fetching \(label) continuation")

        do {
            let continuationData = try await self.requestContinuation(token, authPolicy: authPolicy)
            let (additionalSections, nextToken) = try await InnerTubeTransport.parseOffMain(continuationData) { raw in
                (
                    parse(raw),
                    HomeResponseParser.extractContinuationTokenFromContinuation(raw)
                )
            }
            guard isCurrent() else {
                self.logger.info("Discarding stale \(label) continuation")
                return nil
            }
            setToken(nextToken)

            self.logger.info("\(label.capitalized) continuation loaded: \(additionalSections.count) sections, hasMore: \(nextToken != nil)")
            return additionalSections
        } catch is CancellationError {
            // A cancelled request says nothing about the server-side page, so
            // keep the token: the bottom-of-scroll sentinel is torn down (and
            // its task cancelled) whenever a freshly appended page pushes it
            // out of the lazy stack, and the next appearance must be able to
            // retry the same continuation instead of ending pagination.
            throw CancellationError()
        } catch {
            self.logger.warning("Failed to fetch \(label) continuation: \(error.localizedDescription)")
            if isCurrent() {
                setToken(nil)
            }
            throw error
        }
    }

    /// Checks whether more sections are available for the given content type.
    private func hasMoreSections(for type: PaginatedContentType) -> Bool {
        self.continuationTokens[type] != nil
    }

    // MARK: - Public API Methods (Protocol Conformance)

    /// Fetches the home page content (initial sections only for fast display).
    /// Call `getHomeContinuation` to load additional sections progressively.
    func getHome(forceRefresh: Bool) async throws -> HomeResponse {
        try await self.fetchPaginatedContent(type: .home, bypassCache: forceRefresh)
    }

    /// Fetches the next batch of home sections via continuation.
    /// Returns nil if no more sections are available.
    func getHomeContinuation() async throws -> [HomeSection]? {
        try await self.fetchContinuation(type: .home)
    }

    /// Whether more home sections are available to load.
    var hasMoreHomeSections: Bool {
        self.hasMoreSections(for: .home)
    }

    /// Fetches signed-in, account-backed recommendations without sharing pagination state with Home.
    func getPersonalizedRecommendations() async throws -> HomeResponse {
        self.logger.info("Fetching personalized recommendations")

        let body: [String: Any] = [
            "browseId": PaginatedContentType.home.rawValue,
        ]

        let generation = self.continuationGeneration
        let data = try await self.request("browse", body: body, ttl: APICache.TTL.home)
        let (response, token) = try await InnerTubeTransport.parseOffMain(data) { raw in
            (
                HomeResponseParser.parse(raw),
                HomeResponseParser.extractContinuationToken(from: raw)
            )
        }
        if generation == self.continuationGeneration {
            self.personalizedRecommendationsContinuationToken = token
        }

        let hasMore = generation == self.continuationGeneration && token != nil
        self.logger.info("Personalized recommendations loaded: \(response.sections.count) sections, hasMore: \(hasMore)")
        return response
    }

    /// Fetches the next batch of signed-in recommendation sections.
    func getPersonalizedRecommendationsContinuation() async throws -> [HomeSection]? {
        let generation = self.continuationGeneration
        return try await self.fetchContinuation(
            label: "personalized recommendations",
            token: self.personalizedRecommendationsContinuationToken,
            isCurrent: { generation == self.continuationGeneration },
            setToken: { self.personalizedRecommendationsContinuationToken = $0 },
            authPolicy: .required,
            parse: HomeResponseParser.parseContinuation
        )
    }

    /// Whether more signed-in recommendation sections are available to load.
    var hasMorePersonalizedRecommendationSections: Bool {
        self.personalizedRecommendationsContinuationToken != nil
    }

    /// Fetches the explore page content (initial sections only for fast display).
    func getExplore() async throws -> HomeResponse {
        try await self.fetchPaginatedContent(type: .explore)
    }

    /// Fetches the next batch of explore sections via continuation.
    func getExploreContinuation() async throws -> [HomeSection]? {
        try await self.fetchContinuation(type: .explore)
    }

    /// Whether more explore sections are available to load.
    var hasMoreExploreSections: Bool {
        self.hasMoreSections(for: .explore)
    }

    /// Fetches the charts page content (initial sections only for fast display).
    func getCharts() async throws -> HomeResponse {
        try await self.fetchPaginatedContent(type: .charts)
    }

    /// Fetches the next batch of charts sections via continuation.
    func getChartsContinuation() async throws -> [HomeSection]? {
        try await self.fetchContinuation(type: .charts)
    }

    /// Whether more charts sections are available to load.
    var hasMoreChartsSections: Bool {
        self.hasMoreSections(for: .charts)
    }

    /// Fetches the moods and genres page content (initial sections only for fast display).
    func getMoodsAndGenres() async throws -> HomeResponse {
        try await self.fetchPaginatedContent(type: .moodsAndGenres)
    }

    /// Fetches the next batch of moods and genres sections via continuation.
    func getMoodsAndGenresContinuation() async throws -> [HomeSection]? {
        try await self.fetchContinuation(type: .moodsAndGenres)
    }

    /// Whether more moods and genres sections are available to load.
    var hasMoreMoodsAndGenresSections: Bool {
        self.hasMoreSections(for: .moodsAndGenres)
    }

    /// Fetches the new releases page content (initial sections only for fast display).
    func getNewReleases() async throws -> HomeResponse {
        try await self.fetchPaginatedContent(type: .newReleases)
    }

    /// Fetches the next batch of new releases sections via continuation.
    func getNewReleasesContinuation() async throws -> [HomeSection]? {
        try await self.fetchContinuation(type: .newReleases)
    }

    /// Whether more new releases sections are available to load.
    var hasMoreNewReleasesSections: Bool {
        self.hasMoreSections(for: .newReleases)
    }

    /// Fetches the history page content (initial sections only for fast display).
    /// No cache — history changes with every song played.
    func getHistory() async throws -> HomeResponse {
        try await self.fetchPaginatedContent(type: .history, ttl: nil)
    }

    /// Fetches the next batch of history sections via continuation.
    func getHistoryContinuation() async throws -> [HomeSection]? {
        try await self.fetchContinuation(type: .history, authPolicy: .required)
    }

    /// Whether more history sections are available to load.
    var hasMoreHistorySections: Bool {
        self.hasMoreSections(for: .history)
    }

    /// Fetches the podcasts page content (initial sections only for fast display).
    func getPodcasts() async throws -> [PodcastSection] {
        self.logger.info("Fetching podcasts page")

        let body: [String: Any] = [
            "browseId": PaginatedContentType.podcasts.rawValue,
        ]

        let generation = self.continuationGeneration
        let data = try await request("browse", body: body, ttl: APICache.TTL.home)
        let sections = PodcastParser.parseDiscovery(data)

        // Store continuation token for progressive loading
        let token = HomeResponseParser.extractContinuationToken(from: data)
        if generation == self.continuationGeneration {
            self.continuationTokens[.podcasts] = token
        }

        let hasMore = generation == self.continuationGeneration && token != nil
        self.logger.info("Podcasts page loaded: \(sections.count) initial sections, hasMore: \(hasMore)")
        return sections
    }

    /// Fetches the next batch of podcasts sections via continuation.
    func getPodcastsContinuation() async throws -> [PodcastSection]? {
        let generation = self.continuationGeneration
        return try await self.fetchContinuation(
            label: "podcasts",
            token: self.continuationTokens[.podcasts],
            isCurrent: { generation == self.continuationGeneration },
            setToken: { self.continuationTokens[.podcasts] = $0 },
            parse: PodcastParser.parseContinuation
        )
    }

    /// Whether more podcasts sections are available to load.
    var hasMorePodcastsSections: Bool {
        self.hasMoreSections(for: .podcasts)
    }

    /// Fetches details for a podcast show including its episodes.
    func getPodcastShow(browseId: String) async throws -> PodcastShowDetail {
        self.logger.info("Fetching podcast show: \(browseId)")

        let body: [String: Any] = [
            "browseId": browseId,
        ]

        let data = try await request("browse", body: body, ttl: APICache.TTL.playlist)

        let showDetail = PodcastParser.parseShowDetail(data, showId: browseId)

        self.logger.info("Parsed podcast show '\(showDetail.show.title)' with \(showDetail.episodes.count) episodes")
        return showDetail
    }

    /// Fetches more episodes for a podcast show via continuation.
    func getPodcastEpisodesContinuation(token: String) async throws -> PodcastEpisodesContinuation {
        self.logger.info("Fetching more podcast episodes via continuation")

        let data = try await requestContinuation(token, ttl: APICache.TTL.playlist)
        let continuation = PodcastParser.parseEpisodesContinuation(data)

        self.logger.info("Parsed \(continuation.episodes.count) more episodes")
        return continuation
    }

    /// Makes a continuation request for browse endpoints.
    private func requestContinuation(
        _ token: String,
        ttl: TimeInterval? = APICache.TTL.home,
        authPolicy: InnerTubeAuthPolicy? = nil
    ) async throws -> [String: Any] {
        let body: [String: Any] = [
            "continuation": token,
        ]
        return try await self.request("browse", body: body, ttl: ttl, authPolicy: authPolicy)
    }

    /// Makes a continuation request for next/queue endpoints.
    private func requestContinuation(_ token: String, body additionalBody: [String: Any]) async throws -> [String: Any] {
        var body = additionalBody
        body["continuation"] = token
        return try await self.request("next", body: body)
    }

    /// Searches for content.
    func search(query: String) async throws -> SearchResponse {
        self.logger.info("Searching for: \(query)")

        let body: [String: Any] = [
            "query": query,
        ]

        let data = try await request("search", body: body, ttl: APICache.TTL.search)
        let response = SearchResponseParser.parse(data)
        self.logger.info("Search found \(response.allItems.count) ordered results")
        return response
    }

    /// Searches for songs only (filtered search).
    func searchSongs(query: String) async throws -> [Song] {
        self.logger.info("Searching songs only for: \(query)")

        let body: [String: Any] = [
            "query": query,
            "params": SearchFilterParams.songs,
        ]

        let data = try await request("search", body: body, ttl: APICache.TTL.search)
        let songs = SearchResponseParser.parseSongsOnly(data)
        self.logger.info("Songs search found \(songs.count) songs")
        return songs
    }

    // MARK: - Filtered Search with Pagination

    /// Filter params for YouTube Music search.
    /// Pattern: EgWKAQ (base) + filter code + AWoMEA4QChADEAQQCRAF (no spelling correction)
    private enum SearchFilterParams {
        static let songs = "EgWKAQIIAWoMEA4QChADEAQQCRAF"
        static let videos = "EgWKAQIQAWoMEA4QChADEAQQCRAF"
        static let albums = "EgWKAQIYAWoMEA4QChADEAQQCRAF"
        static let artists = "EgWKAQIgAWoMEA4QChADEAQQCRAF"
        static let profiles = "EgWKAQJYAWoMEA4QChADEAQQCRAF"
        static let playlists = "EgWKAQIoAWoMEA4QChADEAQQCRAF"
        /// Featured playlists (first-party YouTube Music curated playlists)
        static let featuredPlaylists = "EgeKAQQoADgBagwQDhAKEAMQBBAJEAU="
        /// Community playlists (user-created playlists)
        static let communityPlaylists = "EgeKAQQoAEABagwQDhAKEAMQBBAJEAU="
        /// Podcasts (podcast shows)
        static let podcasts = "EgWKAQJQAWoQEBAQCRAEEAMQBRAKEBUQEQ%3D%3D"
        static let episodes = "EgWKAQJIAWoMEA4QChADEAQQCRAF"
    }

    /// Searches for videos only (filtered search with pagination).
    func searchVideos(query: String) async throws -> SearchResponse {
        self.logger.info("Searching videos only for: \(query)")

        let body: [String: Any] = [
            "query": query,
            "params": SearchFilterParams.videos,
        ]

        let data = try await request("search", body: body, ttl: APICache.TTL.search)
        let response = SearchResponseParser.parse(data)

        self.logger.info("Videos search found \(response.videos.count) videos, hasMore: \(response.hasMore)")
        return response
    }

    /// Searches for albums only (filtered search with pagination).
    func searchAlbums(query: String) async throws -> SearchResponse {
        self.logger.info("Searching albums only for: \(query)")

        let body: [String: Any] = [
            "query": query,
            "params": SearchFilterParams.albums,
        ]

        let data = try await request("search", body: body, ttl: APICache.TTL.search)
        let response = SearchResponseParser.parse(data)
        self.logger.info("Albums search found \(response.albums.count) albums and \(response.audiobooks.count) audiobooks, hasMore: \(response.hasMore)")
        return response
    }

    /// Searches for artists only (filtered search with pagination).
    func searchArtists(query: String) async throws -> SearchResponse {
        self.logger.info("Searching artists only for: \(query)")

        let body: [String: Any] = [
            "query": query,
            "params": SearchFilterParams.artists,
        ]

        let data = try await request("search", body: body, ttl: APICache.TTL.search)
        let response = SearchResponseParser.parse(data)
        self.logger.info("Artists search found \(response.artists.count) artists, hasMore: \(response.hasMore)")
        return response
    }

    /// Searches for profiles only (filtered search with pagination).
    func searchProfiles(query: String) async throws -> SearchResponse {
        self.logger.info("Searching profiles only for: \(query)")

        let body: [String: Any] = [
            "query": query,
            "params": SearchFilterParams.profiles,
        ]

        let data = try await request("search", body: body, ttl: APICache.TTL.search)
        let response = SearchResponseParser.parse(data)

        self.logger.info("Profiles search found \(response.profiles.count) profiles, hasMore: \(response.hasMore)")
        return response
    }

    /// Searches for playlists only (filtered search with pagination).
    func searchPlaylists(query: String) async throws -> SearchResponse {
        self.logger.info("Searching playlists only for: \(query)")

        let body: [String: Any] = [
            "query": query,
            "params": SearchFilterParams.playlists,
        ]

        let data = try await request("search", body: body, ttl: APICache.TTL.search)
        let response = SearchResponseParser.parse(data)
        self.logger.info("Playlists search found \(response.playlists.count) playlists, hasMore: \(response.hasMore)")
        return response
    }

    /// Searches for featured playlists only (YouTube Music curated playlists).
    func searchFeaturedPlaylists(query: String) async throws -> SearchResponse {
        self.logger.info("Searching featured playlists only for: \(query)")

        let body: [String: Any] = [
            "query": query,
            "params": SearchFilterParams.featuredPlaylists,
        ]

        let data = try await request("search", body: body, ttl: APICache.TTL.search)
        let response = SearchResponseParser.parse(data)
        self.logger.info("Featured playlists search found \(response.playlists.count) playlists, hasMore: \(response.hasMore)")
        return response
    }

    /// Searches for community playlists only (user-created playlists).
    func searchCommunityPlaylists(query: String) async throws -> SearchResponse {
        self.logger.info("Searching community playlists only for: \(query)")

        let body: [String: Any] = [
            "query": query,
            "params": SearchFilterParams.communityPlaylists,
        ]

        let data = try await request("search", body: body, ttl: APICache.TTL.search)
        let response = SearchResponseParser.parse(data)
        self.logger.info("Community playlists search found \(response.playlists.count) playlists, hasMore: \(response.hasMore)")
        return response
    }

    /// Searches for podcasts only (podcast shows).
    func searchPodcasts(query: String) async throws -> SearchResponse {
        self.logger.info("Searching podcasts only for: \(query)")

        let body: [String: Any] = [
            "query": query,
            "params": SearchFilterParams.podcasts,
        ]

        let data = try await request("search", body: body, ttl: APICache.TTL.search)
        let response = SearchResponseParser.parse(data)
        self.logger.info("Podcasts search found \(response.podcastShows.count) shows, hasMore: \(response.hasMore)")
        return response
    }

    /// Searches for songs only with pagination support.
    func searchSongsWithPagination(query: String) async throws -> SearchResponse {
        self.logger.info("Searching songs with pagination for: \(query)")

        let body: [String: Any] = [
            "query": query,
            "params": SearchFilterParams.songs,
        ]

        let data = try await request("search", body: body, ttl: APICache.TTL.search)
        let response = SearchResponseParser.parse(data)
        self.logger.info("Songs search found \(response.songs.count) songs, hasMore: \(response.hasMore)")
        return response
    }

    /// Searches for podcast episodes only (filtered search with pagination).
    func searchEpisodes(query: String) async throws -> SearchResponse {
        self.logger.info("Searching podcast episodes only for: \(query)")

        let body: [String: Any] = [
            "query": query,
            "params": SearchFilterParams.episodes,
        ]

        let data = try await request("search", body: body, ttl: APICache.TTL.search)
        let response = SearchResponseParser.parse(data)

        self.logger.info("Episodes search found \(response.podcastEpisodes.count) episodes, hasMore: \(response.hasMore)")
        return response
    }

    /// Fetches the next batch of search results for an explicit continuation value.
    func getSearchContinuation(token: String) async throws -> SearchResponse {
        self.logger.info("Fetching search continuation")
        let generation = self.continuationGeneration

        let body: [String: Any] = [
            "continuation": token,
        ]
        let continuationData = try await request("search", body: body, ttl: APICache.TTL.search)
        guard generation == self.continuationGeneration else {
            self.logger.info("Discarding stale search continuation after session reset")
            throw CancellationError()
        }
        let response = SearchResponseParser.parseContinuation(continuationData)

        self.logger.info("Search continuation loaded: \(response.allItems.count) items, hasMore: \(response.hasMore)")
        return response
    }

    /// Clears cached continuation/session state when switching accounts.
    func resetSessionStateForAccountSwitch() {
        self.logger.info("Resetting client session state for account switch")
        self.continuationGeneration &+= 1
        self.cache.invalidateAll()
        self.transport.clearInFlightRequests()
        self.continuationTokens.removeAll()
        self.paginationEpochs.removeAll()
        self.personalizedRecommendationsContinuationToken = nil
        self.likedSongsContinuationToken = nil
    }

    /// Fetches search suggestions for autocomplete.
    func getSearchSuggestions(query: String) async throws -> [SearchSuggestion] {
        guard !query.isEmpty else {
            return []
        }

        self.logger.debug("Fetching search suggestions for: \(query)")

        let body: [String: Any] = [
            "input": query,
        ]

        // No caching for suggestions - they're ephemeral
        let data = try await request("music/get_search_suggestions", body: body)
        let suggestions = SearchSuggestionsParser.parse(data)
        self.logger.debug("Found \(suggestions.count) suggestions")
        return suggestions
    }

    /// Fetches the user's library playlists.
    func getLibraryPlaylists() async throws -> [Playlist] {
        self.logger.info("Fetching library playlists")

        let body: [String: Any] = [
            "browseId": "FEmusic_liked_playlists",
        ]

        let data = try await request("browse", body: body, ttl: APICache.TTL.library)
        let playlists = PlaylistParser.parseLibraryPlaylists(data)
        self.logger.info("Parsed \(playlists.count) library playlists")
        return playlists
    }

    /// Fetches the user's library content including playlists, artists, and podcast shows.
    func getLibraryContent() async throws -> PlaylistParser.LibraryContent {
        self.logger.info("Fetching library content")
        let accountScope = self.cacheScope(authenticated: true)

        let landingData = try await self.request(
            "browse",
            body: ["browseId": "FEmusic_library_landing"],
            ttl: APICache.TTL.library
        )

        let landingContent = PlaylistParser.parseLibraryContent(landingData)
        let playlists = try await self.fetchLibraryPlaylists(fallback: landingContent.playlists)
        let (albums, albumsSource) = try await self.fetchLibraryAlbums(fallback: landingContent.albums)
        let (artists, artistsSource) = try await self.fetchLibraryArtists(fallback: landingContent.artists)
        let uploadedSongsPlaylist = try await self.fetchUploadedSongsPlaylist()
        let content = PlaylistParser.LibraryContent(
            playlists: playlists,
            albums: albums,
            artists: artists,
            podcastShows: landingContent.podcastShows,
            uploadedSongsPlaylist: uploadedSongsPlaylist,
            albumsSource: albumsSource,
            artistsSource: artistsSource,
            accountScope: accountScope
        )

        let hasUploadedSongs = content.uploadedSongsPlaylist != nil
        self.logger.info(
            "Parsed \(content.playlists.count) library playlists, \(content.albums.count) albums, \(content.artists.count) artists, \(content.podcastShows.count) podcasts, uploads: \(hasUploadedSongs)"
        )
        return content
    }

    /// Fetches library playlists from the dedicated browse endpoint with graceful fallback to the library landing preview.
    private func fetchLibraryPlaylists(fallback fallbackPlaylists: [Playlist]) async throws -> [Playlist] {
        do {
            let playlistsData = try await self.request(
                "browse",
                body: ["browseId": "FEmusic_liked_playlists"],
                ttl: APICache.TTL.library
            )
            let dedicatedPlaylists = PlaylistParser.parseLibraryPlaylists(playlistsData)

            if dedicatedPlaylists.isEmpty {
                if !fallbackPlaylists.isEmpty {
                    self.logger.warning("Library playlists endpoint returned no playlists, falling back to landing preview")
                }
                return fallbackPlaylists
            }

            return PlaylistParser.mergedLibraryPlaylists(
                dedicated: dedicatedPlaylists,
                fallback: fallbackPlaylists
            )
        } catch {
            self.logger.warning("Library playlists endpoint failed, falling back to landing preview: \(error.localizedDescription)")
            return fallbackPlaylists
        }
    }

    /// Fetches saved albums from the dedicated browse endpoint with graceful fallback to the Library landing preview.
    private func fetchLibraryAlbums(
        fallback fallbackAlbums: [Album]
    ) async throws -> ([Album], PlaylistParser.LibraryAlbumsSource) {
        do {
            let albumsData = try await self.request(
                "browse",
                body: ["browseId": "FEmusic_liked_albums"],
                ttl: APICache.TTL.library
            )
            let firstPage = PlaylistParser.parseLibraryAlbumsPage(albumsData)
            if !firstPage.isRecognized,
               firstPage.albums.isEmpty,
               firstPage.nextPages.isEmpty
            {
                self.logger.warning("Saved albums endpoint returned an unrecognized response, falling back to landing preview")
                return (fallbackAlbums, .landingFallback)
            }

            var dedicatedAlbums = firstPage.albums
            var pendingCursors = firstPage.nextPages
            var requestedCursors = Set<String>()
            var completedPagination = firstPage.isRecognized

            while !pendingCursors.isEmpty {
                let cursor = pendingCursors.removeFirst()
                guard requestedCursors.insert(cursor).inserted else {
                    completedPagination = false
                    self.logger.warning("Saved albums pagination repeated a continuation token, keeping partial results")
                    continue
                }

                do {
                    let continuationData = try await self.requestContinuation(
                        cursor,
                        ttl: APICache.TTL.library,
                        authPolicy: .required
                    )
                    let page = PlaylistParser.parseLibraryAlbumsContinuation(continuationData)
                    if !page.isRecognized {
                        completedPagination = false
                        self.logger.warning("Saved albums continuation was only partially recognized, keeping partial results")
                    }
                    dedicatedAlbums = PlaylistParser.mergedLibraryAlbums(
                        dedicated: dedicatedAlbums,
                        fallback: page.albums
                    )
                    pendingCursors.append(contentsOf: page.nextPages)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    completedPagination = false
                    self.logger.warning("Saved albums continuation failed, keeping \(dedicatedAlbums.count) loaded albums: \(error.localizedDescription)")
                }
            }

            if dedicatedAlbums.isEmpty {
                if completedPagination {
                    self.logger.info("Saved albums endpoint returned an authoritative empty collection")
                    return ([], .dedicated)
                }

                return (fallbackAlbums, .partial)
            }

            if completedPagination {
                return (dedicatedAlbums, .dedicated)
            }

            return (
                PlaylistParser.mergedLibraryAlbums(
                    dedicated: dedicatedAlbums,
                    fallback: fallbackAlbums
                ),
                .partial
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            self.logger.warning("Saved albums endpoint failed, falling back to landing preview: \(error.localizedDescription)")
            return (fallbackAlbums, .landingFallback)
        }
    }

    /// Fetches followed artists with graceful fallback to the library landing preview.
    private func fetchLibraryArtists(
        fallback fallbackArtists: [Artist]
    ) async throws -> ([Artist], PlaylistParser.LibraryArtistsSource) {
        do {
            let artistsData = try await self.request(
                "browse",
                body: [
                    "browseId": "FEmusic_library_corpus_artists",
                    "params": "ggMCCAU=",
                ],
                ttl: APICache.TTL.library
            )
            let artists = PlaylistParser.parseLibraryArtists(artistsData)

            if !artists.isEmpty {
                return (artists, .dedicated)
            }

            self.logger.warning("Library corpus artists endpoint returned no artists, falling back to landing preview")
        } catch {
            self.logger.warning("Library corpus artists endpoint failed, falling back to landing preview: \(error.localizedDescription)")
        }

        return (fallbackArtists, .landingFallback)
    }

    /// Fetches the uploaded songs surface as a virtual playlist tile when the account has uploads.
    private func fetchUploadedSongsPlaylist() async throws -> Playlist? {
        do {
            let uploadedTracksData = try await self.request(
                "browse",
                body: ["browseId": Playlist.uploadedSongsBrowseID],
                ttl: APICache.TTL.library
            )
            return PlaylistParser.parseUploadedSongsPlaylist(uploadedTracksData)
        } catch {
            self.logger.warning("Uploaded songs endpoint failed, hiding uploads tile: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Liked Songs with Pagination

    /// Continuation token for liked songs pagination.
    private var likedSongsContinuationToken: String?

    /// Whether more liked songs are available to load.
    var hasMoreLikedSongs: Bool {
        self.likedSongsContinuationToken != nil
    }

    /// Fetches the user's liked songs with pagination support.
    /// Uses VLLM (Liked Music playlist) which returns all songs with proper pagination,
    /// unlike FEmusic_liked_videos which is limited to ~13 songs.
    func getLikedSongs() async throws -> LikedSongsResponse {
        self.logger.info("Fetching liked songs via VLLM playlist")

        let body: [String: Any] = [
            "browseId": LikedMusicPlaylist.browseID,
        ]

        let generation = self.continuationGeneration
        let data = try await request("browse", body: body, ttl: APICache.TTL.library)

        // Use playlist parser since VLLM returns playlist format
        let playlistResponse = PlaylistParser.parsePlaylistWithContinuation(data, playlistId: LikedMusicPlaylist.id)

        // Store continuation token for pagination
        if generation == self.continuationGeneration {
            self.likedSongsContinuationToken = playlistResponse.continuationToken
        }
        let hasMore = generation == self.continuationGeneration && playlistResponse.hasMore

        // Convert to LikedSongsResponse format
        let response = LikedSongsResponse(
            songs: playlistResponse.detail.tracks,
            continuationToken: playlistResponse.continuationToken
        )

        self.logger.info("Parsed \(response.songs.count) liked songs, hasMore: \(hasMore)")
        return response
    }

    /// Fetches the next batch of liked songs via continuation.
    /// Returns nil if no more songs are available.
    func getLikedSongsContinuation() async throws -> LikedSongsResponse? {
        guard let token = likedSongsContinuationToken else {
            self.logger.debug("No liked songs continuation token available")
            return nil
        }

        self.logger.info("Fetching liked songs continuation")
        let generation = self.continuationGeneration

        do {
            let continuationData = try await requestContinuation(token, authPolicy: .required)
            // Use playlist continuation parser since VLLM returns playlist format
            let playlistResponse = PlaylistParser.parsePlaylistContinuation(continuationData)
            guard generation == self.continuationGeneration else {
                self.logger.info("Discarding stale liked songs continuation after session reset")
                return nil
            }
            self.likedSongsContinuationToken = playlistResponse.continuationToken
            let hasMore = playlistResponse.hasMore

            // Convert to LikedSongsResponse format
            let response = LikedSongsResponse(
                songs: playlistResponse.tracks,
                continuationToken: playlistResponse.continuationToken
            )

            self.logger.info("Liked songs continuation loaded: \(response.songs.count) songs, hasMore: \(hasMore)")
            return response
        } catch {
            self.logger.warning("Failed to fetch liked songs continuation: \(error.localizedDescription)")
            self.likedSongsContinuationToken = nil
            throw error
        }
    }

    // MARK: - Playlist with Pagination

    /// Fetches playlist details including tracks with pagination support.
    func getPlaylist(id: String) async throws -> PlaylistTracksResponse {
        self.logger.info("Fetching playlist: \(id)")

        // Handle different ID formats:
        // - VL... = playlist (already has prefix)
        // - PL... = playlist (needs VL prefix)
        // - RD... = radio/mix (use as-is)
        // - OLAK... = album (use as-is)
        // - MPRE... = album (use as-is)
        let browseId: String = if id == Playlist.uploadedSongsBrowseID
            || id.hasPrefix("VL")
            || id.hasPrefix("RD")
            || id.hasPrefix("OLAK")
            || id.hasPrefix("MPRE")
            || id.hasPrefix("UC")
        {
            id
        } else if id.hasPrefix("PL") {
            "VL\(id)"
        } else {
            "VL\(id)"
        }

        let body: [String: Any] = [
            "browseId": browseId,
        ]

        let data = try await request("browse", body: body, ttl: APICache.TTL.playlist)

        let response = PlaylistParser.parsePlaylistWithContinuation(data, playlistId: id)

        let hasMore = response.hasMore

        self.logger.info("Parsed playlist '\(response.detail.title)' with \(response.detail.tracks.count) tracks, hasMore: \(hasMore)")
        return response
    }

    /// Fetches all tracks for a playlist using the queue endpoint.
    /// This returns all tracks in a single request without pagination.
    /// More reliable for radio playlists (RDCLAK prefix) where continuation doesn't work correctly.
    func getPlaylistAllTracks(playlistId: String) async throws -> [Song] {
        // Strip VL prefix if present since get_queue uses raw playlist ID
        let rawPlaylistId: String = if playlistId.hasPrefix("VL") {
            String(playlistId.dropFirst(2))
        } else {
            playlistId
        }

        self.logger.info("Fetching all playlist tracks via queue: \(rawPlaylistId)")

        let body: [String: Any] = [
            "playlistId": rawPlaylistId,
        ]

        // No caching for queue endpoint - we want fresh results each time
        let data = try await request("music/get_queue", body: body, ttl: nil)

        let tracks = PlaylistParser.parseQueueTracks(data)
        self.logger.info("Fetched \(tracks.count) tracks from queue endpoint")

        return tracks
    }

    /// Fetches a batch of playlist tracks using the provided continuation token.
    func getPlaylistContinuation(token: String, requiresAuth: Bool) async throws -> PlaylistContinuationResponse {
        self.logger.info("Fetching playlist continuation")

        do {
            let authPolicy: InnerTubeAuthPolicy? = requiresAuth ? .required : nil
            let continuationData = try await requestContinuation(token, authPolicy: authPolicy)
            let response = PlaylistParser.parsePlaylistContinuation(continuationData)
            let hasMore = response.hasMore

            self.logger.info("Playlist continuation loaded: \(response.tracks.count) tracks, hasMore: \(hasMore)")
            return response
        } catch {
            self.logger.warning("Failed to fetch playlist continuation: \(error.localizedDescription)")
            throw error
        }
    }

    /// Fetches artist details including their songs and albums.
    func getArtist(id: String) async throws -> ArtistDetail {
        self.logger.info("Fetching artist: \(id)")

        let body: [String: Any] = [
            "browseId": id,
        ]

        let data = try await request("browse", body: body, ttl: APICache.TTL.artist)

        let topKeys = Array(data.keys)
        self.logger.debug("Artist response top-level keys: \(topKeys)")

        var detail = ArtistParser.parseArtistDetail(data, artistId: id)

        // Artist page top songs don't include duration — fetch via queue endpoint (best-effort)
        let songsNeedingDuration = detail.songs.filter { $0.duration == nil }
        if !songsNeedingDuration.isEmpty {
            do {
                let durations = try await self.fetchSongDurations(videoIds: songsNeedingDuration.map(\.videoId))
                let enrichedSongs = detail.songs.map { song -> Song in
                    if song.duration == nil, let duration = durations[song.videoId] {
                        return Song(
                            id: song.id,
                            title: song.title,
                            artists: song.artists,
                            album: song.album,
                            duration: duration,
                            thumbnailURL: song.thumbnailURL,
                            videoId: song.videoId,
                            hasVideo: song.hasVideo,
                            musicVideoType: song.musicVideoType,
                            likeStatus: song.likeStatus,
                            isInLibrary: song.isInLibrary,
                            feedbackTokens: song.feedbackTokens,
                            audioTrackVideoId: song.audioTrackVideoId
                        )
                    }
                    return song
                }
                detail = ArtistDetail(
                    artist: detail.artist,
                    description: detail.description,
                    songs: enrichedSongs,
                    songsSectionTitle: detail.songsSectionTitle,
                    orderedSections: detail.orderedSections,
                    albums: detail.albums,
                    singles: detail.singles,
                    episodes: detail.episodes,
                    playlistsByArtist: detail.playlistsByArtist,
                    relatedArtists: detail.relatedArtists,
                    podcasts: detail.podcasts,
                    moreEndpoints: detail.moreEndpoints,
                    thumbnailURL: detail.thumbnailURL,
                    channelId: detail.channelId,
                    isSubscribed: detail.isSubscribed,
                    subscriberCount: detail.subscriberCount,
                    subscribedButtonText: detail.subscribedButtonText,
                    unsubscribedButtonText: detail.unsubscribedButtonText,
                    monthlyAudience: detail.monthlyAudience,
                    hasMoreSongs: detail.hasMoreSongs,
                    songsBrowseId: detail.songsBrowseId,
                    songsParams: detail.songsParams,
                    mixPlaylistId: detail.mixPlaylistId,
                    mixVideoId: detail.mixVideoId
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                self.logger.debug("Best-effort duration fetch failed: \(error.localizedDescription)")
            }
        }

        let albumSections = detail.orderedSections.compactMap {
            if case let .albums(albums) = $0.content {
                albums
            } else {
                nil
            }
        }
        let playlistSections = detail.orderedSections.compactMap {
            if case let .playlists(playlists) = $0.content {
                playlists
            } else {
                nil
            }
        }
        let artistSections = detail.orderedSections.compactMap {
            if case let .artists(artists) = $0.content {
                artists
            } else {
                nil
            }
        }
        let artistCount = artistSections.reduce(0) { $0 + $1.count }
        let playlistCount = playlistSections.reduce(0) { $0 + $1.count }
        let albumCount = albumSections.reduce(0) { $0 + $1.count }
        self.logger.info("Parsed artist '\(detail.artist.name)' with \(detail.songs.count) songs, \(albumCount) albums across \(albumSections.count) album sections, \(playlistCount) playlists across \(playlistSections.count) playlist sections and \(artistCount) related artists across \(artistSections.count) artist sections")
        return detail
    }

    /// Fetches durations for a batch of video IDs using the queue endpoint.
    private func fetchSongDurations(videoIds: [String]) async throws -> [String: TimeInterval] {
        guard !videoIds.isEmpty else { return [:] }

        let body: [String: Any] = [
            "videoIds": videoIds,
        ]

        let data = try await request("music/get_queue", body: body, ttl: APICache.TTL.artist)

        var durations: [String: TimeInterval] = [:]
        if let queueDatas = data["queueDatas"] as? [[String: Any]] {
            for queueData in queueDatas {
                guard let content = queueData["content"] as? [String: Any] else { continue }
                // Handle both direct and wrapped renderer structures
                let renderer: [String: Any]? = if let direct = content["playlistPanelVideoRenderer"] as? [String: Any] {
                    direct
                } else if let wrapper = content["playlistPanelVideoWrapperRenderer"] as? [String: Any],
                          let primary = wrapper["primaryRenderer"] as? [String: Any],
                          let wrapped = primary["playlistPanelVideoRenderer"] as? [String: Any]
                {
                    wrapped
                } else {
                    nil
                }
                if let renderer,
                   let videoId = renderer["videoId"] as? String,
                   let lengthText = renderer["lengthText"] as? [String: Any],
                   let runs = lengthText["runs"] as? [[String: Any]],
                   let durationText = runs.first?["text"] as? String,
                   let duration = ParsingHelpers.parseDuration(durationText)
                {
                    durations[videoId] = duration
                }
            }
        }

        self.logger.debug("Fetched durations for \(durations.count)/\(videoIds.count) songs")
        return durations
    }

    /// Fetches all songs for an artist using the songs browse endpoint.
    func getArtistSongs(browseId: String, params: String?) async throws -> [Song] {
        self.logger.info("Fetching artist songs: \(browseId)")

        var body: [String: Any] = [
            "browseId": browseId,
        ]

        if let params {
            body["params"] = params
        }

        let data = try await request("browse", body: body, ttl: APICache.TTL.artist)

        let songs = ArtistParser.parseArtistSongs(data)
        self.logger.info("Parsed \(songs.count) artist songs")
        return songs
    }

    /// Fetches an artist's full discography (`MUSIC_PAGE_TYPE_ARTIST_DISCOGRAPHY`).
    func getArtistDiscography(browseId: String, params: String?) async throws -> [Album] {
        self.logger.info("Fetching artist discography: \(browseId)")

        var body: [String: Any] = [
            "browseId": browseId,
        ]
        if let params {
            body["params"] = params
        }

        let data = try await request("browse", body: body, ttl: APICache.TTL.artist)
        let albums = ArtistParser.parseArtistDiscography(data)
        self.logger.info("Parsed \(albums.count) discography albums")
        return albums
    }

    /// Fetches a filtered artist-page subset (`MUSIC_PAGE_TYPE_ARTIST`) — the
    /// full Latest-episodes listing behind a shelf's "See all". The
    /// authenticated response is a single `gridRenderer` of
    /// `musicMultiRowListItemRenderer` items (including live streams).
    func getArtistEpisodesList(browseId: String, params: String?) async throws -> [ArtistEpisode] {
        self.logger.info("Fetching artist episodes list: \(browseId)")

        var body: [String: Any] = [
            "browseId": browseId,
        ]
        if let params {
            body["params"] = params
        }

        let data = try await request("browse", body: body, ttl: APICache.TTL.artist)
        let episodes = ArtistParser.parseArtistEpisodesGrid(data)
        self.logger.info("Parsed \(episodes.count) episodes")
        return episodes
    }

    // MARK: - Lyrics

    /// Fetches lyrics for a song by video ID.
    /// - Parameter videoId: The video ID of the song
    /// - Returns: Lyrics if available, or Lyrics.unavailable if not
    func getLyrics(videoId: String) async throws -> Lyrics {
        self.logger.info("Fetching lyrics for: \(videoId)")

        // Step 1: Get the lyrics browse ID from the "next" endpoint
        let nextBody: [String: Any] = [
            "videoId": videoId,
            "enablePersistentPlaylistPanel": true,
            "isAudioOnly": true,
            "tunerSettingValue": "AUTOMIX_SETTING_NORMAL",
        ]

        let nextData = try await request("next", body: nextBody)

        guard let lyricsBrowseId = LyricsParser.extractLyricsBrowseId(from: nextData) else {
            self.logger.info("No lyrics available for: \(videoId)")
            return .unavailable
        }

        // Step 2: Fetch the actual lyrics using the browse ID
        let browseBody: [String: Any] = [
            "browseId": lyricsBrowseId,
        ]

        let browseData = try await request("browse", body: browseBody, ttl: APICache.TTL.lyrics)
        let lyrics = LyricsParser.parse(from: browseData)
        self.logger.info("Fetched lyrics for \(videoId): \(lyrics.isAvailable ? "available" : "unavailable")")
        return lyrics
    }

    /// Fetches timed (synced) lyrics for a song from YouTube Music.
    /// Checks the "next" endpoint for timedLyricsModel data, then falls back to browse endpoint for plain lyrics.
    func getTimedLyrics(videoId: String) async throws -> LyricResult {
        self.logger.info("Fetching timed lyrics for: \(videoId)")

        let nextBody: [String: Any] = [
            "videoId": videoId,
            "enablePersistentPlaylistPanel": true,
            "isAudioOnly": true,
            "tunerSettingValue": "AUTOMIX_SETTING_NORMAL",
        ]

        let nextData = try await request("next", body: nextBody)

        // Try to extract timed lyrics first
        if let synced = LyricsParser.extractTimedLyrics(from: nextData) {
            self.logger.info("Found timed lyrics for \(videoId): \(synced.lines.count) lines")
            return .synced(synced)
        }

        // Fall back to plain lyrics via browse endpoint
        if let lyricsBrowseId = LyricsParser.extractLyricsBrowseId(from: nextData) {
            let browseBody: [String: Any] = [
                "browseId": lyricsBrowseId,
            ]
            let browseData = try await request("browse", body: browseBody, ttl: APICache.TTL.lyrics)
            let lyrics = LyricsParser.parse(from: browseData)
            if lyrics.isAvailable {
                self.logger.info("Fell back to plain lyrics for \(videoId)")
                return .plain(lyrics)
            }
        }

        self.logger.info("No timed lyrics available for: \(videoId)")
        return .unavailable
    }

    // MARK: - Radio Queue

    /// Fetches a radio queue (similar songs) based on a video ID.
    /// Uses the "next" endpoint with a radio playlist ID (RDAMVM prefix).
    /// - Parameter videoId: The seed video ID to base the radio on
    /// - Returns: An array of songs forming the radio queue
    func getRadioQueue(videoId: String) async throws -> [Song] {
        self.logger.info("Fetching radio queue for: \(videoId)")

        // Use RDAMVM prefix to request a radio mix based on the song
        let body: [String: Any] = [
            "videoId": videoId,
            "playlistId": "RDAMVM\(videoId)",
            "enablePersistentPlaylistPanel": true,
            "isAudioOnly": true,
            "tunerSettingValue": "AUTOMIX_SETTING_NORMAL",
        ]

        let data = try await request("next", body: body)
        let result = RadioQueueParser.parse(from: data)
        self.logger.info("Fetched radio queue with \(result.songs.count) songs")
        return result.songs
    }

    /// Fetches a mix queue from a playlist ID (e.g., artist mix "RDEM...").
    /// Uses the "next" endpoint with the provided playlist ID.
    /// - Parameters:
    ///   - playlistId: The mix playlist ID (e.g., "RDEM..." for artist mix)
    ///   - startVideoId: Optional starting video ID
    /// - Returns: RadioQueueResult with songs and continuation token for infinite mix
    func getMixQueue(playlistId: String, startVideoId: String?) async throws -> RadioQueueResult {
        self.logger.info("Fetching mix queue for playlist: \(playlistId)")

        var body: [String: Any] = [
            "playlistId": playlistId,
            "enablePersistentPlaylistPanel": true,
            "isAudioOnly": true,
            "tunerSettingValue": "AUTOMIX_SETTING_NORMAL",
        ]

        // Add video ID if provided to start at a specific track
        if let videoId = startVideoId {
            body["videoId"] = videoId
        }

        let data = try await request("next", body: body)
        let result = RadioQueueParser.parse(from: data)
        self.logger.info("Fetched mix queue with \(result.songs.count) songs, hasContinuation: \(result.continuationToken != nil)")
        return result
    }

    /// Fetches more songs for a mix queue using a continuation token.
    /// - Parameter continuationToken: The continuation token from a previous getMixQueue call
    /// - Returns: RadioQueueResult with additional songs and next continuation token
    func getMixQueueContinuation(continuationToken: String) async throws -> RadioQueueResult {
        self.logger.info("Fetching mix queue continuation")

        let body: [String: Any] = [
            "enablePersistentPlaylistPanel": true,
            "isAudioOnly": true,
        ]

        let data = try await requestContinuation(continuationToken, body: body)
        let result = RadioQueueParser.parseContinuation(from: data)
        self.logger.info("Fetched \(result.songs.count) more songs, hasContinuation: \(result.continuationToken != nil)")
        return result
    }

    // MARK: - Song Metadata

    /// Fetches full song metadata including feedbackTokens for library management.
    /// Uses the `next` endpoint to get track details with library status.
    /// - Parameter videoId: The video ID of the song
    /// - Returns: A Song with full metadata including feedbackTokens and inLibrary status
    func getSong(videoId: String) async throws -> Song {
        self.logger.info("Fetching song metadata: \(videoId)")

        // Use the "next" endpoint which returns track info with feedbackTokens
        let body: [String: Any] = [
            "videoId": videoId,
            "enablePersistentPlaylistPanel": true,
            "isAudioOnly": true,
            "tunerSettingValue": "AUTOMIX_SETTING_NORMAL",
        ]

        let data = try await request("next", body: body, ttl: APICache.TTL.songMetadata)
        let song = try SongMetadataParser.parse(data, videoId: videoId)
        self.logger.info("Parsed song '\(song.title)' - inLibrary: \(song.isInLibrary ?? false), hasTokens: \(song.feedbackTokens != nil)")
        return song
    }

    // MARK: - Mood/Genre Category

    /// Fetches content for a moods/genres category page.
    /// These are browse pages that return sections of songs/playlists, not playlist tracks.
    /// - Parameters:
    ///   - browseId: The browse ID (e.g., "FEmusic_moods_and_genres_category")
    ///   - params: Optional params for the category (extracted from navigation button)
    /// - Returns: HomeResponse with sections for the category
    func getMoodCategory(browseId: String, params: String?) async throws -> HomeResponse {
        self.logger.info("Fetching mood category: \(browseId)")

        var body: [String: Any] = [
            "browseId": browseId,
        ]

        if let params {
            body["params"] = params
        }

        let data = try await request("browse", body: body, ttl: APICache.TTL.home)
        let response = HomeResponseParser.parse(data)
        self.logger.info("Mood category loaded: \(response.sections.count) sections")
        return response
    }

    // MARK: - Account Management

    /// Fetches the list of available accounts (primary + brand accounts).
    /// Used for account switching functionality.
    /// - Returns: AccountsListResponse containing all available accounts
    /// - Throws: YTMusicError if not authenticated or request fails
    func fetchAccountsList(allowGuestMode: Bool) async throws -> AccountsListResponse {
        self.logger.info("Fetching accounts list")

        let data = try await request(
            "account/accounts_list",
            body: [:],
            authPolicy: .required,
            allowGuestAuthentication: allowGuestMode
        )
        let response = AccountsListParser.parse(data)

        self.logger.info("Accounts list loaded: \(response.accounts.count) accounts")
        return response
    }

    // MARK: - Like/Library Actions

    /// Rates a song (like/dislike/indifferent).
    /// - Parameters:
    ///   - videoId: The video ID of the song to rate
    ///   - rating: The rating to apply (like, dislike, or indifferent to remove rating)
    func rateSong(videoId: String, rating: LikeStatus) async throws {
        self.logger.info("Rating song \(videoId) with \(rating.rawValue)")

        let body: [String: Any] = [
            "target": ["videoId": videoId],
        ]

        // Endpoint varies by rating type
        let endpoint = switch rating {
        case .like:
            "like/like"
        case .dislike:
            "like/dislike"
        case .indifferent:
            "like/removelike"
        }

        _ = try await self.request(endpoint, body: body)
        self.logger.info("Successfully rated song \(videoId)")

        // Invalidate mutation-affected caches in a single pass
        self.cache.invalidateMutationCaches()
    }

    /// Adds or removes a song from the user's library.
    /// - Parameter feedbackTokens: Tokens obtained from song metadata (use add token to add, remove token to remove)
    func editSongLibraryStatus(feedbackTokens: [String]) async throws {
        guard !feedbackTokens.isEmpty else {
            self.logger.warning("No feedback tokens provided for library edit")
            return
        }

        self.logger.info("Editing song library status with \(feedbackTokens.count) tokens")

        let body: [String: Any] = [
            "feedbackTokens": feedbackTokens,
        ]

        _ = try await self.request("feedback", body: body)
        self.logger.info("Successfully edited library status")

        // Invalidate mutation-affected caches in a single pass
        self.cache.invalidateMutationCaches()
    }

    /// Adds a playlist to the user's library using the like/like endpoint.
    /// This is equivalent to the "Add to Library" action in YouTube Music.
    /// - Parameter playlistId: The playlist ID to add to library
    func subscribeToPlaylist(playlistId: String) async throws {
        self.logger.info("Adding playlist to library: \(playlistId)")

        // Remove VL prefix if present for the API call
        let cleanId = playlistId.hasPrefix("VL") ? String(playlistId.dropFirst(2)) : playlistId

        let body: [String: Any] = [
            "target": ["playlistId": cleanId],
        ]

        _ = try await self.request("like/like", body: body)
        self.logger.info("Successfully added playlist \(playlistId) to library")

        // Invalidate library cache so UI updates
        self.cache.invalidate(matching: "browse:")
    }

    /// Permanently deletes one of the user's own playlists.
    /// - Parameter playlistId: The playlist ID to delete
    func deletePlaylist(playlistId: String) async throws {
        self.logger.info("Deleting playlist: \(playlistId)")

        // Remove VL prefix if present for the API call
        let cleanId = playlistId.hasPrefix("VL") ? String(playlistId.dropFirst(2)) : playlistId

        let body: [String: Any] = [
            "playlistId": cleanId,
        ]

        _ = try await self.request("playlist/delete", body: body)
        self.logger.info("Successfully deleted playlist \(playlistId)")

        self.cache.invalidateMutationCaches()
    }

    /// Fetches the add-to-playlist menu for a song.
    /// - Parameter videoId: The video ID of the song to add
    func getAddToPlaylistOptions(videoId: String) async throws -> AddToPlaylistMenu {
        self.logger.info("Fetching add-to-playlist options for song \(videoId)")

        let body: [String: Any] = [
            "videoIds": [videoId],
        ]

        let data = try await self.request("playlist/get_add_to_playlist", body: body, ttl: APICache.TTL.library)
        let menu = PlaylistParser.parseAddToPlaylistMenu(data)
        self.logger.info("Parsed \(menu.options.count) add-to-playlist options")
        return menu
    }

    /// Creates a playlist and optionally seeds it with songs.
    /// - Parameters:
    ///   - title: Playlist title.
    ///   - description: Optional playlist description.
    ///   - privacyStatus: Desired YouTube playlist privacy setting.
    ///   - videoIds: Initial songs to add to the playlist.
    /// - Returns: The newly-created playlist ID.
    func createPlaylist(
        title: String,
        description: String?,
        privacyStatus: PlaylistPrivacyStatus,
        videoIds: [String]
    ) async throws -> String {
        self.logger.info("Creating playlist: \(title, privacy: .public)")

        var body: [String: Any] = [
            "title": title,
            "privacyStatus": privacyStatus.rawValue,
        ]

        if let description, !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            body["description"] = description
        }

        if !videoIds.isEmpty {
            body["videoIds"] = videoIds
        }

        let data = try await self.request("playlist/create", body: body)
        guard let playlistId = PlaylistParser.parseCreatedPlaylistId(data) else {
            throw YTMusicError.parseError(message: "Missing playlist ID in create playlist response")
        }

        self.logger.info("Successfully created playlist \(playlistId, privacy: .public)")
        self.cache.invalidateMutationCaches()
        return playlistId
    }

    /// Uploads a custom cover image to YouTube Music and applies it to an existing playlist.
    func setPlaylistThumbnail(playlistId: String, imageData: Data, mimeType: String) async throws {
        guard !imageData.isEmpty else { return }
        let cleanPlaylistId = playlistId.hasPrefix("VL") ? String(playlistId.dropFirst(2)) : playlistId
        self.logger.info("Uploading custom thumbnail for playlist \(cleanPlaylistId, privacy: .public)")

        let requestAuth = try await self.transport.authProvider.buildRequestHeaders(authPolicy: .required)
        let brandId = self.brandIdProvider?()
        let thumbnailClientVersion = "1.20261128.03.00"

        let blobId = try await self.uploadPlaylistThumbnailBlob(
            imageData: imageData,
            mimeType: mimeType,
            requestAuth: requestAuth,
            brandId: brandId,
            clientVersion: thumbnailClientVersion
        )

        try await self.applyPlaylistThumbnailBlob(
            blobId: blobId,
            cleanPlaylistId: cleanPlaylistId,
            requestAuth: requestAuth,
            brandId: brandId,
            clientVersion: thumbnailClientVersion
        )

        self.logger.info("Successfully set custom thumbnail for playlist \(cleanPlaylistId, privacy: .public)")
        self.cache.invalidateMutationCaches()
    }

    /// Renames an existing playlist on YouTube Music.
    func renamePlaylist(playlistId: String, title: String) async throws {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            throw YTMusicError.parseError(message: "Playlist name is required")
        }

        let cleanPlaylistId = playlistId.hasPrefix("VL") ? String(playlistId.dropFirst(2)) : playlistId
        self.logger.info("Renaming playlist \(cleanPlaylistId, privacy: .public) to '\(trimmedTitle, privacy: .public)'")

        let body: [String: Any] = [
            "playlistId": cleanPlaylistId,
            "actions": [[
                "action": "ACTION_SET_PLAYLIST_NAME",
                "playlistName": trimmedTitle,
            ]],
        ]

        _ = try await self.request("browse/edit_playlist", body: body)
        self.logger.info("Successfully renamed playlist \(cleanPlaylistId, privacy: .public)")
        self.cache.invalidateMutationCaches()
    }

    private func uploadPlaylistThumbnailBlob(
        imageData: Data,
        mimeType: String,
        requestAuth: InnerTubeAuthHeaders,
        brandId: String?,
        clientVersion: String
    ) async throws -> String {
        guard let startURL = URL(string: "https://music.youtube.com/playlist_image_upload/playlist_custom_thumbnail") else {
            throw YTMusicError.parseError(message: "Invalid thumbnail upload URL")
        }

        // Step 1: Initiate resumable upload to obtain upload slot URL.
        var startRequest = URLRequest(url: startURL)
        startRequest.httpMethod = "POST"
        for (key, value) in requestAuth.headers where key.caseInsensitiveCompare("Content-Type") != .orderedSame {
            startRequest.setValue(value, forHTTPHeaderField: key)
        }
        startRequest.setValue("67", forHTTPHeaderField: "X-Youtube-Client-Name")
        startRequest.setValue(clientVersion, forHTTPHeaderField: "X-Youtube-Client-Version")
        if let brandId, !brandId.isEmpty {
            startRequest.setValue(brandId, forHTTPHeaderField: "X-Goog-PageId")
        }
        startRequest.setValue("start", forHTTPHeaderField: "X-Goog-Upload-Command")
        startRequest.setValue("resumable", forHTTPHeaderField: "X-Goog-Upload-Protocol")
        startRequest.setValue(String(imageData.count), forHTTPHeaderField: "X-Goog-Upload-Header-Content-Length")
        startRequest.setValue(mimeType, forHTTPHeaderField: "X-Goog-Upload-Header-Content-Type")
        startRequest.setValue("cover.jpg", forHTTPHeaderField: "X-Goog-Upload-File-Name")

        let (startData, startResponse) = try await self.transport.session.data(for: startRequest)
        let startStatus = (startResponse as? HTTPURLResponse)?.statusCode ?? -1
        guard let startHTTP = startResponse as? HTTPURLResponse,
              (200 ..< 300).contains(startHTTP.statusCode),
              let uploadURLString = startHTTP.value(forHTTPHeaderField: "X-Goog-Upload-URL"),
              let uploadURL = URL(string: uploadURLString)
        else {
            let bodySnippet = String(data: startData.prefix(200), encoding: .utf8) ?? ""
            throw YTMusicError.parseError(
                message: "Thumbnail upload start failed (HTTP \(startStatus)) \(bodySnippet)"
            )
        }

        // Step 2: Upload image bytes and finalize to get the encrypted blob ID.
        var uploadRequest = URLRequest(url: uploadURL)
        uploadRequest.httpMethod = "POST"
        for (key, value) in requestAuth.headers where key.caseInsensitiveCompare("Content-Type") != .orderedSame {
            uploadRequest.setValue(value, forHTTPHeaderField: key)
        }
        uploadRequest.setValue("67", forHTTPHeaderField: "X-Youtube-Client-Name")
        uploadRequest.setValue(clientVersion, forHTTPHeaderField: "X-Youtube-Client-Version")
        if let brandId, !brandId.isEmpty {
            uploadRequest.setValue(brandId, forHTTPHeaderField: "X-Goog-PageId")
        }
        uploadRequest.setValue("upload, finalize", forHTTPHeaderField: "X-Goog-Upload-Command")
        uploadRequest.setValue("0", forHTTPHeaderField: "X-Goog-Upload-Offset")
        uploadRequest.setValue(mimeType, forHTTPHeaderField: "Content-Type")
        uploadRequest.httpBody = imageData

        let (uploadData, uploadResponse) = try await self.transport.session.data(for: uploadRequest)
        let uploadStatus = (uploadResponse as? HTTPURLResponse)?.statusCode ?? -1
        guard (200 ..< 300).contains(uploadStatus) else {
            let bodySnippet = String(data: uploadData.prefix(200), encoding: .utf8) ?? ""
            throw YTMusicError.parseError(
                message: "Thumbnail upload finalize failed (HTTP \(uploadStatus)) \(bodySnippet)"
            )
        }

        let cleanedJSONData = Self.stripXSSIPrefix(uploadData)
        guard let json = try? JSONSerialization.jsonObject(with: cleanedJSONData) as? [String: Any],
              let blobId = (json["encryptedBlobId"] as? String) ?? (json["playlistScottyEncryptedBlobId"] as? String),
              !blobId.isEmpty
        else {
            let bodySnippet = String(data: uploadData.prefix(200), encoding: .utf8) ?? ""
            throw YTMusicError.parseError(
                message: "Missing blob ID in thumbnail upload response: \(bodySnippet)"
            )
        }

        return blobId
    }

    private func applyPlaylistThumbnailBlob(
        blobId: String,
        cleanPlaylistId: String,
        requestAuth: InnerTubeAuthHeaders,
        brandId: String?,
        clientVersion: String
    ) async throws {
        // Step 3: Bind the uploaded blob ID to the playlist using a current WEB_REMIX clientVersion.
        guard let editURL = URL(string: "\(Self.baseURL)/browse/edit_playlist?prettyPrint=false") else {
            throw YTMusicError.parseError(message: "Invalid edit_playlist URL")
        }

        var context = self.transport.buildContext(authenticated: true, brandId: brandId)
        if var clientDict = context["client"] as? [String: Any] {
            clientDict["clientVersion"] = clientVersion
            context["client"] = clientDict
        }

        let body = Self.buildSetCustomThumbnailBody(
            playlistId: cleanPlaylistId,
            blobId: blobId,
            context: context
        )

        var editRequest = URLRequest(url: editURL)
        editRequest.httpMethod = "POST"
        for (key, value) in requestAuth.headers {
            editRequest.setValue(value, forHTTPHeaderField: key)
        }
        editRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        editRequest.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (editData, editResponse) = try await self.transport.session.data(for: editRequest)
        let editStatus = (editResponse as? HTTPURLResponse)?.statusCode ?? -1
        guard (200 ..< 300).contains(editStatus) else {
            let errorDetail = Self.extractAPIErrorDetail(from: editData)
            throw YTMusicError.parseError(
                message: "edit_playlist HTTP \(editStatus): \(errorDetail)"
            )
        }
    }

    static func buildSetCustomThumbnailBody(
        playlistId: String,
        blobId: String,
        context: [String: Any]
    ) -> [String: Any] {
        let cleanPlaylistId = playlistId.hasPrefix("VL") ? String(playlistId.dropFirst(2)) : playlistId
        return [
            "context": context,
            "playlistId": cleanPlaylistId,
            "actions": [[
                "action": "ACTION_SET_CUSTOM_THUMBNAIL",
                "addedCustomThumbnail": [
                    "playlistScottyEncryptedBlobId": blobId,
                    "imageKey": [
                        "name": "studio_square_thumbnail",
                        "type": "PLAYLIST_IMAGE_TYPE_CUSTOM_THUMBNAIL",
                    ],
                ],
            ]],
        ]
    }

    static func extractAPIErrorDetail(from data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let error = json["error"] as? [String: Any]
        {
            let message = error["message"] as? String
            let status = error["status"] as? String
            if let message, let status {
                return "\(status) — \(message)"
            }
            if let message {
                return message
            }
        }
        let raw = String(data: data.prefix(400), encoding: .utf8) ?? ""
        return raw.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripXSSIPrefix(_ data: Data) -> Data {
        guard let text = String(data: data, encoding: .utf8) else { return data }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix(")]}'") {
            if let newlineIndex = trimmed.firstIndex(of: "\n") {
                return Data(trimmed[trimmed.index(after: newlineIndex)...].utf8)
            }
        }
        return data
    }

    /// Adds a song to an existing playlist.
    /// - Parameters:
    ///   - videoId: The video ID to add
    ///   - playlistId: The destination playlist ID
    ///   - allowDuplicate: Reserved for future duplicate-confirmation UI; YouTube Music handles de-duping server-side.
    func addSongToPlaylist(videoId: String, playlistId: String, allowDuplicate _: Bool = false) async throws {
        self.logger.info("Adding song \(videoId) to playlist \(playlistId)")

        let cleanPlaylistId = playlistId.hasPrefix("VL") ? String(playlistId.dropFirst(2)) : playlistId
        let body: [String: Any] = [
            "playlistId": cleanPlaylistId,
            "actions": [[
                "action": "ACTION_ADD_VIDEO",
                "addedVideoId": videoId,
            ]],
        ]

        _ = try await self.request("browse/edit_playlist", body: body)
        self.logger.info("Successfully added song \(videoId) to playlist \(playlistId)")

        self.cache.invalidateMutationCaches()
    }

    /// Removes a song from a playlist.
    /// - Parameters:
    ///   - videoId: The video ID to remove
    ///   - setVideoId: The playlist-item-specific identifier YouTube Music assigns to
    ///     each track occurrence, required to remove the correct instance (a song can
    ///     appear more than once in a playlist).
    ///   - playlistId: The playlist ID to remove from
    func removeSongFromPlaylist(videoId: String, setVideoId: String, playlistId: String) async throws {
        self.logger.info("Removing song \(videoId) from playlist \(playlistId)")

        let cleanPlaylistId = playlistId.hasPrefix("VL") ? String(playlistId.dropFirst(2)) : playlistId
        let body: [String: Any] = [
            "playlistId": cleanPlaylistId,
            "actions": [[
                "action": "ACTION_REMOVE_VIDEO",
                "removedVideoId": videoId,
                "setVideoId": setVideoId,
            ]],
        ]

        _ = try await self.request("browse/edit_playlist", body: body)
        self.logger.info("Successfully removed song \(videoId) from playlist \(playlistId)")

        self.cache.invalidateMutationCaches()
    }

    /// Removes a playlist from the user's library using the like/removelike endpoint.
    /// This is equivalent to the "Remove from Library" action in YouTube Music.
    /// - Parameter playlistId: The playlist ID to remove from library
    func unsubscribeFromPlaylist(playlistId: String) async throws {
        self.logger.info("Removing playlist from library: \(playlistId)")

        // Remove VL prefix if present for the API call
        let cleanId = playlistId.hasPrefix("VL") ? String(playlistId.dropFirst(2)) : playlistId

        let body: [String: Any] = [
            "target": ["playlistId": cleanId],
        ]

        _ = try await self.request("like/removelike", body: body)
        self.logger.info("Successfully removed playlist \(playlistId) from library")

        // Invalidate library cache so UI updates
        self.cache.invalidate(matching: "browse:")
    }

    // MARK: - Podcast ID Conversion

    /// Converts a podcast show ID (MPSPP prefix) to a playlist ID (PL prefix) for the like/unlike API.
    /// - Podcast show IDs use "MPSPP" + "L" + {idSuffix}, e.g. "MPSPPLXz2p9...".
    /// - The corresponding playlist ID is "PL" + {idSuffix}, e.g. "PLXz2p9...".
    /// - We strip "MPSPP" (5 chars) leaving "LXz2p9...", then prepend "P" to get "PLXz2p9...".
    /// - Parameter showId: The podcast show ID to convert
    /// - Returns: The playlist ID for the like API
    /// - Throws: YTMusicError.invalidInput if the ID format is invalid
    private func convertPodcastShowIdToPlaylistId(_ showId: String) throws -> String {
        guard showId.hasPrefix("MPSPP") else {
            self.logger.warning("ShowId does not have MPSPP prefix, using as-is: \(showId)")
            return showId
        }

        let suffix = String(showId.dropFirst(5)) // "LXz2p9..."

        guard !suffix.isEmpty else {
            self.logger.error("Invalid podcast show ID (missing suffix after MPSPP): \(showId)")
            throw YTMusicError.invalidInput("Invalid podcast show ID: \(showId)")
        }

        guard suffix.hasPrefix("L") else {
            self.logger.error("Invalid podcast show ID (suffix must start with 'L'): \(showId)")
            throw YTMusicError.invalidInput("Invalid podcast show ID format: \(showId)")
        }

        return "P" + suffix // "P" + "LXz2p9..." = "PLXz2p9..."
    }

    /// Subscribes to a podcast show (adds to library).
    /// This uses the like/like endpoint with the playlist ID (PL prefix).
    /// Podcast shows have an MPSPP prefix that maps to PL for the like API.
    /// - Parameter showId: The podcast show ID (MPSPP prefix)
    func subscribeToPodcast(showId: String) async throws {
        self.logger.info("Subscribing to podcast: \(showId)")

        let playlistId = try self.convertPodcastShowIdToPlaylistId(showId)

        let body: [String: Any] = [
            "target": ["playlistId": playlistId],
        ]

        _ = try await self.request("like/like", body: body)
        self.logger.info("Successfully subscribed to podcast \(showId)")

        // Invalidate library cache so UI updates
        self.cache.invalidate(matching: "browse:")
    }

    /// Unsubscribes from a podcast show (removes from library).
    /// This uses the like/removelike endpoint with the playlist ID (PL prefix).
    /// Podcast shows have an MPSPP prefix that maps to PL for the like API.
    /// - Parameter showId: The podcast show ID (MPSPP prefix)
    func unsubscribeFromPodcast(showId: String) async throws {
        self.logger.info("Unsubscribing from podcast: \(showId)")

        let playlistId = try self.convertPodcastShowIdToPlaylistId(showId)

        let body: [String: Any] = [
            "target": ["playlistId": playlistId],
        ]

        self.logger.debug("Calling like/removelike with playlistId=\(playlistId)")
        _ = try await self.request("like/removelike", body: body)
        self.logger.info("Successfully unsubscribed from podcast \(showId)")

        // Invalidate library cache so UI updates
        self.cache.invalidate(matching: "browse:")
    }

    /// Subscribes to an artist by channel ID.
    /// This is equivalent to the "Subscribe" action in YouTube Music.
    /// - Parameter channelId: The channel ID of the artist (e.g., UCxxxxx)
    func subscribeToArtist(channelId: String) async throws {
        self.logger.info("Subscribing to artist: \(channelId)")

        let body: [String: Any] = [
            "channelIds": [channelId],
        ]

        _ = try await self.request("subscription/subscribe", body: body)
        self.logger.info("Successfully subscribed to artist \(channelId)")

        // Invalidate artist cache so UI updates
        self.cache.invalidate(matching: "browse:")
    }

    /// Unsubscribes from an artist by channel ID.
    /// This is equivalent to the "Unsubscribe" action in YouTube Music.
    /// - Parameter channelId: The channel ID of the artist (e.g., UCxxxxx)
    func unsubscribeFromArtist(channelId: String) async throws {
        self.logger.info("Unsubscribing from artist: \(channelId)")

        let body: [String: Any] = [
            "channelIds": [channelId],
        ]

        _ = try await self.request("subscription/unsubscribe", body: body)
        self.logger.info("Successfully unsubscribed from artist \(channelId)")

        // Invalidate artist cache so UI updates
        self.cache.invalidate(matching: "browse:")
    }

    // MARK: - Private Methods

    private func authPolicy(forEndpoint endpoint: String, body: [String: Any]) -> InnerTubeAuthPolicy {
        if Self.authRequiredActionEndpoints.contains(endpoint) {
            return .required
        }

        if endpoint == "browse", let browseId = body["browseId"] as? String {
            if Self.authRequiredBrowseIds.contains(browseId)
                || browseId == LikedMusicPlaylist.browseID
                || browseId.hasPrefix("MPLAUC")
                || browseId == Playlist.uploadedSongsBrowseID
            {
                return .required
            }
        }

        return .optional
    }

    private func cacheScope(authenticated: Bool) -> String {
        guard authenticated else { return "guest" }
        if let accountScope = self.accountScopeProvider?(), !accountScope.isEmpty {
            return accountScope
        }
        let brandId = self.brandIdProvider?() ?? ""
        return brandId.isEmpty ? "primary" : brandId
    }

    private static let authRequiredBrowseIds: Set<String> = [
        "FEmusic_liked_playlists",
        "FEmusic_liked_albums",
        "FEmusic_liked_videos",
        "FEmusic_history",
        "FEmusic_library_landing",
        "FEmusic_library_artists",
        "FEmusic_library_corpus_artists",
        "FEmusic_library_corpus_track_artists",
        "FEmusic_library_songs",
        "FEmusic_recently_played",
        "FEmusic_offline",
        "FEmusic_library_privately_owned_landing",
        "FEmusic_library_privately_owned_tracks",
        "FEmusic_library_privately_owned_albums",
        "FEmusic_library_privately_owned_artists",
    ]

    private static let authRequiredActionEndpoints: Set<String> = [
        "like/like",
        "like/dislike",
        "like/removelike",
        "feedback",
        "subscription/subscribe",
        "subscription/unsubscribe",
        "playlist/get_add_to_playlist",
        "browse/edit_playlist",
        "playlist/create",
        "playlist/delete",
        "account/account_menu",
        "account/accounts_list",
        "notification/get_notification_menu",
        "stats/watchtime",
    ]

    /// Makes a request to the API with optional authentication, caching, coalescing, and retry.
    private func request(
        _ endpoint: String,
        body: [String: Any],
        ttl: TimeInterval? = nil,
        bypassCache: Bool = false,
        authPolicy explicitAuthPolicy: InnerTubeAuthPolicy? = nil,
        allowGuestAuthentication: Bool = false
    ) async throws -> [String: Any] {
        let authPolicy = explicitAuthPolicy ?? self.authPolicy(forEndpoint: endpoint, body: body)
        return try await self.transport.request(
            endpoint,
            body: body,
            cache: self.cache,
            ttl: ttl,
            retry: true,
            bypassCache: bypassCache,
            authPolicy: authPolicy,
            allowGuestAuthentication: allowGuestAuthentication,
            brandId: self.brandIdProvider?(),
            cacheScope: { authenticated in
                self.cacheScope(authenticated: authenticated)
            },
            perform: { endpoint, fullBody, requestAuth in
                try await self.performRequest(endpoint, fullBody: fullBody, requestAuth: requestAuth)
            }
        )
    }

    /// Performs the actual network request using the resolved API key,
    /// refreshing the key once if the server rejects it mid-session (HTTP 400).
    private func performRequest(
        _ endpoint: String,
        fullBody: [String: Any],
        requestAuth: InnerTubeAuthHeaders
    ) async throws -> [String: Any] {
        try self.transport.authProvider.validateAuthIdentity(
            authenticated: requestAuth.authenticated,
            generation: requestAuth.authIdentityGeneration,
            allowGuestAuthentication: requestAuth.allowsGuestAuthentication
        )
        let apiKey = try await self.resolveAPIKey()
        do {
            return try await self.transport.performRequest(
                endpoint,
                fullBody: fullBody,
                requestAuth: requestAuth,
                queryItems: [
                    URLQueryItem(name: "key", value: apiKey),
                    URLQueryItem(name: "prettyPrint", value: "false"),
                ]
            )
        } catch YTMusicError.apiError(_, code: 400) {
            self.logger.info("Refreshing YouTube Music API key after HTTP 400 for \(endpoint)")
            self.apiKeyResolver.invalidate()
            let refreshedKey = try await self.apiKeyResolver.resolve(forceRefresh: true)
            guard refreshedKey != apiKey else {
                throw YTMusicError.apiError(message: "HTTP 400", code: 400)
            }
            return try await self.transport.performRequest(
                endpoint,
                fullBody: fullBody,
                requestAuth: requestAuth,
                queryItems: [
                    URLQueryItem(name: "key", value: refreshedKey),
                    URLQueryItem(name: "prettyPrint", value: "false"),
                ]
            )
        }
    }

    /// Resolves the current YouTube Music web client API key without storing a concrete key in source.
    private func resolveAPIKey() async throws -> String {
        try await self.apiKeyResolver.resolve()
    }
}
