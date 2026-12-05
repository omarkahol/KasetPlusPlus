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
