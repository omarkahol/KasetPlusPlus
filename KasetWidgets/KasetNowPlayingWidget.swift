import AppKit
import KasetWidgetShared
import SwiftUI
import WidgetKit

// MARK: - KasetNowPlayingEntry

struct KasetNowPlayingEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetPlaybackSnapshot
    let artwork: NSImage?

    static let placeholder = KasetNowPlayingEntry(
        date: Date(),
        snapshot: WidgetPlaybackSnapshot(
            source: .music,
            contentId: "placeholder",
            title: "Midnight City",
            subtitle: "M83",
            albumTitle: "Hurry Up, We're Dreaming",
            isPlaying: false,
            isLiked: true,
            duration: 243,
            elapsedTime: 65,
            upNext: [
                WidgetPlaybackSnapshot.UpNextItem(
                    id: "1",
                    videoId: "next-1",
                    title: "Wait",
                    subtitle: "M83"
                ),
                WidgetPlaybackSnapshot.UpNextItem(
                    id: "2",
                    videoId: "next-2",
                    title: "Intro",
                    subtitle: "M83"
                ),
            ],
            favorites: [
                WidgetPlaybackSnapshot.FavoriteEntry(
                    id: "fav-1",
                    title: "Liked Music",
                    subtitle: "Playlist",
                    kind: "Playlist"
                ),
            ]
        ),
        artwork: nil
    )
}

// MARK: - KasetNowPlayingProvider

struct KasetNowPlayingProvider: TimelineProvider {
    func placeholder(in _: Context) -> KasetNowPlayingEntry {
        .placeholder
    }

    func getSnapshot(in context: Context, completion: @escaping (KasetNowPlayingEntry) -> Void) {
        let loaded = WidgetSnapshotReader.load()
        if context.isPreview, !loaded.snapshot.hasContent {
            completion(.placeholder)
            return
        }
        completion(KasetNowPlayingEntry(
            date: Date(),
            snapshot: loaded.snapshot,
            artwork: loaded.artwork
        ))
    }

    func getTimeline(in _: Context, completion: @escaping (Timeline<KasetNowPlayingEntry>) -> Void) {
        let loaded = WidgetSnapshotReader.load()
        let now = Date()
        let entry = KasetNowPlayingEntry(
            date: now,
            snapshot: loaded.snapshot,
            artwork: loaded.artwork
        )

        let policy: TimelineReloadPolicy = if loaded.snapshot.isPlaying,
                                              let range = loaded.snapshot.playbackTimerRange
        {
            .after(min(range.upperBound, now.addingTimeInterval(300)))
        } else {
            .never
        }
        completion(Timeline(entries: [entry], policy: policy))
    }
}

// MARK: - KasetNowPlayingWidget

struct KasetNowPlayingWidget: Widget {
    let kind = "KasetNowPlayingWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: self.kind, provider: KasetNowPlayingProvider()) { entry in
            KasetNowPlayingWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    Color.black.opacity(0.85)
                }
        }
        .configurationDisplayName("Now Playing")
        .description("Control playback and jump to your Up Next queue or pinned favorites.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
