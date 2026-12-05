import Darwin
import Foundation

// MARK: - WidgetIPC

/// Shared IPC constants, snapshot paths, Darwin notification names, and
/// `kaset://` deep-link builders used by both KasetPlusPlus and KasetWidgets.
public enum WidgetIPC {
    // MARK: - Darwin Notifications

    public enum DarwinNotification {
        public static let togglePlayPause = "com.sertacozercan.KasetPlus.widgetCommand.togglePlayPause"
        public static let nextTrack = "com.sertacozercan.KasetPlus.widgetCommand.nextTrack"
        public static let previousTrack = "com.sertacozercan.KasetPlus.widgetCommand.previousTrack"
        public static let toggleLike = "com.sertacozercan.KasetPlus.widgetCommand.toggleLike"

        public static let allCommands: [String] = [
            Self.togglePlayPause,
            Self.nextTrack,
            Self.previousTrack,
            Self.toggleLike,
        ]
    }

    // MARK: - Snapshot Paths

    public static let snapshotDirectoryRelativePath = "Library/Application Support/KasetPlusPlus/WidgetSnapshot"
    public static let snapshotFileName = "snapshot.json"

    /// Resolves the user's real (non-containerized) home directory via `getpwuid(getuid())`
    /// so sandboxed WidgetKit extensions can read the shared Application Support folder
    /// granted by `com.apple.security.temporary-exception.files.home-relative-path.read-only`.
    public static func realHomeDirectoryURL() -> URL {
        if let pwEntry = getpwuid(getuid()), let homeDir = pwEntry.pointee.pw_dir {
            let path = String(cString: homeDir)
            if !path.isEmpty {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    public static func snapshotDirectoryURL(
        homeDirectoryURL: URL = Self.realHomeDirectoryURL()
    ) -> URL {
        homeDirectoryURL.appendingPathComponent(self.snapshotDirectoryRelativePath, isDirectory: true)
    }

    public static func snapshotFileURL(
        homeDirectoryURL: URL = Self.realHomeDirectoryURL()
    ) -> URL {
        self.snapshotDirectoryURL(homeDirectoryURL: homeDirectoryURL)
            .appendingPathComponent(self.snapshotFileName, isDirectory: false)
    }

    public static func artworkFileURL(
        fileName: String,
        homeDirectoryURL: URL = Self.realHomeDirectoryURL()
    ) -> URL {
        self.snapshotDirectoryURL(homeDirectoryURL: homeDirectoryURL)
            .appendingPathComponent(fileName, isDirectory: false)
    }

    // MARK: - Darwin Notification Posting

    public static func postDarwinNotification(_ name: String) {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(
            center,
            CFNotificationName(name as CFString),
            nil,
            nil,
            true
        )
    }

    // MARK: - Deep Links

    public static let appBundleIdentifier = "com.sertacozercan.KasetPlus"
    public static let openAppURL = URL(string: "kaset://open")
    public static let resumePlaybackURL = URL(string: "kaset://resume")

    public static func resumeURL(fallbackVideoId: String?, source: WidgetPlaybackSnapshot.Source) -> URL? {
        guard let fallbackVideoId, !fallbackVideoId.isEmpty else {
            return self.resumePlaybackURL
        }
        var components = URLComponents()
        components.scheme = "kaset"
        components.host = "resume"
        components.queryItems = [
            URLQueryItem(name: "v", value: fallbackVideoId),
            URLQueryItem(name: "source", value: source.rawValue),
        ]
        return components.url
    }

    public static func playSongURL(videoId: String, background: Bool = false) -> URL? {
        guard !videoId.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "kaset"
        components.host = "play"
        var queryItems = [URLQueryItem(name: "v", value: videoId)]
        if background {
            queryItems.append(URLQueryItem(name: "background", value: "1"))
        }
        components.queryItems = queryItems
        return components.url
    }

    public static func playVideoURL(videoId: String) -> URL? {
        self.makeKasetURL(host: "video", queryName: "v", queryValue: videoId)
    }

    public static func playlistURL(id: String) -> URL? {
        self.makeKasetURL(host: "playlist", queryName: "list", queryValue: id)
    }

    public static func albumURL(id: String) -> URL? {
        self.makeKasetURL(host: "album", queryName: "id", queryValue: id)
    }

    public static func artistURL(id: String) -> URL? {
        self.makeKasetURL(host: "artist", queryName: "id", queryValue: id)
    }

    private static func makeKasetURL(host: String, queryName: String, queryValue: String) -> URL? {
        guard !queryValue.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "kaset"
        components.host = host
        components.queryItems = [URLQueryItem(name: queryName, value: queryValue)]
        return components.url
    }
}
