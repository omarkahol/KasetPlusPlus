import AppKit
import Foundation
import os

// MARK: - Constants

/// AppleScript error code for when PlayerService is not available.
private let errPlayerNotAvailable: Int = -1728 // errAENoSuchObject

/// Error message when PlayerService is not available.
private let playerNotAvailableMessage = "Player service not initialized. Please wait for the app to fully launch."

/// Shared logger for scripting commands.
private let logger = DiagnosticsLogger.scripting

// MARK: - Helpers

/// Checks if PlayerService.shared is available. Must be called from main thread.
@MainActor
private func getPlayerService() -> PlayerService? {
    PlayerService.shared
}

private extension NSScriptCommand {
    func requirePlayerService(for commandName: String) -> PlayerService? {
        guard let playerService = MainActor.assumeIsolated({ getPlayerService() }) else {
            logger.error("\(commandName) command failed: PlayerService.shared is nil")
            self.scriptErrorNumber = errPlayerNotAvailable
            self.scriptErrorString = playerNotAvailableMessage
            return nil
        }
        return playerService
    }

    func performAsyncPlayerCommand(
        _ commandName: String,
        action: @escaping @MainActor (PlayerService) async -> Void
    ) -> Any? {
        guard let playerService = self.requirePlayerService(for: commandName) else {
            return nil
        }
        logger.info("Executing \(commandName) command")
        Task { @MainActor in
            await action(playerService)
        }
        return nil
    }

    func performSyncPlayerCommand(
        _ commandName: String,
        action: @MainActor (PlayerService) -> Void
    ) -> Any? {
        guard let playerService = self.requirePlayerService(for: commandName) else {
            return nil
        }
        logger.info("Executing \(commandName) command")
        MainActor.assumeIsolated {
            action(playerService)
        }
        return nil
    }

    func performJSONPlayerCommand(
        _ commandName: String,
        buildInfo: @MainActor (PlayerService) -> [String: Any]
    ) -> String {
        guard let playerService = self.requirePlayerService(for: commandName) else {
            return "{\"error\": \"Player not available\"}"
        }
        return MainActor.assumeIsolated {
            logger.info("Executing \(commandName) command")
            let info = buildInfo(playerService)
            if let data = try? JSONSerialization.data(withJSONObject: info, options: [.sortedKeys]),
               let json = String(data: data, encoding: .utf8)
            {
                return json
            }
            logger.error("\(commandName) command failed: JSON serialization error")
            return "{}"
        }
    }
}

// MARK: - PlayCommand

/// Play command: start or resume playback.
@objc(KasetPlayCommand)
final class PlayCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        self.performAsyncPlayerCommand("play") { playerService in
            await playerService.resume()
        }
    }
}

// MARK: - PlayVideoCommand

/// PlayVideo command: play a specific video by its YouTube video ID.
@objc(KasetPlayVideoCommand)
final class PlayVideoCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        guard let videoId = self.directParameter as? String, !videoId.isEmpty else {
            logger.error("PlayVideo command failed: invalid or empty video ID")
            self.scriptErrorNumber = errAECoercionFail
            self.scriptErrorString = "Video ID must be a non-empty string."
            return nil
        }

        return self.performAsyncPlayerCommand("playVideo") { playerService in
            logger.info("Playing video ID: \(videoId)")
            let song = Song(
                id: videoId,
                title: "Loading...",
                artists: [],
                videoId: videoId
            )
            await playerService.playWithRadio(song: song)
        }
    }
}

// MARK: - PauseCommand

/// Pause command: pause playback.
@objc(KasetPauseCommand)
final class PauseCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        self.performAsyncPlayerCommand("pause") { playerService in
            await playerService.pause()
        }
    }
}

// MARK: - PlayPauseCommand

/// PlayPause command: toggle play/pause state.
@objc(KasetPlayPauseCommand)
final class PlayPauseCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        self.performAsyncPlayerCommand("playPause") { playerService in
            await playerService.playPause()
        }
    }
}

// MARK: - NextTrackCommand

/// NextTrack command: skip to the next track.
@objc(KasetNextTrackCommand)
final class NextTrackCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        self.performAsyncPlayerCommand("nextTrack") { playerService in
            await playerService.next()
        }
    }
}

// MARK: - PreviousTrackCommand

/// PreviousTrack command: go to the previous track.
@objc(KasetPreviousTrackCommand)
final class PreviousTrackCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        self.performAsyncPlayerCommand("previousTrack") { playerService in
            await playerService.previous()
        }
    }
}

// MARK: - SetVolumeCommand

/// SetVolume command: set the playback volume (0-100).
@objc(KasetSetVolumeCommand)
final class SetVolumeCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        guard let volumeValue = directParameter as? Int else {
            logger.error("SetVolume command failed: invalid volume parameter")
            self.scriptErrorNumber = errAECoercionFail
            self.scriptErrorString = "Volume must be an integer between 0 and 100."
            return nil
        }

        let normalizedVolume = Double(max(0, min(100, volumeValue))) / 100.0
        return self.performAsyncPlayerCommand("setVolume") { playerService in
            await playerService.setVolume(normalizedVolume)
        }
    }
}

// MARK: - ToggleShuffleCommand

/// ToggleShuffle command: toggle shuffle mode.
/// This is a synchronous operation.
@objc(KasetToggleShuffleCommand)
final class ToggleShuffleCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        self.performSyncPlayerCommand("toggleShuffle") { playerService in
            playerService.toggleShuffle()
        }
    }
}

// MARK: - CycleRepeatCommand

/// CycleRepeat command: cycle through repeat modes (off, all, one).
/// This is a synchronous operation.
@objc(KasetCycleRepeatCommand)
final class CycleRepeatCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        self.performSyncPlayerCommand("cycleRepeat") { playerService in
            playerService.cycleRepeatMode()
        }
    }
}

// MARK: - ToggleMuteCommand

/// ToggleMute command: toggle mute state.
@objc(KasetToggleMuteCommand)
final class ToggleMuteCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        self.performAsyncPlayerCommand("toggleMute") { playerService in
            await playerService.toggleMute()
        }
    }
}

// MARK: - GetPlayerInfoCommand

/// GetPlayerInfo command: returns current player state as JSON.
/// This is a synchronous operation that returns immediately.
@objc(KasetGetPlayerInfoCommand)
final class GetPlayerInfoCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        self.performJSONPlayerCommand("getPlayerInfo") { playerService in
            let track = playerService.currentTrack
            let repeatMode = switch playerService.repeatMode {
            case .off: "off"
            case .all: "all"
            case .one: "one"
            }

            let likeStatus = switch playerService.currentTrackLikeStatus {
            case .like: "liked"
            case .dislike: "disliked"
            case .indifferent: "none"
            }

            var info: [String: Any] = [
                "isPlaying": playerService.isPlaying,
                "isPaused": playerService.state == .paused,
                "position": playerService.progress,
                "duration": playerService.duration,
                "volume": Int(playerService.volume * 100),
                "shuffling": playerService.shuffleEnabled,
                "repeating": repeatMode,
                "muted": playerService.isMuted,
                "likeStatus": likeStatus,
            ]

            if let track {
                info["currentTrack"] = [
                    "name": track.title,
                    "artist": track.artistsDisplay,
                    "album": track.album?.title ?? "",
                    "duration": track.duration ?? 0,
                    "videoId": track.videoId,
                    "artworkURL": track.thumbnailURL?.absoluteString ?? "",
                ]
            }
            return info
        }
    }
}

// MARK: - LikeTrackCommand

/// LikeTrack command: like/unlike the current track.
/// This is a synchronous operation.
@objc(KasetLikeTrackCommand)
final class LikeTrackCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        self.performSyncPlayerCommand("likeTrack") { playerService in
            playerService.likeCurrentTrack()
        }
    }
}

// MARK: - DislikeTrackCommand

/// DislikeTrack command: dislike/undislike the current track.
/// This is a synchronous operation.
@objc(KasetDislikeTrackCommand)
final class DislikeTrackCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        self.performSyncPlayerCommand("dislikeTrack") { playerService in
            playerService.dislikeCurrentTrack()
        }
    }
}

// MARK: - GetPlayQueueCommand

/// GetPlayQueue command: returns the current playback queue and active index as JSON.
/// This is a synchronous operation that returns immediately.
@objc(KasetGetPlayQueueCommand)
final class GetPlayQueueCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        self.performJSONPlayerCommand("getPlayQueue") { playerService in
            let tracks = playerService.queue.map { track -> [String: Any] in
                [
                    "name": track.title,
                    "artist": track.artistsDisplay,
                    "album": track.album?.title ?? "",
                    "duration": track.duration ?? 0,
                    "videoId": track.videoId,
                    "audioVideoId": track.preferredAudioVideoId,
                    "artworkURL": track.thumbnailURL?.absoluteString ?? "",
                ]
            }

            return [
                "currentIndex": playerService.activePlaybackQueueIndex.map { $0 + 1 } ?? 0,
                "tracks": tracks,
            ]
        }
    }
}

// MARK: - PlayTrackAtIndexCommand

/// PlayTrackAtIndex command: plays a specific track from the queue by its 1-based index.
@objc(KasetPlayTrackAtIndexCommand)
final class PlayTrackAtIndexCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        guard let indexValue = self.directParameter as? Int else {
            logger.error("PlayTrackAtIndex command failed: invalid index parameter")
            self.scriptErrorNumber = errAECoercionFail
            self.scriptErrorString = "Track index must be an integer."
            return nil
        }

        guard let playerService = self.requirePlayerService(for: "playTrackAtIndex") else {
            return nil
        }

        let queueCount = MainActor.assumeIsolated { playerService.queueEntries.count }

        // Convert 1-based AppleScript index to 0-based Swift index
        let zeroBasedIndex = indexValue - 1

        guard zeroBasedIndex >= 0, zeroBasedIndex < queueCount else {
            logger.error("PlayTrackAtIndex command failed: index \(indexValue) out of bounds (1..\(queueCount))")
            self.scriptErrorNumber = -1728 // errAENoSuchObject
            self.scriptErrorString = "Index out of bounds. The queue contains \(queueCount) tracks."
            return nil
        }

        let selection = MainActor.assumeIsolated { () -> (UUID, MusicPlaybackReservation)? in
            guard let entryID = playerService.queueEntries[safe: zeroBasedIndex]?.id else { return nil }
            return (entryID, playerService.reserveMusicPlaybackIntent())
        }
        guard let (entryID, reservation) = selection else { return nil }
        logger.info("Executing playTrackAtIndex command with index: \(indexValue)")
        Task { @MainActor in
            guard let intent = playerService.claimMusicPlaybackIntent(
                reservation,
                queueEntryID: entryID
            ) else { return }
            await playerService.playFromQueue(entryID: entryID, intent: intent)
        }
        return nil
    }
}
