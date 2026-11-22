import Foundation
import Observation

/// View model for the YouTube subscriptions surface: the subscribed-channel
/// rail plus the subscriptions feed.
@MainActor
@Observable
final class YouTubeSubscriptionsViewModel {
    private let feed = PaginatedYouTubeVideoFeed(logContext: "subscriptions")

    /// Current loading state (covers the feed; the rail loads alongside).
    var loadingState: LoadingState {
        self.feed.loadingState
    }

    /// Subscribed channels for the horizontal rail.
    private(set) var channels: [YouTubeChannel] = []

    /// Subscription feed videos.
    var videos: [YouTubeVideo] {
        self.feed.videos
    }

    /// Changes whenever pagination advances, even if the page adds no visible videos.
    var paginationTrigger: Int {
        self.feed.paginationTrigger
    }

    /// Error from the most recent `loadMore()` failure, if any.
    var paginationError: LoadingError? {
        self.feed.paginationError
    }

    var hasMoreVideos: Bool {
        self.feed.hasMoreVideos
    }

    let client: any YouTubeClientProtocol

    init(client: any YouTubeClientProtocol) {
        self.client = client
    }

    func load() async {
        await self.feed.load { isCurrentRun in
            try await self.fetchSubscriptionsFeed(isCurrentRun: isCurrentRun)
        }
    }

    func refresh() async {
        await self.feed.refresh(onReset: {
            self.channels = []
        }, operation: { isCurrentRun in
            try await self.fetchSubscriptionsFeed(isCurrentRun: isCurrentRun)
        })
    }

    private func fetchSubscriptionsFeed(isCurrentRun: () -> Bool) async throws -> YouTubeFeed {
        async let feedTask = self.client.getSubscriptionsFeed()
        async let channelsTask = self.client.getSubscribedChannels()

        let feed = try await feedTask
        // Channel rail is best-effort; the feed alone is still useful.
        let channels = await (try? channelsTask) ?? []
        if isCurrentRun() {
            self.channels = channels
        }
        return feed
    }

    func cancelLoad() {
        self.feed.cancelLoad()
    }

    func loadMore() async {
        await self.feed.loadMore { continuation in
            try await self.client.getPrivateFeedContinuation(continuation: continuation)
        }
    }
}
