import Foundation

// MARK: - SpotifyPlaylistServiceProtocol

/// Protocol for fetching public Spotify playlists, enabling unit testing with mocks.
protocol SpotifyPlaylistServiceProtocol: Sendable {
    func fetchPlaylist(from urlString: String) async throws -> SpotifyPlaylist
}

// MARK: - SpotifyPlaylistService

/// Fetches public Spotify playlist metadata and tracks from Spotify's embed endpoint
/// without requiring Spotify API credentials or OAuth.
final class SpotifyPlaylistService: SpotifyPlaylistServiceProtocol, @unchecked Sendable {
    private let session: URLSession
    private let logger = DiagnosticsLogger.api

    init(session: URLSession = .shared) {
        self.session = session
    }

    /// Extracts a Spotify playlist ID from a web URL or Spotify URI.
    ///
    /// Supported formats:
    /// - `https://open.spotify.com/playlist/<id>?si=...`
    /// - `https://open.spotify.com/intl-en/playlist/<id>`
    /// - `https://open.spotify.com/embed/playlist/<id>`
    /// - `spotify:playlist:<id>`
    static func extractPlaylistID(from input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.lowercased().hasPrefix("spotify:playlist:") {
            let id = String(trimmed.dropFirst("spotify:playlist:".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return Self.isValidSpotifyID(id) ? id : nil
        }

        guard let url = URL(string: trimmed),
              let host = url.host?.lowercased(),
              host == "open.spotify.com" || host == "play.spotify.com"
        else {
            return nil
        }

        let components = url.pathComponents.filter { $0 != "/" }
        guard let playlistIndex = components.firstIndex(of: "playlist"),
              components.indices.contains(playlistIndex + 1)
        else {
            return nil
        }

        let id = components[playlistIndex + 1]
        return Self.isValidSpotifyID(id) ? id : nil
    }

    private static func isValidSpotifyID(_ id: String) -> Bool {
        !id.isEmpty && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    func fetchPlaylist(from urlString: String) async throws -> SpotifyPlaylist {
        guard let playlistId = Self.extractPlaylistID(from: urlString), let embedURL = URL(string: "https://open.spotify.com/embed/playlist/\(playlistId)") else {
            throw SpotifyPlaylistError.invalidURL
        }

        var request = URLRequest(url: embedURL)
        request.timeoutInterval = 20
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await self.session.data(for: request)
        } catch {
            self.logger.error("Failed to fetch Spotify embed page: \(error.localizedDescription)")
            throw SpotifyPlaylistError.networkError(error.localizedDescription)
        }

        if let httpResponse = response as? HTTPURLResponse {
            if httpResponse.statusCode == 404 || httpResponse.statusCode == 400 {
                throw SpotifyPlaylistError.playlistNotFoundOrPrivate
            }
            guard (200 ..< 300).contains(httpResponse.statusCode) else {
                throw SpotifyPlaylistError.networkError("HTTP \(httpResponse.statusCode)")
            }
        }

        guard let html = String(data: data, encoding: .utf8) else {
            throw SpotifyPlaylistError.parseError("Invalid UTF-8 response")
        }

        let playlist = try Self.parseEmbedHTML(html, playlistId: playlistId)
        self.logger.info("Fetched Spotify playlist '\(playlist.name, privacy: .public)' with \(playlist.tracks.count) tracks")
        return playlist
    }

    /// Parses Spotify's `__NEXT_DATA__` JSON embedded in the `/embed/playlist/<id>` HTML response.
    static func parseEmbedHTML(_ html: String, playlistId: String) throws -> SpotifyPlaylist {
        let marker = "<script id=\"__NEXT_DATA__\" type=\"application/json\">"
        guard let startRange = html.range(of: marker) else {
            throw SpotifyPlaylistError.playlistNotFoundOrPrivate
        }
        let afterMarker = html[startRange.upperBound...]
        guard let endRange = afterMarker.range(of: "</script>") else {
            throw SpotifyPlaylistError.parseError("Missing closing script tag")
        }

        let jsonString = String(afterMarker[..<endRange.lowerBound])
        guard let jsonData = jsonString.data(using: .utf8) else {
            throw SpotifyPlaylistError.parseError("Invalid JSON encoding")
        }

        let payload: EmbedNextData
        do {
            payload = try JSONDecoder().decode(EmbedNextData.self, from: jsonData)
        } catch {
            throw SpotifyPlaylistError.parseError(error.localizedDescription)
        }

        guard let entity = payload.props?.pageProps?.state?.data?.entity else {
            throw SpotifyPlaylistError.playlistNotFoundOrPrivate
        }

        let rawTitle = (entity.name ?? entity.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let title = rawTitle.isEmpty ? String(localized: "Imported Spotify Playlist") : Self.normalizeWhitespace(rawTitle)
        let owner = entity.subtitle.map { Self.normalizeWhitespace($0) }.flatMap { $0.isEmpty ? nil : $0 }

        let coverURL = entity.coverArt?.sources?
            .sorted { ($0.width ?? 0) > ($1.width ?? 0) }
            .compactMap { $0.url.flatMap(URL.init(string:)) }
            .first

        let tracks: [SpotifyTrack] = (entity.trackList ?? []).enumerated().compactMap { index, item in
            let trackTitle = Self.normalizeWhitespace(item.title ?? "")
            guard !trackTitle.isEmpty else { return nil }
            let artists = Self.normalizeWhitespace(item.subtitle ?? "")
            let durationSeconds = item.duration.map { TimeInterval($0) / 1000.0 }
            let trackID = "\(index)-\(item.uri ?? item.uid ?? "track")"
            return SpotifyTrack(
                id: trackID,
                title: trackTitle,
                artists: artists,
                durationSeconds: durationSeconds,
                isExplicit: item.isExplicit ?? false
            )
        }

        guard !tracks.isEmpty else {
            throw SpotifyPlaylistError.emptyPlaylist
        }

        return SpotifyPlaylist(
            id: playlistId,
            name: title,
            owner: owner,
            coverArtURL: coverURL,
            tracks: tracks
        )
    }

    private static func normalizeWhitespace(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - EmbedNextData

private struct EmbedNextData: Decodable {
    let props: Props?

    struct Props: Decodable {
        let pageProps: PageProps?
    }

    struct PageProps: Decodable {
        let state: StateContainer?
    }

    struct StateContainer: Decodable {
        let data: EntityContainer?
    }

    struct EntityContainer: Decodable {
        let entity: Entity?
    }

    struct Entity: Decodable {
        let name: String?
        let title: String?
        let subtitle: String?
        let coverArt: CoverArt?
        let trackList: [TrackItem]?
    }

    struct CoverArt: Decodable {
        let sources: [ImageSource]?
    }

    struct ImageSource: Decodable {
        let url: String?
        let width: Int?
        let height: Int?
    }

    struct TrackItem: Decodable {
        let uri: String?
        let uid: String?
        let title: String?
        let subtitle: String?
        let duration: Int?
        let isExplicit: Bool?
    }
}
