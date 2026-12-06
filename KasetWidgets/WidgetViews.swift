import AppIntents
import KasetWidgetShared
import SwiftUI
import WidgetKit

// MARK: - KasetNowPlayingWidgetView

struct KasetNowPlayingWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: KasetNowPlayingEntry

    var body: some View {
        Group {
            switch self.family {
            case .systemSmall:
                SmallNowPlayingView(entry: self.entry)
            case .systemMedium:
                MediumNowPlayingView(entry: self.entry)
            case .systemLarge:
                LargeNowPlayingView(entry: self.entry)
            default:
                MediumNowPlayingView(entry: self.entry)
            }
        }
        .widgetURL(WidgetIPC.openAppURL)
    }
}

// MARK: - SmallNowPlayingView

private struct SmallNowPlayingView: View {
    let entry: KasetNowPlayingEntry

    private var snapshot: WidgetPlaybackSnapshot {
        self.entry.snapshot
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            ArtworkBackdropView(artwork: self.entry.artwork, source: self.snapshot.source)

            LinearGradient(
                colors: [.clear, .black.opacity(0.45), .black.opacity(0.88)],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    SourceBadge(source: self.snapshot.source)
                    Spacer()
                }
                Spacer(minLength: 0)

                HStack(alignment: .bottom, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(self.snapshot.hasContent ? self.snapshot.title : "Kaset++")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        Text(self.snapshot.hasContent ? self.snapshot.subtitle : "Nothing playing")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.8))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)

                    if self.snapshot.hasContent {
                        Button(intent: TogglePlayPauseIntent()) {
                            Image(systemName: self.snapshot.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 30, height: 30)
                                .background(.white.opacity(0.22), in: Circle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(16)
        }
        .clipShape(.rect(cornerRadius: 16))
    }
}

// MARK: - MediumNowPlayingView

private struct MediumNowPlayingView: View {
    let entry: KasetNowPlayingEntry

    var body: some View {
        NowPlayingHeaderView(entry: self.entry, compact: false)
            .padding(14)
    }
}

// MARK: - LargeNowPlayingView

private struct LargeNowPlayingView: View {
    let entry: KasetNowPlayingEntry

    private var snapshot: WidgetPlaybackSnapshot {
        self.entry.snapshot
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NowPlayingHeaderView(entry: self.entry, compact: true)

            Divider()
                .overlay(.white.opacity(0.14))

            if !self.snapshot.upNext.isEmpty {
                SectionHeaderLabel(title: "Up Next")
                VStack(alignment: .leading, spacing: 5) {
                    let upNextLimit = self.snapshot.favorites.isEmpty ? 4 : 2
                    ForEach(self.snapshot.upNext.prefix(upNextLimit)) { item in
                        QuickLaunchRow(
                            title: item.title,
                            subtitle: item.subtitle,
                            systemImage: "music.note",
                            destination: .playTrack(videoId: item.videoId)
                        )
                    }
                }
            }

            if !self.snapshot.favorites.isEmpty {
                SectionHeaderLabel(title: "Pinned & Favorites")
                VStack(alignment: .leading, spacing: 5) {
                    let limit = self.snapshot.upNext.isEmpty ? 4 : 2
                    ForEach(self.snapshot.favorites.prefix(limit)) { fav in
                        QuickLaunchRow(
                            title: fav.title,
                            subtitle: fav.subtitle ?? fav.kind,
                            systemImage: "pin.fill",
                            destination: .link(fav.deepLinkURL)
                        )
                    }
                }
            }

            if self.snapshot.upNext.isEmpty, self.snapshot.favorites.isEmpty {
                Spacer(minLength: 0)
                Text("Play a track or pin items in Kaset++ to see them here.")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.65))
                    .frame(maxWidth: .infinity, alignment: .center)
                Spacer(minLength: 0)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 16)
    }
}

// MARK: - NowPlayingHeaderView

private struct NowPlayingHeaderView: View {
    let entry: KasetNowPlayingEntry
    let compact: Bool

    private var snapshot: WidgetPlaybackSnapshot {
        self.entry.snapshot
    }

    var body: some View {
        HStack(spacing: 12) {
            ArtworkThumbnailView(
                artwork: self.entry.artwork,
                source: self.snapshot.source,
                size: self.compact ? 64 : 96
            )

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(self.snapshot.hasContent ? self.snapshot.title : "Not Playing")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        Text(self.snapshot.hasContent ? self.snapshot.subtitle : "Open Kaset++ to start listening")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.8))
                            .lineLimit(1)

                        if let albumTitle = self.snapshot.albumTitle, !albumTitle.isEmpty, !self.compact {
                            Text(albumTitle)
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.55))
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 0)

                    if self.snapshot.hasContent {
                        Button(intent: ToggleLikeIntent()) {
                            Image(systemName: self.snapshot.isLiked ? "heart.fill" : "heart")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(self.snapshot.isLiked ? Color.pink : Color.white.opacity(0.75))
                                .frame(width: 26, height: 26)
                        }
                        .buttonStyle(.plain)
                    }
                }

                Spacer(minLength: 0)

                HStack(spacing: 8) {
                    PlaybackTimerLabel(snapshot: self.snapshot)
                    Spacer(minLength: 0)

                    if self.snapshot.hasContent {
                        HStack(spacing: 12) {
                            Button(intent: PreviousTrackIntent()) {
                                Image(systemName: "backward.fill")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.9))
                            }
                            .buttonStyle(.plain)

                            Button(intent: TogglePlayPauseIntent()) {
                                Image(systemName: self.snapshot.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 30, height: 30)
                                    .background(.white.opacity(0.18), in: Circle())
                            }
                            .buttonStyle(.plain)

                            Button(intent: NextTrackIntent()) {
                                Image(systemName: "forward.fill")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.9))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .frame(height: self.compact ? 64 : 96)
    }
}

// MARK: - ArtworkBackdropView

private struct ArtworkBackdropView: View {
    let artwork: NSImage?
    let source: WidgetPlaybackSnapshot.Source

    var body: some View {
        if let artwork {
            Image(nsImage: artwork)
                .resizable()
                .widgetAccentedRenderingMode(.fullColor)
                .scaledToFill()
        } else {
            LinearGradient(
                colors: [Color.pink.opacity(0.45), Color.black],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .overlay {
                Image(systemName: self.source == .video ? "play.rectangle.fill" : "music.note")
                    .font(.system(size: 38, weight: .medium))
                    .foregroundStyle(.white.opacity(0.3))
            }
        }
    }
}

// MARK: - ArtworkThumbnailView

private struct ArtworkThumbnailView: View {
    let artwork: NSImage?
    let source: WidgetPlaybackSnapshot.Source
    let size: CGFloat

    var body: some View {
        Group {
            if let artwork {
                Image(nsImage: artwork)
                    .resizable()
                    .widgetAccentedRenderingMode(.fullColor)
                    .scaledToFill()
            } else {
                ZStack {
                    Color.white.opacity(0.1)
                    Image(systemName: self.source == .video ? "play.rectangle.fill" : "music.note")
                        .font(.system(size: self.size * 0.36))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
        }
        .frame(width: self.size, height: self.size)
        .clipShape(.rect(cornerRadius: 12))
    }
}

// MARK: - SourceBadge

private struct SourceBadge: View {
    let source: WidgetPlaybackSnapshot.Source

    var body: some View {
        Image(systemName: self.source == .video ? "play.rectangle.fill" : "music.note")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(.black.opacity(0.45), in: Capsule())
    }
}

// MARK: - PlaybackTimerLabel

private struct PlaybackTimerLabel: View {
    let snapshot: WidgetPlaybackSnapshot

    var body: some View {
        if let range = self.snapshot.playbackTimerRange {
            Text(timerInterval: range, countsDown: false)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.white.opacity(0.75))
        } else if self.snapshot.hasContent {
            Text(self.snapshot.isPlaying ? "Playing" : "Paused")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.65))
        } else {
            Text("Idle")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.5))
        }
    }
}

// MARK: - SectionHeaderLabel

private struct SectionHeaderLabel: View {
    let title: String

    var body: some View {
        Text(self.title.uppercased())
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white.opacity(0.55))
    }
}

// MARK: - QuickLaunchRow

private struct QuickLaunchRow: View {
    enum Destination {
        case link(URL?)
        case playTrack(videoId: String)
    }

    let title: String
    let subtitle: String
    let systemImage: String
    let destination: Destination

    var body: some View {
        let content = HStack(spacing: 8) {
            Image(systemName: self.systemImage)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.7))
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 1) {
                Text(self.title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                if !self.subtitle.isEmpty {
                    Text(self.subtitle)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 6)
        .background(.white.opacity(0.07), in: .rect(cornerRadius: 7))

        switch self.destination {
        case let .link(url):
            if let url {
                Link(destination: url) {
                    content
                }
            } else {
                content
            }

        case let .playTrack(videoId):
            Button(intent: PlayTrackIntent(videoId: videoId)) {
                content
            }
            .buttonStyle(.plain)
        }
    }
}
