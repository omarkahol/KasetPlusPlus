import AppKit
import SwiftUI
import Testing
import WebKit
@testable import KasetPlus

// MARK: - MiniPlayerVideoModeTests

@Suite("MiniPlayer video mode", .serialized, .tags(.service))
@MainActor
struct MiniPlayerVideoModeTests {
    @Test("MiniPlayerWindow mounts VideoWebViewContainer and transitions displayMode to video and back")
    func miniPlayerWindowHostsVideoContainerAndTransitionsDisplayMode() async {
        let playerService = Self.makePlayerService(hasVideo: true)
        let singleton = SingletonPlayerWebView.shared
        let previousDisplayMode = singleton.displayMode
        let previousVideoId = singleton.currentVideoId
        defer {
            singleton.tearDown()
            singleton.displayMode = previousDisplayMode
            singleton.currentVideoId = previousVideoId
        }

        let (window, hostingView) = Self.makeMiniPlayerWindow(
            playerService: playerService,
            size: NSSize(width: 320, height: 320)
        )
        defer { window.close() }

        await Self.pumpRunLoop(iterations: 10)

        #expect(singleton.displayMode == .hidden)
        #expect(singleton.webView != nil)

        // Toggle video mode on: VideoWebViewContainer must retain the singleton WebView
        // even when SwiftUI calls updateNSView on the outgoing PersistentPlayerView.
        playerService.showVideoInMiniPlayer = true
        await Self.pumpRunLoop(iterations: 20)

        let videoContainer = Self.findSubview(ofType: VideoContainerView.self, in: hostingView)
        #expect(videoContainer != nil)
        #expect(singleton.displayMode == .video)
        if let videoContainer, let webView = singleton.webView {
            #expect(webView.superview === videoContainer)
            #expect(videoContainer.bounds.width > 0)
            #expect(videoContainer.bounds.height > 0)
            #expect(webView.frame == videoContainer.bounds)
            #expect(!webView.isHidden)
            #expect(webView.alphaValue > 0)
        }

        // Toggle video mode off: PersistentPlayerView reclaims the WebView in .hidden mode.
        playerService.showVideoInMiniPlayer = false
        await Self.pumpRunLoop(iterations: 20)

        #expect(singleton.displayMode == .hidden)
        #expect(Self.findSubview(ofType: VideoContainerView.self, in: hostingView) == nil)
    }

    @Test("MiniPlayerWindow preserves video hosting across compact and artworkOrVideo resize")
    func miniPlayerWindowPreservesVideoHostingAcrossResize() async {
        let playerService = Self.makePlayerService(hasVideo: true)
        playerService.showVideoInMiniPlayer = true

        let singleton = SingletonPlayerWebView.shared
        let previousDisplayMode = singleton.displayMode
        let previousVideoId = singleton.currentVideoId
        defer {
            singleton.tearDown()
            singleton.displayMode = previousDisplayMode
            singleton.currentVideoId = previousVideoId
        }

        let (window, hostingView) = Self.makeMiniPlayerWindow(
            playerService: playerService,
            size: NSSize(width: 320, height: 184)
        )
        defer { window.close() }

        await Self.pumpRunLoop(iterations: 20)

        let compactContainer = Self.findSubview(ofType: VideoContainerView.self, in: hostingView)
        #expect(compactContainer != nil)
        #expect(singleton.displayMode == .video)
        if let compactContainer, let webView = singleton.webView {
            #expect(webView.superview === compactContainer)
            #expect(compactContainer.bounds.width > 0)
            #expect(compactContainer.bounds.height > 0)
        }

        window.setContentSize(NSSize(width: 320, height: 320))
        await Self.pumpRunLoop(iterations: 20)

        let expandedContainer = Self.findSubview(ofType: VideoContainerView.self, in: hostingView)
        #expect(expandedContainer != nil)
        #expect(singleton.displayMode == .video)
        if let expandedContainer, let webView = singleton.webView {
            #expect(webView.superview === expandedContainer)
            #expect(expandedContainer.bounds.width >= 300)
            #expect(expandedContainer.bounds.height >= 200)
            #expect(webView.frame == expandedContainer.bounds)
        }
    }

    @Test("MiniPlayerWindow shows No video available placeholder when track has no video")
    func miniPlayerWindowShowsPlaceholderWhenTrackHasNoVideo() async {
        let playerService = Self.makePlayerService(hasVideo: false)
        playerService.showVideoInMiniPlayer = true

        let singleton = SingletonPlayerWebView.shared
        let previousDisplayMode = singleton.displayMode
        let previousVideoId = singleton.currentVideoId
        defer {
            singleton.tearDown()
            singleton.displayMode = previousDisplayMode
            singleton.currentVideoId = previousVideoId
        }

        let (window, hostingView) = Self.makeMiniPlayerWindow(
            playerService: playerService,
            size: NSSize(width: 320, height: 320)
        )
        defer { window.close() }

        await Self.pumpRunLoop(iterations: 15)

        #expect(!playerService.shouldHostVideoInMiniPlayer)
        #expect(Self.findSubview(ofType: VideoContainerView.self, in: hostingView) == nil)
        #expect(singleton.displayMode == .hidden)
    }

    @Test("WKWebView video mode script reveals video element and cleans up on removal")
    func wkWebViewVideoModeScriptRevealsVideoAndCleansUp() async throws {
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        let html = """
        <!DOCTYPE html>
        <html>
        <head><style>body { margin: 0; } #player-shell { width: 1px; height: 1px; overflow: hidden; }</style></head>
        <body>
            <ytmusic-app>
                <ytmusic-player-page>
                    <div id="player-shell">
                        <video id="test-video" style="width: 1px; height: 1px;"></video>
                    </div>
                </ytmusic-player-page>
            </ytmusic-app>
        </body>
        </html>
        """

        let delegate = NavigationWaitDelegate()
        webView.navigationDelegate = delegate
        webView.loadHTMLString(html, baseURL: nil)
        await delegate.waitForFinish()

        _ = try await webView.evaluateJavaScript(SingletonPlayerWebView.videoModeInjectionScriptForTesting)
        try? await Task.sleep(for: .milliseconds(50))

        let inspection = try await webView.evaluateJavaScript("""
            (function() {
                const video = document.getElementById('test-video');
                const shell = document.getElementById('player-shell');
                const style = document.getElementById('kaset-video-mode-style-v2');
                const videoRect = video.getBoundingClientRect();
                const videoStyle = getComputedStyle(video);
                return {
                    hasStyle: !!style,
                    videoHasMarker: video.classList.contains('kaset-visible'),
                    shellHasMarker: shell.classList.contains('kaset-visible'),
                    visibility: videoStyle.visibility,
                    position: videoStyle.position,
                    width: Math.round(videoRect.width),
                    height: Math.round(videoRect.height)
                };
            })();
        """) as? [String: Any]

        let info = try #require(inspection)
        #expect(info["hasStyle"] as? Bool == true)
        #expect(info["videoHasMarker"] as? Bool == true)
        #expect(info["shellHasMarker"] as? Bool == true)
        #expect(info["visibility"] as? String == "visible")
        #expect(info["position"] as? String == "fixed")
        #expect(info["width"] as? Int == 320)
        #expect(info["height"] as? Int == 240)

        _ = try await webView.evaluateJavaScript(SingletonPlayerWebView.videoModeRemovalScriptForTesting)

        let afterRemoval = try await webView.evaluateJavaScript("""
            (function() {
                return {
                    hasStyle: !!document.getElementById('kaset-video-mode-style-v2'),
                    markerCount: document.querySelectorAll('.kaset-visible').length,
                    active: window.__kasetVideoModeActive
                };
            })();
        """) as? [String: Any]

        let removed = try #require(afterRemoval)
        #expect(removed["hasStyle"] as? Bool == false)
        #expect(removed["markerCount"] as? Int == 0)
        #expect(removed["active"] as? Bool == false)
    }

    // MARK: - Helpers

    private static func makePlayerService(hasVideo: Bool) -> PlayerService {
        let playerService = PlayerService()
        let song = Song(
            id: "test-video-id",
            title: "Test Video Song",
            artists: [Artist(id: "artist-1", name: "Test Artist")],
            album: nil,
            duration: 180,
            thumbnailURL: nil,
            videoId: "test-video-id",
            hasVideo: hasVideo,
            musicVideoType: hasVideo ? .omv : .atv
        )
        playerService.currentTrack = song
        playerService.pendingPlayVideoId = song.videoId
        playerService.currentTrackHasVideo = hasVideo
        playerService.miniPlayerPanel = .expanded
        playerService.openMiniPlayer(mode: .auxiliary)
        return playerService
    }

    private static func makeMiniPlayerWindow(
        playerService: PlayerService,
        size: NSSize
    ) -> (NSWindow, NSHostingView<AnyView>) {
        let client = MockUITestYTMusicClient()
        let syncedLyricsService = SyncedLyricsService()
        let authService = AuthService()

        let contentView = MiniPlayerWindow(client: client)
            .environment(playerService)
            .environment(WebKitManager.shared)
            .environment(authService)
            .environment(FavoritesManager.shared)
            .environment(SongLikeStatusManager.shared)
            .environment(syncedLyricsService)

        let hostingView = NSHostingView(rootView: AnyView(contentView))
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentView = hostingView
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        window.orderFront(nil)
        return (window, hostingView)
    }

    private static func pumpRunLoop(iterations: Int) async {
        for _ in 0 ..< iterations {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func findSubview<T: NSView>(ofType type: T.Type, in view: NSView) -> T? {
        if let match = view as? T {
            return match
        }
        for subview in view.subviews {
            if let match = self.findSubview(ofType: type, in: subview) {
                return match
            }
        }
        return nil
    }
}

// MARK: - NavigationWaitDelegate

@MainActor
private final class NavigationWaitDelegate: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var didFinish = false

    func waitForFinish() async {
        if self.didFinish { return }
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func webView(_: WKWebView, didFinish _: WKNavigation!) {
        self.didFinish = true
        self.continuation?.resume()
        self.continuation = nil
    }
}
