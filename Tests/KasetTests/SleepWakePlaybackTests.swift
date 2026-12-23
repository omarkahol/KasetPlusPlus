import Foundation
import JavaScriptCore
import Testing
@testable import KasetPlus

// MARK: - SleepWakePlaybackTests

@Suite("Sleep and wake playback lifecycle", .serialized, .tags(.service))
@MainActor
struct SleepWakePlaybackTests {
    @Test("Playing track pauses on system sleep and stays paused after wake")
    func playingTrackPausesOnSleepAndStaysPausedOnWake() async {
        let playerService = PlayerService()
        let delegate = AppDelegate()
        delegate.playerService = playerService

        let song = self.makeSong(id: "sleep-playing-1")
        await playerService.playQueue([song], startingAt: 0)
        playerService.updatePlaybackState(isPlaying: true, progress: 32, duration: 200, observedVideoId: song.videoId)
        #expect(playerService.state == .playing)
        #expect(playerService.shouldResumeAfterInterruption)
        #expect(!playerService.isExplicitPauseIntentActive)

        delegate.handleSystemWillSleep()

        #expect(playerService.state == .paused)
        #expect(!playerService.shouldResumeAfterInterruption)
        #expect(playerService.isExplicitPauseIntentActive)

        delegate.handleSystemDidWake()

        #expect(playerService.state == .paused)
        #expect(!playerService.shouldResumeAfterInterruption)
        #expect(playerService.isExplicitPauseIntentActive)

        // A late or spontaneous playing event from WebKit on wake must not resume playback.
        playerService.updatePlaybackState(isPlaying: true, progress: 33, duration: 200, observedVideoId: song.videoId)
        #expect(playerService.state == .paused)
        #expect(playerService.isExplicitPauseIntentActive)
    }

    @Test("Paused track remains paused across system sleep and wake")
    func pausedTrackRemainsPausedAcrossSleepAndWake() async {
        let playerService = PlayerService()
        let delegate = AppDelegate()
        delegate.playerService = playerService

        let song = self.makeSong(id: "sleep-paused-1")
        await playerService.playQueue([song], startingAt: 0)
        playerService.updatePlaybackState(isPlaying: true, progress: 45, duration: 200, observedVideoId: song.videoId)
        await playerService.pause()
        #expect(playerService.state == .paused)

        delegate.handleSystemWillSleep()
        delegate.handleSystemDidWake()

        #expect(playerService.state == .paused)
        #expect(!playerService.shouldResumeAfterInterruption)
        #expect(playerService.isExplicitPauseIntentActive)

        // A spontaneous playing event on wake must be rejected.
        playerService.updatePlaybackState(isPlaying: true, progress: 46, duration: 200, observedVideoId: song.videoId)
        #expect(playerService.state == .paused)
        #expect(playerService.isExplicitPauseIntentActive)
    }

    @Test("Idle player stays idle across system sleep and wake")
    func idlePlayerStaysIdleAcrossSleepAndWake() {
        let playerService = PlayerService()
        let delegate = AppDelegate()
        delegate.playerService = playerService

        #expect(playerService.state == .idle)

        delegate.handleSystemWillSleep()
        delegate.handleSystemDidWake()

        #expect(playerService.state == .idle)
    }

    @Test("Paused native playback failure does not auto-play in WebView on wake")
    func pausedNativePlaybackFailureDefersWebRecoveryWithoutAutoPlay() {
        let playerService = PlayerService()
        let song = self.makeSong(id: "native-paused-failure")
        playerService.currentTrack = song
        playerService.isPlayingOfflineTrack = true
        playerService.state = .paused
        playerService.progress = 78
        playerService.shouldResumeAfterInterruption = false
        playerService.isExplicitPauseIntentActive = true

        playerService.handleNativePlaybackFailure(
            videoId: song.videoId,
            error: URLError(.networkConnectionLost)
        )

        #expect(!playerService.isPlayingOfflineTrack)
        #expect(playerService.state == .paused)
        #expect(!playerService.shouldResumeAfterInterruption)
        #expect(playerService.isExplicitPauseIntentActive)
        #expect(playerService.isPendingRestoredLoadDeferred)
        #expect(!playerService.shouldAutoResumeAfterRestoredLoad)
        #expect(playerService.pendingRestoredSeek == 78)
    }

    @Test("WebView pause command blocks autoplay and pauses both movie_player and video")
    func pauseCommandScriptBlocksAutoplayAndPausesMoviePlayer() throws {
        let context = try #require(JSContext())
        context.evaluateScript("""
            var window = {
                __kasetAutoplayPending: true,
                __kasetPlaybackSuppressed: false,
                __kasetBlockAutoplay: false,
                __kasetAudioOutput: {
                    stopCount: 0,
                    stop: function() { this.stopCount += 1; }
                }
            };
            var moviePlayer = {
                pauseVideoCount: 0,
                pauseVideo: function() { this.pauseVideoCount += 1; }
            };
            var video = {
                paused: false,
                pauseCount: 0,
                pause: function() { this.paused = true; this.pauseCount += 1; }
            };
            var document = {
                getElementById: function(id) { return id === 'movie_player' ? moviePlayer : null; },
                querySelector: function(selector) { return selector === 'video' ? video : null; }
            };
        """)

        let result = context.evaluateScript(SingletonPlayerWebView.pauseCommandScript)?.toString()

        #expect(result == "paused")
        #expect(context.evaluateScript("window.__kasetAutoplayPending")?.toBool() == false)
        #expect(context.evaluateScript("window.__kasetPlaybackSuppressed")?.toBool() == true)
        #expect(context.evaluateScript("window.__kasetBlockAutoplay")?.toBool() == true)
        #expect(context.evaluateScript("window.__kasetAudioOutput.stopCount")?.toInt32() == 1)
        #expect(context.evaluateScript("moviePlayer.pauseVideoCount")?.toInt32() == 1)
        #expect(context.evaluateScript("video.pauseCount")?.toInt32() == 1)
        #expect(context.evaluateScript("video.paused")?.toBool() == true)
    }

    private func makeSong(id: String) -> Song {
        Song(
            id: id,
            title: "Song \(id)",
            artists: [Artist(id: "artist-\(id)", name: "Artist \(id)")],
            album: nil,
            duration: 200,
            thumbnailURL: nil,
            videoId: id
        )
    }
}
