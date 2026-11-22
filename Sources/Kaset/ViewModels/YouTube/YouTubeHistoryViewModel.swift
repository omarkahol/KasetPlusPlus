import Foundation
import Observation

/// View model for YouTube watch history.
@MainActor
@Observable
final class YouTubeHistoryViewModel {
    private let feed = PaginatedYouTubeVideoFeed(logContext: "YouTube history")

    /// Current loading state.
    var loadingState: LoadingState {
        self.feed.loadingState
    }

    /// History videos (most recent first, as served).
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
        await self.feed.load { _ in
            try await self.client.getHistory()
        }
    }

    func refresh() async {
        await self.feed.refresh { _ in
            try await self.client.getHistory()
        }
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
