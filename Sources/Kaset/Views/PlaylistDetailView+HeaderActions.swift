import SwiftUI

@available(macOS 26.0, *)
extension PlaylistDetailView {
    private func makeFallbackAlbum(from detail: PlaylistDetail) -> Album {
        Album(
            id: detail.id,
            title: detail.title,
            artists: detail.author.map { [$0] },
            thumbnailURL: detail.thumbnailURL,
            year: nil,
            trackCount: detail.trackCount ?? detail.tracks.count
        )
    }

    func headerButtons(_ detail: PlaylistDetail) -> some View {
        let fallbackAlbum = self.makeFallbackAlbum(from: detail)
        let playableTracks = self.playableTracks(
            detail.tracks,
            fallbackArtist: detail.author?.name,
            fallbackAlbum: fallbackAlbum
        )

        return ViewThatFits(in: .horizontal) {
            self.headerActionButtons(
                detail,
                playableTracks: playableTracks,
                fallbackAlbum: fallbackAlbum,
                showsTitles: true
            )
            .fixedSize(horizontal: true, vertical: false)

            self.headerActionButtons(
                detail,
                playableTracks: playableTracks,
                fallbackAlbum: fallbackAlbum,
                showsTitles: false
            )
        }
    }

    private func headerActionButtons(
        _ detail: PlaylistDetail,
        playableTracks: [Song],
        fallbackAlbum: Album,
        showsTitles: Bool
    ) -> some View {
        HStack(spacing: 16) {
            self.playbackButtons(
                detail,
                playableTracks: playableTracks,
                fallbackAlbum: fallbackAlbum,
                showsTitles: showsTitles
            )

            self.downloadAllButton(detail, playableTracks: playableTracks, showsTitles: showsTitles)
            self.keepDownloadedButton(detail, playableTracks: playableTracks, showsTitles: showsTitles)
            self.sidebarButton(detail, showsTitles: showsTitles)
            self.libraryButton(detail, showsTitles: showsTitles)
            self.playlistManagementButtons(detail, showsTitles: showsTitles)
        }
    }

    @ViewBuilder
    private func playbackButtons(
        _ detail: PlaylistDetail,
        playableTracks: [Song],
        fallbackAlbum: Album,
        showsTitles: Bool
    ) -> some View {
        Button {
            self.playAll(
                detail.tracks, fallbackArtist: detail.author?.name,
                fallbackAlbum: fallbackAlbum
            )
        } label: {
            self.headerActionLabel(localized: "Play", systemImage: "play.fill", showsTitle: showsTitles)
                .foregroundStyle(.white)
        }
        .buttonStyle(.glassProminent)
        .controlSize(.large)
        .disabled(playableTracks.isEmpty)
        .help(String(localized: "Play all tracks in this playlist"))

        Button {
            SongActionsHelper.addSongsToQueueNext(
                playableTracks,
                playerService: self.playerService,
                fallbackArtist: detail.author?.name,
                fallbackAlbum: fallbackAlbum
            )
        } label: {
            self.headerActionLabel(localized: "Play Next", systemImage: "text.insert", showsTitle: showsTitles)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .disabled(playableTracks.isEmpty)
        .help(String(localized: "Play this playlist right after the current song"))

        Button {
            SongActionsHelper.addSongsToQueueLast(
                playableTracks,
                playerService: self.playerService,
                fallbackArtist: detail.author?.name,
                fallbackAlbum: fallbackAlbum
            )
        } label: {
            self.headerActionLabel(localized: "Add to Queue", systemImage: "text.append", showsTitle: showsTitles)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .disabled(playableTracks.isEmpty)
        .help(String(localized: "Add this playlist to the end of the queue"))
    }

    @ViewBuilder
    private func downloadAllButton(
        _ detail: PlaylistDetail,
        playableTracks: [Song],
        showsTitles: Bool
    ) -> some View {
        let downloadManager = DownloadManager.shared
        let unDownloadedCount = playableTracks.filter { !downloadManager.isDownloaded(videoId: $0.videoId) }.count
        let allDownloaded = !playableTracks.isEmpty && unDownloadedCount == 0
        let hasActiveDownloads = playableTracks.contains { downloadManager.status(for: $0.videoId)?.isDownloading == true }

        Button {
            if hasActiveDownloads {
                for track in playableTracks {
                    downloadManager.cancel(videoId: track.videoId)
                }
            } else if !allDownloaded {
                downloadManager.downloadAll(
                    songs: playableTracks,
                    playlistId: detail.id,
                    playlistTitle: detail.title,
                    playlistThumbnailURL: detail.thumbnailURL
                )
            }
        } label: {
            if allDownloaded {
                self.headerActionLabel(
                    localized: "Downloaded",
                    systemImage: "checkmark.circle.fill",
                    showsTitle: showsTitles
                )
                .foregroundStyle(.green)
            } else if hasActiveDownloads {
                self.headerActionLabel(
                    localized: "Downloading…",
                    systemImage: "arrow.down.circle.dotted",
                    showsTitle: showsTitles
                )
                .foregroundStyle(.secondary)
            } else {
                self.headerActionLabel(
                    localized: "Download All",
                    systemImage: "arrow.down.circle",
                    showsTitle: showsTitles
                )
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .disabled(playableTracks.isEmpty)
        .help(allDownloaded ? String(localized: "All tracks downloaded") : String(localized: "Download all tracks for offline playback"))
    }

    @ViewBuilder
    private func keepDownloadedButton(
        _ detail: PlaylistDetail,
        playableTracks: [Song],
        showsTitles: Bool
    ) -> some View {
        let syncService = OfflinePlaylistSyncService.shared
        let isKept = syncService.isPlaylistKeptDownloaded(detail.id)

        Button {
            HapticService.toggle()
            if isKept {
                syncService.disableKeepDownloaded(playlistId: detail.id)
            } else {
                syncService.enableKeepDownloaded(
                    playlistId: detail.id,
                    title: detail.title,
                    thumbnailURL: detail.thumbnailURL,
                    songs: playableTracks
                )
            }
        } label: {
            self.headerActionLabel(
                localized: isKept ? "Auto-Synced" : "Keep Downloaded",
                systemImage: isKept ? "arrow.triangle.2.circlepath.circle.fill" : "arrow.triangle.2.circlepath.circle",
                showsTitle: showsTitles
            )
            .foregroundStyle(isKept ? Color.accentColor : Color.primary)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .disabled(playableTracks.isEmpty && !isKept)
        .help(
            isKept
                ? String(localized: "Automatically download new tracks and remove deleted ones when online")
                : String(localized: "Keep this playlist synced for offline playback")
        )
        .task(id: detail.id) {
            if syncService.isPlaylistKeptDownloaded(detail.id) {
                syncService.syncPlaylist(
                    playlistId: detail.id,
                    title: detail.title,
                    thumbnailURL: detail.thumbnailURL,
                    currentSongs: playableTracks
                )
            }
        }
    }

    @ViewBuilder
    private func sidebarButton(_ detail: PlaylistDetail, showsTitles: Bool) -> some View {
        if self.hasPersonalAccount, let sidebarItem = SidebarPinnedItem.from(detail) {
            let isPinnedToSidebar = self.sidebarPinnedItemsManager?.isPinned(sidebarItem) ?? false
            Button {
                self.sidebarPinnedItemsManager?.toggle(sidebarItem)
            } label: {
                self.headerActionLabel(
                    isPinnedToSidebar ? String(localized: "In Sidebar") : String(localized: "Add to Sidebar"),
                    systemImage: isPinnedToSidebar ? "checkmark.circle.fill" : "sidebar.left",
                    showsTitle: showsTitles
                )
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .help(
                isPinnedToSidebar
                    ? String(localized: "Remove from Sidebar")
                    : String(localized: "Add to Sidebar")
            )
        }
    }

    @ViewBuilder
    private func libraryButton(_ detail: PlaylistDetail, showsTitles: Bool) -> some View {
        if !detail.isUploadedSongs, self.hasPersonalAccount {
            let currentlyInLibrary = self.isInLibrary
            let libraryTitle = currentlyInLibrary
                ? String(localized: "Added to Library")
                : String(localized: "Add to Library")
            Button {
                self.toggleLibrary(detail)
            } label: {
                self.headerActionLabel(
                    libraryTitle,
                    systemImage: currentlyInLibrary ? "checkmark.circle.fill" : "plus.circle",
                    showsTitle: showsTitles
                )
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(self.isUpdatingLibrary || (detail.isAlbum && detail.libraryTargetId == nil))
            .help(currentlyInLibrary ? String(localized: "Remove from Library") : String(localized: "Add to Library"))
        }
    }

    @ViewBuilder
    private func playlistManagementButtons(_ detail: PlaylistDetail, showsTitles: Bool) -> some View {
        if !detail.isAlbum, !detail.isUploadedSongs {
            if detail.canDelete {
                Button {
                    self.presentRenamePlaylistDialog(detail)
                } label: {
                    self.headerActionLabel(localized: "Rename", systemImage: "pencil", showsTitle: showsTitles)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(self.isRenamingPlaylist)
                .help(String(localized: "Rename this playlist"))

                Button {
                    self.showCoverEditorSheet = true
                } label: {
                    self.headerActionLabel(localized: "Change Cover", systemImage: "photo", showsTitle: showsTitles)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .help(String(localized: "Upload and crop a custom cover image for this playlist"))
            }

            Button {
                self.showRefineSheet = true
            } label: {
                self.headerActionLabel(localized: "Refine", systemImage: "sparkles", showsTitle: showsTitles)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .requiresIntelligence()
            .help(String(localized: "Use Apple Intelligence to refine this playlist"))

            self.deletePlaylistButton(detail, showsTitles: showsTitles)
        }
    }

    private func presentRenamePlaylistDialog(_ detail: PlaylistDetail) {
        guard !self.isRenamingPlaylist else { return }

        let alert = NSAlert()
        alert.messageText = String(localized: "Rename Playlist")
        alert.informativeText = String(localized: "Enter a new name for this playlist.")
        alert.alertStyle = .informational
        alert.addButton(withTitle: String(localized: "Rename"))
        alert.addButton(withTitle: String(localized: "Cancel"))

        let titleField = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        titleField.stringValue = detail.title
        titleField.placeholderString = String(localized: "Playlist name")
        alert.accessoryView = titleField

        let handleResponse: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .alertFirstButtonReturn else { return }
            let newTitle = titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !newTitle.isEmpty, newTitle != detail.title else { return }

            self.isRenamingPlaylist = true
            Task {
                defer { self.isRenamingPlaylist = false }
                do {
                    try await self.viewModel.renamePlaylist(to: newTitle)
                    await self.libraryViewModel?.refresh()
                } catch {
                    let errorAlert = NSAlert()
                    errorAlert.messageText = String(localized: "Could Not Rename Playlist")
                    errorAlert.informativeText = error.localizedDescription
                    errorAlert.alertStyle = .warning
                    errorAlert.addButton(withTitle: String(localized: "OK"))
                    if let window = NSApp.keyWindow ?? NSApp.mainWindow {
                        _ = await errorAlert.beginSheetModal(for: window)
                    } else {
                        errorAlert.runModal()
                    }
                }
            }
        }

        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            alert.beginSheetModal(for: window, completionHandler: handleResponse)
        } else {
            handleResponse(alert.runModal())
        }
    }

    @ViewBuilder
    private func deletePlaylistButton(_ detail: PlaylistDetail, showsTitles: Bool) -> some View {
        if detail.canDelete {
            Button(role: .destructive) {
                SongActionsHelper.confirmDeletePlaylist(
                    Playlist(
                        id: detail.id,
                        title: detail.title,
                        description: detail.description,
                        thumbnailURL: detail.thumbnailURL,
                        trackCount: detail.trackCount,
                        author: detail.author,
                        canDelete: detail.canDelete
                    ),
                    client: self.viewModel.client,
                    libraryViewModel: self.libraryViewModel,
                    playerService: self.playerService
                ) {
                    if let onPlaylistDeleted = self.onPlaylistDeleted {
                        onPlaylistDeleted()
                    } else {
                        self.dismiss()
                    }
                }
            } label: {
                self.headerActionLabel(
                    localized: "Delete Playlist",
                    systemImage: "trash",
                    showsTitle: showsTitles
                )
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .tint(.red)
            .help(String(localized: "Permanently delete this playlist"))
        }
    }

    @ViewBuilder
    private func headerActionLabel(
        localized title: LocalizedStringKey,
        systemImage: String,
        showsTitle: Bool
    ) -> some View {
        if showsTitle {
            Label(title, systemImage: systemImage)
        } else {
            Image(systemName: systemImage)
                .accessibilityLabel(Text(title))
        }
    }

    @ViewBuilder
    private func headerActionLabel(
        _ title: String,
        systemImage: String,
        showsTitle: Bool
    ) -> some View {
        if showsTitle {
            Label(title, systemImage: systemImage)
        } else {
            Image(systemName: systemImage)
                .accessibilityLabel(title)
        }
    }
}
