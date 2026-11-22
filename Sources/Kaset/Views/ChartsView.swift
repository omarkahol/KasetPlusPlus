import SwiftUI

/// Charts view displaying top songs, albums, and trending charts.
struct ChartsView: View {
    @State var viewModel: ChartsViewModel

    var body: some View {
        SectionFeedView(
            viewModel: self.viewModel.feed,
            navigationTitle: "Charts",
            loadingMessage: String(localized: "Loading charts..."),
            emptyTitle: "No Charts Available",
            emptySystemImage: "chart.line.uptrend.xyaxis",
            emptyDescription: String(localized: "Charts content is currently unavailable."),
            sidebarItem: .charts,
            showsChartRanks: true
        )
    }
}

#Preview {
    let authService = AuthService()
    let client = YTMusicClient(authService: authService, webKitManager: .shared)
    ChartsView(viewModel: ChartsViewModel(client: client))
        .environment(PlayerService())
        .environment(authService)
}
