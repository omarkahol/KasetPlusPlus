import Foundation
import os

// MARK: - SponsorBlock & Return YouTube Dislikes

extension YouTubePlayerService {
    // MARK: - SponsorBlock

    /// Clears SponsorBlock segments when a new video starts loading.
    func setSponsorSegments(_ segments: [SponsorSegment], videoId: String) {
        self.communityMetadata.setSponsorSegments(
            segments,
            for: videoId,
            currentVideoId: self.currentVideo?.videoId
        )
    }

    /// Surfaces an automatic SponsorBlock skip in the native player chrome.
    func handleSponsorBlockSkip(
        start: Double,
        end: Double,
        category: String,
        videoId: String
    ) {
        self.communityMetadata.handleSponsorBlockSkip(
            start: start,
            end: end,
            category: category,
            videoId: videoId,
            currentVideoId: self.currentVideo?.videoId
        )
    }

    func presentSponsorBlockSkip(_ segment: SponsorSegment) {
        self.communityMetadata.presentSponsorBlockSkip(segment)
    }

    /// Returns to the beginning of the last skipped segment. The WebView seek
    /// is tagged as explicit user intent so SponsorBlock lets it play through.
    func undoSponsorBlockSkip() {
        guard let notice = self.sponsorSkipNotice else { return }
        self.dismissSponsorBlockSkipNotice()
        self.seek(to: notice.segment.start)
    }

    func dismissSponsorBlockSkipNotice() {
        self.communityMetadata.dismissSponsorBlockSkipNotice()
    }

    func applyPendingSponsorBlockState(for videoId: String) {
        self.communityMetadata.applyPendingSponsorBlockState(for: videoId)
    }

    // MARK: - Return YouTube Dislikes

    /// Formats an integer count to a compact string (e.g. 12345 → "12.3K").
    static func formatCount(_ count: Int) -> String {
        YouTubeCommunityMetadataCoordinator.formatCount(count)
    }

    func fetchReturnYouTubeDislikes(videoId: String) async {
        await self.communityMetadata.fetchReturnYouTubeDislikes(videoId: videoId)
    }
}
