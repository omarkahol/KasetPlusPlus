import SwiftUI

// MARK: - MiniPlayerGlassIconLabel

struct MiniPlayerGlassIconLabel: View {
    let systemName: String
    let isActive: Bool
    let size: CGFloat
    var fontSize: CGFloat = 14
    var showsBadge: Bool = false

    var body: some View {
        Image(systemName: self.systemName)
            .font(.system(size: self.fontSize, weight: .bold))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(self.isActive ? SettingsManager.shared.accentColor : .white.opacity(0.94))
            .frame(width: self.size, height: self.size)
            .background(self.isActive ? SettingsManager.shared.accentColor.opacity(0.20) : .white.opacity(0.05), in: .circle)
            .overlay {
                Circle()
                    .stroke(self.isActive ? SettingsManager.shared.accentColor.opacity(0.90) : .white.opacity(0.26), lineWidth: self.isActive ? 1.2 : 1)
            }
            .overlay(alignment: .topTrailing) {
                if self.showsBadge {
                    Circle()
                        .fill(SettingsManager.shared.accentColor)
                        .frame(width: 5, height: 5)
                        .offset(x: 1, y: -1)
                }
            }
            .contentShape(.circle)
    }
}

// MARK: - MiniPlayerQueuePane

struct MiniPlayerQueuePane: View {
    @Environment(PlayerService.self) private var playerService
    let reduceMotion: Bool

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if self.playerService.queue.isEmpty {
                    ContentUnavailableView(
                        String(localized: "No Queue"),
                        systemImage: "list.bullet",
                        description: Text(String(localized: "Songs you play next will appear here."))
                    )
                    .foregroundStyle(.white.opacity(0.76))
                    .frame(maxWidth: .infinity, minHeight: 210)
                } else {
                    ForEach(Array(self.playerService.queueEntries.enumerated()), id: \.element.id) { index, entry in
                        MiniPlayerQueueRow(
                            song: entry.song,
                            isSuggested: entry.source == .suggested,
                            isCurrentTrack: index == self.playerService.activePlaybackQueueIndex,
                            reduceMotion: self.reduceMotion
                        ) {
                            let intent = self.playerService.beginMusicPlaybackIntent()
                            Task { @MainActor in
                                await self.playerService.playFromQueue(entryID: entry.id, intent: intent)
                            }
                        }
                    }
                }
            }
            .padding(8)
        }
        .background(.white.opacity(0.07), in: .rect(cornerRadius: 12))
    }
}

// MARK: - MiniPlayerQueueRow

private struct MiniPlayerQueueRow: View {
    let song: Song
    let isSuggested: Bool
    let isCurrentTrack: Bool
    let reduceMotion: Bool
    let onTap: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: self.onTap) {
            HStack(spacing: 7) {
                SongThumbnailView(song: self.song, size: 21, cornerRadius: 4)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        PlayerBarMarqueeText(
                            text: self.song.title,
                            font: .system(size: 9, weight: self.isCurrentTrack ? .semibold : .regular),
                            color: .white.opacity(0.88),
                            height: 12,
                            reduceMotion: self.reduceMotion
                        )
                        .id("\(self.song.videoId)-\(self.isCurrentTrack)")

                        if self.isSuggested {
                            Image(systemName: "sparkles")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundStyle(SettingsManager.shared.accentColor)
                                .accessibilityLabel(Text(String(localized: "Suggested")))
                        }
                    }
                    Text(self.song.artistsDisplay)
                        .font(.system(size: 8))
                        .foregroundStyle(.white.opacity(0.58))
                        .lineLimit(1)
                }
                Spacer()
            }
            .foregroundStyle(.white.opacity(0.88))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(self.rowBackground, in: .rect(cornerRadius: 10))
            .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { hovering in
            self.isHovering = hovering
        }
    }

    private var rowBackground: Color {
        if self.isCurrentTrack {
            return Color.white.opacity(0.12)
        }
        if self.isHovering {
            return Color.white.opacity(0.07)
        }
        return Color.clear
    }
}

// MARK: - MiniPlayerTransportControls

struct MiniPlayerTransportControls: View {
    @Environment(PlayerService.self) private var playerService

    let playSize: CGFloat
    let sideSize: CGFloat
    let spacing: CGFloat

    var body: some View {
        HStack(spacing: self.spacing) {
            self.transportButton(
                systemName: "shuffle",
                size: self.sideSize,
                active: self.playerService.shuffleEnabled,
                accessibilityID: AccessibilityID.MiniPlayer.shuffleButton,
                label: String(localized: "Shuffle")
            ) {
                self.playerService.toggleShuffle()
            }

            self.transportButton(
                systemName: "backward.fill",
                size: self.sideSize + 2,
                accessibilityID: AccessibilityID.MiniPlayer.previousButton,
                label: String(localized: "Previous track")
            ) {
                Task { await self.playerService.previous() }
            }
            .disabled(self.playerService.currentEpisode != nil)

            self.transportButton(
                systemName: self.playerService.isPlaying ? "pause.fill" : "play.fill",
                size: self.playSize,
                accessibilityID: AccessibilityID.MiniPlayer.playPauseButton,
                label: self.playerService.isPlaying ? String(localized: "Pause") : String(localized: "Play")
            ) {
                Task { await self.playerService.playPause() }
            }

            self.transportButton(
                systemName: "forward.fill",
                size: self.sideSize + 2,
                accessibilityID: AccessibilityID.MiniPlayer.nextButton,
                label: String(localized: "Next track")
            ) {
                Task { await self.playerService.next() }
            }
            .disabled(self.playerService.currentEpisode != nil)

            self.transportButton(
                systemName: PlayerBarVolumeControl.repeatIcon(for: self.playerService.repeatMode),
                size: self.sideSize,
                active: self.playerService.repeatMode != .off,
                accessibilityID: AccessibilityID.MiniPlayer.repeatButton,
                label: String(localized: "Repeat")
            ) {
                self.playerService.cycleRepeatMode()
            }
        }
    }

    private func transportButton(
        systemName: String,
        size: CGFloat,
        active: Bool = false,
        accessibilityID: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size, weight: .bold))
                .foregroundStyle(active ? SettingsManager.shared.accentColor : .white.opacity(0.90))
                .frame(width: max(21, size + 7), height: max(21, size + 7))
                .shadow(color: .black.opacity(0.62), radius: 2, y: 1)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(accessibilityID)
        .accessibilityLabel(label)
    }
}

// MARK: - MiniPlayerDownloadButton

struct MiniPlayerDownloadButton: View {
    @Environment(PlayerService.self) private var playerService
    @State private var downloadManager = DownloadManager.shared

    var body: some View {
        if let currentTrack = self.playerService.currentTrack {
            let isDownloaded = self.downloadManager.isDownloaded(videoId: currentTrack.videoId)
            let status = self.downloadManager.status(for: currentTrack.videoId)

            if isDownloaded {
                Menu {
                    Button(String(localized: "Show in Finder")) {
                        if let fileURL = self.downloadManager.fileURL(for: currentTrack.videoId) {
                            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                        }
                    }

                    Divider()

                    Button(role: .destructive) {
                        self.downloadManager.removeDownload(videoId: currentTrack.videoId)
                    } label: {
                        Label(String(localized: "Remove Download"), systemImage: "trash")
                    }
                } label: {
                    MiniPlayerGlassIconLabel(
                        systemName: "checkmark.circle.fill",
                        isActive: true,
                        size: 22,
                        fontSize: 13
                    )
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 22, height: 22)
                .compatGlass(interactive: true, in: .circle)
                .shadow(color: .black.opacity(0.46), radius: 7, y: 2)
                .accessibilityIdentifier(AccessibilityID.MiniPlayer.downloadButton)
                .accessibilityLabel(String(localized: "Downloaded"))
                .help(String(localized: "Downloaded"))
            } else if let status, status.isDownloading {
                Button {
                    self.downloadManager.cancel(videoId: currentTrack.videoId)
                } label: {
                    ZStack {
                        ProgressView(value: max(0.05, status.progress))
                            .progressViewStyle(.circular)
                            .controlSize(.mini)
                    }
                    .frame(width: 22, height: 22)
                    .background(.white.opacity(0.05), in: .circle)
                    .overlay {
                        Circle()
                            .stroke(.white.opacity(0.26), lineWidth: 1)
                    }
                }
                .buttonStyle(.plain)
                .compatGlass(interactive: true, in: .circle)
                .shadow(color: .black.opacity(0.46), radius: 7, y: 2)
                .accessibilityIdentifier(AccessibilityID.MiniPlayer.downloadButton)
                .accessibilityLabel(DownloadButton(song: currentTrack).downloadingHelpText(for: status))
                .help(DownloadButton(song: currentTrack).downloadingHelpText(for: status))
            } else {
                Button {
                    self.downloadManager.download(song: currentTrack)
                } label: {
                    MiniPlayerGlassIconLabel(
                        systemName: "arrow.down.circle",
                        isActive: false,
                        size: 22
                    )
                }
                .buttonStyle(.plain)
                .compatGlass(interactive: true, in: .circle)
                .shadow(color: .black.opacity(0.46), radius: 7, y: 2)
                .accessibilityIdentifier(AccessibilityID.MiniPlayer.downloadButton)
                .accessibilityLabel(String(localized: "Download for Offline Playback"))
                .help(String(localized: "Download for Offline Playback"))
            }
        }
    }
}

// MARK: - MiniPlayerTrackActions

struct MiniPlayerTrackActions: View {
    @Environment(AuthService.self) private var authService
    @Environment(PlayerService.self) private var playerService

    var body: some View {
        if self.authService.hasPersonalAccount {
            HStack(spacing: 5) {
                self.likeButton
                self.moreMenu
            }
        }
    }

    private var likeButton: some View {
        let isLiked = self.playerService.currentTrackLikeStatus == .like
        let label = isLiked ? String(localized: "Remove Like") : String(localized: "Like")

        return Button {
            guard self.authService.hasPersonalAccount else { return }
            self.playerService.likeCurrentTrack()
        } label: {
            MiniPlayerGlassIconLabel(
                systemName: isLiked ? "hand.thumbsup.fill" : "hand.thumbsup",
                isActive: isLiked,
                size: 23,
                fontSize: 12
            )
        }
        .buttonStyle(.plain)
        .compatGlass(interactive: true, in: .circle)
        .shadow(color: .black.opacity(0.46), radius: 7, y: 2)
        .disabled(self.playerService.currentTrack == nil)
        .accessibilityIdentifier(AccessibilityID.MiniPlayer.likeButton)
        .accessibilityLabel(label)
        .accessibilityValue(isLiked ? String(localized: "Liked") : String(localized: "Not liked"))
        .help(label)
    }

    private var moreMenu: some View {
        Menu {
            Button {
                self.playerService.toggleLibraryStatus()
            } label: {
                Label(
                    self.playerService.currentTrackInLibrary ? "Remove from Library" : "Add to Library",
                    systemImage: self.playerService.currentTrackInLibrary ? "minus.circle" : "plus.circle"
                )
            }
            .disabled(self.playerService.currentTrack == nil)

            Button {
                self.playerService.dislikeCurrentTrack()
            } label: {
                Label(
                    self.playerService.currentTrackLikeStatus == .dislike ? "Remove Dislike" : "Dislike",
                    systemImage: self.playerService.currentTrackLikeStatus == .dislike ? "hand.thumbsdown.fill" : "hand.thumbsdown"
                )
            }
            .disabled(self.playerService.currentTrack == nil)
        } label: {
            MiniPlayerGlassIconLabel(systemName: "ellipsis", isActive: false, size: 23, fontSize: 12)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .compatGlass(interactive: true, in: .circle)
        .shadow(color: .black.opacity(0.46), radius: 7, y: 2)
        .accessibilityLabel(String(localized: "More"))
    }
}

// MARK: - MiniPlayerArtworkThumb

struct MiniPlayerArtworkThumb: View {
    let track: Song?
    let size: CGFloat
    let cornerRadius: CGFloat

    var body: some View {
        Group {
            if let track = self.track {
                SongThumbnailView(song: track, size: self.size, cornerRadius: self.cornerRadius)
            } else {
                RoundedRectangle(cornerRadius: self.cornerRadius)
                    .fill(.white.opacity(0.88))
                    .overlay {
                        Image(systemName: "music.note")
                            .font(.system(size: self.size * 0.42, weight: .semibold))
                            .foregroundStyle(.black.opacity(0.32))
                    }
                    .frame(width: self.size, height: self.size)
            }
        }
        .shadow(color: .black.opacity(0.20), radius: 10, y: 4)
    }
}

// MARK: - MiniPlayerFullArtwork

struct MiniPlayerFullArtwork: View {
    let track: Song?

    var body: some View {
        Color.clear
            .overlay {
                GeometryReader { geometry in
                    let targetSide = max(geometry.size.width, geometry.size.height, 1)
                    Group {
                        if let track = self.track {
                            let baseSide: CGFloat = 320
                            SongThumbnailView(song: track, size: baseSide, cornerRadius: 0)
                                .scaleEffect((targetSide / baseSide) * 1.04)
                        } else {
                            Rectangle()
                                .fill(.white.opacity(0.88))
                                .overlay {
                                    Image(systemName: "music.note")
                                        .font(.system(size: min(96, targetSide * 0.3), weight: .semibold))
                                        .foregroundStyle(.black.opacity(0.32))
                                }
                                .frame(width: geometry.size.width, height: geometry.size.height)
                        }
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                }
            }
            .clipped()
    }
}

// MARK: - MiniPlayerTopBackdrop

struct MiniPlayerTopBackdrop: View {
    var body: some View {
        VStack {
            LinearGradient(
                colors: [
                    .black.opacity(0.58),
                    .black.opacity(0.34),
                    .clear,
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 104)

            Spacer()
        }
        .allowsHitTesting(false)
    }
}

// MARK: - MiniPlayerControlBackdrop

struct MiniPlayerControlBackdrop: View {
    var body: some View {
        VStack {
            Spacer()
            ZStack {
                Color.clear
                    .compatGlass(in: Rectangle())
                    .blur(radius: 22)
                    .opacity(0.66)

                LinearGradient(
                    colors: [
                        .clear,
                        .black.opacity(0.40),
                        .black.opacity(0.86),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .frame(height: 170)
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black.opacity(0.65), location: 0.26),
                        .init(color: .black, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - MiniPlayerSurface

struct MiniPlayerSurface: View {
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

struct MiniPlayerDetailSwitcher: View {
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

// MARK: - MiniPlayerLyricsPrefetcher

enum MiniPlayerLyricsPrefetcher {
    @MainActor
    static func prefetchIfNeeded(
        track: Song,
        client: any YTMusicClientProtocol,
        playerService: PlayerService,
        syncedLyricsService: SyncedLyricsService,
        downloadManager: DownloadManager
    ) async {
        let videoId = track.videoId
        let info = LyricsSearchInfo(
            title: track.title,
            artist: track.artistsDisplay,
            album: track.album?.title,
            duration: track.duration,
            videoId: videoId
        )

        if SettingsManager.shared.syncedLyricsEnabled {
            await syncedLyricsService.fetchLyrics(for: info)
        } else {
            syncedLyricsService.currentLyrics = .unavailable
            syncedLyricsService.activeProvider = nil
        }

        guard !Task.isCancelled, playerService.currentTrack?.videoId == videoId else { return }

        // Fall back to plain/unsynced lyrics (offline sidecar, YouTube Music, or plain providers)
        // so the Lyrics availability indicator lights up even when synced lyrics are unavailable.
        if case .unavailable = syncedLyricsService.currentLyrics {
            if let cachedOffline = downloadManager.cachedLyrics(for: videoId), cachedOffline.isAvailable {
                switch cachedOffline {
                case .synced:
                    syncedLyricsService.currentLyrics = cachedOffline
                case let .plain(plain):
                    syncedLyricsService.fallbackToPlainLyrics(plain, videoId: videoId)
                case .unavailable:
                    break
                }
                return
            }

            guard !playerService.isPlayingOfflineTrack else { return }
            let youTubeMusicLyrics = try? await client.getLyrics(videoId: videoId)
            guard !Task.isCancelled, playerService.currentTrack?.videoId == videoId else { return }
            await syncedLyricsService.resolvePlainFallback(
                youTubeMusicLyrics: youTubeMusicLyrics,
                info: info
            )
        }
    }
}

// MARK: - MiniPlayerTrackTitleBlock

struct MiniPlayerTrackTitleBlock: View {
    let track: Song?
    var titleWeight: Font.Weight = .semibold
    var artistOpacity: Double = 0.8

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(self.track?.title ?? String(localized: "Not Playing"))
                .font(.system(size: 13, weight: self.titleWeight))
                .lineLimit(1)
                .foregroundStyle(.white.opacity(0.96))
                .shadow(color: .black.opacity(0.62), radius: 2, y: 1)
                .accessibilityIdentifier(AccessibilityID.MiniPlayer.trackTitle)

            Text(self.track?.artistsDisplay.isEmpty == false ? self.track?.artistsDisplay ?? "" : String(localized: "Kaset++"))
                .font(.system(size: 10, weight: .medium))
                .lineLimit(1)
                .foregroundStyle(.white.opacity(0.78))
                .opacity(self.artistOpacity)
                .shadow(color: .black.opacity(0.58), radius: 2, y: 1)
                .accessibilityIdentifier(AccessibilityID.MiniPlayer.trackArtist)
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .overlay { WindowDragHandle() }
    }
}
