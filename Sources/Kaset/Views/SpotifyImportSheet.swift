import AppKit
import SwiftUI

// MARK: - SpotifyImportSheet

/// Modal sheet for importing a public Spotify playlist into YouTube Music.
struct SpotifyImportSheet: View {
    @State private var viewModel: SpotifyImportViewModel
    var onPlaylistCreated: ((Playlist) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(PlayerService.self) private var playerService
    @FocusState private var isURLFieldFocused: Bool

    init(
        ytMusicClient: any YTMusicClientProtocol,
        spotifyService: any SpotifyPlaylistServiceProtocol = SpotifyPlaylistService(),
        onPlaylistCreated: ((Playlist) -> Void)? = nil
    ) {
        self._viewModel = State(initialValue: SpotifyImportViewModel(
            ytMusicClient: ytMusicClient,
            spotifyService: spotifyService
        ))
        self.onPlaylistCreated = onPlaylistCreated
    }

    var body: some View {
        VStack(spacing: 0) {
            self.headerView
            Divider()
            self.contentView
        }
        .frame(width: 580, height: 540)
        .onDisappear {
            self.viewModel.cancel()
        }
    }

    private var headerView: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.title3)
                .foregroundStyle(.tint)

            Text(String(localized: "Import from Spotify"))
                .font(.headline)

            Spacer()

            Button {
                self.viewModel.cancel()
                self.dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Close"))
        }
        .padding()
    }

    @ViewBuilder private var contentView: some View {
        switch self.viewModel.phase {
        case .input:
            self.inputView
        case .fetchingPlaylist:
            self.fetchingView
        case let .matching(completed, total):
            self.reviewView(matchingProgress: (completed, total))
        case .ready, .creatingPlaylist:
            self.reviewView(matchingProgress: nil)
        case let .completed(playlist):
            self.completedView(playlist)
        }
    }

    // MARK: - Step 1: URL Input

    private var inputView: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "Spotify Playlist URL"))
                    .font(.subheadline.weight(.medium))

                Text(String(localized: "Paste a link to a public Spotify playlist. Kaset will look up its tracks and match them on YouTube Music."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                TextField(
                    String(localized: "https://open.spotify.com/playlist/…"),
                    text: self.$viewModel.urlInput
                )
                .textFieldStyle(.roundedBorder)
                .focused(self.$isURLFieldFocused)
                .onSubmit {
                    if !self.viewModel.urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.viewModel.startImport()
                    }
                }

                Button(String(localized: "Paste")) {
                    if let pasted = NSPasteboard.general.string(forType: .string) {
                        self.viewModel.urlInput = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                .buttonStyle(.bordered)
            }

            if let errorMessage = self.viewModel.errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            Spacer()

            HStack {
                Text(String(localized: "Supports public Spotify playlists (up to 100 tracks)."))
                    .font(.caption)
                    .foregroundStyle(.tertiary)

                Spacer()

                Button(String(localized: "Cancel")) {
                    self.dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(String(localized: "Fetch Playlist")) {
                    self.viewModel.startImport()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(self.viewModel.urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .onAppear {
            self.isURLFieldFocused = true
        }
    }

    // MARK: - Step 2: Fetching

    private var fetchingView: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
            Text(String(localized: "Fetching Spotify playlist…"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Step 3: Preview & Matching

    private func reviewView(matchingProgress: (completed: Int, total: Int)?) -> some View {
        VStack(spacing: 0) {
            self.playlistMetadataBar(matchingProgress: matchingProgress)
            Divider()
            self.trackListView
            Divider()
            self.reviewFooterView(isMatching: matchingProgress != nil)
        }
    }

    private func playlistMetadataBar(matchingProgress: (completed: Int, total: Int)?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                CachedAsyncImage(url: self.viewModel.spotifyPlaylist?.coverArtURL) { image in
                    image
                        .resizable()
                        .scaledToFill()
                } placeholder: {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(.quaternary)
                        .overlay {
                            Image(systemName: "music.note.list")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                        }
                }
                .frame(width: 64, height: 64)
                .clipShape(.rect(cornerRadius: 8))

                VStack(alignment: .leading, spacing: 6) {
                    TextField(
                        String(localized: "Playlist name"),
                        text: self.$viewModel.targetTitle
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(.headline)

                    HStack(spacing: 12) {
                        if let owner = self.viewModel.spotifyPlaylist?.owner {
                            Text(String(localized: "By \(owner)"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Picker(String(localized: "Privacy"), selection: self.$viewModel.privacyStatus) {
                            Text(String(localized: "Private")).tag(PlaylistPrivacyStatus.private)
                            Text(String(localized: "Unlisted")).tag(PlaylistPrivacyStatus.unlisted)
                            Text(String(localized: "Public")).tag(PlaylistPrivacyStatus.public)
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(width: 110)
                    }
                }
            }

            if let matchingProgress {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(
                        value: Double(matchingProgress.completed),
                        total: Double(max(1, matchingProgress.total))
                    )
                    Text(String(localized: "Matching tracks on YouTube Music: \(matchingProgress.completed) of \(matchingProgress.total)…"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                HStack {
                    Text(String(localized: "Matched \(self.viewModel.matchedCount) of \(self.viewModel.trackMatches.count) tracks (\(self.viewModel.includedCount) selected)"))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Spacer()

                    Button(String(localized: "Select All")) {
                        self.viewModel.selectAllMatched()
                    }
                    .buttonStyle(.link)
                    .font(.caption)

                    Button(String(localized: "Deselect All")) {
                        self.viewModel.deselectAll()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }

            if let errorMessage = self.viewModel.errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(16)
    }

    private var trackListView: some View {
        List(self.viewModel.trackMatches) { match in
            self.trackRow(match)
        }
        .listStyle(.inset)
    }

    private func trackRow(_ match: SpotifyTrackMatch) -> some View {
        HStack(spacing: 10) {
            Toggle(
                isOn: Binding(
                    get: { match.isIncluded },
                    set: { _ in self.viewModel.toggleTrackInclusion(id: match.id) }
                )
            ) {
                EmptyView()
            }
            .toggleStyle(.checkbox)
            .disabled(match.matchedSong == nil || self.viewModel.isBusy)

            VStack(alignment: .leading, spacing: 2) {
                Text(match.spotifyTrack.title)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)

                HStack(spacing: 6) {
                    if !match.spotifyTrack.artists.isEmpty {
                        Text(match.spotifyTrack.artists)
                            .lineLimit(1)
                    }
                    if let duration = match.spotifyTrack.formattedDuration {
                        Text("• \(duration)")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()

            self.matchStatusBadge(match.status)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func matchStatusBadge(_ status: SpotifyTrackMatch.Status) -> some View {
        switch status {
        case .pending:
            Text(String(localized: "Queued"))
                .font(.caption)
                .foregroundStyle(.tertiary)
        case .matching:
            ProgressView()
                .controlSize(.small)
        case let .matched(song):
            HStack(spacing: 6) {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(song.title)
                        .font(.caption)
                        .lineLimit(1)
                    Text(song.artistsDisplay)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: 160, alignment: .trailing)

                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
        case .notFound:
            Label(String(localized: "Not found"), systemImage: "xmark.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func reviewFooterView(isMatching: Bool) -> some View {
        HStack {
            Button(String(localized: "Back")) {
                self.viewModel.resetToInput()
            }
            .disabled(self.viewModel.phase == .creatingPlaylist)

            Spacer()

            if self.viewModel.phase == .creatingPlaylist {
                ProgressView()
                    .controlSize(.small)
                    .padding(.trailing, 4)
            }

            Button(String(localized: "Create Playlist (\(self.viewModel.includedCount))")) {
                let owner = self.playerService.currentAccountMutationOwner
                Task {
                    await self.viewModel.createPlaylist(
                        owner: owner,
                        acceptsOwner: { self.playerService.acceptsAccountMutationOwner($0) }
                    )
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(isMatching || !self.viewModel.canCreatePlaylist)
        }
        .padding(16)
    }

    // MARK: - Step 4: Completed

    private func completedView(_ playlist: Playlist) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 44))
                .foregroundStyle(.green)

            Text(String(localized: "Playlist Imported"))
                .font(.title3.weight(.semibold))

            Text(String(localized: "\"\(playlist.title)\" was created with \(playlist.trackCount ?? 0) songs."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if let coverWarning = self.viewModel.coverUploadWarning {
                Label(coverWarning, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 12) {
                Button(String(localized: "Open in Library")) {
                    self.onPlaylistCreated?(playlist)
                    self.dismiss()
                }
                .buttonStyle(.borderedProminent)

                Button(String(localized: "Done")) {
                    self.dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 8)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
