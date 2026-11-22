import Foundation

// MARK: - YouTubePlayerServiceProtocol

/// Protocol abstracting YouTube video playback state and remote-command handling
/// for decoupling consumers such as `NowPlayingManager` and `DiscordRichPresenceService`.
@MainActor
protocol YouTubePlayerServiceProtocol: AnyObject {
    var currentVideo: YouTubeVideo? { get }
    var isPlaying: Bool { get }
    var isPlaybackLoading: Bool { get }
    var isPlayingNativeVideo: Bool { get }
    var progress: Double { get }
    var duration: Double { get }
    var playbackSpeed: Double { get }
    var isLive: Bool { get }
    var isShowingAd: Bool { get }

    func handleRemoteResume(issuedAtMilliseconds: Double)
    func handleRemotePause(issuedAtMilliseconds: Double)
    func handleRemoteTogglePlayPause(issuedAtMilliseconds: Double)
    func handleRemoteSeek(to seconds: Double, issuedAtMilliseconds: Double)
    func handleRemoteSkipForward(issuedAtMilliseconds: Double) async
    func handleRemoteSkipBackward(issuedAtMilliseconds: Double)
}
