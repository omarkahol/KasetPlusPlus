import SwiftUI

/// New Releases view displaying recently released music.
struct NewReleasesView: View {
    @State var viewModel: NewReleasesViewModel

    var body: some View {
        SectionFeedView(
            viewModel: self.viewModel.feed,
            navigationTitle: "New Releases",
            loadingMessage: String(localized: "Loading new releases..."),
            emptyTitle: "No New Releases Available",
            emptySystemImage: "sparkles",
            emptyDescription: String(localized: "New releases are currently unavailable."),
            sidebarItem: .newReleases,
            showsChartRanks: true
        )
    }
}

#Preview {
    let authService = AuthService()
    let client = YTMusicClient(authService: authService, webKitManager: .shared)
    NewReleasesView(viewModel: NewReleasesViewModel(client: client))
        .environment(PlayerService())
        .environment(authService)
}
