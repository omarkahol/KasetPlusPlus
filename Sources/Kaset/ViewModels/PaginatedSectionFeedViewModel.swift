import Foundation
import Observation
import os

/// Shared paginated section-feed view model for Charts, New Releases, Explore,
/// and Moods & Genres.
@MainActor
@Observable
final class PaginatedSectionFeedViewModel {
    enum FeedKind: Sendable {
        case charts
        case newReleases
        case explore
        case moodsAndGenres

        var logLabel: String {
            switch self {
            case .charts: "charts"
            case .newReleases: "new releases"
            case .explore: "explore"
            case .moodsAndGenres: "moods and genres"
            }
        }
    }

    /// Current loading state.
    private(set) var loadingState: LoadingState = .idle

    /// Sections to display.
    private(set) var sections: [HomeSection] = []

    /// Whether more sections are available to load.
    private(set) var hasMoreSections: Bool = true

    /// The API client (exposed for navigation to detail views).
    let client: any YTMusicClientProtocol
    let kind: FeedKind

    private let logger = DiagnosticsLogger.api
    private var isLoadingMoreSections = false
    @ObservationIgnored private var continuationWaiters: [CheckedContinuation<Void, Never>] = []
    private var loadGeneration = 0

    init(client: any YTMusicClientProtocol, kind: FeedKind) {
        self.client = client
        self.kind = kind
    }

    /// Loads initial feed content with a generation guard to discard stale results.
    func load() async {
        guard self.loadingState != .loading else { return }

        self.loadGeneration += 1
        let generation = self.loadGeneration
        self.loadingState = .loading
        self.logger.info("Loading \(self.kind.logLabel) content")

        do {
            let response = try await self.fetchInitialResponse()
            guard generation == self.loadGeneration else { return }
            self.sections = self.filterSections(response.sections)
            self.hasMoreSections = self.hasMoreSectionsForCurrentSource
            self.loadingState = .loaded
            let sectionCount = self.sections.count
            self.logger.info("\(self.kind.logLabel) content loaded: \(sectionCount) sections")
        } catch is CancellationError {
            guard generation == self.loadGeneration else { return }
            self.logger.debug("\(self.kind.logLabel) load cancelled")
            self.loadingState = self.sections.isEmpty ? .idle : .loaded
        } catch {
            guard generation == self.loadGeneration else { return }
            self.logger.error("Failed to load \(self.kind.logLabel): \(error.localizedDescription)")
            self.loadingState = .error(LoadingError(from: error))
        }
    }

    /// Loads one additional continuation page on demand.
    func loadMore() async {
        guard self.hasMoreSections,
              !self.isLoadingMoreSections,
              self.loadingState == .loaded
        else { return }

        let generation = self.loadGeneration
        self.isLoadingMoreSections = true
        self.loadingState = .loadingMore
        defer {
            self.isLoadingMoreSections = false
            if self.loadingState == .loadingMore {
                self.loadingState = .loaded
            }
            self.resumeContinuationWaiters()
        }

        do {
            if let additionalSections = try await self.fetchContinuation() {
                guard generation == self.loadGeneration else { return }
                let sectionsToAppend = self.filterSections(additionalSections)
                self.sections.append(contentsOf: sectionsToAppend)
                self.hasMoreSections = self.hasMoreSectionsForCurrentSource
                self.logger.info("Loaded \(sectionsToAppend.count) more \(self.kind.logLabel) sections on demand")
            } else {
                guard generation == self.loadGeneration else { return }
                self.hasMoreSections = false
            }
        } catch is CancellationError {
            self.logger.debug("\(self.kind.logLabel) continuation load cancelled")
        } catch {
            self.logger.warning("\(self.kind.logLabel) continuation load failed: \(error.localizedDescription)")
        }
    }

    /// Refreshes feed content without clearing existing sections until new data arrives.
    func refresh() async {
        await self.waitForInFlightContinuation()
        self.hasMoreSections = true
        self.isLoadingMoreSections = false
        await self.load()
    }

    private func waitForInFlightContinuation() async {
        guard self.isLoadingMoreSections else { return }
        await withCheckedContinuation { continuation in
            self.continuationWaiters.append(continuation)
        }
    }

    private func resumeContinuationWaiters() {
        let waiters = self.continuationWaiters
        self.continuationWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    // MARK: - Source Dispatch

    private func fetchInitialResponse() async throws -> HomeResponse {
        switch self.kind {
        case .charts:
            try await self.client.getCharts()
        case .newReleases:
            try await self.client.getNewReleases()
        case .explore:
            try await self.client.getExplore()
        case .moodsAndGenres:
            try await self.client.getMoodsAndGenres()
        }
    }

    private func fetchContinuation() async throws -> [HomeSection]? {
        switch self.kind {
        case .charts:
            try await self.client.getChartsContinuation()
        case .newReleases:
            try await self.client.getNewReleasesContinuation()
        case .explore:
            try await self.client.getExploreContinuation()
        case .moodsAndGenres:
            try await self.client.getMoodsAndGenresContinuation()
        }
    }

    private var hasMoreSectionsForCurrentSource: Bool {
        switch self.kind {
        case .charts:
            self.client.hasMoreChartsSections
        case .newReleases:
            self.client.hasMoreNewReleasesSections
        case .explore:
            self.client.hasMoreExploreSections
        case .moodsAndGenres:
            self.client.hasMoreMoodsAndGenresSections
        }
    }

    private func filterSections(_ sections: [HomeSection]) -> [HomeSection] {
        switch self.kind {
        case .explore:
            // Filter out Charts section since it's available in the sidebar.
            sections.filter { $0.title.lowercased() != "charts" }
        case .charts, .newReleases, .moodsAndGenres:
            sections
        }
    }
}
