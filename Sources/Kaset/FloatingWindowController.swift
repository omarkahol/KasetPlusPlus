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

    /// Clamps `frame` so it stays fully within `visibleFrame`.
    static func clampedFrame(_ frame: NSRect, to visibleFrame: NSRect) -> NSRect {
        guard !visibleFrame.isEmpty else { return frame }
        let width = min(frame.width, visibleFrame.width)
        let height = min(frame.height, visibleFrame.height)
        let maxX = max(visibleFrame.minX, visibleFrame.maxX - width)
        let maxY = max(visibleFrame.minY, visibleFrame.maxY - height)
        let originX = min(max(frame.origin.x, visibleFrame.minX), maxX)
        let originY = min(max(frame.origin.y, visibleFrame.minY), maxY)
        return NSRect(x: originX, y: originY, width: width, height: height)
    }

    /// Returns the `visibleFrame` of the screen that best matches `frame` (largest intersection),
    /// falling back to `window?.screen`, `NSScreen.main`, or `NSScreen.screens.first`.
    static func targetVisibleFrame(for frame: NSRect, window: NSWindow? = nil) -> NSRect? {
        let bestScreen = NSScreen.screens.max { lhs, rhs in
            let lhsIntersection = lhs.visibleFrame.intersection(frame)
            let rhsIntersection = rhs.visibleFrame.intersection(frame)
            let lhsArea = lhsIntersection.isNull ? 0 : lhsIntersection.width * lhsIntersection.height
            let rhsArea = rhsIntersection.isNull ? 0 : rhsIntersection.width * rhsIntersection.height
            return lhsArea < rhsArea
        }
        if let bestScreen, !bestScreen.visibleFrame.intersection(frame).isNull {
            return bestScreen.visibleFrame
        }
        return (window?.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
    }

    /// Clamps `frame` to the best matching screen's `visibleFrame`, if any screen is available.
    static func clampWindowFrame(_ frame: NSRect, for window: NSWindow? = nil) -> NSRect {
        guard let visibleFrame = targetVisibleFrame(for: frame, window: window) else {
            return frame
        }
        return Self.clampedFrame(frame, to: visibleFrame)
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

// MARK: - MiniPlayerResizeGuard

/// Window delegate that enforces freeform min/max content bounds for the floating
/// mini player and notifies when a user-initiated live resize finishes.
///
/// Clamping every proposed frame in `windowWillResize(_:to:)` — before geometry is
/// applied — prevents degenerate content rects that can trigger the macOS 26
/// `NSHostingView` safe-area corner-inset crash during live resize.
@MainActor
final class MiniPlayerResizeGuard: NSObject, NSWindowDelegate {
    private let minContentSize: NSSize
    private let maxContentSize: NSSize
    private let onLiveResizeEnd: @MainActor (NSWindow) -> Void

    init(
        minContentSize: NSSize,
        maxContentSize: NSSize,
        onLiveResizeEnd: @escaping @MainActor (NSWindow) -> Void = { _ in }
    ) {
        self.minContentSize = minContentSize
        self.maxContentSize = maxContentSize
        self.onLiveResizeEnd = onLiveResizeEnd
        super.init()
    }

    /// Clamps a proposed content size to `[minContentSize, maxContentSize]`.
    static func clampedContentSize(
        for proposed: NSSize,
        minContentSize: NSSize,
        maxContentSize: NSSize
    ) -> NSSize {
        let width = min(max(proposed.width.rounded(), minContentSize.width), maxContentSize.width)
        let height = min(max(proposed.height.rounded(), minContentSize.height), maxContentSize.height)
        return NSSize(width: width, height: height)
    }

    func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame: NSRect) -> NSRect {
        let visible = window.screen?.visibleFrame ?? defaultFrame
        let targetContent = Self.clampedContentSize(
            for: NSSize(width: (visible.width * 0.45).rounded(), height: (visible.height * 0.65).rounded()),
            minContentSize: self.minContentSize,
            maxContentSize: self.maxContentSize
        )
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: targetContent))
        frame.origin = NSPoint(
            x: visible.midX - frame.width / 2,
            y: visible.midY - frame.height / 2
        )
        return FloatingWindowLifecycle.clampedFrame(frame, to: visible)
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard !sender.styleMask.contains(.fullScreen) else { return frameSize }
        let proposedFrame = NSRect(origin: .zero, size: frameSize)
        let proposedContent = sender.contentRect(forFrameRect: proposedFrame).size
        let clampedContent = Self.clampedContentSize(
            for: proposedContent,
            minContentSize: self.minContentSize,
            maxContentSize: self.maxContentSize
        )
        return sender.frameRect(forContentRect: NSRect(origin: .zero, size: clampedContent)).size
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        self.onLiveResizeEnd(window)
    }
}
