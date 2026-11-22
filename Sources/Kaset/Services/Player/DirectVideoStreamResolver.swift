import Foundation

// MARK: - DirectVideoStreamResolver

/// Resolves direct video stream URLs via YouTube's InnerTube player API for hardware-accelerated,
/// low-latency native video playback via `AVPlayer`.
@MainActor
final class DirectVideoStreamResolver: BaseDirectStreamResolver {
    static let shared = DirectVideoStreamResolver()

    private init() {
        super.init(
            defaultTimeoutSeconds: 6.0,
            prefetchTimeoutSeconds: 4.0,
            maxCacheEntries: 200,
            prewarmsHLSManifest: false
        )
    }
}
