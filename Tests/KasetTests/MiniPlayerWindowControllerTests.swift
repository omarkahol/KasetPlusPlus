import AppKit
import Testing
@testable import KasetPlus

// MARK: - MiniPlayerWindowControllerTests

@Suite("Mini player playback hosting", .serialized, .tags(.service))
@MainActor
struct MiniPlayerWindowControllerTests {
    @Test("Minimizing and restoring an open mini player transfers playback hosting", arguments: [
        PlayerService.MiniPlayerMode.auxiliary,
        .switchFromMainWindow,
    ])
    func miniaturizationTransfersPlaybackHosting(mode: PlayerService.MiniPlayerMode) {
        let playerService = PlayerService()
        playerService.openMiniPlayer(mode: mode)
        let window = Self.makeWindow()
        let controller = MiniPlayerWindowController.makeTestInstance(window: window, playerService: playerService)
        defer { controller.close() }
        #expect(playerService.shouldHostPlaybackInMiniPlayer)

        NotificationCenter.default.post(name: NSWindow.didMiniaturizeNotification, object: window)

        #expect(playerService.isMiniPlayerVisible)
        #expect(playerService.isMiniPlayerMiniaturized)
        #expect(!playerService.shouldHostPlaybackInMiniPlayer)

        let otherWindow = Self.makeWindow()
        defer { otherWindow.close() }
        NotificationCenter.default.post(name: NSWindow.didDeminiaturizeNotification, object: otherWindow)
        #expect(!playerService.shouldHostPlaybackInMiniPlayer)

        NotificationCenter.default.post(name: NSWindow.didDeminiaturizeNotification, object: window)

        #expect(playerService.isMiniPlayerVisible)
        #expect(!playerService.isMiniPlayerMiniaturized)
        #expect(playerService.shouldHostPlaybackInMiniPlayer)

        playerService.showVideo = true
        NotificationCenter.default.post(name: NSWindow.didMiniaturizeNotification, object: window)
        NotificationCenter.default.post(name: NSWindow.didDeminiaturizeNotification, object: window)
        #expect(!playerService.shouldHostPlaybackInMiniPlayer)
    }

    @Test("Closing a minimized window clears its state and ignores late notifications")
    func closingMinimizedWindowClearsState() {
        let playerService = PlayerService()
        playerService.openMiniPlayer()
        let window = Self.makeWindow()
        let controller = MiniPlayerWindowController.makeTestInstance(window: window, playerService: playerService)
        defer { controller.close() }
        NotificationCenter.default.post(name: NSWindow.didMiniaturizeNotification, object: window)
        #expect(playerService.isMiniPlayerMiniaturized)

        controller.closeFromUserAction()

        #expect(!playerService.isMiniPlayerVisible)
        #expect(!playerService.isMiniPlayerMiniaturized)
        #expect(!playerService.shouldHostPlaybackInMiniPlayer)

        playerService.openMiniPlayer()
        NotificationCenter.default.post(name: NSWindow.didMiniaturizeNotification, object: window)
        #expect(!playerService.isMiniPlayerMiniaturized)
        #expect(playerService.shouldHostPlaybackInMiniPlayer)
    }

    @Test("MiniPlayerResizeGuard clamps proposed sizes to min and max content bounds")
    func resizeGuardClampsToMinAndMaxBounds() {
        let minSize = MiniPlayerWindowController.minContentSize
        let maxSize = MiniPlayerWindowController.maxContentSize

        #expect(
            MiniPlayerResizeGuard.clampedContentSize(
                for: NSSize(width: 120, height: 60),
                minContentSize: minSize,
                maxContentSize: maxSize
            ) == minSize
        )
        #expect(
            MiniPlayerResizeGuard.clampedContentSize(
                for: NSSize(width: 1400, height: 1000),
                minContentSize: minSize,
                maxContentSize: maxSize
            ) == maxSize
        )
        #expect(
            MiniPlayerResizeGuard.clampedContentSize(
                for: NSSize(width: 540, height: 280),
                minContentSize: minSize,
                maxContentSize: maxSize
            ) == NSSize(width: 540, height: 280)
        )

        let window = Self.makeWindow()
        let resizeGuard = MiniPlayerResizeGuard(minContentSize: minSize, maxContentSize: maxSize)
        window.delegate = resizeGuard

        let tooSmallFrame = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 100, height: 50)).size
        let clampedSmallFrame = resizeGuard.windowWillResize(window, to: tooSmallFrame)
        let clampedSmallContent = window.contentRect(forFrameRect: NSRect(origin: .zero, size: clampedSmallFrame)).size
        #expect(clampedSmallContent == minSize)

        let tooLargeFrame = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 1200, height: 900)).size
        let clampedLargeFrame = resizeGuard.windowWillResize(window, to: tooLargeFrame)
        let clampedLargeContent = window.contentRect(forFrameRect: NSRect(origin: .zero, size: clampedLargeFrame)).size
        #expect(clampedLargeContent == maxSize)
    }

    @Test("FloatingWindowLifecycle clamps off-screen frames to visible screen bounds")
    func frameClampedToScreenVisibleFrame() {
        let visibleFrame = NSRect(x: 100, y: 50, width: 1280, height: 720)

        let offBottomLeft = NSRect(x: -200, y: -100, width: 320, height: 148)
        let clampedBottomLeft = FloatingWindowLifecycle.clampedFrame(offBottomLeft, to: visibleFrame)
        #expect(clampedBottomLeft == NSRect(x: 100, y: 50, width: 320, height: 148))

        let offTopRight = NSRect(x: 2000, y: 1200, width: 320, height: 148)
        let clampedTopRight = FloatingWindowLifecycle.clampedFrame(offTopRight, to: visibleFrame)
        #expect(clampedTopRight == NSRect(x: 1060, y: 622, width: 320, height: 148))

        let oversized = NSRect(x: 0, y: 0, width: 2000, height: 1000)
        let clampedOversized = FloatingWindowLifecycle.clampedFrame(oversized, to: visibleFrame)
        #expect(clampedOversized == visibleFrame)
    }

    @Test("User-resized dimensions are persisted per panel without clobbering other quick-jump presets")
    func userResizedDimensionsPersistedPerPanel() throws {
        let suiteName = "MiniPlayerWindowControllerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let playerService = PlayerService()
        let window = Self.makeWindow()
        let controller = MiniPlayerWindowController.makeTestInstance(
            window: window,
            playerService: playerService,
            userDefaults: defaults
        )
        defer { controller.close() }

        #expect(controller.preferredContentSize(for: .compact) == NSSize(width: 320, height: 148))
        #expect(controller.preferredContentSize(for: .expanded) == NSSize(width: 320, height: 320))
        #expect(controller.preferredContentSize(for: .lyrics) == NSSize(width: 320, height: 500))

        window.setContentSize(NSSize(width: 480, height: 140))
        window.delegate?.windowDidEndLiveResize?(Notification(name: NSWindow.didEndLiveResizeNotification, object: window))

        #expect(controller.preferredContentSize(for: .compact) == NSSize(width: 480, height: 140))
        #expect(controller.preferredContentSize(for: .expanded) == NSSize(width: 320, height: 320))
        #expect(controller.preferredContentSize(for: .lyrics) == NSSize(width: 320, height: 500))
    }

    @Test("Offline playback disables WebKit and video hosting in mini player")
    func offlinePlaybackDisablesWebHostingInMiniPlayer() {
        let playerService = PlayerService()
        playerService.openMiniPlayer()
        playerService.currentTrackHasVideo = true
        playerService.showVideoInMiniPlayer = true

        #expect(playerService.shouldHostPlaybackInMiniPlayer)
        #expect(playerService.shouldHostVideoInMiniPlayer)

        playerService.isPlayingOfflineTrack = true

        #expect(!playerService.shouldHostPlaybackInMiniPlayer)
        #expect(!playerService.shouldHostVideoInMiniPlayer)
    }

    @Test("Video-in-miniplayer state coordinates cleanly with standalone showVideo")
    func videoInMiniPlayerCoordinatesWithShowVideo() {
        let playerService = PlayerService()
        playerService.openMiniPlayer()
        playerService.currentTrackHasVideo = true

        #expect(!playerService.shouldHostVideoInMiniPlayer)

        playerService.showVideoInMiniPlayer = true
        #expect(playerService.shouldHostVideoInMiniPlayer)
        #expect(!playerService.showVideo)

        playerService.showVideo = true
        #expect(!playerService.showVideoInMiniPlayer)
        #expect(!playerService.shouldHostVideoInMiniPlayer)
        #expect(!playerService.shouldHostPlaybackInMiniPlayer)

        playerService.showVideoInMiniPlayer = true
        #expect(!playerService.showVideo)
        #expect(playerService.shouldHostVideoInMiniPlayer)
        #expect(playerService.shouldHostPlaybackInMiniPlayer)

        playerService.currentTrackHasVideo = false
        #expect(!playerService.shouldHostVideoInMiniPlayer)

        playerService.currentTrackHasVideo = true
        playerService.isMiniPlayerMiniaturized = true
        #expect(!playerService.shouldHostVideoInMiniPlayer)
    }

    @Test("Keep Mini Player on Top sets floating window level on open and updates on toggle")
    func keepMiniPlayerOnTopAppliesWindowLevelOnOpenAndToggle() async throws {
        let suiteName = "MiniPlayerWindowControllerTests.KeepOnTop.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = SettingsManager(defaults: defaults)
        settings.keepMiniPlayerOnTop = true

        let playerService = PlayerService()
        let window = Self.makeWindow()
        let controller = MiniPlayerWindowController.makeTestInstance(
            window: window,
            playerService: playerService,
            userDefaults: defaults,
            settingsManager: settings
        )
        defer { controller.close() }

        #expect(window.level == .floating)
        #expect(!window.hidesOnDeactivate)
        #expect(window.collectionBehavior.contains(.canJoinAllSpaces))

        settings.keepMiniPlayerOnTop = false
        for _ in 0 ..< 20 where window.level != .normal {
            await Task.yield()
        }
        #expect(window.level == .normal)

        settings.keepMiniPlayerOnTop = true
        for _ in 0 ..< 20 where window.level != .floating {
            await Task.yield()
        }
        #expect(window.level == .floating)
    }

    private static func makeWindow() -> NSWindow {
        let window = MiniPlayerTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 184),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        return window
    }
}

// MARK: - MiniPlayerTestWindow

@MainActor
private final class MiniPlayerTestWindow: NSWindow {
    override func saveFrame(usingName _: NSWindow.FrameAutosaveName) {}
}
