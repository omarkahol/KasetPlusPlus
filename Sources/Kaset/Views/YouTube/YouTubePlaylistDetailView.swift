import SwiftUI

/// A YouTube playlist page: header plus its video rows.
struct YouTubePlaylistDetailView: View {
    @State private var viewModel: YouTubePlaylistViewModel
    @State private var settings = SettingsManager.shared

    private static let columns = [
        GridItem(.adaptive(minimum: 260, maximum: 380), spacing: 20, alignment: .top),
    ]

    init(playlistId: String, client: any YouTubeClientProtocol) {
        self._viewModel = State(
            initialValue: YouTubePlaylistViewModel(playlistId: playlistId, client: client)
        )
    }

    var body: some View {
        OfflineGatedContent(
            hasContent: self.viewModel.detail != nil,
            offlineModeMessage: String(localized: "Turn off Offline Mode to browse YouTube.")
        ) {
            Task { await self.viewModel.load() }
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
                        await self.viewModel.load()
                    }
                }
            case .loaded, .loadingMore:
                if let detail = self.viewModel.detail {
                    self.content(for: detail)
                }
            }
        }
        .navigationTitle(Text(self.viewModel.detail?.playlist.title ?? ""))
        .task {
            await self.viewModel.load()
        }
        .task(id: "\(self.viewModel.detail?.videos.count ?? 0)-\(self.settings.dearrowEnabled)") {
            guard self.settings.dearrowEnabled,
                  let videos = self.viewModel.detail?.videos,
                  !videos.isEmpty
            else { return }
            DearrowCache.shared.fetchBatch(for: videos.map(\.videoId))
        }
    }

    private func content(for detail: YouTubePlaylistDetail) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(detail.playlist.title)
                        .font(.title.bold())
                        .lineLimit(2)

                    let meta = [detail.playlist.channelName, detail.playlist.videoCountText]
                        .compactMap(\.self)
                    if !meta.isEmpty {
                        Text(meta.joined(separator: " · "))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }

                    self.saveButton
                        .padding(.top, 4)
                }

                if detail.videos.isEmpty {
                    ContentUnavailableView {
                        Label(String(localized: "No videos"), systemImage: "list.and.film")
                    }
                } else {
                    LazyVGrid(columns: Self.columns, spacing: 20) {
                        ForEach(detail.videos) { video in
                            // Carry the playlist as queue context so the watch
                            // page shows the playlist in its up-next panel.
                            NavigationLink(value: YouTubeRoute.watch(video.inMix(detail.playlist.playlistId))) {
                                VideoCard(video: video)
                            }
                            .buttonStyle(.interactiveCard)
                        }
                    }
                }
            }
            .padding(.vertical, 20)
        }
        // Edge-to-edge with a resting inset so content extends under the
        // floating glass sidebar.
        .contentMargins(.horizontal, DetailContentLayout.horizontalInset, for: .scrollContent)
    }

    /// "Save to library" toggle, mirroring how albums are saved. Shows the
    /// saved state and un-saves on a second tap.
    private var saveButton: some View {
        Button {
            Task {
                await self.viewModel.toggleSaved()
            }
        } label: {
            Label(
                self.viewModel.isSaved
                    ? String(localized: "Saved", comment: "YouTube playlist saved-to-library button, saved state")
                    : String(localized: "Save to library", comment: "YouTube playlist save-to-library button"),
                systemImage: self.viewModel.isSaved ? "checkmark" : "plus"
            )
        }
        .buttonStyle(.borderedProminent)
        .tint(self.viewModel.isSaved ? .secondary : .accentColor)
        .disabled(self.viewModel.isSaveInFlight)
    }
}
