import SwiftUI

/// Moods & Genres view for browsing music by mood or genre.
struct MoodsAndGenresView: View {
    @State var viewModel: MoodsAndGenresViewModel

    var body: some View {
        SectionFeedView(
            viewModel: self.viewModel.feed,
            navigationTitle: "Moods & Genres",
            loadingMessage: String(localized: "Loading moods & genres..."),
            emptyTitle: "No Moods & Genres Available",
            emptySystemImage: "guitars",
            emptyDescription: String(localized: "Content may not be available in your region."),
            sidebarItem: .moodsAndGenres,
            showsChartRanks: false
        )
    }
}

#Preview {
    let authService = AuthService()
    let client = YTMusicClient(authService: authService, webKitManager: .shared)
    MoodsAndGenresView(viewModel: MoodsAndGenresViewModel(client: client))
        .environment(PlayerService())
        .environment(authService)
}
