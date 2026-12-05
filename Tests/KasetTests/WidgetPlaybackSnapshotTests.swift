import Foundation
import Testing
@testable import KasetWidgetShared

@Suite("WidgetPlaybackSnapshot")
struct WidgetPlaybackSnapshotTests {
    @Test("Round-trips snapshot through JSON encoding and decoding")
    func roundTripSerialization() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let snapshot = WidgetPlaybackSnapshot(
            source: .music,
            contentId: "dQw4w9WgXcQ",
            title: "Never Gonna Give You Up",
            subtitle: "Rick Astley",
            albumTitle: "Whenever You Need Somebody",
            isPlaying: true,
            isLiked: true,
            duration: 213,
            elapsedTime: 42,
            updatedAt: now,
            artworkFileName: "artwork-dQw4w9WgXcQ.jpg",
            upNext: [
                WidgetPlaybackSnapshot.UpNextItem(
                    id: "next-1",
                    videoId: "abc123",
                    title: "Together Forever",
                    subtitle: "Rick Astley"
                ),
            ],
            favorites: [
                WidgetPlaybackSnapshot.FavoriteEntry(
                    id: "PL123",
                    title: "80s Classics",
                    subtitle: "Playlist",
                    kind: "Playlist",
                    deepLinkURLString: WidgetIPC.playlistURL(id: "PL123")?.absoluteString
                ),
            ]
        )

        let data = try WidgetPlaybackSnapshot.makeEncoder().encode(snapshot)
        let decoded = try WidgetPlaybackSnapshot.makeDecoder().decode(WidgetPlaybackSnapshot.self, from: data)

        #expect(decoded == snapshot)
        #expect(decoded.hasContent)
        #expect(decoded.currentItemDeepLinkURL == URL(string: "kaset://play?v=dQw4w9WgXcQ"))
        #expect(decoded.upNext.first?.deepLinkURL == URL(string: "kaset://play?v=abc123"))
        #expect(decoded.favorites.first?.deepLinkURL == URL(string: "kaset://playlist?list=PL123"))
    }

    @Test("Computes playback timer range only when playing with positive duration")
    func playbackTimerRange() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let playing = WidgetPlaybackSnapshot(
            contentId: "id1",
            title: "Track",
            isPlaying: true,
            duration: 180,
            elapsedTime: 30,
            updatedAt: now
        )
        let range = playing.playbackTimerRange
        #expect(range?.lowerBound == now.addingTimeInterval(-30))
        #expect(range?.upperBound == now.addingTimeInterval(150))

        let paused = WidgetPlaybackSnapshot(
            contentId: "id1",
            title: "Track",
            isPlaying: false,
            duration: 180,
            elapsedTime: 30,
            updatedAt: now
        )
        #expect(paused.playbackTimerRange == nil)
    }

    @Test("Builds IPC paths and deep-link URLs")
    func ipcPathsAndDeepLinks() {
        let fakeHome = URL(fileURLWithPath: "/Users/testuser", isDirectory: true)
        let dir = WidgetIPC.snapshotDirectoryURL(homeDirectoryURL: fakeHome)
        #expect(dir.path == "/Users/testuser/Library/Application Support/KasetPlusPlus/WidgetSnapshot")
        #expect(WidgetIPC.snapshotFileURL(homeDirectoryURL: fakeHome).lastPathComponent == "snapshot.json")
        #expect(WidgetIPC.artworkFileURL(fileName: "cover.jpg", homeDirectoryURL: fakeHome).lastPathComponent == "cover.jpg")
        #expect(WidgetIPC.playVideoURL(videoId: "xyz") == URL(string: "kaset://video?v=xyz"))
        #expect(WidgetIPC.playSongURL(videoId: "xyz", background: true) == URL(string: "kaset://play?v=xyz&background=1"))
        #expect(WidgetIPC.albumURL(id: "MPRE1") == URL(string: "kaset://album?id=MPRE1"))
        #expect(WidgetIPC.artistURL(id: "UC1") == URL(string: "kaset://artist?id=UC1"))
        #expect(WidgetIPC.playSongURL(videoId: "") == nil)
        #expect(WidgetIPC.playSongURL(videoId: "", background: true) == nil)

        let intent = PlayTrackIntent(videoId: "xyz")
        #expect(intent.videoId == "xyz")
        #expect(PlayTrackIntent.openAppWhenRun == false)
    }
}
