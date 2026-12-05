import AppIntents
import AppKit
import Foundation

// MARK: - TogglePlayPauseIntent

/// AppIntent invoked by widget Play/Pause buttons.
public struct TogglePlayPauseIntent: AudioPlaybackIntent {
    public static let title: LocalizedStringResource = "Play or Pause"
    public static let description = IntentDescription("Toggle playback in KasetPlusPlus.")
    public static let openAppWhenRun = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        let isRunning = await MainActor.run {
            !NSRunningApplication.runningApplications(withBundleIdentifier: WidgetIPC.appBundleIdentifier).isEmpty
        }

        if isRunning {
            WidgetIPC.postDarwinNotification(WidgetIPC.DarwinNotification.togglePlayPause)
            return .result()
        }

        let resumeURL = Self.loadResumeURL()
        if let resumeURL {
            await MainActor.run {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = false
                config.hides = true
                NSWorkspace.shared.open(resumeURL, configuration: config) { _, _ in }
            }
        }
        return .result()
    }

    private static func loadResumeURL() -> URL? {
        let url = WidgetIPC.snapshotFileURL()
        guard let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(WidgetPlaybackSnapshot.self, from: data),
              snapshot.hasContent
        else {
            return WidgetIPC.resumePlaybackURL
        }
        return WidgetIPC.resumeURL(fallbackVideoId: snapshot.contentId, source: snapshot.source)
    }
}

// MARK: - NextTrackIntent

/// AppIntent invoked by widget Next Track buttons.
public struct NextTrackIntent: AudioPlaybackIntent {
    public static let title: LocalizedStringResource = "Next Track"
    public static let description = IntentDescription("Skip to the next track in KasetPlusPlus.")
    public static let openAppWhenRun = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        WidgetIPC.postDarwinNotification(WidgetIPC.DarwinNotification.nextTrack)
        return .result()
    }
}

// MARK: - PreviousTrackIntent

/// AppIntent invoked by widget Previous Track buttons.
public struct PreviousTrackIntent: AudioPlaybackIntent {
    public static let title: LocalizedStringResource = "Previous Track"
    public static let description = IntentDescription("Go back to the previous track in KasetPlusPlus.")
    public static let openAppWhenRun = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        WidgetIPC.postDarwinNotification(WidgetIPC.DarwinNotification.previousTrack)
        return .result()
    }
}

// MARK: - ToggleLikeIntent

/// AppIntent invoked by widget Like buttons.
public struct ToggleLikeIntent: AudioPlaybackIntent {
    public static let title: LocalizedStringResource = "Toggle Like"
    public static let description = IntentDescription("Like or unlike the current track in KasetPlusPlus.")
    public static let openAppWhenRun = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        WidgetIPC.postDarwinNotification(WidgetIPC.DarwinNotification.toggleLike)
        return .result()
    }
}

// MARK: - PlayTrackIntent

/// AppIntent invoked by widget Up Next rows to start a track in the background
/// without activating or focusing KasetPlusPlus.
public struct PlayTrackIntent: AudioPlaybackIntent {
    public static let title: LocalizedStringResource = "Play Track"
    public static let description = IntentDescription("Play a track in KasetPlusPlus without bringing the app to the foreground.")
    public static let openAppWhenRun = false

    @Parameter(title: "Video ID") public var videoId: String

    public init() {
        self.videoId = ""
    }

    public init(videoId: String) {
        self.videoId = videoId
    }

    public func perform() async throws -> some IntentResult {
        guard let url = WidgetIPC.playSongURL(videoId: self.videoId, background: true) else {
            return .result()
        }
        await MainActor.run {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            config.hides = false
            NSWorkspace.shared.open(url, configuration: config) { _, _ in }
        }
        return .result()
    }
}
