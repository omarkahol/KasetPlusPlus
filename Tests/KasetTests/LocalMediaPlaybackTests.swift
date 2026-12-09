import Foundation
import Testing
@testable import KasetPlus

@Suite(.tags(.service))
struct LocalMediaPlaybackTests {
    @Test("URLHandler parses local file URLs as .localFile")
    func urlHandlerParsesLocalFile() {
        let audioURL = URL(fileURLWithPath: "/Users/test/Music/track.mp3")
        let videoURL = URL(fileURLWithPath: "/Users/test/Movies/clip.mp4")

        #expect(URLHandler.parse(audioURL) == .localFile(audioURL))
        #expect(URLHandler.parse(videoURL) == .localFile(videoURL))
    }

    @Test("LocalMediaRegistry generates deterministic local: video IDs")
    func deterministicLocalVideoIds() {
        let url = URL(fileURLWithPath: "/tmp/kaset-sample-track.m4a")
        let first = LocalMediaRegistry.videoId(for: url)
        let second = LocalMediaRegistry.videoId(for: url)

        #expect(first == second)
        #expect(LocalMediaRegistry.isLocalVideoId(first))
        #expect(!LocalMediaRegistry.isLocalVideoId("dQw4w9WgXcQ"))
    }

    @Test("LocalMediaRegistry resolves existing registered file URLs and ignores missing files")
    @MainActor
    func registryResolvesExistingFilesOnly() throws {
        let tempDir = FileManager.default.temporaryDirectory
        let existingURL = tempDir.appendingPathComponent("kaset-test-\(UUID().uuidString).mp3")
        try Data("test".utf8).write(to: existingURL)
        defer { try? FileManager.default.removeItem(at: existingURL) }

        let videoId = LocalMediaRegistry.shared.register(url: existingURL)
        #expect(LocalMediaRegistry.shared.fileURL(for: videoId) == existingURL.standardizedFileURL)
        #expect(LocalMediaRegistry.shared.playbackFileURL(for: videoId) == existingURL.standardizedFileURL)

        let missingURL = tempDir.appendingPathComponent("kaset-missing-\(UUID().uuidString).mp3")
        let missingId = LocalMediaRegistry.shared.register(url: missingURL)
        #expect(LocalMediaRegistry.shared.fileURL(for: missingId) == nil)
    }

    @Test("Queue enrichment skips local: tracks even without artist or artwork metadata")
    @MainActor
    func queueEnrichmentSkipsLocalTracks() {
        let localSong = Song(
            id: "local:1234567890abcdef",
            title: "My Local Track",
            artists: [],
            videoId: "local:1234567890abcdef"
        )
        #expect(!PlayerService.songNeedsQueueEnrichment(localSong))
    }

    @Test("LocalMediaMetadataLoader marks invalid media files as unsupported")
    @MainActor
    func metadataLoaderMarksInvalidFileUnsupported() async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("kaset-invalid-\(UUID().uuidString).mp3")
        try Data("not-an-mp3".utf8).write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let item = await LocalMediaMetadataLoader.load(url: tempURL)
        switch item {
        case let .unsupported(url, _):
            #expect(url == tempURL)
        default:
            Issue.record("Expected .unsupported for invalid media data, got \(item)")
        }
    }
}
