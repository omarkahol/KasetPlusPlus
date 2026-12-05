import AppKit
import SwiftUI

// MARK: - VideoWindowController

/// Manages the floating video window.
@MainActor
final class VideoWindowController {
    static let shared = VideoWindowController()

    private let lifecycle = FloatingWindowLifecycle(frameAutosaveKey: "KasetVideoWindow")

    /// Reference to PlayerService to sync showVideo state
    private weak var playerService: PlayerService?

    private static let minContentSize = NSSize(width: 160, height: 90)
    private var resizeGuard: YouTubeVideoWindowResizeGuard?

    private init() {}

    /// Shows the video window.
    func show(
        playerService: PlayerService,
        webKitManager: WebKitManager,
        authService: AuthService
    ) {
        // Store reference to sync state on close
        self.playerService = playerService

        // Start grace period to prevent race condition when video element is moved
        playerService.videoWindowDidOpen()

        if let existingWindow = self.lifecycle.window {
            // Window exists - just bring it to front without stealing focus
            self.lifecycle.resetClosingState()
            existingWindow.orderFront(nil)
            // Ensure video mode is active
            SingletonPlayerWebView.shared.updateDisplayMode(.video)
            return
        }

        let contentView = VideoPlayerWindow()
            .environment(playerService)
            .environment(webKitManager)
            .environment(authService)

        let hostingView = NSHostingView(rootView: AnyView(contentView))

        // Load saved frame or use default
        let defaultRect = NSRect(x: 0, y: 0, width: 480, height: 270)
        let window = NSWindow(
            contentRect: defaultRect,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        window.contentView = hostingView
        window.isReleasedWhenClosed = false
        window.title = "Video"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        // Normal window level (not always-on-top) for better UX
        window.level = .normal
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let resizeGuard = YouTubeVideoWindowResizeGuard(minContentSize: Self.minContentSize)
        self.resizeGuard = resizeGuard
        window.delegate = resizeGuard
        window.contentMinSize = Self.minContentSize
        window.backgroundColor = .black

        // Use Sparkle/macOS style frame persistence
        window.setFrameAutosaveName(self.lifecycle.frameAutosaveKey)

        // Set accessibility identifier for UI testing
        window.identifier = NSUserInterfaceItemIdentifier(AccessibilityID.VideoWindow.container)

        // If no autosaved frame exists yet, position it in a sane default location (top right)
        if !window.setFrameUsingName(self.lifecycle.frameAutosaveKey) {
            FloatingWindowLifecycle.positionTopRight(window: window, padding: 40)
        }
        let currentContent = window.contentRect(forFrameRect: window.frame).size
        let normalized = YouTubeVideoWindowResizeGuard.normalizedContentSize(
            for: currentContent,
            minContentSize: Self.minContentSize
        )
        if abs(currentContent.width - normalized.width) > 1
            || abs(currentContent.height - normalized.height) > 1
        {
            window.setContentSize(normalized)
        }

        // Show the floating video window without taking key focus away from the main window,
        // so the player bar toggle remains a true one-click toggle while video is open.
        window.orderFront(nil)
        self.lifecycle.attach(window: window, hostingView: hostingView) { [weak self] in
            guard let self else { return }
            self.performCleanup()
            if self.playerService?.showVideo == true {
                self.playerService?.showVideo = false
            }
        }

        // Update WebView display mode for video
        SingletonPlayerWebView.shared.updateDisplayMode(.video)
    }

    /// Closes the video window programmatically (called when showVideo becomes false).
    func close() {
        self.lifecycle.close {
            self.performCleanup()
        }
    }

    /// Shared cleanup logic for both close paths.
    private func performCleanup() {
        // Clear grace period
        self.playerService?.videoWindowDidClose()

        // Return WebView to hidden mode (removes video container CSS)
        SingletonPlayerWebView.shared.updateDisplayMode(.hidden)

        self.lifecycle.window?.delegate = nil
        self.resizeGuard = nil
    }
}
