import Foundation
import Observation

// MARK: - SpotifyImportViewModel

/// ViewModel driving the Spotify-to-YouTube-Music playlist import flow.
@MainActor
@Observable
final class SpotifyImportViewModel {
    enum Phase: Equatable {
        case input
        case fetchingPlaylist
        case matching(completed: Int, total: Int)
        case ready
        case creatingPlaylist
        case completed(Playlist)
    }

    var urlInput = ""
    var phase: Phase = .input
    var spotifyPlaylist: SpotifyPlaylist?
    var targetTitle = ""
    var privacyStatus: PlaylistPrivacyStatus = .private
    var trackMatches: [SpotifyTrackMatch] = []
    var errorMessage: String?
    var coverUploadWarning: String?

    private let spotifyService: any SpotifyPlaylistServiceProtocol
    private let ytMusicClient: any YTMusicClientProtocol
    private var activeTask: Task<Void, Never>?

    init(
        ytMusicClient: any YTMusicClientProtocol,
        spotifyService: any SpotifyPlaylistServiceProtocol = SpotifyPlaylistService()
    ) {
        self.ytMusicClient = ytMusicClient
        self.spotifyService = spotifyService
    }

    var isBusy: Bool {
        switch self.phase {
        case .fetchingPlaylist, .matching, .creatingPlaylist:
            true
        case .input, .ready, .completed:
            false
        }
    }

    var matchedCount: Int {
        self.trackMatches.count { $0.matchedSong != nil }
    }

    var includedCount: Int {
        self.trackMatches.count { $0.isIncluded && $0.matchedSong != nil }
    }

    var unmatchedCount: Int {
        self.trackMatches.count { $0.status == .notFound }
    }

    var canCreatePlaylist: Bool {
        let trimmedTitle = self.targetTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmedTitle.isEmpty && self.includedCount > 0 && !self.isBusy
    }

    /// Starts fetching the Spotify playlist and matching tracks against YouTube Music.
    func startImport() {
        self.activeTask?.cancel()
        self.errorMessage = nil
        self.phase = .fetchingPlaylist

        self.activeTask = Task { [weak self] in
            guard let self else { return }
            await self.performFetchAndMatch()
        }
    }

    /// Resets back to the URL input step, cancelling any in-flight work.
    func resetToInput() {
        self.activeTask?.cancel()
        self.activeTask = nil
        self.spotifyPlaylist = nil
        self.trackMatches = []
        self.targetTitle = ""
        self.errorMessage = nil
        self.phase = .input
    }

    /// Cancels any active background matching or creation task.
    func cancel() {
        self.activeTask?.cancel()
        self.activeTask = nil
    }

    /// Toggles inclusion for a matched track.
    func toggleTrackInclusion(id: String) {
        guard let index = self.trackMatches.firstIndex(where: { $0.id == id }),
              self.trackMatches[index].matchedSong != nil
        else { return }
        self.trackMatches[index].isIncluded.toggle()
    }

    /// Selects all matched tracks for inclusion.
    func selectAllMatched() {
        for index in self.trackMatches.indices where self.trackMatches[index].matchedSong != nil {
            self.trackMatches[index].isIncluded = true
        }
    }

    /// Deselects all tracks.
    func deselectAll() {
        for index in self.trackMatches.indices {
            self.trackMatches[index].isIncluded = false
        }
    }

    /// Creates the YouTube Music playlist from all included matched tracks.
    func createPlaylist(
        owner: MusicAccountMutationOwner,
        acceptsOwner: @escaping @MainActor (MusicAccountMutationOwner) -> Bool
    ) async {
        let selectedSongs = self.trackMatches.compactMap { match -> Song? in
            guard match.isIncluded else { return nil }
            return match.matchedSong
        }
        guard !selectedSongs.isEmpty else {
            self.errorMessage = String(localized: "Select at least one matched track to create a playlist.")
            return
        }

        self.errorMessage = nil
        self.phase = .creatingPlaylist

        let description: String? = if let spotifyOwner = self.spotifyPlaylist?.owner {
            String(localized: "Imported from Spotify (by \(spotifyOwner))")
        } else {
            String(localized: "Imported from Spotify")
        }

        do {
            let request = SpotifyPlaylistConverter.PlaylistCreationRequest(
                title: self.targetTitle,
                description: description,
                privacyStatus: self.privacyStatus,
                coverArtURL: self.spotifyPlaylist?.coverArtURL,
                songs: selectedSongs,
                owner: owner,
                acceptsOwner: acceptsOwner
            )
            let result = try await SpotifyPlaylistConverter.createPlaylist(
                request,
                client: self.ytMusicClient
            )
            self.coverUploadWarning = result.coverUploadWarning
            self.phase = .completed(result.playlist)
        } catch is CancellationError {
            self.phase = .ready
        } catch {
            self.errorMessage = error.localizedDescription
            self.phase = .ready
        }
    }

    // MARK: - Private Matching Pipeline

    private func performFetchAndMatch() async {
        do {
            let playlist = try await self.spotifyService.fetchPlaylist(from: self.urlInput)
            try Task.checkCancellation()

            self.spotifyPlaylist = playlist
            self.targetTitle = playlist.name
            self.trackMatches = playlist.tracks.map {
                SpotifyTrackMatch(spotifyTrack: $0, status: .pending, isIncluded: false)
            }

            let total = playlist.tracks.count
            self.phase = .matching(completed: 0, total: total)
            await self.matchAllTracks(playlist.tracks)
        } catch is CancellationError {
            // Cancelled by user
        } catch {
            self.errorMessage = error.localizedDescription
            self.phase = .input
        }
    }

    private func matchAllTracks(_ tracks: [SpotifyTrack]) async {
        let total = tracks.count
        let maxConcurrency = 5
        let client = self.ytMusicClient
        var completed = 0
        var nextIndex = 0

        await withTaskGroup(of: (Int, Result<Song?, any Error>).self) { group in
            while nextIndex < min(maxConcurrency, tracks.count) {
                let index = nextIndex
                let track = tracks[index]
                self.trackMatches[index].status = .matching
                group.addTask {
                    do {
                        let song = try await SpotifyPlaylistConverter.matchTrack(track, using: client)
                        return (index, .success(song))
                    } catch {
                        return (index, .failure(error))
                    }
                }
                nextIndex += 1
            }

            for await (index, result) in group {
                if Task.isCancelled {
                    group.cancelAll()
                    return
                }

                switch result {
                case let .success(song):
                    if let song {
                        self.trackMatches[index].status = .matched(song)
                        self.trackMatches[index].isIncluded = true
                    } else {
                        self.trackMatches[index].status = .notFound
                        self.trackMatches[index].isIncluded = false
                    }
                case let .failure(error):
                    if let ytError = error as? YTMusicError, case .authExpired = ytError {
                        self.errorMessage = ytError.localizedDescription
                        group.cancelAll()
                        self.phase = .ready
                        return
                    }
                    self.trackMatches[index].status = .notFound
                    self.trackMatches[index].isIncluded = false
                }

                completed += 1
                self.phase = .matching(completed: completed, total: total)

                if nextIndex < tracks.count {
                    let indexToQueue = nextIndex
                    let trackToQueue = tracks[indexToQueue]
                    self.trackMatches[indexToQueue].status = .matching
                    group.addTask {
                        do {
                            let song = try await SpotifyPlaylistConverter.matchTrack(trackToQueue, using: client)
                            return (indexToQueue, .success(song))
                        } catch {
                            return (indexToQueue, .failure(error))
                        }
                    }
                    nextIndex += 1
                }
            }
        }

        if !Task.isCancelled {
            self.phase = .ready
        }
    }
}
