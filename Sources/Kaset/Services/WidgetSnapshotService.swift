import Foundation
import ImageIO
import KasetWidgetShared
import Observation
import UniformTypeIdentifiers
import WidgetKit

// MARK: - WidgetSnapshotService

/// Bridges playback state, queue, favorites, and widget commands between the
/// main KasetPlusPlus app and the KasetWidgets WidgetKit extension.
@MainActor
@Observable
final class WidgetSnapshotService {
    // MARK: - Properties

    private let playerService: PlayerService
    private let youtubePlayerService: YouTubePlayerService
    private let playbackArbiter: PlaybackArbiter
    private let likeStatusManager: SongLikeStatusManager
    private let favoritesManager: FavoritesManager
    private let sidebarPinnedItemsManager: SidebarPinnedItemsManager
    private let homeDirectoryURL: URL

    private var isStarted = false
    private var debounceTask: Task<Void, Never>?
    private var lastWrittenSnapshot: WidgetPlaybackSnapshot?
    private var lastArtworkSourceURL: URL?
    private var lastArtworkFileName: String?

    @ObservationIgnored nonisolated(unsafe) var isObservingDarwin = false

    // MARK: - Initialization

    init(
        playerService: PlayerService,
        youtubePlayerService: YouTubePlayerService,
        playbackArbiter: PlaybackArbiter,
        likeStatusManager: SongLikeStatusManager = .shared,
        favoritesManager: FavoritesManager = .shared,
        sidebarPinnedItemsManager: SidebarPinnedItemsManager = .shared,
        homeDirectoryURL: URL = WidgetIPC.realHomeDirectoryURL()
    ) {
        self.playerService = playerService
        self.youtubePlayerService = youtubePlayerService
        self.playbackArbiter = playbackArbiter
        self.likeStatusManager = likeStatusManager
        self.favoritesManager = favoritesManager
        self.sidebarPinnedItemsManager = sidebarPinnedItemsManager
        self.homeDirectoryURL = homeDirectoryURL
    }

    deinit {
        if self.isObservingDarwin {
            let center = CFNotificationCenterGetDarwinNotifyCenter()
            CFNotificationCenterRemoveEveryObserver(center, Unmanaged.passUnretained(self).toOpaque())
        }
    }

    // MARK: - Lifecycle

    /// Begins observing playback state and listening for widget Darwin commands.
    func start() {
        guard !self.isStarted else { return }
        self.isStarted = true
        self.registerDarwinObservers()
        self.registerObservation()
        self.scheduleSnapshotWrite(immediate: true)
    }

    /// Writes a paused snapshot immediately before app termination.
    func prepareForTermination() {
        self.debounceTask?.cancel()
        self.debounceTask = nil
        guard self.isStarted else { return }

        let snapshot = self.buildSnapshot(
            isPlayingOverride: false,
            artworkFileName: self.lastArtworkFileName
        )
        self.persistSnapshot(snapshot)
        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: - Observation

    private func registerObservation() {
        guard self.isStarted else { return }

        withObservationTracking {
            _ = self.playbackArbiter.activeSource
            _ = self.playerService.currentTrack
            _ = self.playerService.currentTrackMetadataRevision
            _ = self.playerService.state
            _ = self.playerService.duration
            _ = self.playerService.currentIndex
            _ = self.playerService.queueEntries
            _ = self.playerService.currentTrackLikeStatus

            _ = self.youtubePlayerService.currentVideo
            _ = self.youtubePlayerService.isPlaying
            _ = self.youtubePlayerService.duration
            _ = self.youtubePlayerService.currentRating
            _ = self.youtubePlayerService.upNext

            _ = self.likeStatusManager.cacheGeneration
            _ = self.likeStatusManager.lastLikeEvent
            _ = self.favoritesManager.items
            _ = self.sidebarPinnedItemsManager.items
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isStarted else { return }
                self.registerObservation()
                self.scheduleSnapshotWrite(immediate: self.shouldWriteImmediately())
            }
        }
    }

    private func shouldWriteImmediately() -> Bool {
        guard let last = self.lastWrittenSnapshot else { return true }
        let isVideo = self.playbackArbiter.routesMediaKeysToVideo
        let currentSource: WidgetPlaybackSnapshot.Source = isVideo ? .video : .music
        if last.source != currentSource {
            return true
        }
        if isVideo {
            let video = self.youtubePlayerService.currentVideo
            return last.contentId != video?.videoId
                || last.isPlaying != self.youtubePlayerService.isPlaying
                || last.isLiked != (self.youtubePlayerService.currentRating == .like)
                || last.title != (video?.title ?? "")
        }
        let track = self.playerService.currentTrack
        let isLiked: Bool = if let track {
            (self.likeStatusManager.status(for: track) ?? self.playerService.currentTrackLikeStatus) == .like
        } else {
            false
        }
        return last.contentId != track?.videoId
            || last.isPlaying != self.playerService.isPlaying
            || last.isLiked != isLiked
            || last.title != (track?.title ?? "")
    }

    private func scheduleSnapshotWrite(immediate: Bool) {
        self.debounceTask?.cancel()
        self.debounceTask = Task { @MainActor [weak self] in
            if !immediate {
                try? await Task.sleep(for: .milliseconds(300))
            }
            guard !Task.isCancelled, let self, self.isStarted else { return }
            await self.refreshAndPersistSnapshot()
        }
    }

    // MARK: - Snapshot Construction & Persistence

    private func refreshAndPersistSnapshot() async {
        let thumbnailURL = self.currentThumbnailURL()
        let contentId = self.currentContentId()
        let cachedArtwork = self.cachedArtworkFileName(for: thumbnailURL)

        let immediateSnapshot = self.buildSnapshot(artworkFileName: cachedArtwork)
        if immediateSnapshot != self.lastWrittenSnapshot {
            self.persistSnapshot(immediateSnapshot)
            self.lastWrittenSnapshot = immediateSnapshot
            WidgetCenter.shared.reloadAllTimelines()
        }

        guard let thumbnailURL, cachedArtwork == nil else { return }
        let artworkFileName = await self.resolveArtworkFileName(
            for: thumbnailURL,
            contentId: contentId
        )
        guard !Task.isCancelled, let artworkFileName else { return }

        let updatedSnapshot = self.buildSnapshot(artworkFileName: artworkFileName)
        guard updatedSnapshot != self.lastWrittenSnapshot else { return }

        self.persistSnapshot(updatedSnapshot)
        self.lastWrittenSnapshot = updatedSnapshot
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func cachedArtworkFileName(for url: URL?) -> String? {
        guard let url else {
            self.lastArtworkSourceURL = nil
            self.lastArtworkFileName = nil
            return nil
        }
        if url == self.lastArtworkSourceURL, let cached = self.lastArtworkFileName {
            let cachedURL = WidgetIPC.artworkFileURL(fileName: cached, homeDirectoryURL: self.homeDirectoryURL)
            if FileManager.default.fileExists(atPath: cachedURL.path) {
                return cached
            }
        }
        return nil
    }

    private func currentContentId() -> String? {
        if self.playbackArbiter.routesMediaKeysToVideo {
            return self.youtubePlayerService.currentVideo?.videoId
        }
        return self.playerService.currentTrack?.videoId
    }

    private func currentThumbnailURL() -> URL? {
        if self.playbackArbiter.routesMediaKeysToVideo {
            return self.youtubePlayerService.currentVideo?.thumbnailURL
        }
        return self.playerService.currentTrack?.thumbnailURL
    }

    private func buildSnapshot(
        isPlayingOverride: Bool? = nil,
        artworkFileName: String?
    ) -> WidgetPlaybackSnapshot {
        let favorites = self.buildFavoriteEntries()

        if self.playbackArbiter.routesMediaKeysToVideo,
           let video = self.youtubePlayerService.currentVideo
        {
            let upNext = self.youtubePlayerService.upNext.prefix(4).map { item in
                WidgetPlaybackSnapshot.UpNextItem(
                    id: item.videoId,
                    videoId: item.videoId,
                    title: item.title,
                    subtitle: item.channelName ?? "YouTube",
                    deepLinkURLString: WidgetIPC.playVideoURL(videoId: item.videoId)?.absoluteString
                )
            }
            return WidgetPlaybackSnapshot(
                source: .video,
                contentId: video.videoId,
                title: video.title,
                subtitle: video.channelName ?? "YouTube",
                albumTitle: nil,
                isPlaying: isPlayingOverride ?? self.youtubePlayerService.isPlaying,
                isLiked: self.youtubePlayerService.currentRating == .like,
                duration: max(0, self.youtubePlayerService.duration),
                elapsedTime: max(0, self.youtubePlayerService.progress),
                updatedAt: Date(),
                artworkFileName: artworkFileName,
                upNext: upNext,
                favorites: favorites
            )
        }

        let track = self.playerService.currentTrack
        let isLiked: Bool = if let track {
            (self.likeStatusManager.status(for: track) ?? self.playerService.currentTrackLikeStatus) == .like
        } else {
            false
        }

        let queue = self.playerService.queue
        let nextStartIndex = self.playerService.currentIndex + 1
        let upNext: [WidgetPlaybackSnapshot.UpNextItem] = if nextStartIndex < queue.count {
            queue[nextStartIndex...].prefix(4).enumerated().map { offset, song in
                WidgetPlaybackSnapshot.UpNextItem(
                    id: "\(nextStartIndex + offset)-\(song.videoId)",
                    videoId: song.videoId,
                    title: song.title,
                    subtitle: song.artistsDisplay,
                    deepLinkURLString: WidgetIPC.playSongURL(videoId: song.videoId)?.absoluteString
                )
            }
        } else {
            []
        }

        return WidgetPlaybackSnapshot(
            source: .music,
            contentId: track?.videoId,
            title: track?.title ?? "",
            subtitle: track?.artistsDisplay ?? "",
            albumTitle: track?.album?.title,
            isPlaying: isPlayingOverride ?? self.playerService.isPlaying,
            isLiked: isLiked,
            duration: max(0, self.playerService.duration),
            elapsedTime: max(0, self.playerService.progress),
            updatedAt: Date(),
            artworkFileName: artworkFileName,
            upNext: upNext,
            favorites: favorites
        )
    }

    private func buildFavoriteEntries() -> [WidgetPlaybackSnapshot.FavoriteEntry] {
        var seenIds: Set<String> = []
        var entries: [WidgetPlaybackSnapshot.FavoriteEntry] = []

        for pinned in self.sidebarPinnedItemsManager.items {
            guard seenIds.insert(pinned.contentId).inserted else { continue }
            let deepLink: URL? = switch pinned.itemType {
            case let .album(album):
                WidgetIPC.albumURL(id: album.id)
            case let .playlist(playlist):
                WidgetIPC.playlistURL(id: playlist.id)
            }
            entries.append(
                WidgetPlaybackSnapshot.FavoriteEntry(
                    id: pinned.contentId,
                    title: pinned.title,
                    subtitle: pinned.subtitle,
                    kind: pinned.typeLabel,
                    deepLinkURLString: deepLink?.absoluteString
                )
            )
            if entries.count >= 6 {
                return entries
            }
        }

        for item in self.favoritesManager.items {
            guard seenIds.insert(item.contentId).inserted else { continue }
            let deepLink: URL? = switch item.itemType {
            case let .song(song):
                WidgetIPC.playSongURL(videoId: song.videoId)
            case let .album(album):
                WidgetIPC.albumURL(id: album.id)
            case let .playlist(playlist):
                WidgetIPC.playlistURL(id: playlist.id)
            case let .artist(artist):
                WidgetIPC.artistURL(id: artist.id)
            case .podcastShow:
                WidgetIPC.openAppURL
            }
            entries.append(
                WidgetPlaybackSnapshot.FavoriteEntry(
                    id: item.contentId,
                    title: item.title,
                    subtitle: item.subtitle,
                    kind: item.typeLabel,
                    deepLinkURLString: deepLink?.absoluteString
                )
            )
            if entries.count >= 6 {
                break
            }
        }

        return entries
    }

    private func persistSnapshot(_ snapshot: WidgetPlaybackSnapshot) {
        let directoryURL = WidgetIPC.snapshotDirectoryURL(homeDirectoryURL: self.homeDirectoryURL)
        let fileURL = WidgetIPC.snapshotFileURL(homeDirectoryURL: self.homeDirectoryURL)
        do {
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let data = try WidgetPlaybackSnapshot.makeEncoder().encode(snapshot)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            DiagnosticsLogger.app.error("Failed to write widget snapshot: \(error.localizedDescription)")
        }
    }

    // MARK: - Artwork Downscaling & Caching

    private func resolveArtworkFileName(for url: URL?, contentId: String?) async -> String? {
        guard let url else {
            self.lastArtworkSourceURL = nil
            self.lastArtworkFileName = nil
            return nil
        }

        if url == self.lastArtworkSourceURL, let cached = self.lastArtworkFileName {
            let cachedURL = WidgetIPC.artworkFileURL(fileName: cached, homeDirectoryURL: self.homeDirectoryURL)
            if FileManager.default.fileExists(atPath: cachedURL.path) {
                return cached
            }
        }

        do {
            let (rawData, _) = try await URLSession.shared.data(from: url)
            guard !Task.isCancelled else { return nil }
            let jpegData = await Task.detached(priority: .utility) {
                WidgetArtworkEncoder.downscaleToJPEG(data: rawData, maxPixelSize: 320)
            }.value
            guard let jpegData, !Task.isCancelled else { return nil }

            let sanitizedId = (contentId ?? "current")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: ":", with: "_")
            let fileName = "artwork-\(sanitizedId).jpg"
            let directoryURL = WidgetIPC.snapshotDirectoryURL(homeDirectoryURL: self.homeDirectoryURL)
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)

            let destURL = WidgetIPC.artworkFileURL(fileName: fileName, homeDirectoryURL: self.homeDirectoryURL)
            try jpegData.write(to: destURL, options: .atomic)
            self.cleanupOldArtwork(keeping: fileName, in: directoryURL)

            self.lastArtworkSourceURL = url
            self.lastArtworkFileName = fileName
            return fileName
        } catch {
            DiagnosticsLogger.app.debug("Widget artwork fetch failed: \(error.localizedDescription)")
            return nil
        }
    }

    private func cleanupOldArtwork(keeping activeFileName: String, in directoryURL: URL) {
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil
        ) else { return }

        for item in contents where item.lastPathComponent.hasPrefix("artwork-")
            && item.lastPathComponent != activeFileName
        {
            try? FileManager.default.removeItem(at: item)
        }
    }

    // MARK: - Darwin Notification Commands

    private func registerDarwinObservers() {
        guard !self.isObservingDarwin else { return }
        self.isObservingDarwin = true

        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        for name in WidgetIPC.DarwinNotification.allCommands {
            CFNotificationCenterAddObserver(
                center,
                observer,
                widgetDarwinNotificationCallback,
                name as CFString,
                nil,
                .deliverImmediately
            )
        }
    }

    fileprivate func handleDarwinCommand(name: String) {
        switch name {
        case WidgetIPC.DarwinNotification.togglePlayPause:
            if self.playbackArbiter.routesMediaKeysToVideo {
                self.youtubePlayerService.playPause()
                self.scheduleSnapshotWrite(immediate: true)
            } else {
                Task {
                    await self.playerService.playPause()
                    self.scheduleSnapshotWrite(immediate: true)
                }
            }

        case WidgetIPC.DarwinNotification.nextTrack:
            if self.playbackArbiter.routesMediaKeysToVideo {
                Task {
                    await self.youtubePlayerService.skipForward()
                    self.scheduleSnapshotWrite(immediate: true)
                }
            } else {
                Task {
                    await self.playerService.next()
                    await self.ensureMusicPlaybackStartsAfterWidgetSkip()
                    self.scheduleSnapshotWrite(immediate: true)
                }
            }

        case WidgetIPC.DarwinNotification.previousTrack:
            if self.playbackArbiter.routesMediaKeysToVideo {
                self.youtubePlayerService.skipBackward()
                self.scheduleSnapshotWrite(immediate: true)
            } else {
                Task {
                    await self.playerService.previous()
                    await self.ensureMusicPlaybackStartsAfterWidgetSkip()
                    self.scheduleSnapshotWrite(immediate: true)
                }
            }

        case WidgetIPC.DarwinNotification.toggleLike:
            if self.playbackArbiter.routesMediaKeysToVideo {
                Task {
                    await self.youtubePlayerService.toggleLike()
                    self.scheduleSnapshotWrite(immediate: true)
                }
            } else {
                self.playerService.likeCurrentTrack()
                self.scheduleSnapshotWrite(immediate: true)
            }

        default:
            break
        }
    }

    private func ensureMusicPlaybackStartsAfterWidgetSkip() async {
        guard self.playerService.currentTrack != nil else { return }
        if self.playerService.state == .paused {
            await self.playerService.resume()
        } else if self.playerService.state == .loading,
                  !self.playerService.isPlayingOfflineTrack
        {
            SingletonPlayerWebView.shared.play()
        }
    }
}

private func widgetDarwinNotificationCallback(
    _: CFNotificationCenter?,
    observer: UnsafeMutableRawPointer?,
    name: CFNotificationName?,
    _: UnsafeRawPointer?,
    _: CFDictionary?
) {
    guard let observer, let rawName = name?.rawValue as String? else { return }
    let service = Unmanaged<WidgetSnapshotService>.fromOpaque(observer).takeUnretainedValue()
    Task { @MainActor in
        service.handleDarwinCommand(name: rawName)
    }
}

// MARK: - WidgetArtworkEncoder

private enum WidgetArtworkEncoder {
    static func downscaleToJPEG(data: Data, maxPixelSize: Int) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }

        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.82,
        ]
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return mutableData as Data
    }
}
