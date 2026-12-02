import AppKit
import Foundation
import Testing
@testable import KasetPlus

// MARK: - MockSpotifyPlaylistService

private final class MockSpotifyPlaylistService: SpotifyPlaylistServiceProtocol, @unchecked Sendable {
    var result: Result<SpotifyPlaylist, Error>

    init(result: Result<SpotifyPlaylist, Error>) {
        self.result = result
    }

    func fetchPlaylist(from _: String) async throws -> SpotifyPlaylist {
        try self.result.get()
    }
}

// MARK: - SpotifyPlaylistImportTests

@Suite("Spotify Playlist Import", .tags(.service))
struct SpotifyPlaylistImportTests {
    @Test("Extracts playlist ID from supported Spotify URL and URI formats")
    func extractsPlaylistID() {
        let expectedID = "6l7qoTUNyJNw7FgzBd0nUc"

        #expect(
            SpotifyPlaylistService.extractPlaylistID(
                from: "https://open.spotify.com/playlist/6l7qoTUNyJNw7FgzBd0nUc?si=hrUdcmFZT3Ow0MrmUe725g"
            ) == expectedID
        )
        #expect(
            SpotifyPlaylistService.extractPlaylistID(
                from: "https://open.spotify.com/intl-de/playlist/6l7qoTUNyJNw7FgzBd0nUc"
            ) == expectedID
        )
        #expect(
            SpotifyPlaylistService.extractPlaylistID(
                from: "https://open.spotify.com/embed/playlist/6l7qoTUNyJNw7FgzBd0nUc"
            ) == expectedID
        )
        #expect(
            SpotifyPlaylistService.extractPlaylistID(
                from: "spotify:playlist:6l7qoTUNyJNw7FgzBd0nUc"
            ) == expectedID
        )
    }

    @Test("Rejects invalid or non-playlist URLs")
    func rejectsInvalidURLs() {
        #expect(SpotifyPlaylistService.extractPlaylistID(from: "") == nil)
        #expect(SpotifyPlaylistService.extractPlaylistID(from: "https://example.com/playlist/123") == nil)
        #expect(SpotifyPlaylistService.extractPlaylistID(from: "https://open.spotify.com/album/6l7qoTUNyJNw7FgzBd0nUc") == nil)
        #expect(SpotifyPlaylistService.extractPlaylistID(from: "spotify:track:6l7qoTUNyJNw7FgzBd0nUc") == nil)
    }

    @Test("Parses Spotify embed __NEXT_DATA__ HTML and normalizes artist whitespace")
    func parsesEmbedHTML() throws {
        let html = """
        <html><head></head><body>
        <script id="__NEXT_DATA__" type="application/json">
        {
          "props": {
            "pageProps": {
              "state": {
                "data": {
                  "entity": {
                    "name": "Good Covers",
                    "subtitle": "omykhron",
                    "coverArt": {
                      "sources": [
                        { "url": "https://mosaic.scdn.co/300/sample", "width": 300, "height": 300 },
                        { "url": "https://mosaic.scdn.co/640/sample", "width": 640, "height": 640 }
                      ]
                    },
                    "trackList": [
                      {
                        "uri": "spotify:track:1",
                        "title": "The Sound of Silence",
                        "subtitle": "Disturbed",
                        "duration": 248466,
                        "isExplicit": false
                      },
                      {
                        "uri": "spotify:track:2",
                        "title": "Zombie",
                        "subtitle": "Jennel Garcia,\u{00A0}Alex Goot",
                        "duration": 185476,
                        "isExplicit": true
                      }
                    ]
                  }
                }
              }
            }
          }
        }
        </script>
        </body></html>
        """

        let playlist = try SpotifyPlaylistService.parseEmbedHTML(html, playlistId: "6l7qoTUNyJNw7FgzBd0nUc")
        #expect(playlist.id == "6l7qoTUNyJNw7FgzBd0nUc")
        #expect(playlist.name == "Good Covers")
        #expect(playlist.owner == "omykhron")
        #expect(playlist.coverArtURL?.absoluteString == "https://mosaic.scdn.co/640/sample")
        #expect(playlist.tracks.count == 2)
        #expect(playlist.tracks[0].title == "The Sound of Silence")
        #expect(playlist.tracks[0].artists == "Disturbed")
        #expect(playlist.tracks[0].durationSeconds == 248.466)
        #expect(playlist.tracks[1].artists == "Jennel Garcia, Alex Goot")
        #expect(playlist.tracks[1].isExplicit)
    }

    @Test("Throws playlistNotFoundOrPrivate when embed __NEXT_DATA__ is missing")
    func throwsWhenNextDataMissing() {
        #expect(throws: SpotifyPlaylistError.playlistNotFoundOrPrivate) {
            try SpotifyPlaylistService.parseEmbedHTML("<html><body>Not found</body></html>", playlistId: "abc")
        }
    }

    @Test("Throws emptyPlaylist when embed trackList is empty")
    func throwsWhenTrackListEmpty() {
        let html = """
        <script id="__NEXT_DATA__" type="application/json">
        {"props":{"pageProps":{"state":{"data":{"entity":{"name":"Empty","trackList":[]}}}}}}
        </script>
        """
        #expect(throws: SpotifyPlaylistError.emptyPlaylist) {
            try SpotifyPlaylistService.parseEmbedHTML(html, playlistId: "abc")
        }
    }

    @Test("Best match scoring prefers matching title, artist, and duration")
    func bestMatchScoring() {
        let track = SpotifyTrack(
            id: "spotify:track:1",
            title: "The Sound of Silence",
            artists: "Disturbed",
            durationSeconds: 248.0,
            isExplicit: false
        )

        let wrongArtist = Song(
            id: "v1",
            title: "The Sound of Silence",
            artists: [Artist(id: "a1", name: "Simon & Garfunkel")],
            duration: 185.0,
            videoId: "v1"
        )
        let exactMatch = Song(
            id: "v2",
            title: "The Sound of Silence",
            artists: [Artist(id: "a2", name: "Disturbed")],
            duration: 248.0,
            videoId: "v2"
        )

        let match = SpotifyPlaylistConverter.bestMatch(for: track, in: [wrongArtist, exactMatch])
        #expect(match?.videoId == "v2")
    }

    @Test("ViewModel fetches, matches, and creates YouTube Music playlist")
    @MainActor
    func viewModelEndToEndImport() async throws {
        let spotifyPlaylist = SpotifyPlaylist(
            id: "6l7qoTUNyJNw7FgzBd0nUc",
            name: "Good Covers",
            owner: "omykhron",
            coverArtURL: nil,
            tracks: [
                SpotifyTrack(
                    id: "t1",
                    title: "The Sound of Silence",
                    artists: "Disturbed",
                    durationSeconds: 248.0,
                    isExplicit: false
                ),
            ]
        )
        let mockSpotify = MockSpotifyPlaylistService(result: .success(spotifyPlaylist))
        let mockClient = MockYTMusicClient()
        let matchedSong = Song(
            id: "yt-1",
            title: "The Sound of Silence",
            artists: [Artist(id: "a1", name: "Disturbed")],
            duration: 248.0,
            videoId: "yt-1"
        )
        mockClient.searchResponse = SearchResponse(
            songs: [matchedSong],
            albums: [],
            artists: [],
            playlists: []
        )

        let viewModel = SpotifyImportViewModel(ytMusicClient: mockClient, spotifyService: mockSpotify)
        viewModel.urlInput = "https://open.spotify.com/playlist/6l7qoTUNyJNw7FgzBd0nUc"
        viewModel.startImport()

        for _ in 0 ..< 50 where viewModel.phase != .ready {
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(viewModel.phase == .ready)
        #expect(viewModel.matchedCount == 1)
        #expect(viewModel.includedCount == 1)
        #expect(viewModel.targetTitle == "Good Covers")

        let owner = MusicAccountMutationOwner(accountID: "test-account", sessionGeneration: 1)
        await viewModel.createPlaylist(owner: owner, acceptsOwner: { $0 == owner })

        #expect(mockClient.createPlaylistCalls.count == 1)
        #expect(mockClient.createPlaylistCalls.first?.title == "Good Covers")
        #expect(mockClient.createPlaylistCalls.first?.videoIds == ["yt-1"])
        if case let .completed(created) = viewModel.phase {
            #expect(created.title == "Good Covers")
        } else {
            Issue.record("Expected completed phase after creating playlist")
        }
    }

    @Test("PlaylistCoverImageRenderer crops and resizes to exact square JPEG dimensions")
    func coverImageRendererProducesSquareJPEG() throws {
        let sourceSize = NSSize(width: 200, height: 100)
        let image = NSImage(size: sourceSize)
        image.lockFocus()
        NSColor.systemBlue.setFill()
        NSRect(origin: .zero, size: sourceSize).fill()
        image.unlockFocus()

        let jpegData = try #require(PlaylistCoverImageRenderer.renderSquareJPEG(
            image: image,
            zoom: 1.5,
            offset: CGSize(width: 10, height: -5),
            cropSize: 260,
            outputDimension: 640
        ))

        let outputRep = try #require(NSBitmapImageRep(data: jpegData))
        #expect(outputRep.pixelsWide == 640)
        #expect(outputRep.pixelsHigh == 640)
    }

    @Test("Custom thumbnail edit_playlist body includes required imageKey and strips VL prefix")
    @MainActor
    func customThumbnailBodyIncludesImageKey() throws {
        let body = YTMusicClient.buildSetCustomThumbnailBody(
            playlistId: "VLPL12345",
            blobId: "blob-abc",
            context: ["client": ["clientName": "WEB_REMIX"]]
        )

        #expect(body["playlistId"] as? String == "PL12345")
        let actions = try #require(body["actions"] as? [[String: Any]])
        #expect(actions.count == 1)
        #expect(actions[0]["action"] as? String == "ACTION_SET_CUSTOM_THUMBNAIL")
        let added = try #require(actions[0]["addedCustomThumbnail"] as? [String: Any])
        #expect(added["playlistScottyEncryptedBlobId"] as? String == "blob-abc")
        let imageKey = try #require(added["imageKey"] as? [String: Any])
        #expect(imageKey["name"] as? String == "studio_square_thumbnail")
        #expect(imageKey["type"] as? String == "PLAYLIST_IMAGE_TYPE_CUSTOM_THUMBNAIL")
    }

    @Test("PlaylistDetailViewModel renames playlist and updates local detail title")
    @MainActor
    func renamePlaylistUpdatesDetailTitle() async throws {
        let playlist = Playlist(
            id: "PL12345",
            title: "Original Name",
            description: nil,
            thumbnailURL: nil,
            trackCount: 1,
            canDelete: true
        )
        let mockClient = MockYTMusicClient()
        mockClient.playlistDetails["PL12345"] = PlaylistDetail(
            playlist: playlist,
            tracks: []
        )

        let viewModel = PlaylistDetailViewModel(playlist: playlist, client: mockClient)
        await viewModel.load()
        try await viewModel.renamePlaylist(to: "  Renamed Playlist  ")

        #expect(mockClient.renamePlaylistCalls.count == 1)
        #expect(mockClient.renamePlaylistCalls.first?.playlistId == "PL12345")
        #expect(mockClient.renamePlaylistCalls.first?.title == "Renamed Playlist")
        #expect(viewModel.playlistDetail?.title == "Renamed Playlist")
    }
}
