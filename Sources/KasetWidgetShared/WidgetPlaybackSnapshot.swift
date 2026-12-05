import Foundation

// MARK: - WidgetPlaybackSnapshot

/// Serializable playback, queue, and favorites snapshot shared between the
/// main KasetPlusPlus app and the KasetWidgets WidgetKit extension.
public struct WidgetPlaybackSnapshot: Codable, Equatable, Sendable {
    // MARK: - Nested Types

    /// Active playback source in the host app.
    public enum Source: String, Codable, Equatable, Sendable {
        case music
        case video
    }

    /// Compact representation of an upcoming track or video in the queue.
    public struct UpNextItem: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var videoId: String
        public var title: String
        public var subtitle: String
        public var deepLinkURLString: String?

        public init(
            id: String,
            videoId: String,
            title: String,
            subtitle: String,
            deepLinkURLString: String? = nil
        ) {
            self.id = id
            self.videoId = videoId
            self.title = title
            self.subtitle = subtitle
            self.deepLinkURLString = deepLinkURLString
        }

        public var deepLinkURL: URL? {
            if let deepLinkURLString {
                return URL(string: deepLinkURLString)
            }
            return WidgetIPC.playSongURL(videoId: self.videoId)
        }
    }

    /// Compact representation of a pinned favorite or sidebar item.
    public struct FavoriteEntry: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var title: String
        public var subtitle: String?
        public var kind: String
        public var deepLinkURLString: String?

        public init(
            id: String,
            title: String,
            subtitle: String? = nil,
            kind: String,
            deepLinkURLString: String? = nil
        ) {
            self.id = id
            self.title = title
            self.subtitle = subtitle
            self.kind = kind
            self.deepLinkURLString = deepLinkURLString
        }

        public var deepLinkURL: URL? {
            guard let deepLinkURLString else { return nil }
            return URL(string: deepLinkURLString)
        }
    }

    // MARK: - Properties

    public var source: Source
    public var contentId: String?
    public var title: String
    public var subtitle: String
    public var albumTitle: String?
    public var isPlaying: Bool
    public var isLiked: Bool
    public var duration: TimeInterval
    public var elapsedTime: TimeInterval
    public var updatedAt: Date
    public var artworkFileName: String?
    public var upNext: [UpNextItem]
    public var favorites: [FavoriteEntry]

    // MARK: - Initialization

    public init(
        source: Source = .music,
        contentId: String? = nil,
        title: String = "",
        subtitle: String = "",
        albumTitle: String? = nil,
        isPlaying: Bool = false,
        isLiked: Bool = false,
        duration: TimeInterval = 0,
        elapsedTime: TimeInterval = 0,
        updatedAt: Date = Date(),
        artworkFileName: String? = nil,
        upNext: [UpNextItem] = [],
        favorites: [FavoriteEntry] = []
    ) {
        self.source = source
        self.contentId = contentId
        self.title = title
        self.subtitle = subtitle
        self.albumTitle = albumTitle
        self.isPlaying = isPlaying
        self.isLiked = isLiked
        self.duration = duration
        self.elapsedTime = elapsedTime
        self.updatedAt = updatedAt
        self.artworkFileName = artworkFileName
        self.upNext = upNext
        self.favorites = favorites
    }

    // MARK: - Helpers

    /// Empty snapshot used when nothing is currently loaded.
    public static let empty = WidgetPlaybackSnapshot()

    /// Whether there is an active track or video represented by this snapshot.
    public var hasContent: Bool {
        self.contentId != nil && !self.title.isEmpty
    }

    /// Deep-link URL to open the current content (or the app) in KasetPlusPlus.
    public var currentItemDeepLinkURL: URL? {
        guard let contentId, !contentId.isEmpty else {
            return WidgetIPC.openAppURL
        }
        switch self.source {
        case .music:
            return WidgetIPC.playSongURL(videoId: contentId)
        case .video:
            return WidgetIPC.playVideoURL(videoId: contentId)
        }
    }

    /// Estimated playback interval for live `Text(timerInterval:)` rendering.
    public var playbackTimerRange: ClosedRange<Date>? {
        guard self.isPlaying, self.duration > 0 else { return nil }
        let clampedElapsed = min(max(0, self.elapsedTime), self.duration)
        let startDate = self.updatedAt.addingTimeInterval(-clampedElapsed)
        let endDate = startDate.addingTimeInterval(self.duration)
        guard endDate > startDate else { return nil }
        return startDate ... endDate
    }

    /// Shared JSON encoder configured for snapshot persistence.
    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    /// Shared JSON decoder configured for snapshot loading.
    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
