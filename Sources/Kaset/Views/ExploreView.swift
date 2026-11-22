import SwiftUI

/// Explore view displaying new releases, charts, and moods & genres.
struct ExploreView: View {
    @State var viewModel: ExploreViewModel

    var body: some View {
        SectionFeedView(
            viewModel: self.viewModel.feed,
            navigationTitle: "Explore",
            loadingMessage: String(localized: "Loading explore content..."),
            emptyTitle: "No Explore Content Available",
            emptySystemImage: "safari",
            emptyDescription: String(localized: "Explore content is currently unavailable."),
            sidebarItem: .explore,
            scrollViewAccessibilityID: AccessibilityID.Explore.scrollView,
            showsChartRanks: true
        )
    }
}

#Preview {
    let authService = AuthService()
    let client = YTMusicClient(authService: authService, webKitManager: .shared)
    ExploreView(viewModel: ExploreViewModel(client: client))
        .environment(PlayerService())
        .environment(authService)
}
