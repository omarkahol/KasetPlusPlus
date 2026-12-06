import AppKit
import SwiftUI

// MARK: - MiniPlayerWindow

struct MiniPlayerWindow: View {
    private enum Layout {
        static let chromeTopInset: CGFloat = 12
        static let trafficLightSize: CGFloat = 13
        static let contentChromeGap: CGFloat = 20
        static let compactChromeGap: CGFloat = 12
        static let headerTopInset = Self.chromeTopInset + Self.trafficLightSize + Self.contentChromeGap
        static let compactHeaderTopInset = Self.chromeTopInset + Self.trafficLightSize + Self.compactChromeGap
        static let videoOverlayAutoHideDelay: Duration = .seconds(2)
    }

    private enum LayoutMode {
        case compact
        case artworkOrVideo
        case expandedVertical
        case expandedHorizontal
    }

    private enum DetailPane {
        case lyrics
        case queue
    }

    @Environment(PlayerService.self) private var playerService
    @Environment(SyncedLyricsService.self) private var syncedLyricsService

    let client: any YTMusicClientProtocol

    @State private var settings = SettingsManager.shared
    @State private var downloadManager = DownloadManager.shared
    @State private var volumeValue: Double = 1
    @State private var isAdjustingVolume = false
    @State private var detailPane: DetailPane = .lyrics
    @State private var isHovering = false
    @State private var areVideoControlsVisible = false
    @State private var videoControlsHideTask: Task<Void, Never>?
    @State private var airPlayAnchor = AirPlayPickerAnchor()

    var body: some View {
        GeometryReader { geometry in
            let mode = self.layoutMode(for: geometry.size)
            ZStack(alignment: .top) {
                MiniPlayerSurface(
                    cornerRadius: self.panelCornerRadius(for: mode),
                    fillOpacity: mode == .artworkOrVideo ? 0.76 : 0.50
                )
                .overlay { WindowDragHandle() }

                self.panelBody(for: mode, size: geometry.size)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                self.hoverChrome(for: mode)

                MiniPlayerHoverTracker(
                    onHoverChanged: { hovering in
                        self.handleHoverChanged(hovering)
                    },
                    onMouseMoved: {
                        self.handleMouseMoved()
                    }
                )
            }
            .clipShape(.rect(cornerRadius: self.panelCornerRadius(for: mode)))
        }
        .background(alignment: .bottomTrailing) {
            // The picker needs the playback WebView in a visible window. Move
            // the same WebView here while the main window is hidden, unless
            // playing an offline track or hosting video directly.
            if self.playerService.shouldHostPlaybackInMiniPlayer,
               !self.playerService.isPlayingOfflineTrack,
               !self.isShowingVideo
            {
                PersistentPlayerView(videoId: self.playerService.pendingPlayVideoId, isExpanded: false)
                    .frame(width: 1, height: 1)
                    .opacity(0)
                    .allowsHitTesting(false)
            }
        }
        .environment(\.usesLegacyMacOS15UI, self.settings.useLegacyMacOS15UI)
        .contentShape(.rect)
        .accessibilityIdentifier(AccessibilityID.MiniPlayer.container)
        .onChange(of: self.playerService.volume) { _, newValue in
            if !self.isAdjustingVolume {
                self.volumeValue = newValue
            }
        }
        .onChange(of: self.isShowingVideo) { _, showingVideo in
            if showingVideo {
                self.revealVideoControlsAndScheduleHide()
            } else {
                self.videoControlsHideTask?.cancel()
                self.areVideoControlsVisible = false
            }
        }
        .onAppear {
            self.volumeValue = self.playerService.volume
            if self.isShowingVideo {
                self.revealVideoControlsAndScheduleHide()
            }
        }
        .onDisappear {
            self.videoControlsHideTask?.cancel()
        }
    }

    // MARK: - Layout Classification

    private func layoutMode(for size: CGSize) -> LayoutMode {
        if size.height < 170 {
            return .compact
        }
        if size.width >= 520 {
            return .expandedHorizontal
        }
        if size.height >= 380 {
            return .expandedVertical
        }
        if self.playerService.miniPlayerPanel == .lyrics {
            return .expandedVertical
        }
        if self.playerService.miniPlayerPanel == .compact, size.height < 200 {
            return .compact
        }
        return .artworkOrVideo
    }

    private func panelCornerRadius(for mode: LayoutMode) -> CGFloat {
        switch mode {
        case .compact:
            18
        case .artworkOrVideo, .expandedVertical, .expandedHorizontal:
            22
        }
    }

    // MARK: - Panel Bodies

    @ViewBuilder
    private func panelBody(for mode: LayoutMode, size: CGSize) -> some View {
        switch mode {
        case .compact:
            self.compactBody
        case .artworkOrVideo:
            self.artworkOrVideoBody
        case .expandedVertical:
            self.expandedVerticalBody(height: size.height)
        case .expandedHorizontal:
            self.expandedHorizontalBody
        }
    }

    private func hoverChrome(for mode: LayoutMode) -> some View {
        let chromeVisible = self.showsTopChrome(for: mode)
        let pillVisible = self.showsCommandPill(for: mode)

        return HStack(alignment: .center, spacing: 8) {
            self.trafficLights
                .fixedSize()
                .opacity(chromeVisible ? 1 : 0)
                .allowsHitTesting(chromeVisible)
                .animation(AppAnimation.quick, value: chromeVisible)

            Spacer(minLength: 8)

            self.hoverCommandPill(for: mode)
                .opacity(pillVisible ? 1 : 0)
                .blur(radius: pillVisible ? 0 : 5)
                .scaleEffect(pillVisible ? 1 : 0.96, anchor: .topTrailing)
                .allowsHitTesting(pillVisible)
                .animation(AppAnimation.snappy, value: pillVisible)
        }
        .padding(.top, Self.Layout.chromeTopInset)
        .padding(.horizontal, 14)
    }

    private var compactBody: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                self.compactMediaSlot

                VStack(alignment: .leading, spacing: 2) {
                    self.titleText
                        .font(.system(size: 13, weight: .semibold))
                    self.artistText
                        .font(.system(size: 10, weight: .medium))
                        .opacity(0.8)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .overlay { WindowDragHandle() }

                if !self.isShowingVideo {
                    MiniPlayerSoundbarView(
                        isPlaying: self.playerService.isPlaying,
                        barCount: 12
                    )
                    .frame(width: 44, height: 18)
                }

                self.hoverOnly {
                    MiniPlayerTrackActions()
                }
            }

            MiniPlayerSeekSection(compact: true)
            MiniPlayerTransportControls(playSize: 24, sideSize: 15, spacing: 28)
        }
        .padding(.top, Self.Layout.compactHeaderTopInset)
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    @ViewBuilder private var compactMediaSlot: some View {
        if self.isShowingVideo {
            VideoWebViewContainer(videoId: self.playerService.pendingPlayVideoId)
                .frame(width: 74, height: 42)
                .clipShape(.rect(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(.white.opacity(0.18), lineWidth: 0.8)
                }
                .shadow(color: .black.opacity(0.24), radius: 8, y: 3)
        } else {
            MiniPlayerArtworkThumb(track: self.playerService.currentTrack, size: 42, cornerRadius: 6)
                .overlay { WindowDragHandle() }
        }
    }

    private var artworkOrVideoBody: some View {
        let controlsVisible = self.showsOverlayControlsInCard

        return ZStack(alignment: .bottom) {
            if self.isShowingVideo {
                VideoWebViewContainer(videoId: self.playerService.pendingPlayVideoId)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black)
                    .overlay(alignment: .top) {
                        WindowDragHandle()
                            .frame(height: Self.Layout.headerTopInset)
                    }
            } else {
                MiniPlayerFullArtwork(track: self.playerService.currentTrack)
                    .overlay { WindowDragHandle() }
            }

            MiniPlayerTopBackdrop()
                .opacity(controlsVisible ? 1 : 0)
                .animation(AppAnimation.quick, value: controlsVisible)

            MiniPlayerControlBackdrop()
                .opacity(controlsVisible ? 1 : 0)
                .animation(AppAnimation.quick, value: controlsVisible)

            VStack(spacing: 8) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        self.titleText
                            .font(.system(size: 13, weight: .bold))
                        self.artistText
                            .font(.system(size: 10, weight: .medium))
                            .opacity(0.76)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .overlay { WindowDragHandle() }

                    if !self.isShowingVideo {
                        MiniPlayerSoundbarView(
                            isPlaying: self.playerService.isPlaying,
                            barCount: 12
                        )
                        .frame(width: 48, height: 18)
                    }

                    self.hoverOnly {
                        MiniPlayerTrackActions()
                    }
                }

                MiniPlayerSeekSection()
                MiniPlayerTransportControls(playSize: 27, sideSize: 17, spacing: 30)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
            .shadow(color: .black.opacity(0.82), radius: 3, y: 1)
            .opacity(controlsVisible ? 1 : 0)
            .allowsHitTesting(controlsVisible)
            .animation(AppAnimation.quick, value: controlsVisible)
        }
    }

    private func expandedVerticalBody(height: CGFloat) -> some View {
        VStack(spacing: 10) {
            if self.isShowingVideo {
                VideoWebViewContainer(videoId: self.playerService.pendingPlayVideoId)
                    .frame(maxWidth: .infinity)
                    .frame(height: min(176, max(120, height * 0.34)))
                    .background(.black)
                    .clipShape(.rect(cornerRadius: 12))
                    .overlay(alignment: .top) {
                        WindowDragHandle()
                            .frame(height: 36)
                    }
                    .padding(.top, Self.Layout.headerTopInset)
                    .padding(.horizontal, 14)
            }

            VStack(spacing: 7) {
                HStack(spacing: 10) {
                    if !self.isShowingVideo {
                        MiniPlayerArtworkThumb(track: self.playerService.currentTrack, size: 42, cornerRadius: 6)
                            .overlay { WindowDragHandle() }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        self.titleText
                            .font(.system(size: 13, weight: .semibold))
                        self.artistText
                            .font(.system(size: 10, weight: .medium))
                            .opacity(0.8)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .overlay { WindowDragHandle() }

                    if !self.isShowingVideo {
                        MiniPlayerSoundbarView(
                            isPlaying: self.playerService.isPlaying,
                            barCount: 12
                        )
                        .frame(width: 44, height: 18)
                    }

                    self.hoverOnly {
                        MiniPlayerTrackActions()
                    }
                }

                MiniPlayerSeekSection(compact: true)
                MiniPlayerTransportControls(playSize: 25, sideSize: 16, spacing: 30)
            }
            .padding(.top, self.isShowingVideo ? 0 : Self.Layout.headerTopInset)
            .padding(.horizontal, 16)

            self.detailPaneContainer
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
        }
    }

    private var expandedHorizontalBody: some View {
        HStack(spacing: 12) {
            VStack(spacing: 10) {
                if self.isShowingVideo {
                    VideoWebViewContainer(videoId: self.playerService.pendingPlayVideoId)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.black)
                        .clipShape(.rect(cornerRadius: 12))
                        .overlay(alignment: .top) {
                            WindowDragHandle()
                                .frame(height: 36)
                        }
                } else {
                    MiniPlayerFullArtwork(track: self.playerService.currentTrack)
                        .clipShape(.rect(cornerRadius: 12))
                        .overlay { WindowDragHandle() }
                }

                VStack(spacing: 7) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            self.titleText
                                .font(.system(size: 13, weight: .semibold))
                            self.artistText
                                .font(.system(size: 10, weight: .medium))
                                .opacity(0.8)
                        }
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        .overlay { WindowDragHandle() }

                        if !self.isShowingVideo {
                            MiniPlayerSoundbarView(
                                isPlaying: self.playerService.isPlaying,
                                barCount: 12
                            )
                            .frame(width: 44, height: 18)
                        }

                        self.hoverOnly {
                            MiniPlayerTrackActions()
                        }
                    }

                    MiniPlayerSeekSection(compact: true)
                    MiniPlayerTransportControls(playSize: 25, sideSize: 16, spacing: 26)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            self.detailPaneContainer
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.top, Self.Layout.headerTopInset)
        .padding(.horizontal, 14)
        .padding(.bottom, 14)
    }

    private var detailPaneContainer: some View {
        VStack(spacing: 8) {
            MiniPlayerDetailSwitcher(
                isLyricsSelected: self.detailPane == .lyrics,
                hasAvailableLyrics: self.hasAvailableLyrics,
                onSelectLyrics: { self.detailPane = .lyrics },
                onSelectQueue: { self.detailPane = .queue }
            )

            Group {
                switch self.detailPane {
                case .lyrics:
                    Group {
                        if !self.settings.useLegacyMacOS15UI, #available(macOS 26.0, *) {
                            LyricsView(client: self.client, showsHeader: false, preferredWidth: nil)
                        } else {
                            SimpleLyricsView(client: self.client, showsHeader: false, preferredWidth: nil)
                        }
                    }
                    .accessibilityIdentifier(AccessibilityID.MiniPlayer.lyricsView)
                case .queue:
                    MiniPlayerQueuePane(reduceMotion: self.settings.useLegacyMacOS15UI)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Chrome & Actions

    private var trafficLights: some View {
        HStack(spacing: 7) {
            self.trafficButton(color: .red, accessibilityLabel: String(localized: "Close"), accessibilityID: AccessibilityID.MiniPlayer.closeButton) {
                MiniPlayerWindowController.shared.closeFromUserAction()
            }
            self.trafficButton(color: .yellow, accessibilityLabel: String(localized: "Minimize"), accessibilityID: AccessibilityID.MiniPlayer.minimizeButton) {
                MiniPlayerWindowController.shared.miniaturizeFromUserAction()
            }
            self.trafficButton(color: .green, accessibilityLabel: self.expandCollapseLabel, accessibilityID: AccessibilityID.MiniPlayer.expandButton) {
                self.playerService.toggleMiniPlayerPanel()
            }
        }
    }

    private func hoverCommandPill(for mode: LayoutMode) -> some View {
        ViewThatFits(in: .horizontal) {
            self.hoverCommandPillContent(for: mode, spacing: 9, horizontalPadding: 9, collapsesSecondaryActions: false)
            self.hoverCommandPillContent(for: mode, spacing: 6, horizontalPadding: 7, collapsesSecondaryActions: false)
            self.hoverCommandPillContent(for: mode, spacing: 6, horizontalPadding: 7, collapsesSecondaryActions: true)
        }
    }

    private func hoverCommandPillContent(
        for mode: LayoutMode,
        spacing: CGFloat,
        horizontalPadding: CGFloat,
        collapsesSecondaryActions: Bool
    ) -> some View {
        HStack(spacing: spacing) {
            self.primaryCommandButtons(for: mode)
            self.secondaryCommandButtons(collapsesSecondaryActions: collapsesSecondaryActions)
        }
        .font(.system(size: 14, weight: .semibold))
        .foregroundStyle(.white.opacity(0.94))
        .padding(.horizontal, horizontalPadding)
        .frame(height: 30)
        .fixedSize(horizontal: true, vertical: false)
        .background(.black.opacity(0.18), in: .capsule)
        .compatGlass(interactive: true, in: .capsule)
        .overlay {
            Capsule()
                .stroke(
                    LinearGradient(
                        colors: [
                            .white.opacity(0.42),
                            .white.opacity(0.10),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
        }
        .shadow(color: .black.opacity(0.36), radius: 16, y: 6)
    }

    @ViewBuilder
    private func primaryCommandButtons(for mode: LayoutMode) -> some View {
        let isShowingDetail = mode == .expandedVertical || mode == .expandedHorizontal

        self.hoverIconButton(
            systemName: "macwindow",
            accessibilityID: AccessibilityID.MiniPlayer.returnToKasetButton,
            label: String(localized: "Return to Kaset++")
        ) {
            MiniPlayerWindowController.shared.returnToMainWindowFromUserAction()
        }

        if self.canToggleVideo {
            self.hoverIconButton(
                systemName: self.playerService.showVideoInMiniPlayer ? "photo" : "play.rectangle",
                accessibilityID: "miniPlayer.videoToggle",
                label: self.playerService.showVideoInMiniPlayer
                    ? String(localized: "Show Large Artwork")
                    : String(localized: "Video"),
                isActive: self.playerService.showVideoInMiniPlayer
            ) {
                self.playerService.showVideoInMiniPlayer.toggle()
            }
        }

        self.hoverIconButton(
            systemName: self.panelToggleIcon,
            accessibilityID: AccessibilityID.MiniPlayer.panelToggleButton,
            label: self.panelToggleLabel,
            isActive: self.playerService.miniPlayerPanel == .expanded
        ) {
            self.playerService.toggleMiniPlayerPanel()
        }

        self.hoverIconButton(
            systemName: self.hasAvailableLyrics ? "quote.bubble.fill" : "quote.bubble",
            accessibilityID: AccessibilityID.MiniPlayer.lyricsButton,
            label: String(localized: "Lyrics"),
            isActive: isShowingDetail && self.detailPane == .lyrics,
            showsBadge: self.hasAvailableLyrics && !(isShowingDetail && self.detailPane == .lyrics)
        ) {
            if isShowingDetail, self.detailPane == .lyrics {
                self.playerService.miniPlayerPanel = .compact
            } else {
                self.detailPane = .lyrics
                self.playerService.miniPlayerPanel = .lyrics
            }
        }

        self.hoverIconButton(
            systemName: "list.bullet",
            accessibilityID: AccessibilityID.MiniPlayer.queueButton,
            label: String(localized: "Queue"),
            isActive: isShowingDetail && self.detailPane == .queue
        ) {
            if isShowingDetail, self.detailPane == .queue {
                self.playerService.miniPlayerPanel = .compact
            } else {
                self.detailPane = .queue
                self.playerService.miniPlayerPanel = .lyrics
            }
        }
    }

    @ViewBuilder
    private func secondaryCommandButtons(collapsesSecondaryActions: Bool) -> some View {
        if collapsesSecondaryActions {
            self.hoverIconButton(
                systemName: self.volumeIcon,
                accessibilityID: AccessibilityID.MiniPlayer.volumeButton,
                label: String(localized: "Volume"),
                isActive: self.playerService.isMuted
            ) {
                Task { await self.playerService.toggleMute() }
            }

            Menu {
                Button(self.playerService.isAirPlayConnected ? String(localized: "AirPlay Connected") : String(localized: "AirPlay")) {
                    HapticService.toggle()
                    self.playerService.showAirPlayPicker(at: self.airPlayAnchor.screenPoint)
                }
                if let currentTrack = self.playerService.currentTrack,
                   !self.downloadManager.isDownloaded(videoId: currentTrack.videoId)
                {
                    Button(String(localized: "Download for Offline Playback")) {
                        self.downloadManager.download(song: currentTrack)
                    }
                }
            } label: {
                MiniPlayerGlassIconLabel(systemName: "ellipsis", isActive: false, size: 22)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 22, height: 22)
            .compatGlass(interactive: true, in: .circle)
            .shadow(color: .black.opacity(0.46), radius: 7, y: 2)
            .accessibilityLabel(String(localized: "More options"))
        } else {
            self.airPlayButton

            self.hoverIconButton(
                systemName: self.volumeIcon,
                accessibilityID: AccessibilityID.MiniPlayer.volumeButton,
                label: String(localized: "Volume"),
                isActive: self.playerService.isMuted
            ) {
                Task { await self.playerService.toggleMute() }
            }

            MiniPlayerDownloadButton()
        }
    }

    private func hoverOnly(@ViewBuilder content: () -> some View) -> some View {
        let visible = self.isHovering
        return content()
            .opacity(visible ? 1 : 0)
            .blur(radius: visible ? 0 : 4)
            .scaleEffect(visible ? 1 : 0.97)
            .allowsHitTesting(visible)
            .animation(AppAnimation.snappy, value: visible)
    }

    private func trafficButton(color: Color, accessibilityLabel: String, accessibilityID: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Circle()
                .fill(color)
                .frame(width: Self.Layout.trafficLightSize, height: Self.Layout.trafficLightSize)
                .overlay {
                    Circle()
                        .stroke(.black.opacity(0.20), lineWidth: 0.8)
                }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(accessibilityID)
        .accessibilityLabel(accessibilityLabel)
    }

    private func hoverIconButton(
        systemName: String,
        accessibilityID: String,
        label: String,
        isActive: Bool = false,
        showsBadge: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            MiniPlayerGlassIconLabel(
                systemName: systemName,
                isActive: isActive,
                size: 22,
                showsBadge: showsBadge
            )
        }
        .buttonStyle(.plain)
        .compatGlass(interactive: true, in: .circle)
        .shadow(color: .black.opacity(0.46), radius: 7, y: 2)
        .accessibilityIdentifier(accessibilityID)
        .accessibilityLabel(label)
        .help(label)
        .disabled(self.playerService.currentTrack == nil && !self.isEnabledWithoutTrack(accessibilityID: accessibilityID))
    }

    private func isEnabledWithoutTrack(accessibilityID: String) -> Bool {
        accessibilityID == AccessibilityID.MiniPlayer.volumeButton ||
            accessibilityID == AccessibilityID.MiniPlayer.panelToggleButton ||
            accessibilityID == AccessibilityID.MiniPlayer.returnToKasetButton
    }

    private var airPlayButton: some View {
        self.hoverIconButton(
            systemName: "airplayaudio",
            accessibilityID: AccessibilityID.MiniPlayer.airplayButton,
            label: self.playerService.isAirPlayConnected ? String(localized: "AirPlay Connected") : String(localized: "AirPlay"),
            isActive: self.playerService.isAirPlayConnected
        ) {
            HapticService.toggle()
            self.playerService.showAirPlayPicker(at: self.airPlayAnchor.screenPoint)
        }
        .background {
            AirPlayPickerAnchorView(anchor: self.airPlayAnchor)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    // MARK: - Text

    private var titleText: some View {
        Text(self.playerService.currentTrack?.title ?? String(localized: "Not Playing"))
            .lineLimit(1)
            .foregroundStyle(.white.opacity(0.96))
            .shadow(color: .black.opacity(0.62), radius: 2, y: 1)
            .accessibilityIdentifier(AccessibilityID.MiniPlayer.trackTitle)
    }

    private var artistText: some View {
        Text(self.playerService.currentTrack?.artistsDisplay.isEmpty == false ? self.playerService.currentTrack?.artistsDisplay ?? "" : String(localized: "Kaset++"))
            .lineLimit(1)
            .foregroundStyle(.white.opacity(0.78))
            .shadow(color: .black.opacity(0.58), radius: 2, y: 1)
            .accessibilityIdentifier(AccessibilityID.MiniPlayer.trackArtist)
    }

    // MARK: - Hover & State Helpers

    private var isShowingVideo: Bool {
        self.playerService.shouldHostVideoInMiniPlayer && !self.playerService.isPlayingOfflineTrack
    }

    private var canToggleVideo: Bool {
        self.playerService.currentTrackHasVideo && !self.playerService.isPlayingOfflineTrack
    }

    private var hasAvailableLyrics: Bool {
        if self.syncedLyricsService.currentLyrics.isAvailable {
            return true
        }
        if let videoId = self.playerService.currentTrack?.videoId,
           self.downloadManager.cachedLyrics(for: videoId)?.isAvailable == true
        {
            return true
        }
        return false
    }

    private var showsOverlayControlsInCard: Bool {
        if self.isShowingVideo {
            return self.areVideoControlsVisible
        }
        return true
    }

    private func showsTopChrome(for mode: LayoutMode) -> Bool {
        if self.isShowingVideo, mode == .artworkOrVideo {
            return self.areVideoControlsVisible
        }
        return true
    }

    private func showsCommandPill(for mode: LayoutMode) -> Bool {
        if self.isShowingVideo, mode == .artworkOrVideo {
            return self.areVideoControlsVisible
        }
        return self.isHovering || self.playerService.miniPlayerPanel == .expanded
    }

    private func handleHoverChanged(_ hovering: Bool) {
        self.isHovering = hovering
        if self.isShowingVideo {
            if hovering {
                self.revealVideoControlsAndScheduleHide()
            } else {
                self.videoControlsHideTask?.cancel()
                self.areVideoControlsVisible = false
            }
        }
    }

    private func handleMouseMoved() {
        if self.isShowingVideo {
            self.revealVideoControlsAndScheduleHide()
        }
    }

    private func revealVideoControlsAndScheduleHide() {
        self.areVideoControlsVisible = true
        self.videoControlsHideTask?.cancel()
        self.videoControlsHideTask = Task { @MainActor in
            try? await Task.sleep(for: Self.Layout.videoOverlayAutoHideDelay)
            guard !Task.isCancelled else { return }
            self.areVideoControlsVisible = false
        }
    }

    private var panelToggleIcon: String {
        self.playerService.miniPlayerPanel == .expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
    }

    private var panelToggleLabel: String {
        self.playerService.miniPlayerPanel == .expanded ? String(localized: "Show Regular Mini Player") : String(localized: "Show Large Artwork")
    }

    private var expandCollapseLabel: String {
        self.panelToggleLabel
    }

    private var volumeIcon: String {
        PlayerBarVolumeControl.volumeIcon(for: self.isAdjustingVolume ? self.volumeValue : self.playerService.volume)
    }
}

// MARK: - MiniPlayerSurface

private struct MiniPlayerSurface: View {
    let cornerRadius: CGFloat
    let fillOpacity: Double

    var body: some View {
        RoundedRectangle(cornerRadius: self.cornerRadius, style: .continuous)
            .fill(.black.opacity(self.fillOpacity))
            .compatGlass(interactive: true, in: .rect(cornerRadius: self.cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: self.cornerRadius, style: .continuous)
                    .stroke(.white.opacity(0.20), lineWidth: 1)
            }
            .overlay {
                LinearGradient(
                    colors: [
                        .white.opacity(0.12),
                        .clear,
                        .black.opacity(0.18),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .clipShape(.rect(cornerRadius: self.cornerRadius))
                .allowsHitTesting(false)
            }
            .overlay {
                RoundedRectangle(cornerRadius: self.cornerRadius, style: .continuous)
                    .stroke(
                        LinearGradient(
                            colors: [
                                .white.opacity(0.34),
                                .white.opacity(0.06),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.8
                    )
            }
    }
}

// MARK: - MiniPlayerDetailSwitcher

private struct MiniPlayerDetailSwitcher: View {
    let isLyricsSelected: Bool
    let hasAvailableLyrics: Bool
    let onSelectLyrics: () -> Void
    let onSelectQueue: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: self.onSelectLyrics) {
                HStack(spacing: 5) {
                    Image(systemName: "quote.bubble")
                    Text(String(localized: "Lyrics"))
                    if self.hasAvailableLyrics {
                        Circle()
                            .fill(SettingsManager.shared.accentColor)
                            .frame(width: 5, height: 5)
                    }
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(self.isLyricsSelected ? .white : .white.opacity(0.68))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    self.isLyricsSelected ? Color.white.opacity(0.16) : Color.clear,
                    in: .capsule
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(AccessibilityID.MiniPlayer.lyricsButton)

            Button(action: self.onSelectQueue) {
                HStack(spacing: 5) {
                    Image(systemName: "list.bullet")
                    Text(String(localized: "Queue"))
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(!self.isLyricsSelected ? .white : .white.opacity(0.68))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    !self.isLyricsSelected ? Color.white.opacity(0.16) : Color.clear,
                    in: .capsule
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(AccessibilityID.MiniPlayer.queueButton)

            Spacer()
        }
    }
}
