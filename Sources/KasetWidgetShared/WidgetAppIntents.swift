import AppIntents
import Foundation

// MARK: - TogglePlayPauseIntent

/// AppIntent invoked by widget Play/Pause buttons.
public struct TogglePlayPauseIntent: AppIntent {
    public static let title: LocalizedStringResource = "Play or Pause"
    public static let description = IntentDescription("Toggle playback in KasetPlusPlus.")

    public init() {}

    public func perform() async throws -> some IntentResult {
        WidgetIPC.postDarwinNotification(WidgetIPC.DarwinNotification.togglePlayPause)
        return .result()
    }
}

// MARK: - NextTrackIntent

/// AppIntent invoked by widget Next Track buttons.
public struct NextTrackIntent: AppIntent {
    public static let title: LocalizedStringResource = "Next Track"
    public static let description = IntentDescription("Skip to the next track in KasetPlusPlus.")

    public init() {}

    public func perform() async throws -> some IntentResult {
        WidgetIPC.postDarwinNotification(WidgetIPC.DarwinNotification.nextTrack)
        return .result()
    }
}

// MARK: - PreviousTrackIntent

/// AppIntent invoked by widget Previous Track buttons.
public struct PreviousTrackIntent: AppIntent {
    public static let title: LocalizedStringResource = "Previous Track"
    public static let description = IntentDescription("Go back to the previous track in KasetPlusPlus.")

    public init() {}

    public func perform() async throws -> some IntentResult {
        WidgetIPC.postDarwinNotification(WidgetIPC.DarwinNotification.previousTrack)
        return .result()
    }
}

// MARK: - ToggleLikeIntent

/// AppIntent invoked by widget Like buttons.
public struct ToggleLikeIntent: AppIntent {
    public static let title: LocalizedStringResource = "Toggle Like"
    public static let description = IntentDescription("Like or unlike the current track in KasetPlusPlus.")

    public init() {}

    public func perform() async throws -> some IntentResult {
        WidgetIPC.postDarwinNotification(WidgetIPC.DarwinNotification.toggleLike)
        return .result()
    }
}
