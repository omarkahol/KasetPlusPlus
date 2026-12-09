import AppKit
import AVFoundation
import CryptoKit
import Foundation
import UniformTypeIdentifiers

extension Notification.Name {
    /// Posted when a local media file fails to play (e.g. unsupported container/codec).
    static let localMediaPlaybackFailed = Notification.Name("kasetLocalMediaPlaybackFailed")
}

// MARK: - LocalMediaRegistry

/// Tracks locally opened media files by synthetic `local:` video IDs so
/// `PlayerService` and `YouTubePlayerService` can resolve them uniformly
/// alongside `DownloadManager` tracks.
@MainActor
final class LocalMediaRegistry {
    static let shared = LocalMediaRegistry()
    nonisolated static let localPrefix = "local:"

    private var urlByVideoId: [String: URL] = [:]
    private var securityScopedURLs: [String: URL] = [:]

    private init() {}

    /// Returns `true` when `videoId` represents an ad-hoc local file.
    nonisolated static func isLocalVideoId(_ videoId: String) -> Bool {
        videoId.hasPrefix(self.localPrefix)
    }

    /// Generates a deterministic synthetic `local:` identifier for a file URL.
    nonisolated static func videoId(for fileURL: URL) -> String {
        let path = fileURL.standardizedFileURL.path
        let digest = SHA256.hash(data: Data(path.utf8))
        let hex = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return "\(Self.localPrefix)\(hex)"
    }

    /// Registers a local file URL and returns its synthetic `videoId`.
    @discardableResult
    func register(url: URL) -> String {
        let standardized = url.standardizedFileURL
        let videoId = Self.videoId(for: standardized)
        if self.securityScopedURLs[videoId] == nil,
           standardized.startAccessingSecurityScopedResource()
        {
            self.securityScopedURLs[videoId] = standardized
        }
        self.urlByVideoId[videoId] = standardized
        return videoId
    }

    /// Returns the registered local file URL for `videoId`, if any.
    func fileURL(for videoId: String) -> URL? {
        guard let url = self.urlByVideoId[videoId],
              FileManager.default.fileExists(atPath: url.path)
        else {
            return nil
        }
        return url
    }

    /// Resolves a playable local file URL from either `DownloadManager` or `LocalMediaRegistry`.
    func playbackFileURL(for videoId: String) -> URL? {
        DownloadManager.shared.fileURL(for: videoId) ?? self.fileURL(for: videoId)
    }
}

// MARK: - LocalMediaItem

/// Classification and extracted metadata for an opened local media file.
enum LocalMediaItem {
    case audio(song: Song, fileURL: URL)
    case video(video: YouTubeVideo, fileURL: URL)
    case unsupported(url: URL, title: String)
}

// MARK: - LocalMediaMetadataLoader

/// Extracts playable state, audio/video classification, duration, and tags from local files.
@MainActor
enum LocalMediaMetadataLoader {
    /// Loads metadata for multiple local file URLs in order.
    static func loadAll(urls: [URL]) async -> [LocalMediaItem] {
        var items: [LocalMediaItem] = []
        items.reserveCapacity(urls.count)
        for url in urls {
            let item = await Self.load(url: url)
            items.append(item)
        }
        return items
    }

    /// Loads metadata for a single local file URL.
    static func load(url: URL) async -> LocalMediaItem {
        let fallbackTitle = url.deletingPathExtension().lastPathComponent
        let displayTitle = fallbackTitle.isEmpty ? url.lastPathComponent : fallbackTitle
        let videoId = LocalMediaRegistry.shared.register(url: url)

        let asset = AVURLAsset(url: url)
        do {
            let isPlayable = try await asset.load(.isPlayable)
            guard isPlayable else {
                return .unsupported(url: url, title: displayTitle)
            }

            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            let hasVisualVideoTrack = await Self.hasDisplayableVideoTrack(in: videoTracks)

            let durationTime = try await asset.load(.duration)
            let durationSeconds = durationTime.isNumeric ? CMTimeGetSeconds(durationTime) : 0
            let validDuration: TimeInterval? = durationSeconds.isFinite && durationSeconds > 0 ? durationSeconds : nil

            let commonMetadata = try await asset.load(.commonMetadata)
            let title = await Self.stringMetadata(for: .commonIdentifierTitle, in: commonMetadata) ?? displayTitle
            let artistName = await Self.stringMetadata(for: .commonIdentifierArtist, in: commonMetadata)
            let albumName = await Self.stringMetadata(for: .commonIdentifierAlbumName, in: commonMetadata)
            let artworkURL = await Self.extractArtworkURL(from: commonMetadata, videoId: videoId)

            if hasVisualVideoTrack {
                let lengthText = validDuration.map { Self.formatDuration($0) }
                let video = YouTubeVideo(
                    videoId: videoId,
                    title: title,
                    channelName: artistName ?? String(localized: "Local File"),
                    lengthText: lengthText,
                    thumbnailURL: artworkURL
                )
                return .video(video: video, fileURL: url)
            } else {
                let artists = artistName.map { [Artist(id: "local-artist", name: $0)] } ?? []
                let album = albumName.map {
                    Album(
                        id: "local-album",
                        title: $0,
                        artists: artists.isEmpty ? nil : artists,
                        thumbnailURL: artworkURL,
                        year: nil,
                        trackCount: nil
                    )
                }
                let song = Song(
                    id: videoId,
                    title: title,
                    artists: artists,
                    album: album,
                    duration: validDuration,
                    thumbnailURL: artworkURL,
                    videoId: videoId
                )
                return .audio(song: song, fileURL: url)
            }
        } catch {
            return .unsupported(url: url, title: displayTitle)
        }
    }

    private static func hasDisplayableVideoTrack(in tracks: [AVAssetTrack]) async -> Bool {
        for track in tracks {
            if let naturalSize = try? await track.load(.naturalSize),
               naturalSize.width > 0, naturalSize.height > 0
            {
                return true
            }
        }
        return false
    }

    private static func stringMetadata(
        for identifier: AVMetadataIdentifier,
        in items: [AVMetadataItem]
    ) async -> String? {
        let matching = AVMetadataItem.metadataItems(
            from: items,
            filteredByIdentifier: identifier
        )
        for item in matching {
            if let value = try? await item.load(.stringValue) {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
        }
        return nil
    }

    private static func extractArtworkURL(
        from items: [AVMetadataItem],
        videoId: String
    ) async -> URL? {
        let matching = AVMetadataItem.metadataItems(
            from: items,
            filteredByIdentifier: .commonIdentifierArtwork
        )
        guard let item = matching.first,
              let data = try? await item.load(.dataValue),
              !data.isEmpty
        else {
            return nil
        }

        let safeID = videoId.replacingOccurrences(of: ":", with: "_")
        let artworkDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("kaset-local-artwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: artworkDir, withIntermediateDirectories: true)
        let destination = artworkDir.appendingPathComponent("\(safeID).img")
        if !FileManager.default.fileExists(atPath: destination.path) {
            try? data.write(to: destination, options: .atomic)
        }
        return destination
    }

    private static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}

// MARK: - LocalFileOpenPanel

/// Presents a native macOS file picker for opening local audio or video files.
@MainActor
enum LocalFileOpenPanel {
    static func present() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Open Local Media")
        panel.allowedContentTypes = [.audio, .movie]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true

        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        NotificationCenter.default.post(name: .kasetOpenURLs, object: panel.urls)
    }
}
