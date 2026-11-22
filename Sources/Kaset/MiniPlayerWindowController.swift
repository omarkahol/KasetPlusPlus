import AppKit
import SwiftUI

// MARK: - MiniPlayerWindowController

/// Manages the Apple Music-style floating mini player window.
@MainActor
final class MiniPlayerWindowController {
    static let shared = MiniPlayerWindowController()

    private let lifecycle = FloatingWindowLifecycle(frameAutosaveKey: "KasetMiniPlayerWindow")
    private weak var playerService: PlayerService?

    private var window: NSWindow? {
        self.lifecycle.window
    }

    private init() {}

    /// Creates an isolated controller without presenting a window or loading playback.
    static func makeTestInstance(window: NSWindow, playerService: PlayerService) -> MiniPlayerWindowController {
        let controller = MiniPlayerWindowController()
        controller.playerService = playerService
        controller.observeWindow(window, hostingView: nil)
        return controller
    }

    func show(
        playerService: PlayerService,
        client: any YTMusicClientProtocol,
        syncedLyricsService: SyncedLyricsService,
        authService: AuthService
    ) {
        self.playerService = playerService

        let contentView = MiniPlayerWindow(client: client)
            .environment(playerService)
            .environment(WebKitManager.shared)
            .environment(authService)
            .environment(FavoritesManager.shared)
            .environment(SongLikeStatusManager.shared)
            .environment(syncedLyricsService)

        if let existingWindow = self.window {
            self.lifecycle.resetClosingState()
            playerService.isMiniPlayerMiniaturized = existingWindow.isMiniaturized
            self.lifecycle.hostingView?.rootView = AnyView(contentView)
            existingWindow.delegate = nil
            Self.hideStandardWindowButtons(existingWindow)
            self.applyWindowLevel(existingWindow)
            self.applySize(for: playerService.miniPlayerPanel, window: existingWindow)
            existingWindow.orderFront(nil)
            return
        }

        let hostingView = NSHostingView(rootView: AnyView(contentView))

        let window = NSWindow(
            contentRect: Self.contentRect(for: playerService.miniPlayerPanel),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentView = hostingView
        window.isReleasedWhenClosed = false
        window.title = "Mini Player"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.delegate = nil
        window.isMovableByWindowBackground = true
        window.backgroundColor = .clear
        window.isOpaque = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.identifier = NSUserInterfaceItemIdentifier(AccessibilityID.MiniPlayer.container)
        window.setFrameAutosaveName(self.lifecycle.frameAutosaveKey)
        Self.hideStandardWindowButtons(window)
        self.applyWindowLevel(window)

        if !window.setFrameUsingName(self.lifecycle.frameAutosaveKey) {
            FloatingWindowLifecycle.positionTopRight(window: window, padding: 32)
        }
        self.applySize(for: playerService.miniPlayerPanel, window: window)

        self.observeWindow(window, hostingView: hostingView)
        window.orderFront(nil)
    }

    func close() {
        self.lifecycle.close {
            self.performCleanup()
        }
    }

    func closeFromUserAction() {
        _ = self.playerService?.closeMiniPlayer() ?? false
        self.close()
    }

    func returnToMainWindowFromUserAction() {
        _ = self.playerService?.closeMiniPlayer(restoringMainWindow: true) ?? false
        self.close()
    }

    func miniaturizeFromUserAction() {
        self.window?.miniaturize(nil)
    }

    func syncWindowState() {
        guard let window, let playerService else { return }
        self.applyWindowLevel(window)
        self.applySize(for: playerService.miniPlayerPanel, window: window, animated: true)
    }

    func orderFrontIfVisible() {
        self.window?.orderFrontRegardless()
    }

    private func observeWindow(_ window: NSWindow, hostingView: NSHostingView<AnyView>?) {
        self.playerService?.isMiniPlayerMiniaturized = window.isMiniaturized
        self.lifecycle.attach(window: window, hostingView: hostingView) { [weak self] in
            guard let self else { return }
            _ = self.playerService?.closeMiniPlayer() ?? false
            self.performCleanup()
        }
        for name in [NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(self.windowMiniaturizationChanged),
                name: name,
                object: window
            )
        }
    }

    @objc private func windowMiniaturizationChanged(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === self.window else { return }
        self.playerService?.isMiniPlayerMiniaturized = notification.name == NSWindow.didMiniaturizeNotification
    }

    private func performCleanup() {
        if let window = self.window {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didMiniaturizeNotification, object: window)
            NotificationCenter.default.removeObserver(self, name: NSWindow.didDeminiaturizeNotification, object: window)
        }
        self.playerService?.isMiniPlayerMiniaturized = false
        self.playerService = nil
    }

    private func applyWindowLevel(_ window: NSWindow) {
        window.level = SettingsManager.shared.keepMiniPlayerOnTop ? .floating : .normal
    }

    private func applySize(for panel: PlayerService.MiniPlayerPanel, window: NSWindow, animated: Bool = false) {
        let size = Self.contentRect(for: panel).size
        let currentFrame = window.frame
        var nextFrame = currentFrame
        nextFrame.origin.y += currentFrame.height - size.height
        nextFrame.size = size
        let compactSize = Self.contentRect(for: .compact).size
        let lyricsSize = Self.contentRect(for: .lyrics).size
        window.minSize = compactSize
        window.maxSize = lyricsSize
        window.contentMinSize = compactSize
        window.contentMaxSize = lyricsSize
        window.setFrame(nextFrame, display: true, animate: animated)
    }

    private static func contentRect(for panel: PlayerService.MiniPlayerPanel) -> NSRect {
        switch panel {
        case .compact:
            NSRect(x: 0, y: 0, width: 320, height: 184)
        case .expanded:
            NSRect(x: 0, y: 0, width: 320, height: 320)
        case .lyrics:
            NSRect(x: 0, y: 0, width: 320, height: 500)
        }
    }

    private static func hideStandardWindowButtons(_ window: NSWindow) {
        [
            NSWindow.ButtonType.closeButton,
            .miniaturizeButton,
            .zoomButton,
        ].forEach { buttonType in
            window.standardWindowButton(buttonType)?.isHidden = true
        }
    }
}
