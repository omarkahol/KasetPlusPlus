import AppKit
import SwiftUI

// MARK: - FloatingWindowLifecycle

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

// MARK: - YouTubeVideoWindowResizeGuard

/// Window delegate that keeps a floating video window at 16:9 and never lets
/// it shrink below a safe floor.
///
/// Replaces `NSWindow.aspectRatio` / `NSWindow.contentAspectRatio` + `contentMinSize`:
/// when both are set, AppKit reconciles the aspect lock on the dragged axis during a
/// live resize and lets the other axis slip below the floor. The degenerate content
/// rect then makes the macOS 26 `NSHostingView` safe-area corner-inset recompute
/// raise an uncaught `NSException` inside the display-cycle commit, aborting the
/// app. Clamping every proposed frame in `windowWillResize(_:to:)` — before the
/// geometry is applied — keeps a single sizing authority, so nothing competes.
@MainActor
final class YouTubeVideoWindowResizeGuard: NSObject, NSWindowDelegate {
    private let minContentSize: NSSize

    init(minContentSize: NSSize) {
        self.minContentSize = minContentSize
        super.init()
    }

    /// Floors a proposed content size and snaps it to 16:9. Pure function so
    /// both interactive resizes and programmatic frame restores share it.
    ///
    /// `current` lets the clamp follow whichever axis the user is dragging: a
    /// vertical-edge drag changes height but not width, so deriving width from
    /// the changed height keeps that drag responsive instead of snapping back.
    /// Pass `nil` (the default) to always drive off width.
    static func normalizedContentSize(
        for proposed: NSSize,
        minContentSize: NSSize,
        current: NSSize? = nil
    ) -> NSSize {
        // Pick the driving axis: the one that changed more relative to `current`
        // (width by default). Height-driven keeps vertical-edge drags working.
        let heightDriven: Bool = if let current {
            abs(proposed.height - current.height) > abs(proposed.width - current.width)
        } else {
            false
        }

        if heightDriven {
            let height = max(proposed.height, minContentSize.height)
            var width = (height * 16 / 9).rounded()
            if width < minContentSize.width {
                width = minContentSize.width
            }
            return NSSize(width: width, height: height)
        }

        let width = max(proposed.width, minContentSize.width)
        var height = (width * 9 / 16).rounded()
        if height < minContentSize.height {
            height = minContentSize.height
        }
        return NSSize(width: width, height: height)
    }

    /// Zoom target (green button / titlebar double-click). Without
    /// `.fullScreenPrimary` the green light zooms instead of entering
    /// fullscreen; an unclamped zoom would blow the PiP up to screen size
    /// (and autosave that frame). Cap it to a large-but-windowed 16:9 rect.
    func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame: NSRect) -> NSRect {
        let visible = window.screen?.visibleFrame ?? defaultFrame
        let contentWidth = (visible.width * 0.65).rounded()
        let content = Self.normalizedContentSize(
            for: NSSize(width: contentWidth, height: contentWidth * 9 / 16),
            minContentSize: self.minContentSize
        )
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: content))
        frame.origin = NSPoint(
            x: visible.midX - frame.width / 2,
            y: visible.midY - frame.height / 2
        )
        return frame
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        // Never reshape a fullscreen transition: the animation drives the window
        // to screen size (far above the floor), and returning a width-derived
        // 16:9 size would distort it. Only interactive/standard resizes need the
        // clamp.
        guard !sender.styleMask.contains(.fullScreen) else { return frameSize }
        // frameSize is a FRAME size; convert to content, clamp, convert back so
        // the titlebar inset is preserved. Pass the current content size so a
        // vertical-edge drag (height changes, width doesn't) follows the height.
        let proposedFrame = NSRect(origin: .zero, size: frameSize)
        let proposedContent = sender.contentRect(forFrameRect: proposedFrame).size
        let currentContent = sender.contentRect(forFrameRect: sender.frame).size
        let clampedContent = Self.normalizedContentSize(
            for: proposedContent,
            minContentSize: self.minContentSize,
            current: currentContent
        )
        let clampedFrame = sender.frameRect(forContentRect: NSRect(origin: .zero, size: clampedContent))
        return clampedFrame.size
    }
}
