import Foundation

/// Resolves navigable artist and album targets for the player bar when the
/// currently playing track lacks inline navigation metadata.
enum PlayerBarNavigationResolver {
    static func playlist(from album: Album, track: Song) -> Playlist {
        Playlist(
            id: album.id,
            title: album.title,
            description: nil,
            thumbnailURL: album.thumbnailURL ?? track.thumbnailURL,
            trackCount: album.trackCount,
            author: Artist.inline(name: album.artistsDisplay, namespace: "album-artist")
        )
    }

    static func resolveArtist(named name: String, client: any YTMusicClientProtocol) async -> Artist? {
        guard let query = trimmedNonEmpty(name) else { return nil }

        do {
            let response = try await client.searchArtists(query: query)
            return response.artists.first { artist in
                artist.hasNavigableId && Self.matchesSearchResultTitle(artist.name, query: query)
            }
        } catch {
            DiagnosticsLogger.ui.error("Failed to resolve player bar artist: \(error.localizedDescription)")
            return nil
        }
    }

    static func resolveAlbum(for track: Song, client: any YTMusicClientProtocol) async -> Playlist? {
        if let album = track.album,
           let playlist = await resolveAlbum(named: album.title, fallbackTrack: track, client: client)
        {
            return playlist
        }

        do {
            guard let query = Self.searchQuery(parts: [track.title, Self.primaryArtistName(in: track)]) else { return nil }

            let response = try await client.searchSongsWithPagination(query: query)
            let matchedSong = response.songs.first { $0.videoId == track.videoId }
                ?? response.songs.first { song in
                    Self.matchesSearchResultTitle(song.title, query: track.title)
                        && Self.matchesTrackArtist(song, fallbackTrack: track)
                }

            guard let album = matchedSong?.album, album.hasNavigableId else { return nil }
            return Self.playlist(from: album, track: matchedSong ?? track)
        } catch {
            DiagnosticsLogger.ui.error("Failed to resolve player bar album from song search: \(error.localizedDescription)")
            return nil
        }
    }

    static func resolveAlbum(
        named title: String,
        fallbackTrack track: Song,
        client: any YTMusicClientProtocol
    ) async -> Playlist? {
        guard let query = searchQuery(parts: [title, primaryArtistName(in: track)]),
              let artistName = primaryArtistName(in: track)
        else { return nil }

        do {
            let response = try await client.searchAlbums(query: query)
            guard let album = response.albums.first(where: { album in
                album.hasNavigableId
                    && Self.matchesSearchResultTitle(album.title, query: title)
                    && Self.matchesAlbumArtist(album, artistName: artistName)
            }) else {
                return nil
            }

            return Self.playlist(from: album, track: track)
        } catch {
            DiagnosticsLogger.ui.error("Failed to resolve player bar album: \(error.localizedDescription)")
            return nil
        }
    }

    static func primaryArtistName(in track: Song) -> String? {
        track.artists.lazy.compactMap { Self.trimmedNonEmpty($0.name) }.first
    }

    private static func searchQuery(parts: [String?]) -> String? {
        let query = parts.compactMap { part in
            part.flatMap(Self.trimmedNonEmpty)
        }.joined(separator: " ")

        return Self.trimmedNonEmpty(query)
    }

    private static func trimmedNonEmpty(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func matchesTrackArtist(_ song: Song, fallbackTrack track: Song) -> Bool {
        guard let artistName = primaryArtistName(in: track) else { return false }
        return song.artists.contains { Self.matchesSearchResultTitle($0.name, query: artistName) }
    }

    private static func matchesAlbumArtist(_ album: Album, artistName: String) -> Bool {
        guard let artists = album.artists else { return false }
        return artists.contains { Self.matchesSearchResultTitle($0.name, query: artistName) }
    }

    private static func matchesSearchResultTitle(_ title: String, query: String) -> Bool {
        let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).localizedCaseInsensitiveCompare(query)
        return normalizedTitle == .orderedSame
    }
}
