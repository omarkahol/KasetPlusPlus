import SwiftUI

/// Watch history: a paged list of video rows.
struct YouTubeHistoryView: View {
    let viewModel: YouTubeHistoryViewModel

    var body: some View {
        OfflineGatedContent(
            hasContent: !self.viewModel.videos.isEmpty,
            offlineModeMessage: String(localized: "Turn off Offline Mode to browse YouTube.")
        ) {
            Task { await self.viewModel.refresh() }
        } content: {
            switch self.viewModel.loadingState {
            case .idle, .loading:
                LoadingView()
            case let .error(error):
                ErrorView(
                    title: error.title,
                    message: error.message,
                    isRetryable: error.isRetryable
                ) {
                    Task {
                        await self.viewModel.refresh()
                    }
                }
            case .loaded, .loadingMore:
                if self.viewModel.videos.isEmpty {
                    ContentUnavailableView {
                        Label(String(localized: "No history"), systemImage: "clock.arrow.circlepath")
                    } description: {
                        Text("Videos you watch appear here.", comment: "Empty YouTube history description")
                    }
                } else {
                    self.historyList
                }
            }
        }
        .navigationTitle(Text("History", comment: "YouTube history title"))
        // Keyed on the view-model identity so a cold-launch account swap (which
        // rebuilds the model) re-fires the load instead of leaving the fresh,
        // idle model stuck. See YouTubeHomeView for the full rationale.
        .task(id: ObjectIdentifier(self.viewModel)) {
            await self.viewModel.load()
        }
    }

    private static let columns = [
        GridItem(.adaptive(minimum: 260, maximum: 380), spacing: 20, alignment: .top),
    ]

    private var historyList: some View {
        ScrollView {
            VStack(spacing: 20) {
                LazyVGrid(columns: Self.columns, spacing: 20) {
                    ForEach(self.viewModel.videos) { video in
                        NavigationLink(value: YouTubeRoute.watch(video)) {
                            VideoCard(video: video)
                                .equatable()
                        }
                        .buttonStyle(.interactiveCard)
                    }
                }

                if self.viewModel.hasMoreVideos || self.viewModel.loadingState == .loadingMore {
                    LoadMoreFooter(
                        isLoading: self.viewModel.loadingState == .loadingMore,
                        title: "Load More",
                        loadingTitle: "Loading more...",
                        autoLoad: true,
                        autoLoadTrigger: self.viewModel.paginationTrigger,
                        error: self.viewModel.paginationError
                    ) {
                        await self.viewModel.loadMore()
                    }
                }
            }
            .padding(.vertical, 20)
        }
        // Edge-to-edge with a resting inset so the grid extends under the
        // floating glass sidebar.
        .contentMargins(.horizontal, DetailContentLayout.horizontalInset, for: .scrollContent)
    }
}
