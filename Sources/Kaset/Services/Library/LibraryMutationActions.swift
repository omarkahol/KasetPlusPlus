// swiftlint:disable file_length

import Foundation

// MARK: - LibraryMutationService

/// Orchestrates Library mutations that need optimistic UI updates, cache invalidation,
/// and eventual-consistency reconciliation after YouTube Music accepts a change.
@MainActor
// swiftlint:disable:next type_body_length
final class LibraryMutationService {
    static let shared = LibraryMutationService()

    init() {}
    private struct PlaylistDeletionKey: Hashable {
        let playlistId: String
        let owner: MusicAccountMutationOwner?
    }

    private struct PendingPlaylistDeletion {
        let id: UUID
        let task: Task<Void, Error>
    }

    private struct PendingArtistReconciliation {
        let task: Task<Void, Never>
    }

    private enum TrackedMutationResult<Value> {
        case pending
        case value(Value)
    }

    /// Tracks per-entity serialized mutations scoped to an optional `LibraryViewModel` owner.
    @MainActor
    private final class ScopedMutationTracker {
        enum Owner: Hashable {
            case viewModel(ObjectIdentifier)
            case unscoped

            init(libraryViewModel: LibraryViewModel?) {
                if let libraryViewModel {
                    self = .viewModel(ObjectIdentifier(libraryViewModel))
                } else {
                    self = .unscoped
                }
            }
        }

        struct Context {
            let owner: Owner
            let generation: UInt64
        }

        private struct PendingMutation {
            let owner: Owner
            let task: Task<Void, Error>
        }

        private var pending: [UUID: PendingMutation] = [:]
        private var latestIDs: [String: UUID] = [:]
        private var generations: [Owner: UInt64] = [:]

        var pendingTasks: [Task<Void, Error>] {
            self.pending.values.map(\.task)
        }

        func cancelPending(for libraryViewModel: LibraryViewModel?) {
            let owner = Owner(libraryViewModel: libraryViewModel)
            self.generations[owner, default: 0] &+= 1
            let matchingIDs = self.pending.compactMap { id, mutation in
                mutation.owner == owner ? id : nil
            }
            let tasks = matchingIDs.compactMap { self.pending[$0]?.task }
            for task in tasks {
                task.cancel()
            }
        }

        func cancelAll() {
            let owners = Set(self.generations.keys)
                .union(self.pending.values.map(\.owner))
                .union([.unscoped])
            for owner in owners {
                self.generations[owner, default: 0] &+= 1
            }

            let tasks = self.pending.values.map(\.task)
            self.pending.removeAll()
            self.latestIDs.removeAll()
            for task in tasks {
                task.cancel()
            }
        }

        func checkIsCurrent(_ context: Context) throws {
            try self.checkIsCurrent(context.generation, owner: context.owner)
        }

        func checkIsCurrent(_ generation: UInt64, owner: Owner) throws {
            try Task.checkCancellation()
            guard generation == self.generations[owner, default: 0] else {
                throw CancellationError()
            }
        }

        func isCurrent(_ context: Context) -> Bool {
            !Task.isCancelled
                && context.generation == self.generations[context.owner, default: 0]
        }

        func enqueue(
            identity: String,
            libraryViewModel: LibraryViewModel?,
            checkAccountBoundary: @MainActor @escaping () throws -> Void,
            operation: @MainActor @escaping (Context) async throws -> Void
        ) async throws {
            let owner = Owner(libraryViewModel: libraryViewModel)
            try checkAccountBoundary()
            let previousTask = self.latestIDs[identity]
                .flatMap { self.pending[$0]?.task }
            let operationID = UUID()
            let generation = self.generations[owner, default: 0]
            let task = Task { @MainActor in
                if let previousTask {
                    _ = try? await previousTask.value
                }
                try checkAccountBoundary()
                try self.checkIsCurrent(generation, owner: owner)
                try await operation(Context(owner: owner, generation: generation))
            }

            self.pending[operationID] = PendingMutation(owner: owner, task: task)
            self.latestIDs[identity] = operationID
            defer {
                self.pending.removeValue(forKey: operationID)
                if self.latestIDs[identity] == operationID {
                    self.latestIDs.removeValue(forKey: identity)
                }
            }

            try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
        }
    }

    private struct AlbumMutationRequest {
        let album: Album
        let targetPlaylistId: String
        let client: any YTMusicClientProtocol
        let libraryViewModel: LibraryViewModel?
        let reconciliationDelay: Duration
        let onMutationApplied: @MainActor () -> Void
    }

    var artistReconciliationRetryDelays: [Duration] = [.seconds(2), .seconds(3)]

    private var artistReconciliationTasks: [String: PendingArtistReconciliation] = [:]
    private var latestArtistReconciliationIDs: [String: String] = [:]
    private var pendingPlaylistDeletions: [PlaylistDeletionKey: PendingPlaylistDeletion] = [:]
    private let playlistMutationTracker = ScopedMutationTracker()
    private let albumMutationTracker = ScopedMutationTracker()
    private var accountBoundaryGeneration: UInt64 = 0
    private var accountBoundaryDepth: Int = 0
    private var pendingAccountBoundaryMutations: [UUID: Task<Void, Error>] = [:]
    private var accountBoundaryDrainTask: Task<Void, Never>?

    func beginAccountBoundary() {
        self.accountBoundaryDepth += 1
        let throwingTasks = self.playlistMutationTracker.pendingTasks
            + self.albumMutationTracker.pendingTasks
            + self.pendingPlaylistDeletions.values.map(\.task)
            + Array(self.pendingAccountBoundaryMutations.values)
        let nonthrowingTasks = self.artistReconciliationTasks.values.map(\.task)
        self.cancelAllPendingLibraryMutations()
        guard self.accountBoundaryDrainTask == nil, !throwingTasks.isEmpty || !nonthrowingTasks.isEmpty else { return }
        let drainTask = Task { @MainActor in
            for task in throwingTasks {
                _ = try? await task.value
            }
            for task in nonthrowingTasks {
                await task.value
            }
        }
        self.accountBoundaryDrainTask = drainTask
        Task { @MainActor in
            await drainTask.value
            if self.accountBoundaryDrainTask == drainTask {
                self.accountBoundaryDrainTask = nil
            }
        }
    }

    func endAccountBoundary() {
        precondition(self.accountBoundaryDepth > 0, "Unbalanced Library account boundary")
        self.accountBoundaryDepth -= 1
    }

    func awaitAccountBoundaryDrain() async {
        while let drainTask = self.accountBoundaryDrainTask {
            await drainTask.value
            if self.accountBoundaryDrainTask == drainTask {
                self.accountBoundaryDrainTask = nil
            }
        }
    }

    func cancelPendingLibraryMutations(for libraryViewModel: LibraryViewModel?) {
        self.cancelPendingPlaylistMutations(for: libraryViewModel)
        self.cancelPendingAlbumMutations(for: libraryViewModel)
    }

    func cancelAllPendingLibraryMutations() {
        self.accountBoundaryGeneration &+= 1
        self.cancelAllPendingPlaylistMutations()
        self.cancelAllPendingAlbumMutations()
        self.cancelAllPendingPlaylistDeletions()
        self.cancelAllArtistReconciliationTasks()
        self.cancelAllPendingAccountBoundaryMutations()
    }

    func cancelPendingPlaylistMutations(for libraryViewModel: LibraryViewModel?) {
        self.playlistMutationTracker.cancelPending(for: libraryViewModel)
    }

    func cancelAllPendingPlaylistMutations() {
        self.playlistMutationTracker.cancelAll()
    }

    private func cancelAllPendingPlaylistDeletions() {
        let tasks = self.pendingPlaylistDeletions.values.map(\.task)
        self.pendingPlaylistDeletions.removeAll()
        for task in tasks {
            task.cancel()
        }
    }

    private func cancelAllArtistReconciliationTasks() {
        let tasks = self.artistReconciliationTasks.values.map(\.task)
        self.artistReconciliationTasks.removeAll()
        self.latestArtistReconciliationIDs.removeAll()
        for task in tasks {
            task.cancel()
        }
    }

    private func cancelAllPendingAccountBoundaryMutations() {
        let tasks = self.pendingAccountBoundaryMutations.values
        self.pendingAccountBoundaryMutations.removeAll()
        for task in tasks {
            task.cancel()
        }
    }

    private func checkAccountBoundary(_ generation: UInt64) throws {
        try Task.checkCancellation()
        guard self.accountBoundaryDepth == 0,
              self.accountBoundaryDrainTask == nil,
              generation == self.accountBoundaryGeneration
        else { throw CancellationError() }
    }

    private func isAccountBoundaryCurrent(_ generation: UInt64) -> Bool {
        !Task.isCancelled
            && self.accountBoundaryDepth == 0
            && self.accountBoundaryDrainTask == nil
            && generation == self.accountBoundaryGeneration
    }

    private func runTrackedAccountBoundaryMutation(
        _ operation: @MainActor @escaping () async throws -> Void
    ) async throws {
        let boundaryGeneration = self.accountBoundaryGeneration
        try self.checkAccountBoundary(boundaryGeneration)
        let operationID = UUID()
        let task = Task { @MainActor in
            try self.checkAccountBoundary(boundaryGeneration)
            try await operation()
        }
        self.pendingAccountBoundaryMutations[operationID] = task
        defer { self.pendingAccountBoundaryMutations.removeValue(forKey: operationID) }

        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func withAccountBoundaryTracking<Value>(
        _ operation: @MainActor @escaping () async throws -> Value
    ) async throws -> Value {
        let boundaryGeneration = self.accountBoundaryGeneration
        var result: TrackedMutationResult<Value> = .pending
        try await self.runTrackedAccountBoundaryMutation {
            do {
                let value = try await operation()
                try self.checkAccountBoundary(boundaryGeneration)
                result = .value(value)
            } catch {
                guard self.isAccountBoundaryCurrent(boundaryGeneration) else {
                    throw CancellationError()
                }
                throw error
            }
        }
        guard case let .value(value) = result else { throw CancellationError() }
        return value
    }

    func cancelPendingAlbumMutations(for libraryViewModel: LibraryViewModel?) {
        self.albumMutationTracker.cancelPending(for: libraryViewModel)
    }

    func cancelAllPendingAlbumMutations() {
        self.albumMutationTracker.cancelAll()
    }

    /// Adds a song to a playlist.
    func addSongToPlaylist(
        _ song: Song,
        playlist: AddToPlaylistOption,
        client: any YTMusicClientProtocol
    ) async {
        let boundaryGeneration = self.accountBoundaryGeneration
        do {
            try await self.runTrackedAccountBoundaryMutation {
                try self.checkAccountBoundary(boundaryGeneration)
                try await client.addSongToPlaylist(
                    videoId: song.videoId,
                    playlistId: playlist.playlistId,
                    allowDuplicate: false
                )
                try self.checkAccountBoundary(boundaryGeneration)
                self.invalidateResponseCaches()
                DiagnosticsLogger.api.info("Added song '\(song.title)' to playlist '\(playlist.title)'")
            }
        } catch is CancellationError {
            return
        } catch {
            guard self.isAccountBoundaryCurrent(boundaryGeneration) else { return }
            DiagnosticsLogger.api.error("Failed to add song to playlist: \(error.localizedDescription)")
        }
    }

    /// Removes a song from the playlist currently loaded in `viewModel`. The row is removed
    /// optimistically and restored if the server mutation fails.
    func removeSongFromPlaylist(
        _ song: Song,
        from viewModel: PlaylistDetailViewModel,
        client: any YTMusicClientProtocol
    ) async {
        guard let setVideoId = song.playlistSetVideoId else {
            DiagnosticsLogger.api.error("Cannot remove '\(song.title)' from playlist: missing setVideoId")
            HapticService.error()
            return
        }

        let boundaryGeneration = self.accountBoundaryGeneration
        do {
            try await self.runTrackedAccountBoundaryMutation {
                try self.checkAccountBoundary(boundaryGeneration)
                guard let removal = viewModel.beginOptimisticTrackRemoval(setVideoId: setVideoId) else { return }

                var didMutateRemotely = false
                do {
                    try await client.removeSongFromPlaylist(
                        videoId: song.videoId,
                        setVideoId: setVideoId,
                        playlistId: viewModel.playlistID
                    )
                    didMutateRemotely = true
                    viewModel.confirmTrackRemoval(removal)
                    try self.checkAccountBoundary(boundaryGeneration)
                    self.invalidateResponseCaches()
                    HapticService.success()
                    DiagnosticsLogger.api.info("Removed song '\(song.title)' from playlist")
                } catch is CancellationError {
                    if !didMutateRemotely {
                        await viewModel.rollbackTrackRemoval(removal)
                    }
                    throw CancellationError()
                } catch {
                    guard self.isAccountBoundaryCurrent(boundaryGeneration) else {
                        if !didMutateRemotely {
                            await viewModel.rollbackTrackRemoval(removal)
                        }
                        throw CancellationError()
                    }
                    await viewModel.rollbackTrackRemoval(removal)
                    HapticService.error()
                    DiagnosticsLogger.api.error("Failed to remove song from playlist: \(error.localizedDescription)")
                }
            }
        } catch is CancellationError {
            return
        } catch {
            DiagnosticsLogger.api.error("Failed to remove song from playlist: \(error.localizedDescription)")
        }
    }

    /// Adds a playlist to the library.
    func addPlaylistToLibrary(
        _ playlist: Playlist,
        client: any YTMusicClientProtocol,
        libraryViewModel: LibraryViewModel?,
        reconciliationDelay: Duration = .milliseconds(500),
        onMutationApplied: @MainActor @escaping () -> Void = {}
    ) async throws {
        try await self.enqueuePlaylistMutation(
            playlistId: playlist.id,
            libraryViewModel: libraryViewModel
        ) { context in
            do {
                try self.playlistMutationTracker.checkIsCurrent(context)
                try await client.subscribeToPlaylist(playlistId: playlist.id)
                try self.playlistMutationTracker.checkIsCurrent(context)
                self.invalidateResponseCaches()
                LibraryMutationBroadcaster.shared.playlistAdded(playlist)
                onMutationApplied()

                // Library browse responses can lag briefly behind a successful add.
                try await Task.sleep(for: reconciliationDelay)
                try self.playlistMutationTracker.checkIsCurrent(context)
                let reconciled = await LibraryMutationBroadcaster.shared.reconcileAddedPlaylist(
                    playlist,
                    whileValid: { self.playlistMutationTracker.isCurrent(context) }
                )
                guard reconciled else { throw CancellationError() }
                self.invalidateResponseCaches()
                DiagnosticsLogger.api.info("Added playlist to library: \(playlist.title)")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard self.playlistMutationTracker.isCurrent(context) else { throw CancellationError() }
                DiagnosticsLogger.api.error("Failed to add playlist to library: \(error.localizedDescription)")
                throw error
            }
        }
    }

    /// Removes a playlist from the library.
    func removePlaylistFromLibrary(
        _ playlist: Playlist,
        client: any YTMusicClientProtocol,
        libraryViewModel: LibraryViewModel?,
        reconciliationDelay: Duration = .milliseconds(500),
        onMutationApplied: @MainActor @escaping () -> Void = {}
    ) async throws {
        try await self.enqueuePlaylistMutation(
            playlistId: playlist.id,
            libraryViewModel: libraryViewModel
        ) { context in
            do {
                try self.playlistMutationTracker.checkIsCurrent(context)
                try await client.unsubscribeFromPlaylist(playlistId: playlist.id)
                try self.playlistMutationTracker.checkIsCurrent(context)
                self.invalidateResponseCaches()
                libraryViewModel?.markNeedsReloadOnActivation()
                LibraryMutationBroadcaster.shared.playlistRemoved(playlistId: playlist.id)
                onMutationApplied()

                // Library browse responses can lag briefly behind a successful removal.
                try await Task.sleep(for: reconciliationDelay)
                try self.playlistMutationTracker.checkIsCurrent(context)
                let reconciled = await LibraryMutationBroadcaster.shared.reconcileRemovedPlaylist(
                    playlistId: playlist.id,
                    whileValid: { self.playlistMutationTracker.isCurrent(context) }
                )
                guard reconciled else { throw CancellationError() }
                self.invalidateResponseCaches()
                DiagnosticsLogger.api.info("Removed playlist from library: \(playlist.title)")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard self.playlistMutationTracker.isCurrent(context) else { throw CancellationError() }
                DiagnosticsLogger.api.error("Failed to remove playlist from library: \(error.localizedDescription)")
                throw error
            }
        }
    }

    private func enqueuePlaylistMutation(
        playlistId: String,
        libraryViewModel: LibraryViewModel?,
        operation: @MainActor @escaping (ScopedMutationTracker.Context) async throws -> Void
    ) async throws {
        let boundaryGeneration = self.accountBoundaryGeneration
        try await self.playlistMutationTracker.enqueue(
            identity: LibraryContentIdentity.playlistKey(for: playlistId),
            libraryViewModel: libraryViewModel,
            checkAccountBoundary: { try self.checkAccountBoundary(boundaryGeneration) },
            operation: operation
        )
    }

    /// Adds an album to the library using its OLAK playlist target.
    func addAlbumToLibrary(
        _ album: Album,
        targetPlaylistId: String,
        client: any YTMusicClientProtocol,
        libraryViewModel: LibraryViewModel?,
        reconciliationDelay: Duration = .milliseconds(500),
        onMutationApplied: @MainActor @escaping () -> Void = {}
    ) async throws {
        let request = AlbumMutationRequest(
            album: album,
            targetPlaylistId: targetPlaylistId,
            client: client,
            libraryViewModel: libraryViewModel,
            reconciliationDelay: reconciliationDelay,
            onMutationApplied: onMutationApplied
        )
        try await self.enqueueAlbumMutation(
            albumId: album.id,
            targetPlaylistId: targetPlaylistId,
            libraryViewModel: libraryViewModel
        ) { context in
            try await self.performAddAlbumToLibrary(request, context: context)
        }
    }

    private func performAddAlbumToLibrary(
        _ request: AlbumMutationRequest,
        context: ScopedMutationTracker.Context
    ) async throws {
        do {
            try self.albumMutationTracker.checkIsCurrent(context)
            try await request.client.subscribeToPlaylist(playlistId: request.targetPlaylistId)
            try self.albumMutationTracker.checkIsCurrent(context)
            let libraryAlbum = Album(
                id: request.album.id,
                title: request.album.title,
                artists: request.album.artists,
                thumbnailURL: request.album.thumbnailURL,
                year: request.album.year,
                trackCount: request.album.trackCount,
                libraryTargetId: request.targetPlaylistId
            )
            self.invalidateResponseCaches()
            request.libraryViewModel?.markNeedsReloadOnActivation()
            LibraryMutationBroadcaster.shared.albumAdded(libraryAlbum)
            request.onMutationApplied()

            try await Task.sleep(for: request.reconciliationDelay)
            try self.albumMutationTracker.checkIsCurrent(context)
            let reconciled = await LibraryMutationBroadcaster.shared.reconcileAddedAlbum(
                libraryAlbum,
                whileValid: { self.albumMutationTracker.isCurrent(context) }
            )
            guard reconciled else { throw CancellationError() }
            self.invalidateResponseCaches()
            DiagnosticsLogger.api.info("Added album to library: \(request.album.title)")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard self.albumMutationTracker.isCurrent(context) else { throw CancellationError() }
            DiagnosticsLogger.api.error("Failed to add album to library: \(error.localizedDescription)")
            throw error
        }
    }

    /// Removes an album from the library using its OLAK playlist target.
    func removeAlbumFromLibrary(
        _ album: Album,
        targetPlaylistId: String,
        client: any YTMusicClientProtocol,
        libraryViewModel: LibraryViewModel?,
        reconciliationDelay: Duration = .milliseconds(500),
        onMutationApplied: @MainActor @escaping () -> Void = {}
    ) async throws {
        let request = AlbumMutationRequest(
            album: album,
            targetPlaylistId: targetPlaylistId,
            client: client,
            libraryViewModel: libraryViewModel,
            reconciliationDelay: reconciliationDelay,
            onMutationApplied: onMutationApplied
        )
        try await self.enqueueAlbumMutation(
            albumId: album.id,
            targetPlaylistId: targetPlaylistId,
            libraryViewModel: libraryViewModel
        ) { context in
            try await self.performRemoveAlbumFromLibrary(request, context: context)
        }
    }

    private func performRemoveAlbumFromLibrary(
        _ request: AlbumMutationRequest,
        context: ScopedMutationTracker.Context
    ) async throws {
        do {
            try self.albumMutationTracker.checkIsCurrent(context)
            try await request.client.unsubscribeFromPlaylist(playlistId: request.targetPlaylistId)
            try self.albumMutationTracker.checkIsCurrent(context)
            self.invalidateResponseCaches()
            request.libraryViewModel?.markNeedsReloadOnActivation()
            LibraryMutationBroadcaster.shared.albumRemoved(
                albumId: request.album.id,
                targetPlaylistId: request.targetPlaylistId
            )
            request.onMutationApplied()

            try await Task.sleep(for: request.reconciliationDelay)
            try self.albumMutationTracker.checkIsCurrent(context)
            let reconciled = await LibraryMutationBroadcaster.shared.reconcileRemovedAlbum(
                albumId: request.album.id,
                targetPlaylistId: request.targetPlaylistId,
                whileValid: { self.albumMutationTracker.isCurrent(context) }
            )
            guard reconciled else { throw CancellationError() }
            self.invalidateResponseCaches()
            DiagnosticsLogger.api.info("Removed album from library: \(request.album.title)")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard self.albumMutationTracker.isCurrent(context) else { throw CancellationError() }
            DiagnosticsLogger.api.error("Failed to remove album from library: \(error.localizedDescription)")
            throw error
        }
    }

    private func enqueueAlbumMutation(
        albumId: String,
        targetPlaylistId: String,
        libraryViewModel: LibraryViewModel?,
        operation: @MainActor @escaping (ScopedMutationTracker.Context) async throws -> Void
    ) async throws {
        let identity = LibraryContentIdentity.albumKey(
            albumId: albumId,
            targetPlaylistId: targetPlaylistId
        )
        let boundaryGeneration = self.accountBoundaryGeneration
        try await self.albumMutationTracker.enqueue(
            identity: identity,
            libraryViewModel: libraryViewModel,
            checkAccountBoundary: { try self.checkAccountBoundary(boundaryGeneration) },
            operation: operation
        )
    }

    /// Permanently deletes a playlist owned by the user.
    func deletePlaylist(
        _ playlist: Playlist,
        client: any YTMusicClientProtocol,
        libraryViewModel: LibraryViewModel?,
        owner: MusicAccountMutationOwner? = nil,
        whileValid isCurrent: @escaping () -> Bool = { true }
    ) async throws {
        guard isCurrent() else { throw CancellationError() }
        let boundaryGeneration = self.accountBoundaryGeneration
        try self.checkAccountBoundary(boundaryGeneration)
        let key = PlaylistDeletionKey(
            playlistId: LibraryContentIdentity.playlistKey(for: playlist.id),
            owner: owner
        )
        if let pendingDeletion = self.pendingPlaylistDeletions[key] {
            try await pendingDeletion.task.value
            return
        }

        let operationID = UUID()
        let pinnedItemsManager = SidebarPinnedItemsManager.shared
        let removedPins = pinnedItemsManager.stagePlaylistPinRemoval(matching: playlist.id)
        let removalReceipt = LibraryMutationBroadcaster.shared.playlistRemoved(
            playlistId: playlist.id
        )
        let task = Task { @MainActor in
            var didDeleteRemotely = false
            do {
                try self.checkAccountBoundary(boundaryGeneration)
                guard isCurrent() else { throw CancellationError() }
                try await client.deletePlaylist(playlistId: playlist.id)
                didDeleteRemotely = true
                pinnedItemsManager.commitPlaylistPinRemoval(removedPins)
                try self.checkAccountBoundary(boundaryGeneration)
                guard isCurrent() else { throw CancellationError() }
                self.invalidateResponseCaches()
                libraryViewModel?.markNeedsReloadOnActivation()
                DiagnosticsLogger.api.info("Deleted playlist: \(playlist.title)")

                // Library browse responses can lag briefly behind a successful deletion.
                try await Task.sleep(for: .milliseconds(500))
                try self.checkAccountBoundary(boundaryGeneration)
                guard isCurrent() else { throw CancellationError() }
                let reconciled = await LibraryMutationBroadcaster.shared.reconcileRemovedPlaylist(
                    playlistId: playlist.id,
                    whileValid: { self.isAccountBoundaryCurrent(boundaryGeneration) && isCurrent() }
                )
                guard reconciled else { throw CancellationError() }
                self.invalidateResponseCaches()
            } catch is CancellationError {
                if !didDeleteRemotely {
                    pinnedItemsManager.restore(removedPins)
                    LibraryMutationBroadcaster.shared.rollbackPlaylistRemoval(
                        playlist,
                        receipt: removalReceipt
                    )
                }
                throw CancellationError()
            } catch {
                guard self.isAccountBoundaryCurrent(boundaryGeneration), isCurrent() else {
                    if !didDeleteRemotely {
                        pinnedItemsManager.restore(removedPins)
                        LibraryMutationBroadcaster.shared.rollbackPlaylistRemoval(
                            playlist,
                            receipt: removalReceipt
                        )
                    }
                    throw CancellationError()
                }
                guard isCurrent() else {
                    if !didDeleteRemotely {
                        pinnedItemsManager.restore(removedPins)
                    }
                    throw CancellationError()
                }
                pinnedItemsManager.restore(removedPins)
                LibraryMutationBroadcaster.shared.rollbackPlaylistRemoval(
                    playlist,
                    receipt: removalReceipt
                )
                DiagnosticsLogger.api.error("Failed to delete playlist: \(error.localizedDescription)")
                throw error
            }
        }
        self.pendingPlaylistDeletions[key] = PendingPlaylistDeletion(
            id: operationID,
            task: task
        )
        defer {
            if self.pendingPlaylistDeletions[key]?.id == operationID {
                self.pendingPlaylistDeletions.removeValue(forKey: key)
            }
        }
        try await task.value
    }

    /// Subscribes to a podcast show (adds to library).
    func subscribeToPodcast(
        _ show: PodcastShow,
        client: any YTMusicClientProtocol,
        libraryViewModel: LibraryViewModel?
    ) async throws {
        let boundaryGeneration = self.accountBoundaryGeneration
        try await self.runTrackedAccountBoundaryMutation {
            do {
                try self.checkAccountBoundary(boundaryGeneration)
                try await client.subscribeToPodcast(showId: show.id)
                try self.checkAccountBoundary(boundaryGeneration)
                self.invalidateResponseCaches()
                libraryViewModel?.markNeedsReloadOnActivation()
                if let libraryViewModel {
                    libraryViewModel.addToLibrary(podcast: show)

                    // Library browse responses can lag briefly behind a successful subscribe.
                    try await Task.sleep(for: .milliseconds(500))
                    try self.checkAccountBoundary(boundaryGeneration)
                    await libraryViewModel.refresh()
                    try self.checkAccountBoundary(boundaryGeneration)
                    self.invalidateResponseCaches()

                    if !libraryViewModel.isInLibrary(podcastId: show.id) {
                        libraryViewModel.addToLibrary(podcast: show)
                        self.invalidateResponseCaches()
                    }
                }
                DiagnosticsLogger.api.info("Subscribed to podcast: \(show.title)")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard self.isAccountBoundaryCurrent(boundaryGeneration) else { throw CancellationError() }
                throw error
            }
        }
    }

    /// Unsubscribes from a podcast show (removes from library).
    func unsubscribeFromPodcast(
        _ show: PodcastShow,
        client: any YTMusicClientProtocol,
        libraryViewModel: LibraryViewModel?
    ) async throws {
        DiagnosticsLogger.api.debug("Attempting to unsubscribe from podcast: \(show.id), libraryViewModel is \(libraryViewModel == nil ? "nil" : "present")")
        let boundaryGeneration = self.accountBoundaryGeneration
        try await self.runTrackedAccountBoundaryMutation {
            do {
                try self.checkAccountBoundary(boundaryGeneration)
                try await client.unsubscribeFromPodcast(showId: show.id)
                try self.checkAccountBoundary(boundaryGeneration)
                self.invalidateResponseCaches()
                libraryViewModel?.markNeedsReloadOnActivation()
                if let libraryViewModel {
                    libraryViewModel.removeFromLibrary(podcastId: show.id)

                    // Library browse responses can lag briefly behind a successful removal.
                    try await Task.sleep(for: .milliseconds(500))
                    try self.checkAccountBoundary(boundaryGeneration)
                    await libraryViewModel.refresh()
                    try self.checkAccountBoundary(boundaryGeneration)
                    self.invalidateResponseCaches()

                    if libraryViewModel.isInLibrary(podcastId: show.id) {
                        libraryViewModel.removeFromLibrary(podcastId: show.id)
                        self.invalidateResponseCaches()
                    }
                }
                DiagnosticsLogger.api.info("Unsubscribed from podcast: \(show.title)")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard self.isAccountBoundaryCurrent(boundaryGeneration) else { throw CancellationError() }
                throw error
            }
        }
    }

    /// Subscribes to an artist (adds to library).
    func subscribeToArtist(
        _ artist: Artist,
        channelId: String,
        client: any YTMusicClientProtocol,
        libraryViewModel: LibraryViewModel?
    ) async throws {
        let boundaryGeneration = self.accountBoundaryGeneration
        let accountScopeGeneration = libraryViewModel?.currentAccountScopeGeneration
        try await self.runTrackedAccountBoundaryMutation {
            try self.checkAccountBoundary(boundaryGeneration)
            if let libraryViewModel {
                self.addArtistToLibrary(artist, channelId: channelId, libraryViewModel: libraryViewModel)
                libraryViewModel.markNeedsReloadOnActivation()
            }

            var didMutateRemotely = false
            do {
                try await client.subscribeToArtist(channelId: channelId)
                didMutateRemotely = true
                try self.checkAccountBoundary(boundaryGeneration)
                self.invalidateResponseCaches()
                if let libraryViewModel {
                    self.scheduleArtistReconciliation(
                        artist,
                        channelId: channelId,
                        expectedInLibrary: true,
                        libraryViewModel: libraryViewModel,
                        boundaryGeneration: boundaryGeneration
                    )
                }
                DiagnosticsLogger.api.info("Subscribed to artist: \(artist.name)")
            } catch is CancellationError {
                if !didMutateRemotely,
                   let libraryViewModel,
                   libraryViewModel.currentAccountScopeGeneration == accountScopeGeneration
                {
                    self.removeArtistFromLibrary(artist, channelId: channelId, libraryViewModel: libraryViewModel)
                    libraryViewModel.markNeedsReloadOnActivation()
                }
                throw CancellationError()
            } catch {
                guard self.isAccountBoundaryCurrent(boundaryGeneration) else {
                    if !didMutateRemotely,
                       let libraryViewModel,
                       libraryViewModel.currentAccountScopeGeneration == accountScopeGeneration
                    {
                        self.removeArtistFromLibrary(artist, channelId: channelId, libraryViewModel: libraryViewModel)
                        libraryViewModel.markNeedsReloadOnActivation()
                    }
                    throw CancellationError()
                }
                if let libraryViewModel {
                    self.removeArtistFromLibrary(artist, channelId: channelId, libraryViewModel: libraryViewModel)
                    libraryViewModel.markNeedsReloadOnActivation()
                }
                DiagnosticsLogger.api.error("Failed to subscribe to artist: \(error.localizedDescription)")
                throw error
            }
        }
    }

    /// Unsubscribes from an artist (removes from library).
    func unsubscribeFromArtist(
        _ artist: Artist,
        channelId: String,
        client: any YTMusicClientProtocol,
        libraryViewModel: LibraryViewModel?
    ) async throws {
        let boundaryGeneration = self.accountBoundaryGeneration
        let accountScopeGeneration = libraryViewModel?.currentAccountScopeGeneration
        try await self.runTrackedAccountBoundaryMutation {
            try self.checkAccountBoundary(boundaryGeneration)
            if let libraryViewModel {
                self.removeArtistFromLibrary(artist, channelId: channelId, libraryViewModel: libraryViewModel)
                libraryViewModel.markNeedsReloadOnActivation()
            }

            var didMutateRemotely = false
            do {
                try await client.unsubscribeFromArtist(channelId: channelId)
                didMutateRemotely = true
                try self.checkAccountBoundary(boundaryGeneration)
                self.invalidateResponseCaches()
                if let libraryViewModel {
                    self.scheduleArtistReconciliation(
                        artist,
                        channelId: channelId,
                        expectedInLibrary: false,
                        libraryViewModel: libraryViewModel,
                        boundaryGeneration: boundaryGeneration
                    )
                }
                DiagnosticsLogger.api.info("Unsubscribed from artist: \(artist.name)")
            } catch is CancellationError {
                if !didMutateRemotely,
                   let libraryViewModel,
                   libraryViewModel.currentAccountScopeGeneration == accountScopeGeneration
                {
                    self.addArtistToLibrary(artist, channelId: channelId, libraryViewModel: libraryViewModel)
                    libraryViewModel.markNeedsReloadOnActivation()
                }
                throw CancellationError()
            } catch {
                guard self.isAccountBoundaryCurrent(boundaryGeneration) else {
                    if !didMutateRemotely,
                       let libraryViewModel,
                       libraryViewModel.currentAccountScopeGeneration == accountScopeGeneration
                    {
                        self.addArtistToLibrary(artist, channelId: channelId, libraryViewModel: libraryViewModel)
                        libraryViewModel.markNeedsReloadOnActivation()
                    }
                    throw CancellationError()
                }
                if let libraryViewModel {
                    self.addArtistToLibrary(artist, channelId: channelId, libraryViewModel: libraryViewModel)
                    libraryViewModel.markNeedsReloadOnActivation()
                }
                DiagnosticsLogger.api.error("Failed to unsubscribe from artist: \(error.localizedDescription)")
                throw error
            }
        }
    }

    func invalidateResponseCaches() {
        // Library mutations can leave stale data in both the app-level cache and URL loading cache.
        APICache.shared.invalidateMutationCaches()
        URLCache.shared.removeAllCachedResponses()
    }

    private func scheduleArtistReconciliation(
        _ artist: Artist,
        channelId: String,
        expectedInLibrary: Bool,
        libraryViewModel: LibraryViewModel,
        boundaryGeneration: UInt64
    ) {
        let normalizedArtistId = Artist.publicChannelId(for: channelId) ?? channelId
        if let previousID = self.latestArtistReconciliationIDs[normalizedArtistId] {
            self.artistReconciliationTasks[previousID]?.task.cancel()
        }
        let operationID = UUID().uuidString
        let task = Task { @MainActor in
            defer {
                self.artistReconciliationTasks.removeValue(forKey: operationID)
                if self.latestArtistReconciliationIDs[normalizedArtistId] == operationID {
                    self.latestArtistReconciliationIDs.removeValue(forKey: normalizedArtistId)
                }
            }

            for delay in self.artistReconciliationRetryDelays {
                guard self.isAccountBoundaryCurrent(boundaryGeneration) else { return }
                do {
                    try await Task.sleep(for: delay)
                } catch {
                    return
                }

                guard self.isAccountBoundaryCurrent(boundaryGeneration) else { return }

                self.invalidateResponseCaches()
                await libraryViewModel.refresh()
                guard self.isAccountBoundaryCurrent(boundaryGeneration) else { return }
                self.invalidateResponseCaches()

                let needsReconciliation = libraryViewModel.needsArtistLibraryReconciliation(
                    artistIds: self.artistLibraryAliases(for: artist, channelId: channelId),
                    expectedInLibrary: expectedInLibrary
                )
                let isInLibrary = self.isArtistInLibrary(
                    artist,
                    channelId: channelId,
                    libraryViewModel: libraryViewModel
                )
                if !needsReconciliation, isInLibrary == expectedInLibrary {
                    DiagnosticsLogger.api.debug(
                        "Artist library reconciliation converged with backend state for \(artist.name, privacy: .public)"
                    )
                    return
                }

                DiagnosticsLogger.api.debug(
                    "Artist library reconciliation is still waiting on backend propagation for \(artist.name, privacy: .public)"
                )
                if isInLibrary != expectedInLibrary {
                    DiagnosticsLogger.api.debug(
                        "Artist library reconciliation is reapplying optimistic state for \(artist.name, privacy: .public)"
                    )
                }

                if expectedInLibrary {
                    self.addArtistToLibrary(artist, channelId: channelId, libraryViewModel: libraryViewModel)
                } else {
                    self.removeArtistFromLibrary(artist, channelId: channelId, libraryViewModel: libraryViewModel)
                }
                libraryViewModel.markNeedsReloadOnActivation()
            }
        }
        self.artistReconciliationTasks[operationID] = PendingArtistReconciliation(task: task)
        self.latestArtistReconciliationIDs[normalizedArtistId] = operationID
    }

    private func addArtistToLibrary(
        _ artist: Artist,
        channelId: String,
        libraryViewModel: LibraryViewModel
    ) {
        let libraryArtistId = self.preferredLibraryArtistId(for: artist, channelId: channelId)
        libraryViewModel.addToLibrary(artist: artist, libraryArtistId: libraryArtistId)
        for artistId in self.artistLibraryAliases(for: artist, channelId: channelId) {
            libraryViewModel.addToLibrarySet(artistId: artistId)
        }
    }

    private func removeArtistFromLibrary(
        _ artist: Artist,
        channelId: String,
        libraryViewModel: LibraryViewModel
    ) {
        for artistId in self.artistLibraryAliases(for: artist, channelId: channelId) {
            libraryViewModel.removeFromLibrary(artistId: artistId)
        }
    }

    private func isArtistInLibrary(
        _ artist: Artist,
        channelId: String,
        libraryViewModel: LibraryViewModel
    ) -> Bool {
        self.artistLibraryAliases(for: artist, channelId: channelId)
            .contains(where: { libraryViewModel.isInLibrary(artistId: $0) })
    }

    private func artistLibraryAliases(for artist: Artist, channelId: String) -> [String] {
        var ids = Set([channelId, artist.id])
        if let publicChannelId = artist.publicChannelId {
            ids.insert(publicChannelId)
        }
        return Array(ids)
    }

    private func preferredLibraryArtistId(for artist: Artist, channelId: String) -> String {
        if artist.hasNavigableId {
            return artist.id
        }

        return channelId
    }
}

// MARK: - LibraryMutationActions

/// Static facade forwarding to `LibraryMutationService.shared` for callers
/// that have not yet migrated to dependency injection.
@MainActor
enum LibraryMutationActions {
    static var artistReconciliationRetryDelays: [Duration] {
        get { LibraryMutationService.shared.artistReconciliationRetryDelays }
        set { LibraryMutationService.shared.artistReconciliationRetryDelays = newValue }
    }

    static func beginAccountBoundary() {
        LibraryMutationService.shared.beginAccountBoundary()
    }

    static func endAccountBoundary() {
        LibraryMutationService.shared.endAccountBoundary()
    }

    static func awaitAccountBoundaryDrain() async {
        await LibraryMutationService.shared.awaitAccountBoundaryDrain()
    }

    static func cancelPendingLibraryMutations(for libraryViewModel: LibraryViewModel?) {
        LibraryMutationService.shared.cancelPendingLibraryMutations(for: libraryViewModel)
    }

    static func cancelAllPendingLibraryMutations() {
        LibraryMutationService.shared.cancelAllPendingLibraryMutations()
    }

    static func cancelPendingPlaylistMutations(for libraryViewModel: LibraryViewModel?) {
        LibraryMutationService.shared.cancelPendingPlaylistMutations(for: libraryViewModel)
    }

    static func cancelAllPendingPlaylistMutations() {
        LibraryMutationService.shared.cancelAllPendingPlaylistMutations()
    }

    static func withAccountBoundaryTracking<Value>(
        _ operation: @MainActor @escaping () async throws -> Value
    ) async throws -> Value {
        try await LibraryMutationService.shared.withAccountBoundaryTracking(operation)
    }

    static func cancelPendingAlbumMutations(for libraryViewModel: LibraryViewModel?) {
        LibraryMutationService.shared.cancelPendingAlbumMutations(for: libraryViewModel)
    }

    static func cancelAllPendingAlbumMutations() {
        LibraryMutationService.shared.cancelAllPendingAlbumMutations()
    }

    static func addSongToPlaylist(
        _ song: Song,
        playlist: AddToPlaylistOption,
        client: any YTMusicClientProtocol
    ) async {
        await LibraryMutationService.shared.addSongToPlaylist(song, playlist: playlist, client: client)
    }

    static func removeSongFromPlaylist(
        _ song: Song,
        from viewModel: PlaylistDetailViewModel,
        client: any YTMusicClientProtocol
    ) async {
        await LibraryMutationService.shared.removeSongFromPlaylist(song, from: viewModel, client: client)
    }

    static func addPlaylistToLibrary(
        _ playlist: Playlist,
        client: any YTMusicClientProtocol,
        libraryViewModel: LibraryViewModel?,
        reconciliationDelay: Duration = .milliseconds(500),
        onMutationApplied: @MainActor @escaping () -> Void = {}
    ) async throws {
        try await LibraryMutationService.shared.addPlaylistToLibrary(
            playlist,
            client: client,
            libraryViewModel: libraryViewModel,
            reconciliationDelay: reconciliationDelay,
            onMutationApplied: onMutationApplied
        )
    }

    static func removePlaylistFromLibrary(
        _ playlist: Playlist,
        client: any YTMusicClientProtocol,
        libraryViewModel: LibraryViewModel?,
        reconciliationDelay: Duration = .milliseconds(500),
        onMutationApplied: @MainActor @escaping () -> Void = {}
    ) async throws {
        try await LibraryMutationService.shared.removePlaylistFromLibrary(
            playlist,
            client: client,
            libraryViewModel: libraryViewModel,
            reconciliationDelay: reconciliationDelay,
            onMutationApplied: onMutationApplied
        )
    }

    static func addAlbumToLibrary(
        _ album: Album,
        targetPlaylistId: String,
        client: any YTMusicClientProtocol,
        libraryViewModel: LibraryViewModel?,
        reconciliationDelay: Duration = .milliseconds(500),
        onMutationApplied: @MainActor @escaping () -> Void = {}
    ) async throws {
        try await LibraryMutationService.shared.addAlbumToLibrary(
            album,
            targetPlaylistId: targetPlaylistId,
            client: client,
            libraryViewModel: libraryViewModel,
            reconciliationDelay: reconciliationDelay,
            onMutationApplied: onMutationApplied
        )
    }

    static func removeAlbumFromLibrary(
        _ album: Album,
        targetPlaylistId: String,
        client: any YTMusicClientProtocol,
        libraryViewModel: LibraryViewModel?,
        reconciliationDelay: Duration = .milliseconds(500),
        onMutationApplied: @MainActor @escaping () -> Void = {}
    ) async throws {
        try await LibraryMutationService.shared.removeAlbumFromLibrary(
            album,
            targetPlaylistId: targetPlaylistId,
            client: client,
            libraryViewModel: libraryViewModel,
            reconciliationDelay: reconciliationDelay,
            onMutationApplied: onMutationApplied
        )
    }

    static func deletePlaylist(
        _ playlist: Playlist,
        client: any YTMusicClientProtocol,
        libraryViewModel: LibraryViewModel?,
        owner: MusicAccountMutationOwner? = nil,
        whileValid isCurrent: @escaping () -> Bool = { true }
    ) async throws {
        try await LibraryMutationService.shared.deletePlaylist(
            playlist,
            client: client,
            libraryViewModel: libraryViewModel,
            owner: owner,
            whileValid: isCurrent
        )
    }

    static func subscribeToPodcast(
        _ show: PodcastShow,
        client: any YTMusicClientProtocol,
        libraryViewModel: LibraryViewModel?
    ) async throws {
        try await LibraryMutationService.shared.subscribeToPodcast(show, client: client, libraryViewModel: libraryViewModel)
    }

    static func unsubscribeFromPodcast(
        _ show: PodcastShow,
        client: any YTMusicClientProtocol,
        libraryViewModel: LibraryViewModel?
    ) async throws {
        try await LibraryMutationService.shared.unsubscribeFromPodcast(show, client: client, libraryViewModel: libraryViewModel)
    }

    static func subscribeToArtist(
        _ artist: Artist,
        channelId: String,
        client: any YTMusicClientProtocol,
        libraryViewModel: LibraryViewModel?
    ) async throws {
        try await LibraryMutationService.shared.subscribeToArtist(
            artist,
            channelId: channelId,
            client: client,
            libraryViewModel: libraryViewModel
        )
    }

    static func unsubscribeFromArtist(
        _ artist: Artist,
        channelId: String,
        client: any YTMusicClientProtocol,
        libraryViewModel: LibraryViewModel?
    ) async throws {
        try await LibraryMutationService.shared.unsubscribeFromArtist(
            artist,
            channelId: channelId,
            client: client,
            libraryViewModel: libraryViewModel
        )
    }

    static func invalidateResponseCaches() {
        LibraryMutationService.shared.invalidateResponseCaches()
    }
}
