import Foundation
import Observation

/// View model for the New Releases view.
@MainActor
@Observable
final class NewReleasesViewModel {
    let feed: PaginatedSectionFeedViewModel

    var loadingState: LoadingState {
        self.feed.loadingState
    }

    var sections: [HomeSection] {
        self.feed.sections
    }

    var hasMoreSections: Bool {
        self.feed.hasMoreSections
    }

    var client: any YTMusicClientProtocol {
        self.feed.client
    }

    init(client: any YTMusicClientProtocol) {
        self.feed = PaginatedSectionFeedViewModel(client: client, kind: .newReleases)
    }

    func load() async {
        await self.feed.load()
    }

    func loadMore() async {
        await self.feed.loadMore()
    }

    func refresh() async {
        await self.feed.refresh()
    }
}
