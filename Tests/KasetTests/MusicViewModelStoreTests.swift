import Foundation
import Testing
@testable import KasetPlus

@Suite("MusicViewModelStore", .serialized, .tags(.viewModel), .timeLimit(.minutes(1)))
@MainActor
struct MusicViewModelStoreTests {
    @Test("Reset for account change replaces all music view models")
    func resetForAccountChangeReplacesViewModels() {
        let client = MockYTMusicClient()
        let store = MusicViewModelStore(client: client)
        let originalHome = store.home
        let originalExplore = store.explore
        let originalLibrary = store.library
        let originalHistory = store.history
        let availability = PodcastsAvailabilityService()

        store.resetForAccountChange(
            podcastsAvailability: availability,
            accountId: "brand-123",
            scopeID: "scope-123",
            isPrimary: false
        )

        #expect(store.home !== originalHome)
        #expect(store.explore !== originalExplore)
        #expect(store.library !== originalLibrary)
        #expect(store.history !== originalHistory)
    }
}
