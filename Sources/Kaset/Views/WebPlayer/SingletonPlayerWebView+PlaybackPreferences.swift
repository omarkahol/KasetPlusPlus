import Foundation

// MARK: - SingletonPlayerWebView Media Controls

extension SingletonPlayerWebView {
    struct MediaSessionSyncState: Equatable, Sendable, Encodable {
        struct Input {
            let state: PlayerService.PlaybackState
            let isPlaying: Bool
            let track: Song?
            let duration: TimeInterval
            let progress: TimeInterval
            let isPlayingOffline: Bool
            let hasConfirmedWebPlayback: Bool
            let routesToYouTubeVideo: Bool
        }

        let title: String
        let artist: String
        let album: String
        let artworkURL: String?
        let playbackState: String
        let duration: TimeInterval
        let playbackRate: Double
        let position: TimeInterval

        nonisolated static func desired(for input: Input) -> MediaSessionSyncState? {
            guard !input.routesToYouTubeVideo,
                  input.hasConfirmedWebPlayback,
                  !input.isPlayingOffline,
                  let track = input.track
            else {
                return nil
            }
            let artist = track.artists.map(\.name).joined(separator: ", ")
            let album = track.album?.title ?? ""
            let artworkURL = track.thumbnailURL?.absoluteString
            let playbackState = switch input.state {
            case .playing, .buffering, .loading:
                "playing"
            case .idle, .paused, .ended, .error:
                "paused"
            }
            let rawDuration = input.duration > 0 ? input.duration : (track.duration ?? 0)
            let effectiveDuration = rawDuration.isFinite && rawDuration > 0 ? rawDuration : 0
            let rate = (playbackState == "playing" && input.isPlaying) ? 1.0 : 0.0
            let sanitizedProgress = input.progress.isFinite ? max(0, input.progress) : 0
            let effectivePosition = effectiveDuration > 0
                ? min(sanitizedProgress, effectiveDuration)
                : sanitizedProgress
            return MediaSessionSyncState(
                title: track.title,
                artist: artist,
                album: album,
                artworkURL: artworkURL,
                playbackState: playbackState,
                duration: effectiveDuration,
                playbackRate: rate,
                position: effectivePosition
            )
        }

        nonisolated static func shouldSync(
            previous: MediaSessionSyncState?,
            current: MediaSessionSyncState,
            publishedAt: Date?,
            now: Date = Date()
        ) -> Bool {
            guard let previous else { return true }
            if previous.title != current.title
                || previous.artist != current.artist
                || previous.album != current.album
                || previous.artworkURL != current.artworkURL
                || previous.playbackState != current.playbackState
                || previous.duration != current.duration
                || previous.playbackRate != current.playbackRate
            {
                return true
            }
            return NowPlayingManager.shouldRepublishElapsedTime(
                publishedElapsed: previous.position,
                publishedAt: publishedAt,
                currentElapsed: current.position,
                rate: previous.playbackRate,
                now: now
            )
        }
    }

    /// Updates the authoritative MediaSession state in the singleton WebView and
    /// prevents YouTube's web JS from overwriting it while Kaset owns the track.
    func syncMediaSession(_ state: MediaSessionSyncState?) {
        self.mediaSessionSyncState = state
        guard let webView = self.webView else { return }
        let script = Self.mediaSessionSyncScript(state: state)
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    static func mediaSessionSyncScript(state: MediaSessionSyncState?) -> String {
        guard let state,
              let jsonData = try? JSONEncoder().encode(state),
              let jsonString = String(data: jsonData, encoding: .utf8)
        else {
            return """
                (function() {
                    window.__kasetOwnsMediaSession = false;
                    window.__kasetMediaSessionState = null;
                    try {
                        var ms = navigator.mediaSession;
                        if (ms) {
                            window.__kasetApplyingMediaSession = true;
                            try {
                                ms.metadata = null;
                                ms.playbackState = 'none';
                                if (typeof ms.setPositionState === 'function') {
                                    try { ms.setPositionState(); } catch (e) {}
                                }
                            } finally {
                                window.__kasetApplyingMediaSession = false;
                            }
                        }
                        if (typeof window.__kasetRefreshMediaControlStyle === 'function') {
                            window.__kasetRefreshMediaControlStyle();
                        }
                    } catch (e) {}
                })();
            """
        }

        return """
            (function() {
                var state = \(jsonString);
                window.__kasetOwnsMediaSession = true;
                window.__kasetMediaSessionState = state;
                window.__kasetApplyMediaSession = function() {
                    var current = window.__kasetMediaSessionState;
                    if (!current || !window.__kasetOwnsMediaSession) return;
                    try {
                        var ms = navigator.mediaSession;
                        if (!ms) return;
                        window.__kasetApplyingMediaSession = true;
                        try {
                            if (typeof MediaMetadata === 'function') {
                                var artwork = current.artworkURL ? [{ src: current.artworkURL }] : [];
                                ms.metadata = new MediaMetadata({
                                    title: current.title || '',
                                    artist: current.artist || '',
                                    album: current.album || '',
                                    artwork: artwork
                                });
                            }
                            ms.playbackState = current.playbackState || 'paused';
                            if (typeof ms.setPositionState === 'function' && current.duration > 0) {
                                var clampedPosition = Math.min(Math.max(0, current.position || 0), current.duration);
                                ms.setPositionState({
                                    duration: current.duration,
                                    playbackRate: current.playbackRate,
                                    position: clampedPosition
                                });
                            }
                        } finally {
                            window.__kasetApplyingMediaSession = false;
                        }
                    } catch (e) {}
                };
                if (typeof window.__kasetRefreshMediaControlStyle === 'function') {
                    window.__kasetRefreshMediaControlStyle();
                } else {
                    window.__kasetApplyMediaSession();
                }
            })();
        """
    }

    /// Updates the current page and the bootstrap state used by future page loads.
    func setMediaControlStyle(useNextPrev: Bool) {
        self.mediaControlUsesNextPrev = useNextPrev
        self.refreshInstalledUserScripts()

        guard let webView = self.webView else { return }
        let script = Self.mediaControlStyleSyncScript(useNextPrev: useNextPrev)
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    func mediaControlBootstrapScript() -> String {
        Self.mediaControlStyleBootstrapScript(useNextPrev: self.mediaControlUsesNextPrev)
    }

    /// Re-asserts Kaset's `nexttrack`/`previoustrack` media-session override immediately.
    ///
    /// The document-start `setActionHandler` wrapper keeps YouTube from overwriting
    /// Kaset-owned next/previous handlers, so normal operation relies on bounded
    /// event-driven refreshes instead of a steady animation-frame loop.
    func reassertMediaControlOverride() {
        guard self.mediaControlUsesNextPrev, let webView = self.webView else { return }
        webView.evaluateJavaScript(
            "if (typeof window.__kasetRefreshMediaControlStyle === 'function') { window.__kasetRefreshMediaControlStyle(); }",
            completionHandler: nil
        )
    }

    /// Performs a bounded re-assertion when the app enters the background.
    ///
    /// YouTube handler writes are blocked by the document-start wrapper while Kaset owns
    /// next/previous, so no steady background timer is needed.
    func beginBackgroundMediaControlReassertion() {
        guard self.mediaControlUsesNextPrev else { return }
        self.reassertMediaControlOverride()
        self.mediaControlReassertTimer?.invalidate()
        self.mediaControlReassertTimer = nil
    }

    /// Clears any legacy background re-assertion timer.
    func endBackgroundMediaControlReassertion() {
        self.mediaControlReassertTimer?.invalidate()
        self.mediaControlReassertTimer = nil
    }

    static func mediaControlStyleBootstrapScript(useNextPrev: Bool) -> String {
        let jsBoolean = useNextPrev ? "true" : "false"
        return """
            (function() {
                try {
                    localStorage.setItem('kasetUseNextPrev', '\(jsBoolean)');
                } catch (e) {}
                window.__kasetUseNextPrev = \(jsBoolean);

                // Wrap setActionHandler and MediaSession state at document start so YouTube
                // registrations cannot steal remote-command ownership or overwrite Kaset's
                // authoritative metadata/playbackState/positionState while Kaset owns the track.
                try {
                    if (typeof window.__kasetInstallingMediaControlHandlers !== 'boolean') {
                        window.__kasetInstallingMediaControlHandlers = false;
                    }
                    if (typeof window.__kasetOwnsMediaSession !== 'boolean') {
                        window.__kasetOwnsMediaSession = false;
                    }
                    if (typeof window.__kasetApplyingMediaSession !== 'boolean') {
                        window.__kasetApplyingMediaSession = false;
                    }
                    var ms = navigator.mediaSession;
                    if (ms && !ms.__kasetSetActionHandlerWrapped) {
                        var orig = ms.setActionHandler.bind(ms);
                        ms.setActionHandler = function(type, handler) {
                            var isSeekSkip = type === 'seekforward' || type === 'seekbackward';
                            var isNextPrevious = type === 'nexttrack' || type === 'previoustrack';
                            var isKasetTransport = type === 'play' || type === 'pause' || type === 'seekto';
                            if (isSeekSkip) {
                                return orig(type, null);
                            }
                            if (isNextPrevious) {
                                if (window.__kasetUseNextPrev) {
                                    if (!window.__kasetInstallingMediaControlHandlers) {
                                        return undefined;
                                    }
                                } else {
                                    return orig(type, null);
                                }
                            }
                            if (isKasetTransport
                                && window.__kasetOwnsMediaSession
                                && !window.__kasetInstallingMediaControlHandlers) {
                                return undefined;
                            }
                            return orig(type, handler);
                        };
                        ms.__kasetSetActionHandlerWrapped = true;
                    }
                    if (ms && !ms.__kasetMediaSessionStateWrapped) {
                        if (typeof ms.setPositionState === 'function') {
                            var origSetPositionState = ms.setPositionState.bind(ms);
                            ms.setPositionState = function(state) {
                                if (window.__kasetOwnsMediaSession && !window.__kasetApplyingMediaSession) {
                                    return undefined;
                                }
                                return origSetPositionState(state);
                            };
                        }
                        var proto = Object.getPrototypeOf(ms);
                        var guardMediaSessionProperty = function(propName) {
                            var desc = Object.getOwnPropertyDescriptor(ms, propName)
                                || (proto && Object.getOwnPropertyDescriptor(proto, propName));
                            if (!desc || !desc.configurable) {
                                return;
                            }
                            var backingValue = desc.value;
                            Object.defineProperty(ms, propName, {
                                configurable: true,
                                enumerable: desc.enumerable !== false,
                                get: function() {
                                    return desc.get ? desc.get.call(ms) : backingValue;
                                },
                                set: function(value) {
                                    if (window.__kasetOwnsMediaSession && !window.__kasetApplyingMediaSession) {
                                        return;
                                    }
                                    if (desc.set) {
                                        desc.set.call(ms, value);
                                    } else {
                                        backingValue = value;
                                    }
                                }
                            });
                        };
                        guardMediaSessionProperty('metadata');
                        guardMediaSessionProperty('playbackState');
                        ms.__kasetMediaSessionStateWrapped = true;
                    }
                } catch (e) {}
            })();
        """
    }

    static func mediaControlStyleSyncScript(useNextPrev: Bool) -> String {
        let jsBoolean = useNextPrev ? "true" : "false"
        let clearWebViewSkipHandlers = if useNextPrev {
            ""
        } else {
            """
                try {
                    var ms = navigator.mediaSession;
                    ms.setActionHandler('nexttrack', null);
                    ms.setActionHandler('previoustrack', null);
                    ms.setActionHandler('seekforward', null);
                    ms.setActionHandler('seekbackward', null);
                } catch (e) {}
            """
        }

        return """
            (function() {
                try {
                    localStorage.setItem('kasetUseNextPrev', '\(jsBoolean)');
                } catch (e) {}
                window.__kasetUseNextPrev = \(jsBoolean);
                if (typeof window.__kasetRefreshMediaControlStyle === 'function') {
                    window.__kasetRefreshMediaControlStyle();
                }
                \(clearWebViewSkipHandlers)
            })();
        """
    }

    static var mediaControlOverrideScript: String {
        """
        (function() {
            \(eventTimestampFunctionJS)
            const observerEpoch = (window.performance && performance.timeOrigin)
                ? performance.timeOrigin : Date.now();
            const documentID = Number(window.__kasetDocumentID || 0);
            if (typeof window.__kasetUseNextPrev !== 'boolean') {
                try {
                    window.__kasetUseNextPrev =
                        localStorage.getItem('kasetUseNextPrev') === 'true';
                } catch (e) {
                    window.__kasetUseNextPrev = false;
                }
            }

            function withKasetMediaControlInstall(action) {
                var previousFlag = window.__kasetInstallingMediaControlHandlers === true;
                window.__kasetInstallingMediaControlHandlers = true;
                try {
                    action();
                } finally {
                    window.__kasetInstallingMediaControlHandlers = previousFlag;
                }
            }

            function applyOverride() {
                var ownsMediaSession = window.__kasetOwnsMediaSession === true;
                if (!window.__kasetUseNextPrev && !ownsMediaSession) {
                    return;
                }
                try {
                    var ms = navigator.mediaSession;
                    withKasetMediaControlInstall(function() {
                        if (window.__kasetUseNextPrev) {
                            ms.setActionHandler('seekforward', null);
                            ms.setActionHandler('seekbackward', null);
                            ms.setActionHandler('nexttrack', function() {
                                window.webkit.messageHandlers.singletonPlayer
                                    .postMessage({
                                        type: 'REMOTE_NEXT',
                                        documentGeneration: window.__kasetDocumentGeneration,
                                        commandIssuedAtMilliseconds: __kasetEventTimestampMilliseconds(),
                                        observerEpoch: observerEpoch,
                                        documentID: documentID
                                    });
                            });
                            ms.setActionHandler('previoustrack', function() {
                                window.webkit.messageHandlers.singletonPlayer
                                    .postMessage({
                                        type: 'REMOTE_PREVIOUS',
                                        documentGeneration: window.__kasetDocumentGeneration,
                                        commandIssuedAtMilliseconds: __kasetEventTimestampMilliseconds(),
                                        observerEpoch: observerEpoch,
                                        documentID: documentID
                                    });
                            });
                        }
                        if (ownsMediaSession) {
                            ms.setActionHandler('play', function() {
                                window.webkit.messageHandlers.singletonPlayer
                                    .postMessage({
                                        type: 'REMOTE_PLAY',
                                        documentGeneration: window.__kasetDocumentGeneration,
                                        commandIssuedAtMilliseconds: __kasetEventTimestampMilliseconds(),
                                        observerEpoch: observerEpoch,
                                        documentID: documentID
                                    });
                            });
                            ms.setActionHandler('pause', function() {
                                window.webkit.messageHandlers.singletonPlayer
                                    .postMessage({
                                        type: 'REMOTE_PAUSE',
                                        documentGeneration: window.__kasetDocumentGeneration,
                                        commandIssuedAtMilliseconds: __kasetEventTimestampMilliseconds(),
                                        observerEpoch: observerEpoch,
                                        documentID: documentID
                                    });
                            });
                            ms.setActionHandler('seekto', function(details) {
                                var seekTime = details
                                    && typeof details.seekTime === 'number'
                                    && Number.isFinite(details.seekTime)
                                    ? Math.max(0, details.seekTime)
                                    : 0;
                                window.webkit.messageHandlers.singletonPlayer
                                    .postMessage({
                                        type: 'REMOTE_SEEK_TO',
                                        position: seekTime,
                                        documentGeneration: window.__kasetDocumentGeneration,
                                        commandIssuedAtMilliseconds: __kasetEventTimestampMilliseconds(),
                                        observerEpoch: observerEpoch,
                                        documentID: documentID
                                    });
                            });
                        }
                    });
                    if (ownsMediaSession && typeof window.__kasetApplyMediaSession === 'function') {
                        window.__kasetApplyMediaSession();
                    }
                } catch (e) {}
            }

            window.__kasetRefreshMediaControlStyle = function() {
                applyOverride();
            };

            window.__kasetRefreshMediaControlStyle();

            // Re-apply on bounded page lifecycle events where YouTube recreates the player.
            function attachVideoOverride() {
                var v = document.querySelector('video');
                if (!v || v.__kasetOverrideAttached) return;
                v.__kasetOverrideAttached = true;
                ['playing','loadedmetadata','loadeddata','canplay','seeked']
                    .forEach(function(e) { v.addEventListener(e, applyOverride); });
                applyOverride();
            }

            attachVideoOverride();
            new MutationObserver(attachVideoOverride)
                .observe(document.documentElement, {childList:true, subtree:true});
        })();
        """
    }

    // MARK: - Playback Audio Quality

    /// Updates the current page and the bootstrap state used by future page loads.
    func setPlaybackAudioQuality(_ quality: SettingsManager.PlaybackAudioQuality) {
        self.playbackAudioQuality = quality
        self.refreshInstalledUserScripts()

        guard let webView = self.webView else { return }
        let script = Self.playbackAudioQualitySyncScript(quality: quality)
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    func playbackAudioQualityBootstrapScript() -> String {
        Self.playbackAudioQualityBootstrapScript(quality: self.playbackAudioQuality)
    }
}
