// swiftlint:disable file_length
import AppKit
import CoreSpotlight
import SwiftUI

extension Notification.Name {
    static let openMusicDestinationFromURL = Notification.Name("KasetOpenMusicDestinationFromURL")
}

extension EnvironmentValues {
    @Entry var searchFocusTrigger: Binding<Bool> = .constant(false)
}

extension EnvironmentValues {
    @Entry var sidebarNavigationReselectGenerations: Binding<[NavigationItem: Int]> = .constant([:])
}

extension EnvironmentValues {
    @Entry var navigationSelection: Binding<NavigationItem?> = .constant(nil)
}

extension EnvironmentValues {
    @Entry var showCommandBar: Binding<Bool> = .constant(false)
}

extension EnvironmentValues {
    @Entry var showWhatsNew: Binding<Bool> = .constant(false)
}

extension EnvironmentValues {
    @Entry var usesLegacyMacOS15UI = false
}

extension EnvironmentValues {
    @Entry var libraryViewModel: LibraryViewModel?
}

// MARK: - PlaylistDeletionAction

struct PlaylistDeletionAction: Equatable {
    let id: UUID
    private let handler: () -> Void

    init(id: UUID = UUID(), handler: @escaping () -> Void) {
        self.id = id
        self.handler = handler
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
    }

    func callAsFunction() {
        self.handler()
    }
}

extension EnvironmentValues {
    @Entry var onPlaylistDeleted: PlaylistDeletionAction?
}

// MARK: - KasetApp

/// Main entry point for the Kaset macOS application.
@main
struct KasetApp: App {
    /// App delegate for lifecycle management (background playback).
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @Environment(\.openWindow) private var openWindow

    @State private var authService: AuthService
    @State private var webKitManager = WebKitManager.shared
    @State private var playerService: PlayerService
    @State private var youtubePlayerService: YouTubePlayerService
    @State private var playbackArbiter: PlaybackArbiter
    @State private var sharedClient: any YTMusicClientProtocol
    @State private var sharedYouTubeClient: any YouTubeClientProtocol
    @State private var notificationService: NotificationService?
    @State private var updaterService = UpdaterService()
    @State private var favoritesManager = FavoritesManager.shared
    @State private var sidebarPinnedItemsManager = SidebarPinnedItemsManager.shared
    @State private var likeStatusManager = SongLikeStatusManager.shared
    @State private var accountService: AccountService?
    @State private var scrobblingCoordinator: ScrobblingCoordinator
    @State private var nowPlayingTracklistProvider: NowPlayingTracklistProvider
    @State private var syncedLyricsService: SyncedLyricsService
    @State private var miniPlayerCoordinator: MiniPlayerLifecycleCoordinator
    @State private var equalizerService = EqualizerService.shared
    @State private var settings = SettingsManager.shared
    @State private var podcastsAvailabilityService = PodcastsAvailabilityService()
    @State private var widgetSnapshotService: WidgetSnapshotService

    /// Triggers search field focus when set to true.
    @State private var searchFocusTrigger = false

    @State private var textInputFocusState = TextInputFocusState()

    @State private var sidebarNavigationReselectGenerations: [NavigationItem: Int] = [:]

    /// Current navigation selection for keyboard navigation.
    @State private var navigationSelection: NavigationItem? = SettingsManager.shared.launchNavigationItem

    /// Current navigation selection for the YouTube (video) experience.
    @State private var youtubeNavigationSelection: YouTubeNavigationItem? = .home

    /// Monotonic command request consumed by `MainWindow` to refresh the active Home feed.
    @State private var homeRefreshRequestID = 0

    /// Whether the command bar is visible.
    @State private var showCommandBar = false

    /// Whether the "What's New" sheet should be shown.
    @State private var showWhatsNew = false

    /// Incoming app URLs received before auth initialization and guest-startup
    /// cleanup complete. These are replayed only after guest cleanup has run so
    /// cleanup cannot erase URL-started playback.
    @State private var pendingIncomingURLs: [URL] = []
    @State private var pendingLocalFileURLs: [URL] = []

    @State private var didCompleteStartupPlaybackCleanup = false

    // swiftlint:disable:next function_body_length
    init() {
        Bundle.enableAppLocalizationOverride()

        let auth = AuthService()
        let webkit = WebKitManager.shared
        let player = PlayerService()

        // Use mock client in UI test mode, real client otherwise
        let realClient = YTMusicClient(authService: auth, webKitManager: webkit)
        #if DEBUG
            let client: YTMusicClientProtocol = if UITestConfig.isUITestMode {
                MockUITestYTMusicClient()
            } else {
                realClient
            }
        #else
            let client: YTMusicClientProtocol = realClient
        #endif

        // Wire up dependencies
        player.setYTMusicClient(client)
        player.setAuthService(auth)
        SongLikeStatusManager.shared.setClient(client)

        // Set shared instance for AppleScript access
        PlayerService.shared = player

        // Create account service
        let account = AccountService(ytMusicClient: client, authService: auth, webKitManager: webkit)
        let beginAccountBoundary: @MainActor @Sendable () -> Void = {
            LibraryMutationActions.beginAccountBoundary()
        }
        let endAccountBoundary: @MainActor @Sendable () -> Void = {
            LibraryMutationActions.endAccountBoundary()
        }
        let drainAccountBoundary: @MainActor @Sendable () async -> Void = {
            await LibraryMutationActions.awaitAccountBoundaryDrain()
        }
        auth.setAccountBoundaryHandlers(
            willBegin: beginAccountBoundary,
            didEnd: endAccountBoundary,
            drain: drainAccountBoundary
        )
        account.setAccountBoundaryHandlers(
            willBegin: beginAccountBoundary,
            didEnd: endAccountBoundary,
            drain: drainAccountBoundary
        )

        // Wire up brand account provider so API requests use the correct account
        realClient.brandIdProvider = { [weak account] in
            account?.currentBrandId
        }
        realClient.accountScopeProvider = { [weak account] in
            account?.currentAccountScopeID
        }

        // YouTube (video) client — same login, www.youtube.com origin
        let realYouTubeClient = YouTubeClient(authService: auth, webKitManager: webkit, askFeatureEnabled: true)
        realYouTubeClient.brandIdProvider = { [weak account] in
            account?.currentBrandId
        }
        realYouTubeClient.accountCacheIdentityProvider = { [weak account] in
            account?.currentAccount?.cacheIdentity
        }
        realYouTubeClient.askAccountBindingProvider = { [weak account] in
            guard let account,
                  let currentAccount = account.currentAccount,
                  currentAccount.isPrimary,
                  account.verifiedAccountId == currentAccount.id,
                  let scopeID = account.currentAccountScopeID
            else {
                return nil
            }
            return YouTubeAskAccountBinding(scopeID: scopeID)
        }
        #if DEBUG
            let youtubeClient: YouTubeClientProtocol = if UITestConfig.isUITestMode {
                MockUITestYouTubeClient()
            } else {
                realYouTubeClient
            }
        #else
            let youtubeClient: YouTubeClientProtocol = realYouTubeClient
        #endif

        // YouTube video playback service + the one-audio-source arbiter
        let youtubePlayer = YouTubePlayerService(webKitManager: webkit)
        youtubePlayer.youtubeClient = youtubeClient
        let arbiter = PlaybackArbiter(playerService: player, youtubePlayerService: youtubePlayer)

        if !UITestConfig.isUITestMode, !UITestConfig.isRunningUnitTests {
            Task {
                await InnerTubeStreamResolver.shared.prewarmVisitorData()
            }
            Task {
                await HLSManifestCache.shared.prewarmConnection()
            }
        }

        _authService = State(initialValue: auth)
        _webKitManager = State(initialValue: webkit)
        _playerService = State(initialValue: player)
        _youtubePlayerService = State(initialValue: youtubePlayer)
        _playbackArbiter = State(initialValue: arbiter)
        _sharedClient = State(initialValue: client)
        _sharedYouTubeClient = State(initialValue: youtubeClient)
        let syncedLyrics = SyncedLyricsService(
            providers: [
                YTMusicSyncedProvider(client: client),
                LRCLibProvider(),
            ],
            plainFallbackProviders: [LyricsOvhProvider()],
            usesOfflineSidecarCache: true
        )
        _syncedLyricsService = State(initialValue: syncedLyrics)
        let miniPlayerCoordinator = MiniPlayerLifecycleCoordinator(
            playerService: player,
            client: client,
            syncedLyricsService: syncedLyrics,
            authService: auth
        )
        _miniPlayerCoordinator = State(initialValue: miniPlayerCoordinator)
        _notificationService = State(initialValue: NotificationService(playerService: player))
        _accountService = State(initialValue: account)

        // Playback-UI tracklist provider: owns seek-bar segmentation for the current item and is
        // driven by the player, so segments show even without Last.fm connected. Scrobbling keeps
        // its provisional classification state but shares the same cached/coalescing parser.
        let mixTracklistParser = MixTracklistParser(youTubeClient: youtubeClient)
        let tracklistProvider = NowPlayingTracklistProvider(parser: mixTracklistParser)
        player.setNowPlayingTracklistProvider(tracklistProvider)
        _nowPlayingTracklistProvider = State(initialValue: tracklistProvider)

        // Create the scrobbling coordinator with the shared parser. Its classification lifecycle is
        // intentionally independent from the current-item UI provider.
        let lastFMService = LastFMService(credentialStore: KeychainCredentialStore())
        let listenBrainzService = ListenBrainzService(credentialStore: KeychainCredentialStore())
        let scrobblingCoordinator = ScrobblingCoordinator(
            playerService: player,
            services: [lastFMService, listenBrainzService],
            mixTracklistParser: mixTracklistParser
        )
        scrobblingCoordinator.restoreAuthState()
        scrobblingCoordinator.startMonitoring()
        _scrobblingCoordinator = State(initialValue: scrobblingCoordinator)

        let widgetSnapshotService = WidgetSnapshotService(
            playerService: player,
            youtubePlayerService: youtubePlayer,
            playbackArbiter: arbiter
        )
        _widgetSnapshotService = State(initialValue: widgetSnapshotService)

        // Wire up PlayerService to AppDelegate immediately (not in onAppear)
        // This ensures playerService is available for lifecycle events like queue restoration
        self.appDelegate.playerService = player
        self.appDelegate.scrobblingCoordinator = scrobblingCoordinator
        self.appDelegate.widgetSnapshotService = widgetSnapshotService

        if UITestConfig.isUITestMode {
            DiagnosticsLogger.ui.info("App launched in UI Test mode")
        }

        // Compile ad-blocking content rules at startup (async, non-blocking)
        Task { @MainActor in
            await AdBlockService.compile()
        }

        if !UITestConfig.isRunningUnitTests {
            Self.syncAudioPlaybackSettings()
            miniPlayerCoordinator.startObserving()
            widgetSnapshotService.start()
            _ = ICloudSyncService.shared
            _ = GlobalHotKeyService.shared
        }
    }

    /// Keeps `NativeAudioPlayer` and `NativeVideoPlayer` synchronized with
    /// crossfade and loudness normalization preferences in `SettingsManager`.
    @MainActor
    private static func syncAudioPlaybackSettings() {
        let settings = SettingsManager.shared
        let audioPlayer = NativeAudioPlayer.shared
        let videoPlayer = NativeVideoPlayer.shared

        audioPlayer.crossfadeEnabled = settings.crossfadeEnabled
        audioPlayer.crossfadeDuration = settings.crossfadeDuration
        audioPlayer.loudnessNormalizationEnabled = settings.loudnessNormalizationEnabled
        videoPlayer.loudnessNormalizationEnabled = settings.loudnessNormalizationEnabled

        withObservationTracking {
            _ = settings.crossfadeEnabled
            _ = settings.crossfadeDuration
            _ = settings.loudnessNormalizationEnabled
        } onChange: {
            Task { @MainActor in
                Self.syncAudioPlaybackSettings()
            }
        }
    }

    var body: some Scene {
        self.configuredMainScene()

        Settings {
            SettingsView()
                .id(self.settings.contentLanguage)
                .tint(self.settings.accentColor)
                .environment(\.locale, self.settings.contentLanguage.locale)
                .environment(self.authService)
                .environment(self.accountService)
                .environment(self.updaterService)
                .environment(self.scrobblingCoordinator)
                .environment(self.equalizerService)
        }

        WindowGroup(
            String(localized: "DeArrow Titles"),
            id: DearrowTitlesWindow.windowID,
            for: DearrowTitlesWindowContext.self
        ) { $context in
            if let context {
                DearrowTitlesWindow(context: context)
                    .tint(self.settings.accentColor)
                    .environment(\.locale, self.settings.contentLanguage.locale)
                    .environment(\.usesLegacyMacOS15UI, self.settings.useLegacyMacOS15UI)
                    .environment(self.youtubePlayerService)
            }
        }
        .defaultSize(width: 460, height: 500)
        .windowResizability(.contentMinSize)
        .commands {
            // Check for Updates command in app menu
            CommandGroup(after: .appInfo) {
                Button(String(localized: "Check for Updates...")) {
                    self.updaterService.checkForUpdates()
                }
                .disabled(!self.updaterService.canCheckForUpdates)
            }

            // Open local audio/video file
            CommandGroup(after: .newItem) {
                Button(String(localized: "Open File...")) {
                    LocalFileOpenPanel.present()
                }
                .keyboardShortcut("o", modifiers: .command)
            }

            // Playback commands — routed to whichever player is active
            // (the YouTube video player when it played last, music otherwise).
            CommandMenu("Playback") {
                // Play/Pause - Space
                Button(self.activePlayerIsPlaying ? "Pause" : "Play") {
                    if self.playbackArbiter.routesMediaKeysToVideo {
                        self.youtubePlayerService.playPause()
                    } else {
                        Task {
                            await self.playerService.playPause()
                        }
                    }
                }
                .keyboardShortcut(self.playbackShortcut(.space, modifiers: []))
                .disabled(self.shouldDisablePlaybackCommand)

                // YouTube video seek - ← / →
                Button(String(localized: "Back 30 Seconds")) {
                    self.youtubePlayerService.seekBackward()
                }
                .keyboardShortcut(self.playbackShortcut(.leftArrow, modifiers: []))
                .disabled(self.shouldDisableVideoSeekCommands)

                Button(String(localized: "Forward 30 Seconds")) {
                    self.youtubePlayerService.seekForward()
                }
                .keyboardShortcut(self.playbackShortcut(.rightArrow, modifiers: []))
                .disabled(self.shouldDisableVideoSeekCommands)

                Divider()

                // Next Track - ⌘→
                Button(String(localized: "Next")) {
                    if self.playbackArbiter.routesMediaKeysToVideo {
                        Task {
                            await self.youtubePlayerService.skipForward()
                        }
                    } else {
                        Task {
                            await self.playerService.next()
                        }
                    }
                }
                .keyboardShortcut(self.playbackShortcut(.rightArrow, modifiers: .command))
                .disabled(self.shouldDisableTrackNavigationCommands)

                // Previous Track - ⌘←
                Button(String(localized: "Previous")) {
                    if self.playbackArbiter.routesMediaKeysToVideo {
                        self.youtubePlayerService.skipBackward()
                    } else {
                        Task {
                            await self.playerService.previous()
                        }
                    }
                }
                .keyboardShortcut(self.playbackShortcut(.leftArrow, modifiers: .command))
                .disabled(self.shouldDisableTrackNavigationCommands)

                Divider()

                // Volume Up - ⌘↑
                Button(String(localized: "Volume Up")) {
                    Task {
                        await self.playerService.setVolume(min(1.0, self.playerService.volume + 0.1))
                    }
                }
                .keyboardShortcut(self.playbackShortcut(.upArrow, modifiers: .command))

                // Volume Down - ⌘↓
                Button(String(localized: "Volume Down")) {
                    Task {
                        await self.playerService.setVolume(max(0.0, self.playerService.volume - 0.1))
                    }
                }
                .keyboardShortcut(self.playbackShortcut(.downArrow, modifiers: .command))

                // Mute
                Button(self.playerService.isMuted ? "Unmute" : "Mute") {
                    Task {
                        await self.playerService.toggleMute()
                    }
                }

                Divider()

                // Shuffle - ⌘S
                Button(self.playerService.shuffleEnabled ? "Shuffle Off" : "Shuffle On") {
                    self.playerService.toggleShuffle()
                }
                .keyboardShortcut("s", modifiers: .command)

                // Repeat - ⌘R
                Button(self.repeatModeLabel) {
                    self.playerService.cycleRepeatMode()
                }
                .keyboardShortcut("r", modifiers: .command)

                // Refresh video playback - ⌘⌥R. Recovers a stuck/black player
                // after a network interruption, reloading at the same position.
                Button(String(localized: "Refresh")) {
                    self.youtubePlayerService.refreshCurrentVideo()
                }
                .keyboardShortcut("r", modifiers: [.command, .option])

                Divider()

                // Lyrics - ⌘L
                Button(self.playerService.showLyrics ? "Hide Lyrics" : "Show Lyrics") {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        self.playerService.showLyrics.toggle()
                    }
                }
                .keyboardShortcut("l", modifiers: .command)
            }

            // Navigation commands - replace default sidebar toggle
            // Each routes to the active source's equivalent destination.
            CommandGroup(replacing: .sidebar) {
                Button(String(localized: "Refresh")) {
                    self.homeRefreshRequestID += 1
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!self.canRefreshHome)

                Divider()

                // Home - ⌘1
                Button(String(localized: "Home")) {
                    if self.settings.appSource == .video {
                        self.youtubeNavigationSelection = .home
                    } else {
                        self.navigationSelection = .home
                    }
                }
                .keyboardShortcut("1", modifiers: .command)

                // Explore - ⌘2
                Button(String(localized: "Explore")) {
                    if self.settings.appSource == .video {
                        self.youtubeNavigationSelection = .explore
                    } else {
                        self.navigationSelection = .explore
                    }
                }
                .keyboardShortcut("2", modifiers: .command)

                // Library - ⌘3
                Button(String(localized: "Library")) {
                    if self.settings.appSource == .video {
                        self.youtubeNavigationSelection = .playlists
                    } else {
                        self.navigationSelection = .library
                    }
                }
                .keyboardShortcut("3", modifiers: .command)

                Divider()

                // Switch Source - ⌘⇧Y
                Button(self.settings.appSource == .music ? "Switch to YouTube" : "Switch to Music") {
                    if self.settings.appSource == .video {
                        // Pause a docked video in place — no pop-out handoff.
                        self.youtubePlayerService.prepareForSourceSwitch()
                    }
                    withAnimation(.easeInOut(duration: 0.2)) {
                        self.settings.appSource = self.settings.appSource == .music ? .video : .music
                    }
                }
                .keyboardShortcut("y", modifiers: [.command, .shift])

                // Toggle Offline Mode - ⌘⌥O
                Button(self.settings.isOfflineModeEnabled ? String(localized: "Disable Offline Mode") : String(localized: "Enable Offline Mode")) {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        self.settings.isOfflineModeEnabled.toggle()
                    }
                }
                .keyboardShortcut("o", modifiers: [.command, .option])

                Divider()

                // Search - ⌘F
                Button(String(localized: "Search")) {
                    if self.settings.appSource == .video {
                        self.youtubeNavigationSelection = .search
                        return
                    }
                    self.activateMusicSearch()
                }
                .keyboardShortcut("f", modifiers: .command)

                // Command Bar - ⌘K
                if PlatformCapabilities.supportsCommandBar(usesLegacyMacOS15UI: self.settings.useLegacyMacOS15UI) {
                    Button(String(localized: "Command Bar")) {
                        self.showCommandBar = true
                    }
                    .keyboardShortcut("k", modifiers: .command)
                }

                Divider()

                // Float on Top — only togglable while the video is popped out and
                // not mid-fullscreen (fullscreen owns the window level).
                Toggle(String(localized: "Float on Top"), isOn: self.$settings.keepYouTubeVideoOnTop)
                    .disabled(self.youtubePlayerService.surfaceLocation != .floating
                        || self.youtubePlayerService.isWindowFullscreen)
            }

            // Window menu - show main window
            CommandGroup(after: .windowArrangement) {
                Button(String(localized: "Switch to Mini Player")) {
                    if self.playerService.isMiniPlayerVisible,
                       self.playerService.miniPlayerMode == .switchFromMainWindow
                    {
                        _ = self.playerService.closeMiniPlayer()
                    } else {
                        self.playerService.openMiniPlayer(mode: .switchFromMainWindow)
                    }
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])

                Divider()

                Button(String(localized: "Kaset++")) {
                    self.showMainWindow()
                }
                .keyboardShortcut("0", modifiers: .command)
            }

            // Help menu - What's New
            CommandGroup(after: .appInfo) {
                Divider()
                Button(String(localized: "What's New in Kaset++")) {
                    self.showWhatsNew = true
                }
            }
        }
    }
}

// MARK: - KasetApp Helpers

extension KasetApp {
    private func configuredMainScene() -> some Scene {
        self.miniPlayerCoordinator.updateOpenWindowAction(self.openWindow)
        return Window("Kaset++", id: "main") {
            // Skip UI during unit tests to prevent window spam
            if UITestConfig.isRunningUnitTests, !UITestConfig.isUITestMode {
                Color.clear
                    .frame(width: 1, height: 1)
            } else {
                self.configuredMainWindowContent()
            }
        }
        .defaultSize(width: MainWindowLayout.defaultWidth, height: MainWindowLayout.defaultHeight)
        .windowResizability(.contentMinSize)
        .handlesExternalEvents(matching: ["*"])
    }

    private func configuredMainWindowRoot() -> some View {
        MainWindow(
            navigationSelection: self.$navigationSelection,
            youtubeNavigationSelection: self.$youtubeNavigationSelection,
            homeRefreshRequestID: self.$homeRefreshRequestID,
            didCompleteStartupPlaybackCleanup: self.$didCompleteStartupPlaybackCleanup,
            client: self.sharedClient,
            youtubeClient: self.sharedYouTubeClient
        )
        .id(self.settings.contentLanguage)
        .tint(self.settings.accentColor)
        .environment(\.locale, self.settings.contentLanguage.locale)
        .environment(self.authService)
        .environment(self.webKitManager)
        .environment(self.playerService)
        .environment(self.youtubePlayerService)
        .environment(self.favoritesManager)
        .environment(self.sidebarPinnedItemsManager)
        .environment(self.likeStatusManager)
        .environment(self.accountService)
        .environment(self.scrobblingCoordinator)
        .environment(self.nowPlayingTracklistProvider)
        .environment(self.syncedLyricsService)
        .environment(self.equalizerService)
        .environment(self.podcastsAvailabilityService)
        .environment(\.searchFocusTrigger, self.$searchFocusTrigger)
        .environment(\.sidebarNavigationReselectGenerations, self.$sidebarNavigationReselectGenerations)
        .environment(\.navigationSelection, self.$navigationSelection)
        .environment(\.showCommandBar, self.$showCommandBar)
        .environment(\.showWhatsNew, self.$showWhatsNew)
        .environment(\.usesLegacyMacOS15UI, self.settings.useLegacyMacOS15UI)
    }

    private func configuredMainWindowContent() -> some View {
        let startupState = self.authService.startupState
        return self.configuredMainWindowRoot()
            .background {
                MainWindowRegistrationView(
                    register: { [weak appDelegate = self.appDelegate] window in
                        appDelegate?.registerMainWindow(window)
                    },
                    unregister: { [weak appDelegate = self.appDelegate] window in
                        appDelegate?.unregisterMainWindow(window)
                    }
                )
            }
            .onAppear {
                DiagnosticsLogger.app.info("KasetApp: App content appeared")
                self.textInputFocusState.startMonitoring()
                // Wire up PlayerService to AppDelegate for dock menu and AppleScript actions
                // This runs synchronously so AppleScript commands can access playerService immediately
                self.appDelegate.playerService = self.playerService
                // Drain any cold-launch URLs once `onReceive` below is subscribed.
                self.appDelegate.beginOpenURLDelivery()
                // Reference notificationService to keep SwiftUI from deallocating it
                _ = self.notificationService
            }
            .onReceive(NotificationCenter.default.publisher(for: .globalHotKeyOpenCommandBar)) { _ in
                self.showCommandBar = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .kasetOpenURLs)) { notification in
                guard let urls = notification.object as? [URL] else { return }
                let fileURLs = urls.filter(\.isFileURL)
                let otherURLs = urls.filter { !$0.isFileURL }
                for url in otherURLs {
                    self.handleIncomingURL(url)
                }
                if !fileURLs.isEmpty {
                    self.handleLocalFileURLs(fileURLs)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .localMediaPlaybackFailed)) { notification in
                let failedURL = notification.object as? URL
                let title = notification.userInfo?["title"] as? String
                self.presentUnsupportedLocalMediaAlert(urls: failedURL.map { [$0] } ?? [], fallbackTitle: title)
            }
            .onContinueUserActivity(CSSearchableItemActionType) { userActivity in
                if let videoId = userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
                   !videoId.isEmpty
                {
                    Task { @MainActor in
                        await self.playerService.play(videoId: videoId)
                    }
                }
            }
            .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { userActivity in
                if let url = userActivity.webpageURL {
                    self.handleIncomingURL(url)
                }
            }
            .task(id: startupState) {
                await self.runMainWindowStartupTask()
            }
            // Claim deep links for this existing window so macOS does not
            // spawn/tear down a second scene around `kaset://`.
            .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
            .onChange(of: self.playerService.state) { _, newState in
                self.handlePlayerStateChange(newState)
            }
            .onChange(of: self.youtubePlayerService.surfaceLocation) { _, location in
                self.handleYouTubeSurfaceLocationChange(location)
            }
            .onChange(of: self.youtubePlayerService.popInRequest) { _, request in
                // Pop-in from the floating window: bring the app to the
                // video source; YouTubeContentView opens/adopts the
                // watch view and consumes the request.
                guard request != nil else { return }
                self.settings.appSource = .video
                self.showMainWindow()
            }
            .task {
                NowPlayingManager.shared.configureYouTubeRouting(
                    youtubePlayerService: self.youtubePlayerService,
                    arbiter: self.playbackArbiter
                )
                DiscordRichPresenceService.shared.configure(
                    playerService: self.playerService,
                    youtubePlayerService: self.youtubePlayerService
                )
            }
            .onChange(of: self.settings.discordRichPresenceEnabled) { _, _ in
                DiscordRichPresenceService.shared.refreshEnablement()
            }
            .onChange(of: NetworkMonitor.shared.isConnected) { _, isConnected in
                // Auto-retry (issue #19): when connectivity returns, revive a
                // video that stalled during the outage instead of leaving it stuck.
                if isConnected {
                    self.youtubePlayerService.handleNetworkRestored()
                }
            }
            .onChange(of: self.settings.keepYouTubeVideoOnTop) { _, _ in
                YouTubeVideoWindowController.shared.syncWindowState()
            }
    }

    private func handlePlayerStateChange(_ newState: PlayerService.PlaybackState) {
        switch newState {
        case .playing:
            self.equalizerService.retryStartIfEnabled()
            // One audio source at a time: music starting pauses video.
            self.playbackArbiter.musicDidStartPlaying()
        case .loading, .buffering:
            if !self.playerService.isRestoringPlaybackSession {
                self.playbackArbiter.musicDidStartPlaying()
            }
        case .idle, .paused, .ended, .error:
            break
        }
    }

    private func runMainWindowStartupTask() async {
        guard let startupState = self.authService.startupState else { return }
        DiagnosticsLogger.app.info("KasetApp: Root task started")
        let signOutSequence = self.authService.signOutSequence
        // Check if user is already logged in from previous session
        guard await self.authService.checkLoginStatusForStartup(
                  expectedState: startupState
              ), !Task.isCancelled,
              self.authService.startupState == startupState,
              self.authService.signOutSequence == signOutSequence
        else { return }
        DiagnosticsLogger.app.info("KasetApp: Login status check complete")
        if !self.didCompleteStartupPlaybackCleanup {
            if self.authService.signOutSequence > 0 {
                self.playerService.clearPlaybackForSignOut()
                self.youtubePlayerService.stop()
            } else if self.authService.state.isLoggedIn {
                self.playerService.clearGuestPlaybackForAuthenticatedStartup()
            } else {
                self.playerService.clearPlaybackForGuestStartup()
                self.youtubePlayerService.stop()
            }
            self.didCompleteStartupPlaybackCleanup = true
        }
        self.drainPendingIncomingURLsIfReady()

        // Pre-warm the singleton player webview in the background so the YouTube Music SPA
        // is already booted and warm before the user selects their first track.
        _ = SingletonPlayerWebView.shared.getWebView(
            webKitManager: self.webKitManager,
            playerService: self.playerService,
            usesCookieFreeDataStore: self.authService.shouldUseCookieFreePlaybackDataStore
        )

        // This task owns account loading for startup, login, and recovery.
        self.accountService?.authenticationIdentityDidChange()
        await self.accountService?.fetchAccounts()

        // Refresh Ko-fi supporter status (no-op unless a worker URL
        // is configured and an email was verified).
        await SupportManager.shared.refreshFromKofi()

        // Warm up Foundation Models in background (macOS 26+ only)
        if !self.settings.useLegacyMacOS15UI, #available(macOS 26.0, *),
           !FoundationModelsService.shared.isWarmedUp
        {
            await FoundationModelsService.shared.warmup()
        }
    }

    private func handleYouTubeSurfaceLocationChange(_ location: YouTubePlayerService.SurfaceLocation) {
        // The floating window hosts the video surface whenever it is popped out
        // (or the inline watch view went away).
        if location == .floating {
            YouTubeVideoWindowController.shared.show(youtubePlayerService: self.youtubePlayerService, authService: self.authService)
        } else {
            YouTubeVideoWindowController.shared.close()
        }
    }

    private func activateMusicSearch() {
        let alreadyOnSearch = self.navigationSelection == .search
        self.navigationSelection = .search
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(100))
            if alreadyOnSearch {
                self.sidebarNavigationReselectGenerations[.search, default: 0] += 1
            }
            self.searchFocusTrigger = true
        }
    }

    /// Shows the main window.
    private func showMainWindow() {
        MainWindowOpener.bringMainWindowToFront(openWindow: self.openWindow)
    }

    @discardableResult
    private func focusExistingMainWindow() -> Bool {
        MainWindowOpener.focusExistingMainWindow()
    }

    /// Whether the currently routed player (video or music) is playing.
    private var activePlayerIsPlaying: Bool {
        if self.playbackArbiter.routesMediaKeysToVideo {
            self.youtubePlayerService.isPlaying
        } else {
            self.playerService.isPlaying
        }
    }

    private func playbackShortcut(_ key: KeyEquivalent, modifiers: EventModifiers) -> KeyboardShortcut? {
        guard !self.textInputFocusState.isFocused else { return nil }
        return KeyboardShortcut(key, modifiers: modifiers)
    }

    private var shouldDisablePlaybackCommand: Bool {
        !self.playbackArbiter.routesMediaKeysToVideo
            && self.playerService.currentTrack == nil
            && self.playerService.pendingPlayVideoId == nil
    }

    private var shouldDisableTrackNavigationCommands: Bool {
        !self.playbackArbiter.routesMediaKeysToVideo && self.playerService.currentEpisode != nil
    }

    private var shouldDisableVideoSeekCommands: Bool {
        self.textInputFocusState.isFocused
            || !self.playbackArbiter.routesMediaKeysToVideo
            || self.youtubePlayerService.currentVideo == nil
    }

    private var canRefreshHome: Bool {
        switch self.settings.appSource {
        case .music:
            self.navigationSelection == .home
        case .video:
            self.youtubeNavigationSelection == .home
        }
    }

    /// Label for repeat mode menu item.
    private var repeatModeLabel: String {
        switch self.playerService.repeatMode {
        case .off:
            "Repeat All"
        case .all:
            "Repeat One"
        case .one:
            "Repeat Off"
        }
    }

    // MARK: - URL Handling

    /// Handles an incoming URL (from custom scheme).
    private func handleIncomingURL(_ url: URL) {
        DiagnosticsLogger.app.info("Received URL: \(url.absoluteString)")

        guard !self.authService.state.isInitializing, self.didCompleteStartupPlaybackCleanup else {
            DiagnosticsLogger.app.info("Startup auth/guest cleanup still running; deferring incoming URL")
            self.pendingIncomingURLs.append(url)
            return
        }

        self.handleReadyIncomingURL(url)
    }

    private func drainPendingIncomingURLsIfReady() {
        if self.didCompleteStartupPlaybackCleanup, !self.pendingLocalFileURLs.isEmpty {
            let localURLs = self.pendingLocalFileURLs
            self.pendingLocalFileURLs.removeAll()
            self.handleLocalFileURLs(localURLs)
        }

        guard !self.authService.state.isInitializing,
              self.didCompleteStartupPlaybackCleanup,
              !self.pendingIncomingURLs.isEmpty
        else { return }

        let urls = self.pendingIncomingURLs
        self.pendingIncomingURLs.removeAll()
        for url in urls {
            self.handleReadyIncomingURL(url)
        }
    }

    private func handleLocalFileURLs(_ urls: [URL]) {
        guard self.didCompleteStartupPlaybackCleanup else {
            DiagnosticsLogger.app.info("Startup playback cleanup still running; deferring \(urls.count) local file URL(s)")
            self.pendingLocalFileURLs.append(contentsOf: urls)
            return
        }

        Task { @MainActor in
            let items = await LocalMediaMetadataLoader.loadAll(urls: urls)
            var audioSongs: [Song] = []
            var videos: [YouTubeVideo] = []
            var unsupportedURLs: [URL] = []

            for item in items {
                switch item {
                case let .audio(song, _):
                    audioSongs.append(song)
                case let .video(video, _):
                    videos.append(video)
                case let .unsupported(url, _):
                    unsupportedURLs.append(url)
                }
            }

            if !audioSongs.isEmpty {
                self.settings.appSource = .music
                self.showMainWindow()
                await self.playerService.playLocalSongs(audioSongs)
            } else if let firstVideo = videos.first {
                self.settings.appSource = .video
                self.showMainWindow()
                self.youtubePlayerService.play(
                    video: firstVideo,
                    usesCookieFreeDataStore: self.authService.shouldUseCookieFreePlaybackDataStore
                )
                self.youtubePlayerService.popOutToWindow()
            }

            if !unsupportedURLs.isEmpty {
                self.presentUnsupportedLocalMediaAlert(urls: unsupportedURLs, fallbackTitle: nil)
            }
        }
    }

    private func presentUnsupportedLocalMediaAlert(urls: [URL], fallbackTitle: String?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Unsupported Media Format")
        let names = urls.map(\.lastPathComponent).joined(separator: ", ")
        let displayName = names.isEmpty ? (fallbackTitle ?? String(localized: "This file")) : names
        alert.informativeText = String(
            localized: "\(displayName) uses a format that cannot be played natively by KasetPlusPlus."
        )
        if let firstURL = urls.first {
            alert.addButton(withTitle: String(localized: "Open in Default App"))
            alert.addButton(withTitle: String(localized: "OK"))
            if alert.runModal() == .alertFirstButtonReturn {
                NSWorkspace.shared.open(firstURL)
            }
        } else {
            alert.addButton(withTitle: String(localized: "OK"))
            alert.runModal()
        }
    }

    private func handleReadyIncomingURL(_ url: URL) {
        guard let content = URLHandler.parse(url) else {
            DiagnosticsLogger.app.warning("Unrecognized URL format: \(url.absoluteString)")
            return
        }

        self.handleParsedContent(content)
    }

    /// Handles parsed URL content.
    private func handleParsedContent(_ content: URLHandler.ParsedContent) {
        switch content {
        case let .song(videoId, background):
            if !background {
                self.showMainWindow()
            }
            if self.playerService.currentTrack?.videoId == videoId {
                DiagnosticsLogger.app.info("Song \(videoId) is already active; skipping restart")
                return
            }
            DiagnosticsLogger.app.info("Playing song from URL: \(videoId)")
            let song = Song(
                id: videoId,
                title: "Loading...",
                artists: [],
                videoId: videoId
            )
            Task {
                // Match AppleScript `play video` / other external play entry points.
                await self.playerService.playWithRadio(song: song)
            }

        case .openApp:
            self.showMainWindow()

        case let .youtubeVideo(videoId):
            self.showMainWindow()
            DiagnosticsLogger.app.info("Playing YouTube video from URL")
            // Switch to the video experience and play in the floating
            // window (no inline watch view is open yet).
            self.settings.appSource = .video
            self.youtubePlayerService.play(
                video: YouTubeVideo(videoId: videoId, title: String(localized: "YouTube video")),
                usesCookieFreeDataStore: self.authService.shouldUseCookieFreePlaybackDataStore
            )
            self.youtubePlayerService.popOutToWindow()

        case let .resume(fallbackVideoId, isYouTubeVideo):
            DiagnosticsLogger.app.info("Resuming playback from URL")
            if isYouTubeVideo, let fallbackVideoId {
                self.settings.appSource = .video
                self.youtubePlayerService.play(
                    video: YouTubeVideo(videoId: fallbackVideoId, title: String(localized: "YouTube video")),
                    usesCookieFreeDataStore: self.authService.shouldUseCookieFreePlaybackDataStore
                )
            } else if self.playerService.currentTrack != nil {
                Task {
                    if self.playerService.state != .playing {
                        await self.playerService.playPause()
                    }
                }
            } else if let fallbackVideoId {
                let song = Song(
                    id: fallbackVideoId,
                    title: "Loading...",
                    artists: [],
                    videoId: fallbackVideoId
                )
                Task {
                    await self.playerService.playWithRadio(song: song)
                }
            }

        case let .playlist(id):
            self.showMainWindow()
            self.settings.appSource = .music
            NotificationCenter.default.post(
                name: .openMusicDestinationFromURL,
                object: URLHandler.ParsedContent.playlist(id: id)
            )

        case let .album(id):
            self.showMainWindow()
            self.settings.appSource = .music
            NotificationCenter.default.post(
                name: .openMusicDestinationFromURL,
                object: URLHandler.ParsedContent.album(id: id)
            )

        case let .artist(id):
            self.showMainWindow()
            self.settings.appSource = .music
            NotificationCenter.default.post(
                name: .openMusicDestinationFromURL,
                object: URLHandler.ParsedContent.artist(id: id)
            )

        case let .localFile(url):
            self.handleLocalFileURLs([url])
        }
    }
}

// MARK: - SettingsView

/// Main settings view with tabbed navigation.
struct SettingsView: View {
    @Environment(UpdaterService.self) private var updaterService
    @Environment(ScrobblingCoordinator.self) private var scrobblingCoordinator
    @State private var settings = SettingsManager.shared

    var body: some View {
        TabView {
            GeneralSettingsView(updaterService: self.updaterService)
                .tabItem {
                    Label(String(localized: "General"), systemImage: "gearshape")
                }

            if self.settings.youTubeMusicEnabled {
                MusicSettingsView()
                    .tabItem {
                        Label(String(localized: "Music"), systemImage: "music.note")
                    }

                DownloadsSettingsView()
                    .tabItem {
                        Label(String(localized: "Downloads"), systemImage: "arrow.down.circle")
                    }
            }

            YouTubeSettingsView()
                .tabItem {
                    Label(String(localized: "YouTube"), systemImage: "play.rectangle.fill")
                }

            EqualizerSettingsView()
                .tabItem {
                    Label(String(localized: "Equalizer"), systemImage: "slider.vertical.3")
                }

            ScrobblingSettingsView()
                .environment(self.scrobblingCoordinator)
                .tabItem {
                    Label(String(localized: "Scrobbling"), systemImage: "music.note.list")
                }

            // Conditionally rendered (Apple Intelligence is macOS 26+ and
            // hidden in legacy UI mode). Placed near the end so that when it is
            // absent, only the trailing Extensions tab shifts — the stable core
            // tabs (General…Scrobbling) keep their positions.
            if !self.settings.useLegacyMacOS15UI, #available(macOS 26.0, *) {
                IntelligenceSettingsView()
                    .tabItem {
                        Label(String(localized: "Intelligence"), systemImage: "sparkles")
                    }
            }

            ExtensionsSettingsView()
                .tabItem {
                    Label(String(localized: "Extensions"), systemImage: "puzzlepiece.extension")
                }

            AddonsSettingsView()
                .tabItem {
                    Label("Addons", systemImage: "app.connected.to.app.below.fill")
                }
        }
        // 880 wide so all tabs fit in the toolbar without overflowing into
        // the "»" menu (the localized labels are wide); height 520 fits the
        // Equalizer tab's six-band slider grid + curve preview. Other tabs grow
        // comfortably into the extra space.
        .frame(width: 880, height: 520)
    }
}

// MARK: - MiniPlayerLifecycleCoordinator

/// Observes `PlayerService` mini-player state independently of `MainWindow`'s
/// SwiftUI view lifecycle so the mini player can open, sync, and restore the
/// main window even when `MainWindow` has been closed with `⌘W`.
@MainActor
private final class MiniPlayerLifecycleCoordinator {
    private let playerService: PlayerService
    private let client: any YTMusicClientProtocol
    private let syncedLyricsService: SyncedLyricsService
    private let authService: AuthService
    private var openWindowAction: OpenWindowAction?
    private var lastObservedVisibility = false
    private var isObserving = false

    init(
        playerService: PlayerService,
        client: any YTMusicClientProtocol,
        syncedLyricsService: SyncedLyricsService,
        authService: AuthService
    ) {
        self.playerService = playerService
        self.client = client
        self.syncedLyricsService = syncedLyricsService
        self.authService = authService
        self.lastObservedVisibility = playerService.isMiniPlayerVisible
    }

    func updateOpenWindowAction(_ action: OpenWindowAction) {
        self.openWindowAction = action
    }

    func startObserving() {
        guard !self.isObserving else { return }
        self.isObserving = true
        self.observeVisibility()
        self.observeWindowSync()
    }

    private func observeVisibility() {
        withObservationTracking {
            _ = self.playerService.isMiniPlayerVisible
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                let isVisible = self.playerService.isMiniPlayerVisible
                if isVisible != self.lastObservedVisibility {
                    self.lastObservedVisibility = isVisible
                    self.handleVisibilityChange(isVisible)
                }
                self.observeVisibility()
            }
        }
    }

    private func observeWindowSync() {
        withObservationTracking {
            _ = self.playerService.miniPlayerPanel
            _ = SettingsManager.shared.keepMiniPlayerOnTop
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                MiniPlayerWindowController.shared.syncWindowState()
                self.observeWindowSync()
            }
        }
    }

    private func handleVisibilityChange(_ isVisible: Bool) {
        if isVisible {
            MiniPlayerWindowController.shared.show(
                playerService: self.playerService,
                client: self.client,
                syncedLyricsService: self.syncedLyricsService,
                authService: self.authService
            )
            if self.playerService.miniPlayerMode == .switchFromMainWindow {
                Task { @MainActor [weak self] in
                    // Let the AppKit mini-player window order front before hiding
                    // the main SwiftUI scene. Otherwise AppKit can see a transient
                    // no-visible-window state and terminate the app.
                    try? await Task.sleep(for: .milliseconds(100))
                    guard let self,
                          self.playerService.isMiniPlayerVisible,
                          self.playerService.miniPlayerMode == .switchFromMainWindow
                    else { return }
                    self.hideMainWindow()
                }
            }
        } else {
            MiniPlayerWindowController.shared.close()
            if self.playerService.consumeMiniPlayerMainWindowRestoreRequest() {
                MainWindowOpener.bringMainWindowToFront(openWindow: self.openWindowAction)
            }
        }
    }

    private func hideMainWindow() {
        for window in NSApplication.shared.windows where window.frameAutosaveName == MainWindowLayout.autosaveName {
            window.orderOut(nil)
            return
        }

        for window in NSApplication.shared.windows where window.canBecomeMain {
            if AccessibilityID.isAuxiliaryPlayerWindowIdentifier(window.identifier?.rawValue) {
                continue
            }
            window.orderOut(nil)
            return
        }
    }
}
