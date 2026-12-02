import Foundation

// MARK: - SpotifyPlaylist

/// Represents a public Spotify playlist fetched from Spotify's embed metadata.
struct SpotifyPlaylist: Sendable, Equatable {
    let id: String
    let name: String
    let owner: String?
    let coverArtURL: URL?
    let tracks: [SpotifyTrack]
}

// MARK: - SpotifyTrack

/// Represents a single track inside a Spotify playlist.
struct SpotifyTrack: Identifiable, Sendable, Equatable, Hashable {
    let id: String
    let title: String
    let artists: String
    let durationSeconds: TimeInterval?
    let isExplicit: Bool

    /// Formatted duration string (e.g. "4:08") for display.
    var formattedDuration: String? {
        guard let durationSeconds else { return nil }
        let totalSeconds = Int(durationSeconds.rounded())
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%d:%02d", minutes, seconds)
    }

    /// Normalized search query combining title and artists for YouTube Music lookup.
    var searchQuery: String {
        if self.artists.isEmpty {
            return self.title
        }
        return "\(self.title) \(self.artists)"
    }
}

// MARK: - SpotifyPlaylistError

/// Errors thrown while parsing or fetching a Spotify playlist.
enum SpotifyPlaylistError: LocalizedError, Equatable {
    case invalidURL
    case playlistNotFoundOrPrivate
    case emptyPlaylist
    case networkError(String)
    case parseError(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            String(localized: "Enter a valid Spotify playlist URL (e.g. https://open.spotify.com/playlist/…).")
        case .playlistNotFoundOrPrivate:
            String(localized: "This Spotify playlist could not be found or is private.")
        case .emptyPlaylist:
            String(localized: "This Spotify playlist has no tracks to import.")
        case let .networkError(message):
            String(localized: "Network error: \(message)")
        case let .parseError(message):
            String(localized: "Could not read Spotify playlist data: \(message)")
        }
    }
}
