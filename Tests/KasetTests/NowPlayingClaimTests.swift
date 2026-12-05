import Foundation
import MediaPlayer
import Testing
@testable import KasetPlus

@Suite("Now playing claim", .serialized, .tags(.service))
struct NowPlayingClaimTests {
    @Test("Actively playing or starting claims native playing state for music")
    func activePlaybackClaimsPlaying() {
        let track = (title: "Song", artist: "Artist")
        let expected = NowPlayingManager.NowPlayingClaim.claim(
            title: "Song",
            artist: "Artist",
            playbackState: .playing
        )
        #expect(NowPlayingManager.desiredClaim(state: .playing, track: track, activeVideo: nil) == expected)
        #expect(NowPlayingManager.desiredClaim(state: .buffering, track: track, activeVideo: nil) == expected)
        #expect(NowPlayingManager.desiredClaim(state: .loading, track: track, activeVideo: nil) == expected)
    }

    @Test("Not playing with a track yields a minimal claim")
    func pausedWithTrackClaims() {
        let track = (title: "Song", artist: "Artist")
        let expected = NowPlayingManager.NowPlayingClaim.claim(
            title: "Song",
            artist: "Artist",
            playbackState: .paused
        )
        #expect(NowPlayingManager.desiredClaim(state: .paused, track: track, activeVideo: nil) == expected)
        #expect(NowPlayingManager.desiredClaim(state: .ended, track: track, activeVideo: nil) == expected)
        #expect(NowPlayingManager.desiredClaim(state: .idle, track: track, activeVideo: nil) == expected)
        #expect(NowPlayingManager.desiredClaim(state: .error("boom"), track: track, activeVideo: nil) == expected)
    }

    @Test("Not playing with no track releases the native claim")
    func idleWithoutTrackReleasesClaim() {
        #expect(NowPlayingManager.desiredClaim(state: .idle, track: nil, activeVideo: nil) == .release)
        #expect(NowPlayingManager.desiredClaim(state: .paused, track: nil, activeVideo: nil) == .release)
    }

    @Test("Confirmed web playback hands the Now Playing card to WebKit")
    func confirmedWebPlaybackIsHandsOff() {
        let track = (title: "Song", artist: "Artist")

        #expect(NowPlayingManager.desiredClaim(
            state: .playing,
            track: track,
            activeVideo: nil,
            isPlayingOffline: false,
            hasConfirmedWebPlayback: true
        ) == .handsOff)

        #expect(NowPlayingManager.desiredClaim(
            state: .playing,
            track: track,
            activeVideo: nil,
            isPlayingOffline: true,
            hasConfirmedWebPlayback: true
        ) == .claim(title: "Song", artist: "Artist", playbackState: .playing))
    }

    @Test("Video media-key ownership uses video metadata until playback is confirmed")
    func videoOwnershipUsesFallbackClaim() {
        let track = (title: "Song", artist: "Artist")
        let video = NowPlayingManager.ActiveVideoClaim(
            title: "Video",
            artist: "Channel",
            playbackState: .paused,
            isPlaybackConfirmed: false
        )
        let expected = NowPlayingManager.NowPlayingClaim.claim(
            title: "Video",
            artist: "Channel",
            playbackState: .paused
        )

        #expect(NowPlayingManager.desiredClaim(
            state: .paused,
            track: track,
            activeVideo: video
        ) == expected)
    }

    @Test("Confirmed video playback hands the Now Playing card to WebKit")
    func playingVideoIsHandsOff() {
        let track = (title: "Song", artist: "Artist")
        let video = NowPlayingManager.ActiveVideoClaim(
            title: "Video",
            artist: "Channel",
            playbackState: .playing,
            isPlaybackConfirmed: true
        )

        #expect(NowPlayingManager.desiredClaim(
            state: .paused,
            track: track,
            activeVideo: video
        ) == .handsOff)
    }

    @Test("A loading video keeps its fallback even if the previous document was playing")
    func loadingVideoWithStalePlayingStateKeepsClaim() {
        let video = NowPlayingManager.ActiveVideoClaim(
            title: "Next Video",
            artist: "Channel",
            playbackState: .playing,
            isPlaybackConfirmed: false
        )
        let expected = NowPlayingManager.NowPlayingClaim.claim(
            title: "Next Video",
            artist: "Channel",
            playbackState: .playing
        )

        #expect(NowPlayingManager.desiredClaim(
            state: .paused,
            track: nil,
            activeVideo: video
        ) == expected)
    }

    @Test("Only tagged native metadata is treated as Kaset's claim")
    func nativeClaimOwnershipTag() {
        let nativeInfo: [String: Any] = [
            MPNowPlayingInfoPropertyServiceIdentifier: NowPlayingManager.nativeClaimServiceIdentifier,
        ]
        let webKitInfo: [String: Any] = [MPMediaItemPropertyTitle: "Song"]

        #expect(NowPlayingManager.isNativeClaim(nativeInfo))
        #expect(NowPlayingManager.isNativeClaim(webKitInfo) == false)
        #expect(NowPlayingManager.isNativeClaim(nil) == false)
    }

    @Test("Elapsed time republishes on seek jumps but not on normal playback ticks")
    func elapsedTimeRepublishThreshold() {
        let baseDate = Date(timeIntervalSince1970: 1_000_000)

        // Normal 1s tick at 1.0x rate -> no republish needed
        #expect(NowPlayingManager.shouldRepublishElapsedTime(
            publishedElapsed: 10.0,
            publishedAt: baseDate,
            currentElapsed: 11.0,
            rate: 1.0,
            now: baseDate.addingTimeInterval(1.0)
        ) == false)

        // Forward seek jump of +15s -> republish needed
        #expect(NowPlayingManager.shouldRepublishElapsedTime(
            publishedElapsed: 10.0,
            publishedAt: baseDate,
            currentElapsed: 26.0,
            rate: 1.0,
            now: baseDate.addingTimeInterval(1.0)
        ))

        // Backward seek while paused -> republish needed
        #expect(NowPlayingManager.shouldRepublishElapsedTime(
            publishedElapsed: 30.0,
            publishedAt: baseDate,
            currentElapsed: 5.0,
            rate: 0.0,
            now: baseDate.addingTimeInterval(2.0)
        ))
    }

    @Test("Web MediaSession sync state includes metadata, playbackState, and clamped timing")
    func webMediaSessionSyncStateIncludesAuthoritativeFields() {
        let song = Song(
            id: "song-1",
            title: "Track Title",
            artists: [Artist(id: "a1", name: "Artist One"), Artist(id: "a2", name: "Artist Two")],
            album: Album(id: "alb-1", title: "Album Name", artists: nil, thumbnailURL: nil, year: nil, trackCount: nil),
            duration: 240,
            thumbnailURL: URL(string: "https://example.com/art.jpg"),
            videoId: "vid-1"
        )

        let playingState = SingletonPlayerWebView.MediaSessionSyncState.desired(for: .init(
            state: .playing,
            isPlaying: true,
            track: song,
            duration: 0,
            progress: 42.5,
            isPlayingOffline: false,
            hasConfirmedWebPlayback: true,
            routesToYouTubeVideo: false
        ))
        #expect(playingState == SingletonPlayerWebView.MediaSessionSyncState(
            title: "Track Title",
            artist: "Artist One, Artist Two",
            album: "Album Name",
            artworkURL: "https://example.com/art.jpg",
            playbackState: "playing",
            duration: 240,
            playbackRate: 1.0,
            position: 42.5
        ))

        let pausedState = SingletonPlayerWebView.MediaSessionSyncState.desired(for: .init(
            state: .paused,
            isPlaying: false,
            track: song,
            duration: 180,
            progress: 210,
            isPlayingOffline: false,
            hasConfirmedWebPlayback: true,
            routesToYouTubeVideo: false
        ))
        #expect(pausedState == SingletonPlayerWebView.MediaSessionSyncState(
            title: "Track Title",
            artist: "Artist One, Artist Two",
            album: "Album Name",
            artworkURL: "https://example.com/art.jpg",
            playbackState: "paused",
            duration: 180,
            playbackRate: 0.0,
            position: 180
        ))
    }

    @Test("Web MediaSession sync state is nil when Kaset does not own web music playback")
    func webMediaSessionSyncStateNilOutsideConfirmedWebMusic() {
        let song = Song(
            id: "song-1",
            title: "Track Title",
            artists: [Artist(id: "a1", name: "Artist One")],
            videoId: "vid-1"
        )

        #expect(SingletonPlayerWebView.MediaSessionSyncState.desired(for: .init(
            state: .playing,
            isPlaying: true,
            track: song,
            duration: 120,
            progress: 10,
            isPlayingOffline: false,
            hasConfirmedWebPlayback: false,
            routesToYouTubeVideo: false
        )) == nil)

        #expect(SingletonPlayerWebView.MediaSessionSyncState.desired(for: .init(
            state: .playing,
            isPlaying: true,
            track: song,
            duration: 120,
            progress: 10,
            isPlayingOffline: true,
            hasConfirmedWebPlayback: true,
            routesToYouTubeVideo: false
        )) == nil)

        #expect(SingletonPlayerWebView.MediaSessionSyncState.desired(for: .init(
            state: .playing,
            isPlaying: true,
            track: song,
            duration: 120,
            progress: 10,
            isPlayingOffline: false,
            hasConfirmedWebPlayback: true,
            routesToYouTubeVideo: true
        )) == nil)

        #expect(SingletonPlayerWebView.MediaSessionSyncState.desired(for: .init(
            state: .playing,
            isPlaying: true,
            track: nil,
            duration: 120,
            progress: 10,
            isPlayingOffline: false,
            hasConfirmedWebPlayback: true,
            routesToYouTubeVideo: false
        )) == nil)
    }

    @Test("Web MediaSession sync deduplicates normal ticks but triggers on metadata or seek jumps")
    func webMediaSessionSyncDeduplication() {
        let baseDate = Date(timeIntervalSince1970: 2_000_000)
        let initial = SingletonPlayerWebView.MediaSessionSyncState(
            title: "Song",
            artist: "Artist",
            album: "Album",
            artworkURL: "https://example.com/1.jpg",
            playbackState: "playing",
            duration: 200,
            playbackRate: 1.0,
            position: 10
        )
        let normalTick = SingletonPlayerWebView.MediaSessionSyncState(
            title: "Song",
            artist: "Artist",
            album: "Album",
            artworkURL: "https://example.com/1.jpg",
            playbackState: "playing",
            duration: 200,
            playbackRate: 1.0,
            position: 11
        )
        let seekJump = SingletonPlayerWebView.MediaSessionSyncState(
            title: "Song",
            artist: "Artist",
            album: "Album",
            artworkURL: "https://example.com/1.jpg",
            playbackState: "playing",
            duration: 200,
            playbackRate: 1.0,
            position: 45
        )
        let metadataEnriched = SingletonPlayerWebView.MediaSessionSyncState(
            title: "Song",
            artist: "Artist",
            album: "Enriched Album",
            artworkURL: "https://example.com/1.jpg",
            playbackState: "playing",
            duration: 200,
            playbackRate: 1.0,
            position: 11
        )

        #expect(SingletonPlayerWebView.MediaSessionSyncState.shouldSync(
            previous: nil,
            current: initial,
            publishedAt: nil,
            now: baseDate
        ))
        #expect(SingletonPlayerWebView.MediaSessionSyncState.shouldSync(
            previous: initial,
            current: normalTick,
            publishedAt: baseDate,
            now: baseDate.addingTimeInterval(1.0)
        ) == false)
        #expect(SingletonPlayerWebView.MediaSessionSyncState.shouldSync(
            previous: initial,
            current: seekJump,
            publishedAt: baseDate,
            now: baseDate.addingTimeInterval(1.0)
        ))
        #expect(SingletonPlayerWebView.MediaSessionSyncState.shouldSync(
            previous: initial,
            current: metadataEnriched,
            publishedAt: baseDate,
            now: baseDate.addingTimeInterval(1.0)
        ))
    }

    @Test("Remote MediaSession bridge message types pass document ID gate")
    func remoteMediaSessionMessagesPassDocumentIDGate() {
        for messageType in ["REMOTE_NEXT", "REMOTE_PREVIOUS", "REMOTE_PLAY", "REMOTE_PAUSE", "REMOTE_SEEK_TO"] {
            #expect(SingletonPlayerWebView.isRemoteMediaCommandMessageType(messageType))
            #expect(SingletonPlayerWebView.acceptsBridgeDocumentID(1, expectedDocumentID: 2, messageType: messageType))
        }
        #expect(SingletonPlayerWebView.isRemoteMediaCommandMessageType("STATE_UPDATE") == false)
    }
}
