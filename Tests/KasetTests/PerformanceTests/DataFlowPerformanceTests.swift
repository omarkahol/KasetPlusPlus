import Foundation
import Testing
@testable import KasetPlus

/// Performance tests for app data-flow helpers that are hot during large library/playlist loads.
@Suite(.serialized, .tags(.slow))
@MainActor
struct DataFlowPerformanceTests {
    @Test("Like status single write performance")
    func likeStatusSingleWritePerformance() {
        let manager = SongLikeStatusManager.shared
        let videoIds = (0 ..< 10000).map { "liked-video-\($0)" }
        let clock = ContinuousClock()

        for _ in 0 ..< 5 {
            let elapsed = clock.measure {
                manager.clearCache()
                for videoId in videoIds {
                    manager.setStatus(.like, for: videoId)
                }
                #expect(manager.status(for: videoIds[9999]) == .like)
            }
            #expect(elapsed < .seconds(5))
        }
    }

    @Test("Queue persistence large queue performance")
    func queuePersistenceLargeQueuePerformance() {
        let player = PlayerService()
        let songs = (0 ..< 3000).map { index in
            TestFixtures.makeSong(id: "persist-video-\(index)", title: "Persist Song \(index)")
        }
        let clock = ContinuousClock()
        defer { Self.clearSavedPlaybackSession() }

        for _ in 0 ..< 5 {
            let elapsed = clock.measure {
                Self.clearSavedPlaybackSession()
                player.setQueue(songs)
                player.currentIndex = songs.count / 2
                player.saveQueueForPersistence()
                #expect(UserDefaults.standard.data(forKey: "kaset.saved.playbackSession") != nil)
            }
            #expect(elapsed < .seconds(5))
        }
    }

    @Test("Bulk queue removal performance")
    func bulkQueueRemovalPerformance() {
        let player = PlayerService()
        let entries = (0 ..< 3000).map { index in
            QueueEntry(
                id: UUID(),
                song: TestFixtures.makeSong(id: "remove-video-\(index)", title: "Remove Song \(index)")
            )
        }
        let entryIDsToRemove = Set(entries.enumerated().compactMap { index, entry in
            index.isMultiple(of: 2) ? entry.id : nil
        })
        let clock = ContinuousClock()
        defer { Self.clearSavedPlaybackSession() }

        for _ in 0 ..< 5 {
            let elapsed = clock.measure {
                Self.clearSavedPlaybackSession()
                player.setQueue(entries: entries)
                player.currentIndex = entries.count - 1
                player.removeFromQueue(entryIDs: entryIDsToRemove)
                #expect(player.queueEntries.count == entries.count - entryIDsToRemove.count)
            }
            #expect(elapsed < .seconds(5))
        }
    }

    private static func clearSavedPlaybackSession() {
        UserDefaults.standard.removeObject(forKey: "kaset.saved.queue")
        UserDefaults.standard.removeObject(forKey: "kaset.saved.queueIndex")
        UserDefaults.standard.removeObject(forKey: "kaset.saved.playbackSession")
    }
}
