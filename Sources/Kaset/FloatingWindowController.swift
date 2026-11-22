import AppKit
import SwiftUI

/// Shared lifecycle helper for floating `NSWindow` controllers
/// (`MiniPlayerWindowController`, `VideoWindowController`, `YouTubeVideoWindowController`),
/// handling re-entrant close guards, frame autosave, close-notification observation,
/// and default top-right screen positioning.
@MainActor
final class FloatingWindowLifecycle {
    var window: NSWindow?
    var hostingView: NSHostingView<AnyView>?
    private(set) var isClosing = false
    let frameAutosaveKey: String
    var shouldSaveFrame: @MainActor (NSWindow) -> Bool

    private var closeObserver: NSObjectProtocol?

    init(
        frameAutosaveKey: String,
        shouldSaveFrame: @escaping @MainActor (NSWindow) -> Bool = { _ in true }
    ) {
        self.frameAutosaveKey = frameAutosaveKey
        self.shouldSaveFrame = shouldSaveFrame
    }

    func resetClosingState() {
        self.isClosing = false
    }

    /// Registers the window and observes `NSWindow.willCloseNotification` for user-initiated closes.
    func attach(
        window: NSWindow,
        hostingView: NSHostingView<AnyView>?,
        onUserClose: @escaping @MainActor () -> Void
    ) {
        self.removeCloseObserver()
        self.window = window
        self.hostingView = hostingView
        self.isClosing = false

        self.closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] notification in
            let closingWindow = notification.object as? NSWindow
            MainActor.assumeIsolated {
                guard let self, !self.isClosing else { return }
                self.isClosing = true
                if let closingWindow, self.shouldSaveFrame(closingWindow) {
                    closingWindow.saveFrame(usingName: self.frameAutosaveKey)
                }
                self.removeCloseObserver()
                onUserClose()
                self.clearReferences()
            }
        }
    }

    /// Programmatically closes the window, saving its frame and running `cleanup` once.
    func close(cleanup: @MainActor () -> Void) {
        guard !self.isClosing, let window = self.window else { return }

        self.isClosing = true
        self.removeCloseObserver()
        if self.shouldSaveFrame(window) {
            window.saveFrame(usingName: self.frameAutosaveKey)
        }
        cleanup()
        window.close()
        self.clearReferences()
    }

    func clearReferences() {
        self.removeCloseObserver()
        self.window = nil
        self.hostingView = nil
        self.isClosing = false
    }

    private func removeCloseObserver() {
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
            self.closeObserver = nil
        }
    }

    /// Positions `window` near the top-right corner of the main screen's visible frame.
    static func positionTopRight(window: NSWindow, padding: CGFloat) {
        guard let screen = NSScreen.main else { return }
        let screenFrame = screen.visibleFrame
        let windowSize = window.frame.size
        window.setFrameOrigin(
            NSPoint(
                x: screenFrame.maxX - windowSize.width - padding,
                y: screenFrame.maxY - windowSize.height - padding
            )
        )
    }
}
