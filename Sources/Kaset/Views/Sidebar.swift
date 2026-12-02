import SwiftUI

/// Sidebar navigation for the main window, styled like Apple Music.
struct Sidebar: View {
    private enum SidebarSelection: Hashable {
        case navigation(NavigationItem)
        case pinned(SidebarPinnedItem)
    }

    @Binding var selection: NavigationItem?
    @Binding var pinnedSelection: SidebarPinnedItem?
    let client: any YTMusicClientProtocol
    var onReselectNavigationItem: ((NavigationItem) -> Void)?
    var onReselectPinnedItem: ((SidebarPinnedItem) -> Void)?
    @Environment(AuthService.self) private var authService
    @Environment(PlayerService.self) private var playerService
    @Environment(SidebarPinnedItemsManager.self) private var sidebarPinnedItemsManager
    @Environment(PodcastsAvailabilityService.self) private var podcastsAvailability
    @State private var settings = SettingsManager.shared
    @State private var isCreatingPlaylist = false
    @State private var isImportingSpotifyPlaylist = false
    @State private var isHoveringPlaylistsHeader = false

    var body: some View {
        List {
            // Main navigation
            Section {
                self.navigationRow(.search)
                    .accessibilityIdentifier(AccessibilityID.Sidebar.searchItem)

                self.navigationRow(.home)
                    .accessibilityIdentifier(AccessibilityID.Sidebar.homeItem)
            }

            // Discover section
            Section(String(localized: "Discover")) {
                self.navigationRow(.explore)
                    .accessibilityIdentifier(AccessibilityID.Sidebar.exploreItem)

                self.navigationRow(.charts)
                    .accessibilityIdentifier(AccessibilityID.Sidebar.chartsItem)

                self.navigationRow(.moodsAndGenres)
                    .accessibilityIdentifier(AccessibilityID.Sidebar.moodsAndGenresItem)

                self.navigationRow(.newReleases)
                    .accessibilityIdentifier(AccessibilityID.Sidebar.newReleasesItem)

                if self.podcastsAvailability.availability != .unavailable {
                    self.navigationRow(.podcasts)
                        .accessibilityIdentifier(AccessibilityID.Sidebar.podcastsItem)
                }
            }

            // Collection section
            Section(String(localized: "Collection")) {
                if self.hasPersonalAccount {
                    self.navigationRow(.library)
                        .accessibilityIdentifier(AccessibilityID.Sidebar.libraryItem)

                    self.navigationRow(.likedMusic)
                        .accessibilityIdentifier(AccessibilityID.Sidebar.likedMusicItem)

                    self.navigationRow(.history)
                        .accessibilityIdentifier(AccessibilityID.Sidebar.historyItem)
                }

                self.navigationRow(.downloads)
                    .accessibilityIdentifier(AccessibilityID.Sidebar.downloadsItem)

                self.offlineModeRow
            }

            if self.hasPersonalAccount {
                Section {
                    ForEach(self.sidebarPinnedItemsManager.items) { item in
                        self.sidebarPinnedRow(item)
                    }
                    .onMove { source, destination in
                        self.sidebarPinnedItemsManager.move(from: source, to: destination)
                    }
                } header: {
                    self.playlistsSectionHeader
                }
            }
        }
        .listStyle(.sidebar)
        .compatTranslucentSidebar()
        .accessibilityIdentifier(AccessibilityID.Sidebar.container)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // Source toggle + profile section at bottom (shared with YouTubeSidebar)
            SidebarFooterView()
        }
        .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 300)
        .sheet(isPresented: self.$isImportingSpotifyPlaylist) {
            SpotifyImportSheet(ytMusicClient: self.client) { playlist in
                let pinnedItem = SidebarPinnedItem.from(playlist)
                self.sidebarPinnedItemsManager.add(pinnedItem)
                self.selectPinnedItem(pinnedItem)
            }
        }
    }

    private var hasPersonalAccount: Bool {
        self.authService.hasPersonalAccount
    }

    private var currentSidebarSelection: SidebarSelection? {
        if let pinnedSelection {
            return .pinned(pinnedSelection)
        }

        if let selection {
            return .navigation(selection)
        }

        return nil
    }

    private func navigationRow(_ item: NavigationItem) -> some View {
        KasetSidebarRow(
            title: item.displayName,
            systemImage: item.icon,
            isSelected: self.currentSidebarSelection == .navigation(item)
        ) {
            self.selectNavigationItem(item)
        }
    }

    private func selectNavigationItem(_ item: NavigationItem) {
        let newSelection = SidebarSelection.navigation(item)
        if self.currentSidebarSelection == newSelection {
            self.onReselectNavigationItem?(item)
            HapticService.navigation()
            return
        }
        self.selection = item
        self.pinnedSelection = nil
        HapticService.navigation()
    }

    private func selectPinnedItem(_ item: SidebarPinnedItem) {
        let newSelection = SidebarSelection.pinned(item)
        if self.currentSidebarSelection == newSelection {
            self.onReselectPinnedItem?(item)
            HapticService.navigation()
            return
        }
        self.selection = nil
        self.pinnedSelection = item
        HapticService.navigation()
    }

    private var playlistsSectionHeader: some View {
        HStack {
            Text(String(localized: "Playlists"))

            Spacer()

            if self.isCreatingPlaylist {
                ProgressView()
                    .controlSize(.small)
                    .padding(.trailing, 8)
            } else {
                Menu {
                    Button {
                        self.presentCreatePlaylistDialog()
                    } label: {
                        Label(String(localized: "Create Playlist"), systemImage: "plus")
                    }

                    Button {
                        self.isImportingSpotifyPlaylist = true
                    } label: {
                        Label(String(localized: "Import from Spotify…"), systemImage: "arrow.triangle.2.circlepath")
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .foregroundStyle(.secondary)
                .opacity(self.isHoveringPlaylistsHeader ? 1 : 0)
                .padding(.trailing, 8)
                .help(String(localized: "Create Playlist"))
                .accessibilityLabel(String(localized: "Create Playlist"))
            }
        }
        .onHover { hovering in
            withAnimation(AppAnimation.quick) {
                self.isHoveringPlaylistsHeader = hovering
            }
        }
    }

    private func presentCreatePlaylistDialog() {
        guard !self.isCreatingPlaylist else { return }
        let owner = self.playerService.currentAccountMutationOwner

        SongActionsHelper.presentCreatePlaylistDialog(
            informativeText: "Create a new playlist.",
            request: SongActionsHelper.PlaylistCreationRequest(
                client: self.client,
                videoIds: [],
                whileValid: { self.playerService.acceptsAccountMutationOwner(owner) }
            ),
            onWillCreate: {
                guard !self.isCreatingPlaylist else { return false }
                self.isCreatingPlaylist = true
                return true
            },
            completion: { result in
                self.isCreatingPlaylist = false
                guard self.playerService.acceptsAccountMutationOwner(owner) else { return }

                switch result {
                case let .success(playlist):
                    let pinnedItem = SidebarPinnedItem.from(playlist)
                    self.sidebarPinnedItemsManager.add(pinnedItem)
                    self.selectPinnedItem(pinnedItem)
                case let .failure(failure):
                    SongActionsHelper.presentPlaylistCreationError(failure)
                }
            }
        )
    }

    private func sidebarPinnedRow(_ item: SidebarPinnedItem) -> some View {
        KasetSidebarRow(
            title: item.title,
            systemImage: item.systemImage,
            isSelected: self.currentSidebarSelection == .pinned(item)
        ) {
            self.selectPinnedItem(item)
        }
        .contextMenu {
            Button {
                self.sidebarPinnedItemsManager.moveUp(contentId: item.contentId)
            } label: {
                Label(String(localized: "Move Up"), systemImage: "chevron.up")
            }

            Button {
                self.sidebarPinnedItemsManager.moveDown(contentId: item.contentId)
            } label: {
                Label(String(localized: "Move Down"), systemImage: "chevron.down")
            }

            Button {
                self.sidebarPinnedItemsManager.moveToTop(contentId: item.contentId)
            } label: {
                Label(String(localized: "Move to Top"), systemImage: "arrow.up.to.line")
            }

            Button {
                self.sidebarPinnedItemsManager.moveToEnd(contentId: item.contentId)
            } label: {
                Label(String(localized: "Move to End"), systemImage: "arrow.down.to.line")
            }

            Divider()

            Button(role: .destructive) {
                if self.pinnedSelection?.contentId == item.contentId {
                    self.pinnedSelection = nil
                }
                self.sidebarPinnedItemsManager.remove(contentId: item.contentId)
            } label: {
                Label(String(localized: "Remove from Sidebar"), systemImage: "sidebar.left")
            }
        }
    }

    private var offlineModeRow: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.15)) {
                self.settings.isOfflineModeEnabled.toggle()
                if self.settings.isOfflineModeEnabled {
                    self.selection = .downloads
                    self.pinnedSelection = nil
                }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: self.settings.isOfflineModeEnabled ? "antenna.radiowaves.left.and.right.slash" : "bolt.slash")
                    .foregroundStyle(self.settings.isOfflineModeEnabled ? self.settings.accentColor : .secondary)
                    .frame(width: 16)

                Text(String(localized: "Offline Mode"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 0)

                Toggle("", isOn: Binding(
                    get: { self.settings.isOfflineModeEnabled },
                    set: { isEnabled in
                        self.settings.isOfflineModeEnabled = isEnabled
                        if isEnabled {
                            self.selection = .downloads
                            self.pinnedSelection = nil
                        }
                    }
                ))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 1, leading: 10, bottom: 1, trailing: 10))
        .listRowBackground(self.offlineModeRowBackground)
        .accessibilityIdentifier(AccessibilityID.Sidebar.offlineModeToggle)
        .keyboardShortcut("o", modifiers: [.command, .option])
        .help(String(localized: "Toggle Offline Mode (⌘⌥O)"))
    }

    @ViewBuilder private var offlineModeRowBackground: some View {
        if self.settings.isOfflineModeEnabled {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(self.settings.accentColor.opacity(0.12))
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
        }
    }
}

#Preview {
    let authService = AuthService()
    let client = YTMusicClient(authService: authService, webKitManager: .shared)
    Sidebar(selection: .constant(.home), pinnedSelection: .constant(nil), client: client)
        .frame(width: 220)
        .environment(authService)
        .environment(PlayerService())
        .environment(SidebarPinnedItemsManager(skipLoad: true))
        .environment(PodcastsAvailabilityService())
}
