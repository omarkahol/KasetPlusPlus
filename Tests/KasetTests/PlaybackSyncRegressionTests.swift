import Foundation
import Testing
@testable import KasetPlus

@Suite("Playback & media key sync regressions", .serialized, .tags(.service))
@MainActor
struct PlaybackSyncRegressionTests {
    @Test("Caption normalization treats empty and 'off' codes as nil")
    func captionNormalization() {
        #expect(YouTubePlayerService.normalizedCaptionLanguageCode(nil) == nil)
        #expect(YouTubePlayerService.normalizedCaptionLanguageCode("") == nil)
        #expect(YouTubePlayerService.normalizedCaptionLanguageCode("   ") == nil)
        #expect(YouTubePlayerService.normalizedCaptionLanguageCode("off") == nil)
        #expect(YouTubePlayerService.normalizedCaptionLanguageCode("OFF") == nil)
        #expect(YouTubePlayerService.normalizedCaptionLanguageCode(" en ") == "en")
    }

    @Test("Music starting transfers PlaybackArbiter activeSource from video to music")
    func arbiterTransfersSourceToMusic() {
        let playerService = PlayerService()
        let youtubeService = YouTubePlayerService(webKitManager: .shared)
        let arbiter = PlaybackArbiter(playerService: playerService, youtubePlayerService: youtubeService)

        arbiter.videoWillStartPlaying()
        #expect(arbiter.activeSource == .video)

        arbiter.musicDidStartPlaying()
        #expect(arbiter.activeSource == .music)
        #expect(arbiter.routesMediaKeysToVideo == false)
    }

    @Test("Native video playPause resumes immediately when paused even after prior resume intent")
    func nativeVideoPlayPauseResumesWhenPaused() {
        let controller = MockYouTubeWatchPlaybackController()
        let service = YouTubePlayerService(webKitManager: .shared, playbackController: controller)
        let video = YouTubeVideo(
            videoId: "vid1",
            title: "Test Video",
            channelName: "Channel",
            channelId: nil,
            lengthText: "2:00",
            viewCountText: nil,
            publishedText: nil,
            thumbnailURL: nil
        )

        service.play(video: video)
        // Simulate native video paused before playback started.
        service.performPause()
        #expect(service.isPlaying == false)

        // First playPause press must resume immediately, not pause again.
        service.performPlayPause()
        #expect(service.isPlaying == true)
    }

    @Test("Video start fences music state synchronously so stale music callbacks cannot reclaim activeSource")
    func videoStartFencesMusicStateSynchronously() {
        let playerService = PlayerService()
        playerService.state = .playing
        let controller = MockYouTubeWatchPlaybackController()
        let youtubeService = YouTubePlayerService(
            playbackController: controller,
            prefersNativeVideoStreaming: false
        )
        let arbiter = PlaybackArbiter(playerService: playerService, youtubePlayerService: youtubeService)
        let video = YouTubeVideo(
            videoId: "vid-switch-1",
            title: "Switch Video",
            channelName: "Channel",
            channelId: nil,
            lengthText: "2:00",
            viewCountText: nil,
            publishedText: nil,
            thumbnailURL: nil
        )

        youtubeService.play(video: video)

        #expect(arbiter.activeSource == .video)
        #expect(playerService.state == .paused)
        #expect(playerService.isExplicitPauseIntentActive == true)

        // A late music state update arriving before the async pause Task settles
        // must not flip activeSource back to music or pause the video.
        arbiter.musicDidStartPlaying()
        #expect(arbiter.activeSource == .video)
        #expect(controller.pauseCount == 0)
    }

    @Test("Music starting pauses a YouTube video that is still loading")
    func musicStartPausesLoadingVideo() {
        let playerService = PlayerService()
        let controller = MockYouTubeWatchPlaybackController()
        let youtubeService = YouTubePlayerService(
            playbackController: controller,
            prefersNativeVideoStreaming: false
        )
        let arbiter = PlaybackArbiter(playerService: playerService, youtubePlayerService: youtubeService)
        let video = YouTubeVideo(
            videoId: "vid-loading-1",
            title: "Loading Video",
            channelName: "Channel",
            channelId: nil,
            lengthText: "2:00",
            viewCountText: nil,
            publishedText: nil,
            thumbnailURL: nil
        )

        youtubeService.play(video: video)
        #expect(youtubeService.isPlaybackLoading == true)
        #expect(youtubeService.isPlaying == false)

        // Genuine music resume clears the explicit pause fence.
        playerService.isExplicitPauseIntentActive = false
        arbiter.musicDidStartPlaying()

        #expect(arbiter.activeSource == .music)
        #expect(controller.pauseCount == 1)
    }

    @Test("Playing a new YouTube video clears leftover prepareForSourceSwitch pauseInPlace flag")
    func playClearsLeftoverPauseInPlaceOnDisappear() {
        let controller = MockYouTubeWatchPlaybackController()
        let youtubeService = YouTubePlayerService(
            playbackController: controller,
            prefersNativeVideoStreaming: false
        )
        let firstVideo = YouTubeVideo(
            videoId: "vid-first",
            title: "First",
            channelName: "Channel",
            channelId: nil,
            lengthText: "1:00",
            viewCountText: nil,
            publishedText: nil,
            thumbnailURL: nil
        )
        let secondVideo = YouTubeVideo(
            videoId: "vid-second",
            title: "Second",
            channelName: "Channel",
            channelId: nil,
            lengthText: "2:00",
            viewCountText: nil,
            publishedText: nil,
            thumbnailURL: nil
        )

        youtubeService.play(video: firstVideo)
        youtubeService.prepareForSourceSwitch()

        // Playing a new video must reset pauseInPlaceOnDisappear so navigating away
        // from the new video tears down or pops out instead of staying orphaned inline.
        youtubeService.play(video: secondVideo)
        youtubeService.activeInlineVideoId = secondVideo.videoId
        youtubeService.inlineSurfaceWillDisappear(videoId: secondVideo.videoId)

        #expect(youtubeService.currentVideo == nil)
    }
}
