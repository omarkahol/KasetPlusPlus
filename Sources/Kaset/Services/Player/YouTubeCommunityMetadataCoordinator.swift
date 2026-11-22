import Foundation
import Observation
import os

// MARK: - YouTubeCommunityMetadataCoordinator

/// Coordinates community metadata for YouTube video playback:
/// SponsorBlock segments/skip notices, Return YouTube Dislike counts, and DeArrow titles/thumbnails.
@MainActor
@Observable
final class YouTubeCommunityMetadataCoordinator {
    var sponsorSegments: [SponsorSegment] = []
    private(set) var sponsorSkipNotice: SponsorSkipNotice?
    private(set) var rydDislikes: Int?
    private(set) var rydLikes: Int?

    @ObservationIgnored private var sponsorSkipNoticeDismissTask: Task<Void, Never>?
    @ObservationIgnored var pendingSponsorSegments: (videoId: String, segments: [SponsorSegment])?
    @ObservationIgnored var pendingSponsorSkip: (videoId: String, segment: SponsorSegment)?
    @ObservationIgnored var rydFetchVideoId: String?

    private let session: URLSession
    private let logger = DiagnosticsLogger.player

    init(session: URLSession = .shared) {
        self.session = session
    }

    /// Resets per-video community metadata state.
    func reset(preservingPendingSponsorBlockState: Bool = false) {
        self.sponsorSegments = []
        self.dismissSponsorBlockSkipNotice()
        if !preservingPendingSponsorBlockState {
            self.pendingSponsorSegments = nil
            self.pendingSponsorSkip = nil
        }
        self.rydDislikes = nil
        self.rydLikes = nil
        self.rydFetchVideoId = nil
    }

    // MARK: - SponsorBlock

    func setSponsorSegments(_ segments: [SponsorSegment], for videoId: String, currentVideoId: String?) {
        if currentVideoId == videoId {
            self.pendingSponsorSegments = nil
            self.sponsorSegments = segments
        } else {
            self.pendingSponsorSegments = (videoId, segments)
        }
    }

    func handleSponsorBlockSkip(
        start: Double,
        end: Double,
        category: String,
        videoId: String,
        currentVideoId: String?
    ) {
        guard start.isFinite,
              end.isFinite,
              start >= 0,
              end > start,
              !category.isEmpty
        else { return }

        let segment = SponsorSegment(start: start, end: end, category: category)
        guard currentVideoId == videoId else {
            self.pendingSponsorSkip = (videoId, segment)
            return
        }
        self.presentSponsorBlockSkip(segment)
    }

    func presentSponsorBlockSkip(_ segment: SponsorSegment) {
        let notice = SponsorSkipNotice(segment: segment)
        self.sponsorSkipNotice = notice
        self.sponsorSkipNoticeDismissTask?.cancel()
        self.sponsorSkipNoticeDismissTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                return
            }
            guard self?.sponsorSkipNotice?.id == notice.id else { return }
            self?.sponsorSkipNotice = nil
            self?.sponsorSkipNoticeDismissTask = nil
        }
    }

    func dismissSponsorBlockSkipNotice() {
        self.sponsorSkipNoticeDismissTask?.cancel()
        self.sponsorSkipNoticeDismissTask = nil
        self.sponsorSkipNotice = nil
    }

    func applyPendingSponsorBlockState(for videoId: String) {
        if let pendingSponsorSegments, pendingSponsorSegments.videoId == videoId {
            self.sponsorSegments = pendingSponsorSegments.segments
        }
        self.pendingSponsorSegments = nil

        if let pendingSponsorSkip, pendingSponsorSkip.videoId == videoId {
            self.presentSponsorBlockSkip(pendingSponsorSkip.segment)
        }
        self.pendingSponsorSkip = nil
    }

    // MARK: - DeArrow

    func fetchDeArrowIfNeeded(videoId: String) {
        DearrowCache.shared.fetchOneIfNeeded(videoId: videoId)
    }

    // MARK: - Return YouTube Dislikes

    /// Formats an integer count to a compact string (e.g. 12345 → "12.3K").
    static func formatCount(_ count: Int) -> String {
        if count >= 1_000_000 {
            let m = Double(count) / 1_000_000.0
            return String(format: m >= 100 ? "%.0fM" : (m >= 10 ? "%.1fM" : "%.2fM"), m)
        }
        if count >= 1000 {
            let k = Double(count) / 1000.0
            return String(format: k >= 100 ? "%.0fK" : (k >= 10 ? "%.1fK" : "%.2fK"), k)
        }
        return "\(count)"
    }

    func fetchReturnYouTubeDislikes(videoId: String) async {
        guard SettingsManager.shared.returnYouTubeDislikesEnabled,
              videoId != self.rydFetchVideoId
        else { return }

        self.rydFetchVideoId = videoId

        guard var components = URLComponents(string: "https://returnyoutubedislikeapi.com/votes") else {
            return
        }
        components.queryItems = [URLQueryItem(name: "videoId", value: videoId)]
        guard let url = components.url else { return }

        var request = URLRequest(url: url)
        request.timeoutInterval = 10

        do {
            let (data, response) = try await self.session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200 ... 299).contains(http.statusCode) {
                throw URLError(.badServerResponse)
            }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw URLError(.cannotParseResponse)
            }
            self.rydDislikes = json["dislikes"] as? Int
            self.rydLikes = json["likes"] as? Int
        } catch {
            self.rydDislikes = nil
            self.rydLikes = nil
            self.rydFetchVideoId = nil
            self.logger.error(
                """
                Return YouTube Dislike lookup failed for \(videoId): \(error.localizedDescription). \
                If this persists, check whether returnyoutubedislikeapi.com is blocked by a \
                network-level ad/tracker filter.
                """
            )
        }
    }
}
