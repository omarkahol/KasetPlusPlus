import AppKit
import SwiftUI

// MARK: - MiniPlayerHoverTracker

/// AppKit-backed hover and pointer-movement tracker for the floating mini player.
///
/// SwiftUI's `.onHover` is unreliable on non-key floating `NSWindow`s. This view installs
/// an `NSTrackingArea` with `.activeAlways` so hover and idle-cursor timers work even
/// when the mini player is inactive or not the key window.
struct MiniPlayerHoverTracker: NSViewRepresentable {
    let onHoverChanged: (Bool) -> Void
    let onMouseMoved: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onHoverChanged: self.onHoverChanged, onMouseMoved: self.onMouseMoved)
    }

    func makeNSView(context: Context) -> HoverTrackingNSView {
        let view = HoverTrackingNSView()
        view.coordinator = context.coordinator
        return view
    }

    func updateNSView(_ nsView: HoverTrackingNSView, context: Context) {
        context.coordinator.onHoverChanged = self.onHoverChanged
        context.coordinator.onMouseMoved = self.onMouseMoved
        nsView.coordinator = context.coordinator
    }

    final class Coordinator {
        var onHoverChanged: (Bool) -> Void
        var onMouseMoved: () -> Void

        init(
            onHoverChanged: @escaping (Bool) -> Void,
            onMouseMoved: @escaping () -> Void
        ) {
            self.onHoverChanged = onHoverChanged
            self.onMouseMoved = onMouseMoved
        }
    }
}

// MARK: - HoverTrackingNSView

final class HoverTrackingNSView: NSView {
    weak var coordinator: MiniPlayerHoverTracker.Coordinator?
    private var trackingArea: NSTrackingArea?
    private var isCurrentlyInside = false

    override func hitTest(_: NSPoint) -> NSView? {
        // Never intercept clicks, drags, or slider interactions.
        nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()

        if let existing = self.trackingArea {
            self.removeTrackingArea(existing)
        }

        let options: NSTrackingArea.Options = [
            .mouseEnteredAndExited,
            .mouseMoved,
            .activeAlways,
            .inVisibleRect,
        ]
        let area = NSTrackingArea(rect: self.bounds, options: options, owner: self, userInfo: nil)
        self.addTrackingArea(area)
        self.trackingArea = area
        self.syncInitialHoverStateIfNeeded()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        self.syncInitialHoverStateIfNeeded()
    }

    override func mouseEntered(with _: NSEvent) {
        self.isCurrentlyInside = true
        self.coordinator?.onHoverChanged(true)
        self.coordinator?.onMouseMoved()
    }

    override func mouseMoved(with _: NSEvent) {
        if !self.isCurrentlyInside {
            self.isCurrentlyInside = true
            self.coordinator?.onHoverChanged(true)
        }
        self.coordinator?.onMouseMoved()
    }

    override func mouseExited(with _: NSEvent) {
        self.isCurrentlyInside = false
        self.coordinator?.onHoverChanged(false)
    }

    private func syncInitialHoverStateIfNeeded() {
        guard let window else {
            if self.isCurrentlyInside {
                self.isCurrentlyInside = false
                let coordinator = self.coordinator
                Task { @MainActor in
                    coordinator?.onHoverChanged(false)
                }
            }
            return
        }
        let pointInWindow = window.mouseLocationOutsideOfEventStream
        let pointInView = self.convert(pointInWindow, from: nil)
        let inside = self.bounds.contains(pointInView)
        if inside != self.isCurrentlyInside {
            self.isCurrentlyInside = inside
            let coordinator = self.coordinator
            Task { @MainActor in
                coordinator?.onHoverChanged(inside)
                if inside {
                    coordinator?.onMouseMoved()
                }
            }
        }
    }
}
