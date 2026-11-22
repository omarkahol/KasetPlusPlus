import Foundation
import Observation

/// Shared single-flight loader and pagination state for YouTube video feeds
/// (`YouTubeSubscriptionsViewModel`, `YouTubeHistoryViewModel`).
@MainActor
@Observable
final class PaginatedYouTubeVideoFeed {
    /// Current loading state.
    private(set) var loadingState: LoadingState = .idle

    /// Loaded videos in feed order.
    private(set) var videos: [YouTubeVideo] = []

    /// Continuation token for the next page.
    private var continuation: String?

    /// Changes whenever pagination advances, even if the page adds no visible videos.
    private(set) var paginationTrigger = 0

    /// Error from the most recent `loadMore()` failure, preserved alongside `continuation`
    /// so the UI can offer an inline retry without losing pagination state.
    private(set) var paginationError: LoadingError?

    var hasMoreVideos: Bool {
        self.continuation != nil
    }

    private var loadGeneration = 0
    private var loadTask: Task<Void, Never>?
    private let logger = DiagnosticsLogger.api
    private let logContext: String

    init(logContext: String) {
        self.logContext = logContext
    }

    /// Runs a single-flight initial load. Concurrent callers coalesce onto the active task.
    func load(operation: @escaping @MainActor (_ isCurrentRun: @escaping () -> Bool) async throws -> YouTubeFeed) async {
        if case .loaded = self.loadingState {
            return
        }
        if let existing = self.loadTask {
            await existing.value
            return
        }
        self.loadGeneration += 1
        let runID = self.loadGeneration
        let task = Task { await self.performLoad(runID: runID, operation: operation) }
        self.loadTask = task
        await task.value
    }

    private func performLoad(
        runID: Int,
        operation: @escaping @MainActor (_ isCurrentRun: @escaping () -> Bool) async throws -> YouTubeFeed
    ) async {
        defer {
            if self.loadGeneration == runID {
                self.loadTask = nil
            }
        }
        guard runID == self.loadGeneration, !Task.isCancelled else { return }
        self.loadingState = .loading
        self.paginationError = nil
        do {
            let feed = try await operation { [weak self] in
                self?.loadGeneration == runID
            }
            guard runID == self.loadGeneration else { return }
            self.videos = feed.videos
            self.continuation = feed.continuation
            self.paginationTrigger += 1
            self.loadingState = .loaded
        } catch {
            guard runID == self.loadGeneration else { return }
            if error is CancellationError {
                self.loadingState = .idle
                return
            }
            self.logger.error("Failed to load \(self.logContext): \(error.localizedDescription)")
            self.loadingState = .error(LoadingError(from: error))
        }
    }

    /// Cancels any in-flight load, resets pagination state, and reloads from scratch.
    func refresh(
        onReset: (() -> Void)? = nil,
        operation: @escaping @MainActor (_ isCurrentRun: @escaping () -> Bool) async throws -> YouTubeFeed
    ) async {
        self.cancelLoad()
        self.loadingState = .idle
        self.videos = []
        self.continuation = nil
        self.paginationError = nil
        self.paginationTrigger += 1
        onReset?()
        await self.load(operation: operation)
    }

    /// Cancels any in-flight initial load and invalidates its generation.
    func cancelLoad() {
        self.loadTask?.cancel()
        self.loadTask = nil
        self.loadGeneration += 1
    }

    /// Fetches and appends the next page using the stored continuation token.
    /// Preserves `continuation` on error and records `paginationError` for inline retry.
    func loadMore(fetchPage: @escaping @MainActor (_ continuation: String) async throws -> YouTubeFeed) async {
        guard self.loadingState == .loaded, let continuation = self.continuation else { return }

        self.loadingState = .loadingMore
        self.paginationError = nil
        do {
            let feed = try await fetchPage(continuation)
            let existing = Set(self.videos.map(\.videoId))
            self.videos.append(contentsOf: feed.videos.filter { !existing.contains($0.videoId) })
            self.continuation = feed.continuation
            self.paginationTrigger += 1
            self.loadingState = .loaded
        } catch {
            if error is CancellationError {
                self.loadingState = .loaded
                return
            }
            self.logger.error("Failed to load more \(self.logContext): \(error.localizedDescription)")
            self.paginationError = LoadingError(from: error)
            self.loadingState = .loaded
        }
    }
}
