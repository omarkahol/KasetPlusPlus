import Foundation
import Observation

// MARK: - DiscordRichPresenceService

/// Publishes what Kaset is playing to the local Discord client (issue #34).
///
/// Uses `withObservationTracking` on the active players when connected, and
/// only uses a backoff timer when waiting for the local Discord IPC socket.
@MainActor
@Observable
final class DiscordRichPresenceService {
    static let shared = DiscordRichPresenceService()

    /// How the connection is doing, surfaced in Settings so a failure is
    /// visible instead of the presence just never appearing.
    enum Status: Equatable {
        case disabled
        case waitingForDiscord
        case connected
        case rejected(String)
        case failed(String)
    }

    private(set) var status: Status = .disabled

    private let client = DiscordIPCClient()
    private let logger = DiagnosticsLogger.player
    private var pollTask: Task<Void, Never>?
    private var observationGeneration: UInt64 = 0
    private var lastSnapshot: DiscordPresenceSnapshot?
    private var isConnected = false
    /// The Application ID the running loop is using, so editing the field
    /// reconnects instead of silently keeping the old identity.
    private var activeApplicationID: String?

    private weak var playerService: (any PlayerServiceProtocol)?
    private weak var youtubePlayerService: (any YouTubePlayerServiceProtocol)?

    /// Backoff when Discord is not running, so we are not stat-ing ten socket
    /// paths continuously all day.
    private static let idleRetryInterval: Duration = .seconds(30)

    private init() {}

    func configure(
        playerService: any PlayerServiceProtocol,
        youtubePlayerService: any YouTubePlayerServiceProtocol
    ) {
        self.playerService = playerService
        self.youtubePlayerService = youtubePlayerService
        self.refreshEnablement()
    }

    /// Starts or stops the observation/connection loop to match current settings.
    func refreshEnablement() {
        let settings = SettingsManager.shared
        guard settings.discordRichPresenceEnabled else {
            self.stop(status: .disabled)
            return
        }
        // A build whose application ID constant is broken simply stays off; the
        // suite pins that constant so it cannot ship that way.
        let applicationID = DiscordPresenceActivity.defaultApplicationID
        guard DiscordPresenceActivity.isValidApplicationID(applicationID) else {
            self.stop(status: .disabled)
            return
        }
        if self.pollTask != nil || self.isConnected {
            guard self.activeApplicationID != applicationID else { return }
            self.stop(status: .waitingForDiscord)
        }
        self.activeApplicationID = applicationID
        self.status = .waitingForDiscord
        self.observationGeneration &+= 1
        let generation = self.observationGeneration
        self.pollTask = Task { [weak self] in
            await self?.connectAndObserve(generation: generation)
        }
    }

    private func stop(status: Status) {
        self.observationGeneration &+= 1
        self.pollTask?.cancel()
        self.pollTask = nil
        self.lastSnapshot = nil
        self.activeApplicationID = nil
        self.status = status
        let client = self.client
        self.isConnected = false
        Task { await client.disconnect() }
    }

    // MARK: - Connection & Observation

    private func connectAndObserve(generation: UInt64) async {
        while !Task.isCancelled, self.observationGeneration == generation {
            let applicationID = self.activeApplicationID ?? DiscordPresenceActivity.defaultApplicationID
            do {
                try await self.client.connect(applicationID: applicationID)
                guard !Task.isCancelled, self.observationGeneration == generation else { return }
                self.isConnected = true
                self.status = .connected
                self.lastSnapshot = nil
                self.pollTask = nil
                await self.publishAndObserve(generation: generation)
                return
            } catch DiscordIPCError.discordNotRunning {
                self.status = .waitingForDiscord
            } catch let DiscordIPCError.rejected(code, message) {
                self.logger.error("Discord rejected the Rich Presence handshake (\(code)): \(message)")
                self.stop(status: .rejected(message))
                return
            } catch {
                self.status = .failed(error.localizedDescription)
            }
            try? await Task.sleep(for: Self.idleRetryInterval)
        }
    }

    private func publishAndObserve(generation: UInt64) async {
        guard self.isConnected, self.observationGeneration == generation else { return }

        var snapshot: DiscordPresenceSnapshot?
        withObservationTracking {
            snapshot = self.currentSnapshot()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.observationGeneration == generation, self.isConnected else { return }
                await self.publishAndObserve(generation: generation)
            }
        }

        guard snapshot != self.lastSnapshot else { return }

        do {
            let payload = snapshot.map(DiscordPresenceActivity.payload)
            try await self.client.setActivity(payload, processID: ProcessInfo.processInfo.processIdentifier)
            self.lastSnapshot = snapshot
            self.status = .connected
        } catch {
            // Discord quit or the socket died: drop back to reconnecting.
            self.logger.error("Discord presence update failed: \(error.localizedDescription)")
            self.isConnected = false
            self.lastSnapshot = nil
            self.status = .waitingForDiscord
            await self.client.disconnect()
            guard self.observationGeneration == generation else { return }
            self.pollTask = Task { [weak self] in
                try? await Task.sleep(for: Self.idleRetryInterval)
                guard let self, !Task.isCancelled, self.observationGeneration == generation else { return }
                await self.connectAndObserve(generation: generation)
            }
        }
    }

    // MARK: - Snapshot

    /// Reads whichever player is actually playing. Video wins when it has a
    /// current video, matching how the rest of the app treats source priority.
    private func currentSnapshot() -> DiscordPresenceSnapshot? {
        if let youtube = self.youtubePlayerService, let video = youtube.currentVideo {
            return DiscordPresenceSnapshot(
                title: video.title,
                artist: video.channelName,
                artworkURL: video.thumbnailURL,
                isPlaying: youtube.isPlaying,
                duration: youtube.duration,
                isVideo: true,
                startedAt: Self.startInstant(elapsed: youtube.progress, isPlaying: youtube.isPlaying)
            )
        }
        if let player = self.playerService, let track = player.currentTrack {
            let isPlaying = player.state == .playing
            return DiscordPresenceSnapshot(
                title: track.title,
                artist: track.artists.map(\.name).joined(separator: ", "),
                artworkURL: track.thumbnailURL,
                isPlaying: isPlaying,
                duration: player.duration,
                isVideo: false,
                startedAt: Self.startInstant(elapsed: player.progress, isPlaying: isPlaying)
            )
        }
        return nil
    }

    /// When the track started, in wall-clock terms, rounded to a second so a
    /// steady poll does not report a "new" snapshot on every tick.
    nonisolated static func startInstant(elapsed: TimeInterval, isPlaying: Bool, now: Date = Date()) -> Date? {
        guard isPlaying, elapsed.isFinite, elapsed >= 0 else { return nil }
        return Date(timeIntervalSince1970: (now.timeIntervalSince1970 - elapsed).rounded())
    }
}
