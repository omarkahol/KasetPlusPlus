import Foundation
import Testing
@testable import KasetPlus

// MARK: - MockOfflinePlaylistDownloadManager

@MainActor
private final class MockOfflinePlaylistDownloadManager: OfflinePlaylistDownloadManaging {
    struct EnqueuedDownloadRecord: Equatable {
        let videoId: String
        let playlistId: String?
        let playlistTitle: String?
    }

    var downloadedSongs: [DownloadedSong] = []
    var enqueuedDownloads: [EnqueuedDownloadRecord] = []
    var removedVideoIds: [String] = []

    func isDownloaded(videoId: String) -> Bool {
        self.downloadedSongs.contains { $0.videoId == videoId }
    }

    func download(song: Song, mediaType: MediaType, playlistId: String?, playlistTitle: String?) {
        self.enqueuedDownloads.append(
            EnqueuedDownloadRecord(videoId: song.videoId, playlistId: playlistId, playlistTitle: playlistTitle)
        )
        self.downloadedSongs.append(
            DownloadedSong(
                id: song.videoId,
                videoId: song.videoId,
                title: song.title,
                artists: song.artists,
                albumTitle: song.album?.title,
                duration: song.duration,
                artworkPath: nil,
                localRelativePath: "Music/\(song.videoId).m4a",
                fileSize: 1024,
                downloadDate: Date(),
                audioFormat: "m4a",
                mediaType: mediaType,
                playlistId: playlistId,
                playlistTitle: playlistTitle
            )
        )
    }

    func removeDownload(videoId: String) {
        self.removedVideoIds.append(videoId)
        self.downloadedSongs.removeAll { $0.videoId == videoId }
    }

    @discardableResult
    func addPlaylistMembership(videoId: String, playlistId: String, playlistTitle: String) -> Bool {
        guard let index = self.downloadedSongs.firstIndex(where: { $0.videoId == videoId }) else {
            return false
        }
        return self.downloadedSongs[index].addPlaylistMembership(id: playlistId, title: playlistTitle)
    }

    func removePlaylistMembership(videoId: String, playlistId: String) {
        guard let index = self.downloadedSongs.firstIndex(where: { $0.videoId == videoId }) else {
            return
        }
        _ = self.downloadedSongs[index].removePlaylistMembership(id: playlistId)
    }

    func backfillMetadataIfNeeded(for _: Song) {}

    @discardableResult
    func cachePlaylistArtwork(playlistId _: String, thumbnailURL _: URL?, forceRefresh _: Bool) async -> String? {
        nil
    }
}

// MARK: - OfflinePlaylistSyncAndDownloadTests

@MainActor
@Suite("DownloadedSong & OfflinePlaylistSyncService")
struct OfflinePlaylistSyncAndDownloadTests {
    private func makeSong(id: String, title: String) -> Song {
        Song(
            id: id,
            title: title,
            artists: [Artist(id: "a1", name: "Artist")],
            album: nil,
            duration: 200,
            thumbnailURL: nil,
            videoId: id
        )
    }

    @Test("DownloadedSong decodes legacy JSON without playlistId/playlistTitle and round-trips new fields")
    func downloadedSongBackwardsCompatibleDecoding() throws {
        let legacyJSON = """
        {
            "id": "vid1",
            "videoId": "vid1",
            "title": "Legacy Track",
            "artists": [],
            "localRelativePath": "Music/Legacy Track [vid1].m4a",
            "downloadDate": 0,
            "audioFormat": "m4a"
        }
        """
        let legacyData = Data(legacyJSON.utf8)
        let decodedLegacy = try JSONDecoder().decode(DownloadedSong.self, from: legacyData)
        #expect(decodedLegacy.videoId == "vid1")
        #expect(decodedLegacy.playlistId == nil)
        #expect(decodedLegacy.playlistTitle == nil)

        let withPlaylist = DownloadedSong(
            id: "vid2",
            videoId: "vid2",
            title: "Playlist Track",
            artists: [],
            albumTitle: nil,
            duration: 180,
            artworkPath: nil,
            localRelativePath: "Music/Playlist Track [vid2].m4a",
            fileSize: 2048,
            downloadDate: Date(timeIntervalSince1970: 1000),
            audioFormat: "m4a",
            mediaType: .audio,
            playlistId: "PL123",
            playlistTitle: "Road Trip"
        )
        let encoded = try JSONEncoder().encode(withPlaylist)
        let decodedNew = try JSONDecoder().decode(DownloadedSong.self, from: encoded)
        #expect(decodedNew.playlistId == "PL123")
        #expect(decodedNew.playlistTitle == "Road Trip")
    }

    @Test("OfflinePlaylistSyncService downloads new tracks and prunes removed tracks when online")
    func offlinePlaylistSyncAddsAndPrunes() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OfflinePlaylistSyncTests-\(UUID().uuidString)", isDirectory: true)
        let storageURL = tempDir.appendingPathComponent("synced.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let downloadManager = MockOfflinePlaylistDownloadManager()
        var online = true
        let service = OfflinePlaylistSyncService(
            storageURL: storageURL,
            downloadManager: downloadManager,
            isOnline: { online }
        )

        let song1 = self.makeSong(id: "s1", title: "Track 1")
        let song2 = self.makeSong(id: "s2", title: "Track 2")
        let song3 = self.makeSong(id: "s3", title: "Track 3")

        // Enable Keep Downloaded with [s1, s2]
        service.enableKeepDownloaded(playlistId: "PL1", title: "Chill Mix", songs: [song1, song2])
        #expect(service.isPlaylistKeptDownloaded("PL1") == true)
        #expect(downloadManager.enqueuedDownloads.count == 2)
        #expect(downloadManager.downloadedSongs.count == 2)

        // When offline, syncPlaylist is a no-op
        online = false
        let offlineResult = service.syncPlaylist(playlistId: "PL1", title: "Chill Mix", currentSongs: [song2, song3])
        #expect(offlineResult.added == 0)
        #expect(offlineResult.pruned == 0)

        // When online again, [s2, s3] adds s3 and prunes s1
        online = true
        let onlineResult = service.syncPlaylist(playlistId: "PL1", title: "Chill Mix", currentSongs: [song2, song3])
        #expect(onlineResult.added == 1)
        #expect(onlineResult.pruned == 1)
        #expect(downloadManager.removedVideoIds == ["s1"])
        #expect(Set(downloadManager.downloadedSongs.map(\.videoId)) == ["s2", "s3"])

        // Reloading from disk preserves tracked playlist
        let reloaded = OfflinePlaylistSyncService(
            storageURL: storageURL,
            downloadManager: downloadManager,
            isOnline: { true }
        )
        #expect(reloaded.isPlaylistKeptDownloaded("PL1") == true)
    }

    @Test("Canonicalizes VL-prefixed playlist IDs and preserves multi-playlist memberships through JSON")
    func canonicalizesPlaylistIdsAndPreservesMemberships() throws {
        let song = DownloadedSong(
            id: "s1",
            videoId: "s1",
            title: "Song 1",
            artists: [],
            albumTitle: nil,
            duration: 180,
            artworkPath: "Artworks/s1.jpg",
            localRelativePath: "Music/s1.m4a",
            fileSize: 1000,
            downloadDate: Date(),
            audioFormat: "m4a",
            playlists: [
                DownloadedPlaylistRef(id: "VLLM", title: "Liked Music"),
                DownloadedPlaylistRef(id: "LM", title: "Liked Music"),
                DownloadedPlaylistRef(id: "VLPL123", title: "My Mix"),
            ]
        )

        let data = try JSONEncoder().encode([song])
        let decoded = try JSONDecoder().decode([DownloadedSong].self, from: data)
        #expect(decoded.count == 1)
        #expect(decoded[0].playlists.map(\.id) == ["LM", "PL123"])
        #expect(decoded[0].belongsToPlaylist(id: "VLLM"))
        #expect(decoded[0].belongsToPlaylist(id: "LM"))
        #expect(decoded[0].belongsToPlaylist(id: "VLPL123"))
    }

    @Test("DownloadedPlaylistGroup prefers playlist cover artworkPath over track artwork fallback")
    func playlistGroupPrefersPlaylistCoverOverTrackArtwork() {
        let song = DownloadedSong(
            id: "s1",
            videoId: "s1",
            title: "Song 1",
            artists: [],
            albumTitle: nil,
            duration: 180,
            artworkPath: "Artworks/s1.jpg",
            localRelativePath: "Music/s1.m4a",
            fileSize: 1000,
            downloadDate: Date(),
            audioFormat: "m4a",
            playlists: [
                DownloadedPlaylistRef(
                    id: "PL123",
                    title: "My Mix",
                    artworkPath: "PlaylistArtworks/PL123.jpg"
                ),
            ]
        )

        let withCover = DownloadedPlaylistGroup(
            id: "PL123",
            playlistId: "PL123",
            title: "My Mix",
            artworkPath: "PlaylistArtworks/PL123.jpg",
            songs: [song],
            isOtherGroup: false
        )
        #expect(withCover.primaryArtworkPath == "PlaylistArtworks/PL123.jpg")

        let withoutCover = DownloadedPlaylistGroup(
            id: "PL123",
            playlistId: "PL123",
            title: "My Mix",
            artworkPath: nil,
            songs: [song],
            isOtherGroup: false
        )
        #expect(withoutCover.primaryArtworkPath == "Artworks/s1.jpg")
    }

    @Test("DownloadManager persists playlist cover keyed by canonical ID and reloads from index")
    func downloadManagerPersistsPlaylistArtwork() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DownloadManagerPlaylistCover-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let musicDir = tempDir.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: musicDir, withIntermediateDirectories: true)
        let audioFile = musicDir.appendingPathComponent("Track 1 [t1].m4a")
        try Data("audio".utf8).write(to: audioFile)

        let seedSong = DownloadedSong(
            id: "t1",
            videoId: "t1",
            title: "Track 1",
            artists: [],
            albumTitle: nil,
            duration: 180,
            artworkPath: nil,
            localRelativePath: "Music/Track 1 [t1].m4a",
            fileSize: 5,
            downloadDate: Date(),
            audioFormat: "m4a",
            playlists: [DownloadedPlaylistRef(id: "VLPL999", title: "Initial Mix")]
        )
        let indexData = try JSONEncoder().encode([seedSong])
        try indexData.write(to: tempDir.appendingPathComponent("downloads_index.json"))

        let expectedCoverBytes = Data("cover-v1".utf8)
        let manager = DownloadManager(downloadsDirectory: tempDir) { _ in
            expectedCoverBytes
        }

        let coverURL = try #require(URL(string: "https://example.com/playlist-cover-v1.jpg"))
        let relativePath = await manager.cachePlaylistArtwork(
            playlistId: "VLPL999",
            thumbnailURL: coverURL,
            forceRefresh: false
        )

        #expect(relativePath == "PlaylistArtworks/PL999.jpg")
        let savedCoverFile = tempDir.appendingPathComponent("PlaylistArtworks/PL999.jpg")
        #expect(FileManager.default.fileExists(atPath: savedCoverFile.path))
        #expect(try Data(contentsOf: savedCoverFile) == expectedCoverBytes)
        #expect(manager.downloadedSongs.first?.playlists.first?.artworkPath == "PlaylistArtworks/PL999.jpg")

        // Reloading from disk preserves the persisted playlist cover path
        let reloaded = DownloadManager(downloadsDirectory: tempDir)
        #expect(reloaded.existingPlaylistArtworkPath(for: "PL999") == "PlaylistArtworks/PL999.jpg")
        #expect(reloaded.downloadedSongs.first?.playlists.first?.artworkPath == "PlaylistArtworks/PL999.jpg")
    }

    @Test("syncPlaylist updates playlist title and refreshes local cover thumbnail")
    func syncPlaylistUpdatesTitleAndCover() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DownloadManagerSyncPlaylist-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let musicDir = tempDir.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: musicDir, withIntermediateDirectories: true)
        try Data("audio".utf8).write(to: musicDir.appendingPathComponent("Track 1 [t1].m4a"))

        let playlistArtDir = tempDir.appendingPathComponent("PlaylistArtworks", isDirectory: true)
        try FileManager.default.createDirectory(at: playlistArtDir, withIntermediateDirectories: true)
        let oldCoverData = Data("old-cover".utf8)
        let coverFile = playlistArtDir.appendingPathComponent("PL42.jpg")
        try oldCoverData.write(to: coverFile)

        let seedSong = DownloadedSong(
            id: "t1",
            videoId: "t1",
            title: "Track 1",
            artists: [],
            albumTitle: nil,
            duration: 180,
            artworkPath: nil,
            localRelativePath: "Music/Track 1 [t1].m4a",
            fileSize: 5,
            downloadDate: Date(),
            audioFormat: "m4a",
            playlists: [
                DownloadedPlaylistRef(
                    id: "PL42",
                    title: "Old Title",
                    artworkPath: "PlaylistArtworks/PL42.jpg"
                ),
            ]
        )
        try JSONEncoder().encode([seedSong]).write(to: tempDir.appendingPathComponent("downloads_index.json"))

        let newCoverData = Data("new-cover-v2".utf8)
        let manager = DownloadManager(downloadsDirectory: tempDir) { _ in
            newCoverData
        }

        let client = MockYTMusicClient()
        let updatedPlaylist = Playlist(
            id: "VLPL42",
            title: "Renamed Playlist",
            description: nil,
            thumbnailURL: URL(string: "https://example.com/new-cover.jpg"),
            trackCount: 1
        )
        let track1 = self.makeSong(id: "t1", title: "Track 1")
        client.playlistDetails["PL42"] = PlaylistDetail(playlist: updatedPlaylist, tracks: [track1])

        await manager.syncPlaylist(id: "PL42", using: client)

        let updatedRef = try #require(manager.downloadedSongs.first?.playlists.first)
        #expect(updatedRef.id == "PL42")
        #expect(updatedRef.title == "Renamed Playlist")
        #expect(updatedRef.artworkPath == "PlaylistArtworks/PL42.jpg")
        #expect(try Data(contentsOf: coverFile) == newCoverData)
        #expect(manager.playlistArtworkRevisions["PL42"] == 1)

        // Verify persisted index has the updated title & artworkPath
        let reloaded = DownloadManager(downloadsDirectory: tempDir)
        let reloadedRef = try #require(reloaded.downloadedSongs.first?.playlists.first)
        #expect(reloadedRef.title == "Renamed Playlist")
        #expect(reloadedRef.artworkPath == "PlaylistArtworks/PL42.jpg")
    }

    @Test("syncPlaylistMemberships updates titles and covers for library and extra playlists")
    func syncPlaylistMembershipsUpdatesTitlesAndCovers() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DownloadManagerSyncMemberships-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let musicDir = tempDir.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: musicDir, withIntermediateDirectories: true)
        try Data("audio".utf8).write(to: musicDir.appendingPathComponent("Track 1 [t1].m4a"))

        let seedSong = DownloadedSong(
            id: "t1",
            videoId: "t1",
            title: "Track 1",
            artists: [],
            albumTitle: nil,
            duration: 180,
            artworkPath: nil,
            localRelativePath: "Music/Track 1 [t1].m4a",
            fileSize: 5,
            downloadDate: Date(),
            audioFormat: "m4a",
            playlists: [DownloadedPlaylistRef(id: "PL_LIB", title: "Unknown Playlist")]
        )
        try JSONEncoder().encode([seedSong]).write(to: tempDir.appendingPathComponent("downloads_index.json"))

        let coverBytes = Data("library-cover".utf8)
        let manager = DownloadManager(downloadsDirectory: tempDir) { _ in
            coverBytes
        }

        let client = MockYTMusicClient()
        let libraryPlaylist = Playlist(
            id: "VLPL_LIB",
            title: "Fresh Library Title",
            description: nil,
            thumbnailURL: URL(string: "https://example.com/lib-cover.jpg"),
            trackCount: 1
        )
        client.libraryContentResponses = [
            PlaylistParser.LibraryContent(playlists: [libraryPlaylist], artists: [], podcastShows: []),
        ]
        client.playlistDetails["VLPL_LIB"] = PlaylistDetail(
            playlist: libraryPlaylist,
            tracks: [self.makeSong(id: "t1", title: "Track 1")]
        )

        await manager.syncPlaylistMemberships(using: client)

        let syncedRef = try #require(manager.downloadedSongs.first?.playlists.first)
        #expect(syncedRef.id == "PL_LIB")
        #expect(syncedRef.title == "Fresh Library Title")
        #expect(syncedRef.artworkPath == "PlaylistArtworks/PL_LIB.jpg")
        let savedCover = tempDir.appendingPathComponent("PlaylistArtworks/PL_LIB.jpg")
        #expect(try Data(contentsOf: savedCover) == coverBytes)
    }
}
