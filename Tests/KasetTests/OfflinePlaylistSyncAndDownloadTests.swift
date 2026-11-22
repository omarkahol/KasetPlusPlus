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
}
