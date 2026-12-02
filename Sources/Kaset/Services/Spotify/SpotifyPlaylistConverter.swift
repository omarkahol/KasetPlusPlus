import Foundation

// MARK: - SpotifyTrackMatch

/// Represents the YouTube Music matching state for a single Spotify track.
struct SpotifyTrackMatch: Identifiable, Equatable {
    enum Status: Equatable {
        case pending
        case matching
        case matched(Song)
        case notFound
    }

    let spotifyTrack: SpotifyTrack
    var status: Status
    var isIncluded: Bool

    var id: String {
        self.spotifyTrack.id
    }

    var matchedSong: Song? {
        if case let .matched(song) = self.status {
            return song
        }
        return nil
    }
}

// MARK: - SpotifyPlaylistConverter

/// Matches Spotify tracks against YouTube Music and creates the resulting playlist.
enum SpotifyPlaylistConverter {
    private static let logger = DiagnosticsLogger.api

    /// Searches YouTube Music for the best matching `Song` for a Spotify track.
    static func matchTrack(
        _ track: SpotifyTrack,
        using client: any YTMusicClientProtocol
    ) async throws -> Song? {
        try Task.checkCancellation()

        let songResults = try await client.searchSongs(query: track.searchQuery)
        if let best = Self.bestMatch(for: track, in: songResults) {
            return best
        }

        // Fallback to general search if the songs-filtered search returned no suitable match.
        let generalResponse = try await client.search(query: track.searchQuery)
        return Self.bestMatch(for: track, in: generalResponse.songs)
    }

    /// Scores candidate YouTube Music songs against a Spotify track and returns the best match.
    static func bestMatch(for track: SpotifyTrack, in candidates: [Song]) -> Song? {
        let playableCandidates = candidates.filter { !$0.videoId.isEmpty }
        guard !playableCandidates.isEmpty else { return nil }

        let targetTitle = Self.normalize(track.title)
        let targetCoreTitle = Self.normalize(Self.stripParentheticals(track.title))
        let targetArtists = Self.splitArtists(track.artists).map { Self.normalize($0) }.filter { !$0.isEmpty }

        var bestCandidate: Song?
        var bestScore = Int.min

        for (index, candidate) in playableCandidates.enumerated() {
            var score = 0
            let candidateTitle = Self.normalize(candidate.title)
            let candidateCoreTitle = Self.normalize(Self.stripParentheticals(candidate.title))
            let candidateArtists = Self.normalize(candidate.artistsDisplay)

            // Slight tie-breaker preference for higher-ranked YouTube Music search results.
            score += max(0, 5 - index)

            if candidate.isPlayable {
                score += 5
            } else {
                score -= 50
            }

            // Title similarity
            if !targetTitle.isEmpty {
                if candidateTitle == targetTitle {
                    score += 50
                } else if !targetCoreTitle.isEmpty, candidateCoreTitle == targetCoreTitle {
                    score += 40
                } else if candidateTitle.contains(targetTitle) || targetTitle.contains(candidateTitle) {
                    score += 30
                } else {
                    score += Self.wordOverlapScore(target: targetTitle, candidate: candidateTitle, maxPoints: 25)
                }
            }

            // Artist similarity
            if !targetArtists.isEmpty {
                let matchedArtists = targetArtists.filter { artist in
                    candidateArtists.contains(artist) || candidateTitle.contains(artist)
                }
                if matchedArtists.count == targetArtists.count {
                    score += 35
                } else if !matchedArtists.isEmpty {
                    score += 25
                } else {
                    let combinedArtists = targetArtists.joined(separator: " ")
                    score += Self.wordOverlapScore(target: combinedArtists, candidate: candidateArtists, maxPoints: 15)
                }
            }

            // Duration proximity
            if let targetDuration = track.durationSeconds, let candidateDuration = candidate.duration {
                let diff = abs(targetDuration - candidateDuration)
                if diff <= 3.0 {
                    score += 20
                } else if diff <= 8.0 {
                    score += 10
                } else if diff > 30.0 {
                    score -= 15
                }
            }

            if score > bestScore {
                bestScore = score
                bestCandidate = candidate
            }
        }

        return bestScore >= 15 ? bestCandidate : nil
    }

    /// Parameters for creating an imported playlist on YouTube Music.
    struct PlaylistCreationRequest {
        let title: String
        let description: String?
        let privacyStatus: PlaylistPrivacyStatus
        let coverArtURL: URL?
        let songs: [Song]
        let owner: MusicAccountMutationOwner
        let acceptsOwner: @MainActor (MusicAccountMutationOwner) -> Bool
    }

    /// Result of creating an imported playlist on YouTube Music.
    struct PlaylistCreationResult: Equatable {
        let playlist: Playlist
        let coverUploadWarning: String?
    }

    /// Creates a YouTube Music playlist from matched songs and notifies library views.
    @MainActor
    static func createPlaylist(
        _ request: PlaylistCreationRequest,
        client: any YTMusicClientProtocol
    ) async throws -> PlaylistCreationResult {
        let trimmedTitle = request.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            throw YTMusicError.parseError(message: "Playlist name is required")
        }
        guard request.acceptsOwner(request.owner) else {
            throw CancellationError()
        }

        let videoIds = request.songs.map(\.preferredAudioVideoId)
        guard !videoIds.isEmpty else {
            throw YTMusicError.parseError(message: "Select at least one matched track to create a playlist")
        }

        return try await LibraryMutationActions.withAccountBoundaryTracking {
            let playlistId = try await client.createPlaylist(
                title: trimmedTitle,
                description: request.description,
                privacyStatus: request.privacyStatus,
                videoIds: videoIds
            )
            guard !Task.isCancelled, request.acceptsOwner(request.owner) else {
                throw CancellationError()
            }

            var coverUploadWarning: String?
            if let coverArtURL = request.coverArtURL {
                coverUploadWarning = await Self.applyCoverArt(
                    from: coverArtURL,
                    toPlaylistId: playlistId,
                    using: client
                )
            }

            let playlist = Playlist(
                id: playlistId,
                title: trimmedTitle,
                description: request.description,
                thumbnailURL: request.coverArtURL ?? request.songs.first?.thumbnailURL,
                trackCount: request.songs.count,
                canDelete: true
            )

            SongActionsHelper.invalidateLibraryResponseCaches()
            LibraryMutationBroadcaster.shared.playlistCreated(playlist)

            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, request.acceptsOwner(request.owner) else {
                LibraryMutationBroadcaster.shared.discardCreatedPlaylist(playlist)
                throw CancellationError()
            }

            SongActionsHelper.invalidateLibraryResponseCaches()
            let didReconcile = await LibraryMutationBroadcaster.shared.reconcileCreatedPlaylist(
                playlist,
                whileValid: { !Task.isCancelled && request.acceptsOwner(request.owner) }
            )
            guard didReconcile, !Task.isCancelled, request.acceptsOwner(request.owner) else {
                LibraryMutationBroadcaster.shared.discardCreatedPlaylist(playlist)
                throw CancellationError()
            }

            SongActionsHelper.invalidateLibraryResponseCaches()
            Self.logger.info("Imported Spotify playlist as '\(trimmedTitle, privacy: .public)' with \(request.songs.count) songs")
            return PlaylistCreationResult(playlist: playlist, coverUploadWarning: coverUploadWarning)
        }
    }

    // MARK: - Cover Art Upload Helper

    @MainActor
    private static func applyCoverArt(
        from url: URL,
        toPlaylistId playlistId: String,
        using client: any YTMusicClientProtocol
    ) async -> String? {
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200 ..< 300).contains(http.statusCode) {
                let message = "HTTP \(http.statusCode) downloading cover"
                Self.logger.warning("Skipping playlist cover upload: \(message)")
                return message
            }
            guard !data.isEmpty else { return "Empty cover image data" }
            let mimeType = (response as? HTTPURLResponse)?.mimeType ?? "image/jpeg"
            try await client.setPlaylistThumbnail(playlistId: playlistId, imageData: data, mimeType: mimeType)
            return nil
        } catch {
            // Custom thumbnail upload is best-effort (e.g. YouTube requires phone-verified accounts).
            self.logger.warning("Could not upload Spotify cover to YouTube Music playlist: \(error.localizedDescription)")
            return error.localizedDescription
        }
    }

    // MARK: - String Normalization Helpers

    private static func normalize(_ value: String) -> String {
        let folded = value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        let scalars = folded.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        return String(scalars)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripParentheticals(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\([^)]*\\)", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\[[^]]*\\]", with: " ", options: .regularExpression)
    }

    private static func splitArtists(_ artists: String) -> [String] {
        artists
            .replacingOccurrences(of: " & ", with: ",")
            .replacingOccurrences(of: " feat. ", with: ",", options: .caseInsensitive)
            .replacingOccurrences(of: " ft. ", with: ",", options: .caseInsensitive)
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private static func wordOverlapScore(target: String, candidate: String, maxPoints: Int) -> Int {
        let targetWords = Set(target.split(separator: " ").map(String.init))
        let candidateWords = Set(candidate.split(separator: " ").map(String.init))
        guard !targetWords.isEmpty else { return 0 }
        let overlap = targetWords.intersection(candidateWords).count
        return Int((Double(overlap) / Double(targetWords.count)) * Double(maxPoints))
    }
}
