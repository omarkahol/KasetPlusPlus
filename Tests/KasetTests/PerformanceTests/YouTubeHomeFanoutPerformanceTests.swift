import Testing
@testable import KasetPlus

/// Performance coverage for YouTube Home cold-load topic rail fanout.
@Suite(.tags(.slow))
@MainActor
struct YouTubeHomeFanoutPerformanceTests {
    @Test("Cold load with eight topic chips performance")
    func coldLoadWithEightTopicChipsPerformance() async {
        let clock = ContinuousClock()

        for _ in 0 ..< 5 {
            let elapsed = await clock.measure {
                let mockClient = MockYouTubeClient()
                mockClient.homeFeed = YouTubeFeed(
                    videos: MockYouTubeClient.makeVideos(count: 12),
                    continuation: nil
                )
                mockClient.homeChips = (0 ..< 8).map { index in
                    YouTubeHomeChip(title: "Topic \(index)", continuation: "tok-\(index)")
                }
                mockClient.homeTopicFeeds = Dictionary(uniqueKeysWithValues: (0 ..< 8).map { index in
                    (
                        "tok-\(index)",
                        YouTubeFeed(videos: MockYouTubeClient.makeVideos(count: 8), continuation: nil)
                    )
                })

                let sut = YouTubeHomeViewModel(client: mockClient)
                await sut.load()

                #expect(mockClient.homeFeedCallCount == 1)
                #expect(mockClient.requestedTopicContinuations.count == 2)
                #expect(Set(mockClient.requestedTopicContinuations) == Set(["tok-0", "tok-1"]))
                #expect(sut.hasMoreTopicRails)
                #expect(!sut.isLoadingTopicRails)
            }
            #expect(elapsed < .seconds(5))
        }
    }
}
