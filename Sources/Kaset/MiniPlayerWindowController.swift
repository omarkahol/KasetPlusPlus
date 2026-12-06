import AppKit
import SwiftUI

// MARK: - MiniPlayerWindowController

/// Manages the Apple Music-style floating mini player window.
@MainActor
final class MiniPlayerWindowController {
    static let shared = MiniPlayerWindowController()

    static let minContentSize = NSSize(width: 320, height: 180)
    static let maxContentSize = NSSize(width: 960, height: 760)

    private let lifecycle = FloatingWindowLifecycle(frameAutosaveKey: "KasetMiniPlayerWindow")
    private weak var playerService: PlayerService?
    private var resizeGuard: MiniPlayerResizeGuard?
    private var userDefaults: UserDefaults = .standard
    private var settingsManager: SettingsManager = .shared
    private var keepOnTopObservationGeneration: UInt64 = 0

    private var window: NSWindow? {
        self.lifecycle.window
    }

    private init() {}

    /// Creates an isolated controller without presenting a window or loading playback.
    static func makeTestInstance(
        window: NSWindow,
        playerService: PlayerService,
        userDefaults: UserDefaults = .standard,
        settingsManager: SettingsManager = .shared
    ) -> MiniPlayerWindowController {
        let controller = MiniPlayerWindowController()
        controller.playerService = playerService
        controller.userDefaults = userDefaults
        controller.settingsManager = settingsManager
        controller.attachResizeGuard(to: window)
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
            if self.resizeGuard == nil || existingWindow.delegate !== self.resizeGuard {
                self.attachResizeGuard(to: existingWindow)
            }
            Self.hideStandardWindowButtons(existingWindow)
            self.applyWindowLevel(existingWindow)
            self.applySize(for: playerService.miniPlayerPanel, window: existingWindow)
            existingWindow.orderFront(nil)
            return
        }

        let hostingView = NSHostingView(rootView: AnyView(contentView))

        let initialSize = self.preferredContentSize(for: playerService.miniPlayerPanel)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentView = hostingView
        window.isReleasedWhenClosed = false
        window.title = "Mini Player"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.backgroundColor = .clear
        window.isOpaque = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.identifier = NSUserInterfaceItemIdentifier(AccessibilityID.MiniPlayer.container)
        window.contentMinSize = Self.minContentSize
        window.contentMaxSize = Self.maxContentSize
        window.setFrameAutosaveName(self.lifecycle.frameAutosaveKey)
        self.attachResizeGuard(to: window)
        Self.hideStandardWindowButtons(window)
        self.applyWindowLevel(window)

        if !window.setFrameUsingName(self.lifecycle.frameAutosaveKey) {
            FloatingWindowLifecycle.positionTopRight(window: window, padding: 32)
        }
        let clampedSavedFrame = FloatingWindowLifecycle.clampWindowFrame(window.frame, for: window)
        if clampedSavedFrame != window.frame {
            window.setFrame(clampedSavedFrame, display: false)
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
        guard let window else { return }
        self.applyWindowLevel(window)
        if let playerService {
            self.applySize(for: playerService.miniPlayerPanel, window: window, animated: true)
        }
    }

    func orderFrontIfVisible() {
        self.window?.orderFrontRegardless()
    }

    /// Default quick-jump content size for each mini player panel preset.
    static func defaultContentSize(for panel: PlayerService.MiniPlayerPanel) -> NSSize {
        switch panel {
        case .compact:
            NSSize(width: 320, height: 184)
        case .expanded:
            NSSize(width: 320, height: 320)
        case .lyrics:
            NSSize(width: 320, height: 500)
        }
    }

    /// Returns the preferred content size for `panel`, using any saved user-resized
    /// dimensions (clamped to min/max bounds) or falling back to the quick-jump default.
    func preferredContentSize(for panel: PlayerService.MiniPlayerPanel) -> NSSize {
        if let saved = self.savedContentSize(for: panel) {
            return MiniPlayerResizeGuard.clampedContentSize(
                for: saved,
                minContentSize: Self.minContentSize,
                maxContentSize: Self.maxContentSize
            )
        }
        return Self.defaultContentSize(for: panel)
    }

    private func attachResizeGuard(to window: NSWindow) {
        let guardDelegate = MiniPlayerResizeGuard(
            minContentSize: Self.minContentSize,
            maxContentSize: Self.maxContentSize
        ) { [weak self] resizedWindow in
            self?.handleLiveResizeEnd(resizedWindow)
        }
        self.resizeGuard = guardDelegate
        window.delegate = guardDelegate
    }

    private func handleLiveResizeEnd(_ window: NSWindow) {
        guard window === self.window,
              let panel = self.playerService?.miniPlayerPanel
        else { return }
        let contentSize = window.contentRect(forFrameRect: window.frame).size
        let clamped = MiniPlayerResizeGuard.clampedContentSize(
            for: contentSize,
            minContentSize: Self.minContentSize,
            maxContentSize: Self.maxContentSize
        )
        self.saveContentSize(clamped, for: panel)
        window.saveFrame(usingName: self.lifecycle.frameAutosaveKey)
    }

    private func saveContentSize(_ size: NSSize, for panel: PlayerService.MiniPlayerPanel) {
        let key = Self.panelSizeDefaultsKey(for: panel)
        self.userDefaults.set(
            ["width": Double(size.width), "height": Double(size.height)],
            forKey: key
        )
    }

    private func savedContentSize(for panel: PlayerService.MiniPlayerPanel) -> NSSize? {
        let key = Self.panelSizeDefaultsKey(for: panel)
        guard let dict = self.userDefaults.dictionary(forKey: key),
              let width = dict["width"] as? Double,
              let height = dict["height"] as? Double
        else { return nil }
        return NSSize(width: width, height: height)
    }

    private static func panelSizeDefaultsKey(for panel: PlayerService.MiniPlayerPanel) -> String {
        let suffix = switch panel {
        case .compact:
            "compact"
        case .expanded:
            "expanded"
        case .lyrics:
            "lyrics"
        }
        return "KasetMiniPlayerSize.\(suffix)"
    }

    private func observeWindow(_ window: NSWindow, hostingView: NSHostingView<AnyView>?) {
        self.playerService?.isMiniPlayerMiniaturized = window.isMiniaturized
        self.applyWindowLevel(window)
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
        self.keepOnTopObservationGeneration &+= 1
        self.observeKeepOnTopSetting(generation: self.keepOnTopObservationGeneration)
    }

    private func observeKeepOnTopSetting(generation: UInt64) {
        guard generation == self.keepOnTopObservationGeneration, self.window != nil else { return }
        withObservationTracking {
            _ = self.settingsManager.keepMiniPlayerOnTop
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self,
                      generation == self.keepOnTopObservationGeneration,
                      let window = self.window
                else { return }
                self.applyWindowLevel(window)
                if self.settingsManager.keepMiniPlayerOnTop, window.isVisible {
                    window.orderFrontRegardless()
                }
                self.observeKeepOnTopSetting(generation: generation)
            }
        }
    }

    @objc private func windowMiniaturizationChanged(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === self.window else { return }
        self.playerService?.isMiniPlayerMiniaturized = notification.name == NSWindow.didMiniaturizeNotification
    }

    private func performCleanup() {
        self.keepOnTopObservationGeneration &+= 1
        if let window = self.window {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didMiniaturizeNotification, object: window)
            NotificationCenter.default.removeObserver(self, name: NSWindow.didDeminiaturizeNotification, object: window)
            window.delegate = nil
        }
        self.resizeGuard = nil
        self.playerService?.isMiniPlayerMiniaturized = false
        self.playerService = nil
    }

    private func applyWindowLevel(_ window: NSWindow) {
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.level = self.settingsManager.keepMiniPlayerOnTop ? .floating : .normal
    }

    private func applySize(for panel: PlayerService.MiniPlayerPanel, window: NSWindow, animated: Bool = false) {
        let targetContentSize = self.preferredContentSize(for: panel)
        let targetFrameSize = window.frameRect(forContentRect: NSRect(origin: .zero, size: targetContentSize)).size
        let currentFrame = window.frame
        var nextFrame = currentFrame
        nextFrame.origin.y += currentFrame.height - targetFrameSize.height
        nextFrame.size = targetFrameSize
        nextFrame = FloatingWindowLifecycle.clampWindowFrame(nextFrame, for: window)
        window.contentMinSize = Self.minContentSize
        window.contentMaxSize = Self.maxContentSize
        window.setFrame(nextFrame, display: true, animate: animated)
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
