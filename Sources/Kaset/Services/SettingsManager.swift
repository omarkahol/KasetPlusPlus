import AppKit
import Foundation
import Observation
import SwiftUI

extension Notification.Name {
    static let forceOriginalAudioLanguageEnabled = Notification.Name("com.sertacozercan.kaset.forceOriginalAudioLanguageEnabled")
    static let globalHotKeySettingsDidChange = Notification.Name("com.sertacozercan.kaset.globalHotKeySettingsDidChange")
    static let iCloudSyncSettingsDidChange = Notification.Name("com.sertacozercan.kaset.iCloudSyncSettingsDidChange")
}

// MARK: - TranslationLanguageOption

/// A target language option for lyrics translation.
struct TranslationLanguageOption: Identifiable, Hashable, Sendable {
    let code: String
    let displayName: String

    var id: String {
        self.code
    }
}

// MARK: - SettingsManager

/// Manages user preferences persisted via UserDefaults.
@MainActor
@Observable
final class SettingsManager {
    static let shared = SettingsManager()

    private let defaults: UserDefaults

    // MARK: - Settings Keys

    enum Keys {
        static let appSource = "settings.appSource"
        static let youTubeMusicEnabled = "settings.youTubeMusicEnabled"
        static let showNowPlayingNotifications = "settings.showNowPlayingNotifications"
        static let defaultLaunchPage = "settings.defaultLaunchPage"
        static let lastUsedPage = "settings.lastUsedPage"
        static let hapticFeedbackEnabled = "settings.hapticFeedbackEnabled"
        static let telemetryEnabled = "settings.telemetryEnabled"
        static let rememberPlaybackSettings = "settings.rememberPlaybackSettings"
        static let lastFMEnabled = "settings.lastFMEnabled"
        static let enabledServices = "settings.enabledServices"
        static let scrobblePercentThreshold = "settings.scrobblePercentThreshold"
        static let scrobbleMinSeconds = "settings.scrobbleMinSeconds"
        static let mediaControlStyle = "settings.mediaControlStyle"
        static let playbackAudioQuality = "settings.playbackAudioQuality"
        static let syncedLyricsEnabled = "settings.syncedLyricsEnabled"
        static let romanizationEnabled = "settings.romanizationEnabled"
        static let contentLanguage = "settings.contentLanguage"
        static let keepMiniPlayerOnTop = "settings.keepMiniPlayerOnTop"
        static let keepYouTubeVideoOnTop = "settings.keepYouTubeVideoOnTop"
        static let showMenuBarExtra = "settings.showMenuBarExtra"
        static let smartShuffleEnabled = "settings.smartShuffleEnabled"
        static let smartShuffleSuggestEveryN = "settings.smartShuffleSuggestEveryN"
        static let smartShuffleBurst = "settings.smartShuffleBurst"
        static let smartShuffleSuggestionsAhead = "settings.smartShuffleSuggestionsAhead"
        static let ambientBackdropEnabled = "settings.ambientBackdropEnabled"
        static let ambientBackdropStyle = "settings.ambientBackdropStyle"
        static let controlsOnVideo = "settings.controlsOnVideo"
        static let popOutVideoOnNavigateAway = "settings.popOutVideoOnNavigateAway"
        static let keepPlayingVideoOnNavigateAway = "settings.keepPlayingVideoOnNavigateAway"
        static let sponsorBlockEnabled = "settings.sponsorBlock.enabled"
        static let sponsorBlockCategories = "settings.sponsorBlock.categories"
        static let adBlockEnabled = "settings.adBlock.enabled"
        static let returnYouTubeDislikesEnabled = "settings.ryd.enabled"
        static let dearrowEnabled = "settings.dearrow.enabled"
        static let dearrowUserID = "settings.dearrow.userID"
        static let discordRichPresenceEnabled = "settings.discord.richPresence.enabled"
        static let hasCompletedInitialOnboarding = "settings.onboarding.completed"
        static let distractionFreeEnabled = "settings.distractionFree.enabled"
        static let youtubeAutoplayEnabled = "settings.youtube.autoplay.enabled"
        static let forceOriginalAudioLanguage = "settings.youtube.forceOriginalAudioLanguage"
        static let accentColorHex = "settings.accentColorHex"
        static let downloadAudioFormat = "settings.downloadAudioFormat"
        static let videoDownloadQuality = "settings.videoDownloadQuality"
        static let downloadDirectoryPath = "settings.downloadDirectoryPath"
        static let customYtdlpPath = "settings.customYtdlpPath"
        static let customFfmpegPath = "settings.customFfmpegPath"
        static let maxConcurrentDownloads = "settings.maxConcurrentDownloads"
        static let isOfflineModeEnabled = "isOfflineModeEnabled"
        static let isFastNativeStreamingEnabled = "settings.isFastNativeStreamingEnabled"
        static let crossfadeEnabled = "settings.crossfadeEnabled"
        static let crossfadeDuration = "settings.crossfadeDuration"
        static let loudnessNormalizationEnabled = "settings.loudnessNormalizationEnabled"
        static let lyricsTranslationLanguage = "settings.lyricsTranslationLanguage"
        static let iCloudSyncEnabled = "settings.iCloudSyncEnabled"
        static let globalHotKeysEnabled = "settings.globalHotKeysEnabled"
        static let globalHotKeyBindings = "settings.globalHotKeyBindings"
        #if DEBUG
            static let useLegacyMacOS15UI = "settings.debug.useLegacyMacOS15UI"
        #endif
    }

    // MARK: - Settings Properties

    /// The active content source (YouTube Music or regular YouTube).
    var appSource: AppSource {
        didSet {
            self.defaults.set(self.appSource.rawValue, forKey: Keys.appSource)
        }
    }

    /// The app-wide accent color. Drives the root `.tint(...)` (so every standard
    /// control follows) and the brand accent used by custom UI (`Self.brandAccent`
    /// in the player, watch page, etc.). Defaults to the KasetPlus brand color.
    var accentColor: Color {
        didSet {
            self.defaults.set(Self.hex(from: self.accentColor), forKey: Keys.accentColorHex)
        }
    }

    /// The default brand accent (used when the user hasn't picked a custom one).
    static var defaultAccentColor: Color {
        PackageResourceLookup.brandAccent
    }

    /// Whether a custom accent (different from the brand default) is in effect.
    var isUsingCustomAccent: Bool {
        self.defaults.string(forKey: Keys.accentColorHex) != nil
    }

    /// Restores the brand accent and forgets any custom choice.
    func resetAccentColor() {
        self.defaults.removeObject(forKey: Keys.accentColorHex)
        // Assigning re-persists the hex; remove it again so `isUsingCustomAccent`
        // reflects "default" and a fresh install stays keyless.
        self.accentColor = Self.defaultAccentColor
        self.defaults.removeObject(forKey: Keys.accentColorHex)
    }

    /// Serializes a color to a `#RRGGBB` sRGB hex string for persistence.
    static func hex(from color: Color) -> String {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .init(srgbRed: 1, green: 0, blue: 0.337, alpha: 1)
        let r = Int((ns.redComponent * 255).rounded())
        let g = Int((ns.greenComponent * 255).rounded())
        let b = Int((ns.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    /// Parses a `#RRGGBB` sRGB hex string back into a color.
    static func color(fromHex hex: String) -> Color? {
        var value = hex
        if value.hasPrefix("#") {
            value.removeFirst()
        }
        guard value.count == 6, let rgb = Int(value, radix: 16) else { return nil }
        return Color(
            .sRGB,
            red: Double((rgb >> 16) & 0xFF) / 255,
            green: Double((rgb >> 8) & 0xFF) / 255,
            blue: Double(rgb & 0xFF) / 255
        )
    }

    /// Whether the YouTube Music experience is available. When off, the Music
    /// surface, its source toggle, and the Music settings tab are hidden and the
    /// app stays on regular YouTube (feature request #8).
    var youTubeMusicEnabled: Bool {
        didSet {
            self.defaults.set(self.youTubeMusicEnabled, forKey: Keys.youTubeMusicEnabled)
            if !self.youTubeMusicEnabled, self.appSource == .music {
                self.appSource = .video
            }
        }
    }

    /// Whether to show system notifications when the track changes.
    var showNowPlayingNotifications: Bool {
        didSet {
            self.defaults.set(self.showNowPlayingNotifications, forKey: Keys.showNowPlayingNotifications)
        }
    }

    /// The default page to show when the app launches.
    var defaultLaunchPage: LaunchPage {
        didSet {
            self.defaults.set(self.defaultLaunchPage.rawValue, forKey: Keys.defaultLaunchPage)
        }
    }

    /// Whether haptic feedback is enabled.
    var hapticFeedbackEnabled: Bool {
        didSet {
            self.defaults.set(self.hapticFeedbackEnabled, forKey: Keys.hapticFeedbackEnabled)
        }
    }

    /// Whether anonymous breakage telemetry is sent (see `Telemetry`). Opt-out.
    var telemetryEnabled: Bool {
        didSet {
            self.defaults.set(self.telemetryEnabled, forKey: Keys.telemetryEnabled)
        }
    }

    /// Whether to remember shuffle/repeat settings across app restarts.
    var rememberPlaybackSettings: Bool {
        didSet {
            self.defaults.set(self.rememberPlaybackSettings, forKey: Keys.rememberPlaybackSettings)
            // Clear stale values when setting is disabled to prevent unexpected restoration
            if !self.rememberPlaybackSettings {
                self.defaults.removeObject(forKey: "playerShuffleEnabled")
                self.defaults.removeObject(forKey: "playerShuffleMode")
                self.defaults.removeObject(forKey: "playerRepeatMode")
            }
        }
    }

    /// Which buttons to show in the Now Playing widget: skip forward/backward or next/previous track.
    var mediaControlStyle: MediaControlStyle {
        didSet {
            self.defaults.set(self.mediaControlStyle.rawValue, forKey: Keys.mediaControlStyle)
        }
    }

    /// Preferred audio quality for playback through the YouTube Music WebView.
    var playbackAudioQuality: PlaybackAudioQuality {
        didSet {
            self.defaults.set(self.playbackAudioQuality.rawValue, forKey: Keys.playbackAudioQuality)
        }
    }

    /// Per-service enabled flags stored as a dictionary.
    private var enabledServices: [String: Bool] {
        didSet {
            self.defaults.set(self.enabledServices, forKey: Keys.enabledServices)
        }
    }

    /// Whether a specific scrobbling service is enabled by name.
    func isServiceEnabled(_ serviceName: String) -> Bool {
        self.enabledServices[serviceName] ?? false
    }

    /// Sets the enabled state for a specific scrobbling service by name.
    func setServiceEnabled(_ serviceName: String, _ enabled: Bool) {
        self.enabledServices[serviceName] = enabled
    }

    /// Whether Last.fm scrobbling is enabled (backward-compatible convenience).
    var lastFMEnabled: Bool {
        get { self.isServiceEnabled("Last.fm") }
        set { self.setServiceEnabled("Last.fm", newValue) }
    }

    /// Percentage of track duration required before scrobbling (0.0–1.0).
    var scrobblePercentThreshold: Double {
        didSet {
            self.defaults.set(self.scrobblePercentThreshold, forKey: Keys.scrobblePercentThreshold)
        }
    }

    /// Minimum seconds of play time before scrobbling (overrides percentage for long tracks).
    var scrobbleMinSeconds: TimeInterval {
        didSet {
            self.defaults.set(self.scrobbleMinSeconds, forKey: Keys.scrobbleMinSeconds)
        }
    }

    /// The last page the user was on (for "Last Used" option).
    var lastUsedPage: LaunchPage {
        didSet {
            self.defaults.set(self.lastUsedPage.rawValue, forKey: Keys.lastUsedPage)
        }
    }

    /// Whether synced lyrics are preferred.
    var syncedLyricsEnabled: Bool {
        didSet {
            self.defaults.set(self.syncedLyricsEnabled, forKey: Keys.syncedLyricsEnabled)
        }
    }

    /// Whether romanization of non-Latin lyrics is enabled.
    var romanizationEnabled: Bool {
        didSet {
            self.defaults.set(self.romanizationEnabled, forKey: Keys.romanizationEnabled)
        }
    }

    /// Whether the mini player floats above other windows.
    var keepMiniPlayerOnTop: Bool {
        didSet {
            self.defaults.set(self.keepMiniPlayerOnTop, forKey: Keys.keepMiniPlayerOnTop)
        }
    }

    /// Whether the popped-out YouTube video window floats above standard windows.
    var keepYouTubeVideoOnTop: Bool {
        didSet {
            self.defaults.set(self.keepYouTubeVideoOnTop, forKey: Keys.keepYouTubeVideoOnTop)
        }
    }

    /// Whether to show the native menu bar extra player item.
    var showMenuBarExtra: Bool {
        didSet {
            self.defaults.set(self.showMenuBarExtra, forKey: Keys.showMenuBarExtra)
        }
    }

    // MARK: - Smart Shuffle defaults & ranges (single source of truth)

    /// Default cadence: insert a burst of suggestions every N originals.
    static let smartShuffleSuggestEveryNDefault = 3
    /// Valid range for the insert-every-N cadence.
    static let smartShuffleSuggestEveryNRange = 1 ... 6
    /// Default number of suggestions inserted at each slot.
    static let smartShuffleBurstDefault = 1
    /// Valid range for the per-insertion burst.
    static let smartShuffleBurstRange = 1 ... 5
    /// Default number of suggestions to keep queued ahead of the current track.
    static let smartShuffleSuggestionsAheadDefault = 20
    /// Valid range for how many suggestions to keep queued ahead.
    static let smartShuffleSuggestionsAheadRange = 5 ... 100

    private static func clamp<T: Comparable>(_ value: T, to range: ClosedRange<T>) -> T {
        min(max(value, range.lowerBound), range.upperBound)
    }

    /// Whether Smart Shuffle (the third shuffle state) is available from the shuffle button.
    var smartShuffleEnabled: Bool {
        didSet {
            self.defaults.set(self.smartShuffleEnabled, forKey: Keys.smartShuffleEnabled)
        }
    }

    /// Smart Shuffle interleave cadence: insert a burst of suggestions every N songs (1...6).
    var smartShuffleSuggestEveryN: Int {
        didSet {
            let clamped = Self.clamp(self.smartShuffleSuggestEveryN, to: Self.smartShuffleSuggestEveryNRange)
            if clamped != self.smartShuffleSuggestEveryN {
                self.smartShuffleSuggestEveryN = clamped
            }
            self.defaults.set(clamped, forKey: Keys.smartShuffleSuggestEveryN)
        }
    }

    /// Smart Shuffle burst: how many suggestions to insert at each slot (1...5).
    var smartShuffleBurst: Int {
        didSet {
            let clamped = Self.clamp(self.smartShuffleBurst, to: Self.smartShuffleBurstRange)
            if clamped != self.smartShuffleBurst {
                self.smartShuffleBurst = clamped
            }
            self.defaults.set(clamped, forKey: Keys.smartShuffleBurst)
        }
    }

    /// Smart Shuffle: how many suggestions to keep queued ahead of the current track (5...100).
    var smartShuffleSuggestionsAhead: Int {
        didSet {
            let clamped = Self.clamp(self.smartShuffleSuggestionsAhead, to: Self.smartShuffleSuggestionsAheadRange)
            if clamped != self.smartShuffleSuggestionsAhead {
                self.smartShuffleSuggestionsAhead = clamped
            }
            self.defaults.set(clamped, forKey: Keys.smartShuffleSuggestionsAhead)
        }
    }

    /// Whether the ambient color backdrop is shown on the YouTube watch page.
    /// Applies to regular YouTube videos only, not the Music experience.
    var ambientBackdropEnabled: Bool {
        didSet {
            self.defaults.set(self.ambientBackdropEnabled, forKey: Keys.ambientBackdropEnabled)
        }
    }

    /// Whether playback controls are shown on the video itself (YouTube-style)
    /// instead of the docked bar, on the YouTube watch page.
    var controlsOnVideoEnabled: Bool {
        didSet {
            self.defaults.set(self.controlsOnVideoEnabled, forKey: Keys.controlsOnVideo)
        }
    }

    /// Whether YouTube videos automatically switch to their original audio track
    /// instead of auto-dubbed tracks when multiple audio tracks are available.
    var forceOriginalAudioLanguage: Bool {
        didSet {
            self.defaults.set(self.forceOriginalAudioLanguage, forKey: Keys.forceOriginalAudioLanguage)
            if self.forceOriginalAudioLanguage, !oldValue {
                NotificationCenter.default.post(name: .forceOriginalAudioLanguageEnabled, object: nil)
            }
        }
    }

    /// The chosen ambient backdrop style when the feature is enabled.
    var ambientBackdropStyle: AmbientBackdropStyle {
        didSet {
            self.defaults.set(self.ambientBackdropStyle.rawValue, forKey: Keys.ambientBackdropStyle)
        }
    }

    /// Whether a playing YouTube video pops out into the floating window when
    /// the user navigates away from the inline watch view. When disabled,
    /// playback stops instead. Applies to regular YouTube videos only, not the
    /// Music experience.
    var popOutVideoOnNavigateAway: Bool {
        didSet {
            self.defaults.set(self.popOutVideoOnNavigateAway, forKey: Keys.popOutVideoOnNavigateAway)
        }
    }

    /// Whether a playing YouTube video keeps playing docked — controlled from
    /// the bottom player bar, with no floating pop-out window — when the user
    /// navigates away from the inline watch view. When on, this takes precedence
    /// over `popOutVideoOnNavigateAway`; the user returns to the video from the
    /// bar. Off by default so existing behavior is unchanged. Regular YouTube
    /// videos only, not the Music experience.
    var keepPlayingVideoOnNavigateAway: Bool {
        didSet {
            self.defaults.set(self.keepPlayingVideoOnNavigateAway, forKey: Keys.keepPlayingVideoOnNavigateAway)
        }
    }

    /// Whether SponsorBlock auto-skip is enabled for YouTube videos.
    var sponsorBlockEnabled: Bool {
        didSet {
            self.defaults.set(self.sponsorBlockEnabled, forKey: Keys.sponsorBlockEnabled)
        }
    }

    /// SponsorBlock categories to skip (e.g. sponsor, selfpromo, intro).
    var sponsorBlockCategories: [String] {
        didSet {
            self.defaults.set(self.sponsorBlockCategories, forKey: Keys.sponsorBlockCategories)
        }
    }

    /// Whether the built-in ad blocker is enabled. Blocks ad/tracking domains
    /// in all WebViews and auto-skips YouTube in-video ads.
    var adBlockEnabled: Bool {
        didSet {
            self.defaults.set(self.adBlockEnabled, forKey: Keys.adBlockEnabled)
        }
    }

    /// Whether Return YouTube Dislikes is enabled. Shows dislike counts
    /// fetched from the RYD API next to the dislike button in the player bar.
    var returnYouTubeDislikesEnabled: Bool {
        didSet {
            self.defaults.set(self.returnYouTubeDislikesEnabled, forKey: Keys.returnYouTubeDislikesEnabled)
        }
    }

    /// Whether Discord Rich Presence is enabled. Publishes the current track
    /// or video to the local Discord client over its IPC socket (issue #34).
    var discordRichPresenceEnabled: Bool {
        didSet {
            self.defaults.set(self.discordRichPresenceEnabled, forKey: Keys.discordRichPresenceEnabled)
        }
    }

    /// Whether DeArrow is enabled. Replaces clickbait video titles with
    /// community-submitted accurate titles from the DeArrow API.
    var dearrowEnabled: Bool {
        didSet {
            self.defaults.set(self.dearrowEnabled, forKey: Keys.dearrowEnabled)
        }
    }

    /// Persistent local user ID for DeArrow title voting & submissions.
    /// Lazily generates and persists a 36-character UUID string on first use.
    var dearrowUserID: String {
        if let existing = self.defaults.string(forKey: Keys.dearrowUserID), existing.count >= 30 {
            return existing
        }
        let generated = UUID().uuidString
        self.defaults.set(generated, forKey: Keys.dearrowUserID)
        return generated
    }

    /// Distraction-free mode: hides the comments and the related-videos rail on
    /// the YouTube watch page so only the video and its metadata remain.
    var distractionFreeEnabled: Bool {
        didSet {
            self.defaults.set(self.distractionFreeEnabled, forKey: Keys.distractionFreeEnabled)
        }
    }

    /// YouTube-style autoplay: when a video finishes, automatically play the next
    /// suggested (up-next) video. Off by default; the fork otherwise stops at the
    /// end (YouTube's own autonav is always disabled).
    var youtubeAutoplayEnabled: Bool {
        didSet {
            self.defaults.set(self.youtubeAutoplayEnabled, forKey: Keys.youtubeAutoplayEnabled)
        }
    }

    /// Whether the one-time first-launch onboarding (the addons walkthrough)
    /// has been completed. The full onboarding — changelog → Continue → Addons →
    /// Done — is shown only once, on first launch. Later versions surface just the
    /// changelog (What's New), without the addons step.
    var hasCompletedInitialOnboarding: Bool {
        didSet {
            self.defaults.set(self.hasCompletedInitialOnboarding, forKey: Keys.hasCompletedInitialOnboarding)
        }
    }

    /// Available SponsorBlock segment categories.
    static let sponsorBlockCategoryOptions: [(id: String, label: String)] = [
        ("sponsor", String(localized: "Sponsor")),
        ("selfpromo", String(localized: "Self-promotion")),
        ("interaction", String(localized: "Interaction Reminder")),
        ("intro", String(localized: "Intro")),
        ("outro", String(localized: "Outro")),
        ("preview", String(localized: "Preview / Recap")),
        ("music_offtopic", String(localized: "Non-Music")),
        ("filler", String(localized: "Filler")),
    ]

    /// The style the YouTube watch page should actually render: the chosen
    /// style when enabled, `.off` when the feature is disabled.
    var resolvedAmbientStyle: AmbientBackdropStyle {
        self.ambientBackdropEnabled ? self.ambientBackdropStyle : .off
    }

    /// The language used for the app interface and API content.
    var contentLanguage: ContentLanguage {
        didSet {
            self.defaults.set(self.contentLanguage.rawValue, forKey: Keys.contentLanguage)
            AppLocalization.setLanguage(self.contentLanguage.languageCode)
            APICache.shared.invalidateAll()
        }
    }

    #if DEBUG
        /// Debug-only switch that forces the app to render macOS 15 fallback UI on newer OS versions.
        var useLegacyMacOS15UI: Bool {
            didSet {
                self.defaults.set(self.useLegacyMacOS15UI, forKey: Keys.useLegacyMacOS15UI)
            }
        }
    #else
        /// Release builds always use the native UI for the host OS.
        let useLegacyMacOS15UI = false
    #endif

    /// Preferred audio quality/format for offline downloads.
    var downloadAudioFormat: DownloadAudioFormat {
        didSet {
            self.defaults.set(self.downloadAudioFormat.rawValue, forKey: Keys.downloadAudioFormat)
        }
    }

    /// Preferred video quality for offline downloads.
    var videoDownloadQuality: VideoDownloadQuality {
        didSet {
            self.defaults.set(self.videoDownloadQuality.rawValue, forKey: Keys.videoDownloadQuality)
        }
    }

    /// Custom download directory path on disk.
    var downloadDirectoryPath: String {
        didSet {
            self.defaults.set(self.downloadDirectoryPath, forKey: Keys.downloadDirectoryPath)
        }
    }

    /// Resolved URL of the download directory.
    var resolvedDownloadDirectory: URL {
        URL(fileURLWithPath: self.downloadDirectoryPath, isDirectory: true)
    }

    /// User-specified custom path to yt-dlp binary (if any).
    var customYtdlpPath: String {
        didSet {
            self.defaults.set(self.customYtdlpPath, forKey: Keys.customYtdlpPath)
        }
    }

    /// User-specified custom path to ffmpeg binary (if any).
    var customFfmpegPath: String {
        didSet {
            self.defaults.set(self.customFfmpegPath, forKey: Keys.customFfmpegPath)
        }
    }

    /// Maximum concurrent downloads allowed at once (1...5).
    var maxConcurrentDownloads: Int {
        didSet {
            let clamped = min(max(self.maxConcurrentDownloads, 1), 5)
            if clamped != self.maxConcurrentDownloads {
                self.maxConcurrentDownloads = clamped
            }
            self.defaults.set(clamped, forKey: Keys.maxConcurrentDownloads)
        }
    }

    /// Whether Offline Mode is enabled. When enabled, only downloaded tracks will play natively via AVPlayer.
    var isOfflineModeEnabled: Bool {
        didSet {
            self.defaults.set(self.isOfflineModeEnabled, forKey: Keys.isOfflineModeEnabled)
        }
    }

    /// Whether fast native audio streaming (bypassing WebView via yt-dlp) is enabled.
    var isFastNativeStreamingEnabled: Bool {
        didSet {
            self.defaults.set(self.isFastNativeStreamingEnabled, forKey: Keys.isFastNativeStreamingEnabled)
        }
    }

    // MARK: - Audio & Crossfade Defaults

    /// Default crossfade duration in seconds.
    static let crossfadeDurationDefault: Double = 4.0
    /// Valid crossfade duration range in seconds (1...12).
    static let crossfadeDurationRange: ClosedRange<Double> = 1.0 ... 12.0

    /// Curated target languages for lyrics translation.
    static let supportedTranslationLanguages: [TranslationLanguageOption] = [
        TranslationLanguageOption(code: "en", displayName: "English"),
        TranslationLanguageOption(code: "es", displayName: "Español"),
        TranslationLanguageOption(code: "fr", displayName: "Français"),
        TranslationLanguageOption(code: "de", displayName: "Deutsch"),
        TranslationLanguageOption(code: "it", displayName: "Italiano"),
        TranslationLanguageOption(code: "pt", displayName: "Português"),
        TranslationLanguageOption(code: "ja", displayName: "日本語"),
        TranslationLanguageOption(code: "ko", displayName: "한국어"),
        TranslationLanguageOption(code: "zh-Hans", displayName: "简体中文"),
        TranslationLanguageOption(code: "zh-Hant", displayName: "繁體中文"),
        TranslationLanguageOption(code: "ar", displayName: "العربية"),
        TranslationLanguageOption(code: "ru", displayName: "Русский"),
        TranslationLanguageOption(code: "hi", displayName: "हिन्दी"),
        TranslationLanguageOption(code: "tr", displayName: "Türkçe"),
        TranslationLanguageOption(code: "nl", displayName: "Nederlands"),
        TranslationLanguageOption(code: "pl", displayName: "Polski"),
        TranslationLanguageOption(code: "sv", displayName: "Svenska"),
        TranslationLanguageOption(code: "uk", displayName: "Українська"),
        TranslationLanguageOption(code: "id", displayName: "Bahasa Indonesia"),
        TranslationLanguageOption(code: "he", displayName: "עברית"),
        TranslationLanguageOption(code: "vi", displayName: "Tiếng Việt"),
        TranslationLanguageOption(code: "th", displayName: "ไทย"),
        TranslationLanguageOption(code: "el", displayName: "Ελληνικά"),
        TranslationLanguageOption(code: "cs", displayName: "Čeština"),
        TranslationLanguageOption(code: "da", displayName: "Dansk"),
        TranslationLanguageOption(code: "fi", displayName: "Suomi"),
        TranslationLanguageOption(code: "nb", displayName: "Norsk"),
        TranslationLanguageOption(code: "ro", displayName: "Română"),
    ]

    /// Whether audio crossfade between tracks is enabled.
    var crossfadeEnabled: Bool {
        didSet {
            self.defaults.set(self.crossfadeEnabled, forKey: Keys.crossfadeEnabled)
        }
    }

    /// Duration of the crossfade transition in seconds (clamped to 1...12).
    var crossfadeDuration: Double {
        didSet {
            let clamped = Self.clamp(self.crossfadeDuration, to: Self.crossfadeDurationRange)
            if clamped != self.crossfadeDuration {
                self.crossfadeDuration = clamped
            }
            self.defaults.set(clamped, forKey: Keys.crossfadeDuration)
        }
    }

    /// Whether loudness normalization is enabled during playback.
    var loudnessNormalizationEnabled: Bool {
        didSet {
            self.defaults.set(self.loudnessNormalizationEnabled, forKey: Keys.loudnessNormalizationEnabled)
        }
    }

    /// BCP-47 language code for lyrics translation (default `"en"`).
    var lyricsTranslationLanguage: String {
        didSet {
            let trimmed = self.lyricsTranslationLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolved = trimmed.isEmpty ? "en" : trimmed
            if resolved != self.lyricsTranslationLanguage {
                self.lyricsTranslationLanguage = resolved
            }
            self.defaults.set(resolved, forKey: Keys.lyricsTranslationLanguage)
        }
    }

    /// Whether iCloud sync via `NSUbiquitousKeyValueStore` is enabled.
    var iCloudSyncEnabled: Bool {
        didSet {
            self.defaults.set(self.iCloudSyncEnabled, forKey: Keys.iCloudSyncEnabled)
            if self.iCloudSyncEnabled != oldValue {
                NotificationCenter.default.post(name: .iCloudSyncSettingsDidChange, object: nil)
            }
        }
    }

    /// Whether system-wide global keyboard shortcuts are enabled.
    var globalHotKeysEnabled: Bool {
        didSet {
            self.defaults.set(self.globalHotKeysEnabled, forKey: Keys.globalHotKeysEnabled)
            if self.globalHotKeysEnabled != oldValue {
                NotificationCenter.default.post(name: .globalHotKeySettingsDidChange, object: nil)
            }
        }
    }

    /// Custom global hotkey bindings keyed by `GlobalHotKeyAction.rawValue`.
    var globalHotKeyBindings: [String: GlobalHotKeyBinding] {
        didSet {
            if let data = try? JSONEncoder().encode(self.globalHotKeyBindings) {
                self.defaults.set(data, forKey: Keys.globalHotKeyBindings)
            }
            if self.globalHotKeyBindings != oldValue {
                NotificationCenter.default.post(name: .globalHotKeySettingsDidChange, object: nil)
            }
        }
    }

    // MARK: - Initialization

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Load persisted settings or use defaults
        self.showNowPlayingNotifications = defaults.object(forKey: Keys.showNowPlayingNotifications) as? Bool ?? true
        self.isOfflineModeEnabled = defaults.object(forKey: Keys.isOfflineModeEnabled) as? Bool ?? false
        self.isFastNativeStreamingEnabled = defaults.object(forKey: Keys.isFastNativeStreamingEnabled) as? Bool ?? false
        self.crossfadeEnabled = defaults.object(forKey: Keys.crossfadeEnabled) as? Bool ?? false
        self.crossfadeDuration = Self.clamp(
            defaults.object(forKey: Keys.crossfadeDuration) as? Double ?? Self.crossfadeDurationDefault,
            to: Self.crossfadeDurationRange
        )
        self.loudnessNormalizationEnabled = defaults.object(forKey: Keys.loudnessNormalizationEnabled) as? Bool ?? false
        self.lyricsTranslationLanguage = Self.nonEmptyString(from: defaults, key: Keys.lyricsTranslationLanguage, default: "en")
        self.iCloudSyncEnabled = defaults.object(forKey: Keys.iCloudSyncEnabled) as? Bool ?? true
        self.globalHotKeysEnabled = defaults.object(forKey: Keys.globalHotKeysEnabled) as? Bool ?? false
        self.globalHotKeyBindings = Self.decodeHotKeyBindings(from: defaults)
        if let rawValue = defaults.string(forKey: Keys.lastUsedPage),
           let page = LaunchPage(rawValue: rawValue)
        {
            self.lastUsedPage = page
        } else {
            self.lastUsedPage = .home
        }
        self.hapticFeedbackEnabled = defaults.object(forKey: Keys.hapticFeedbackEnabled) as? Bool ?? true
        self.telemetryEnabled = defaults.object(forKey: Keys.telemetryEnabled) as? Bool ?? true
        self.rememberPlaybackSettings = defaults.object(forKey: Keys.rememberPlaybackSettings) as? Bool ?? false

        // Load per-service enabled flags, migrating from legacy lastFMEnabled if needed
        self.enabledServices = Self.loadEnabledServices(from: defaults)
        self.scrobblePercentThreshold = defaults.object(forKey: Keys.scrobblePercentThreshold) as? Double ?? 0.5
        self.scrobbleMinSeconds = defaults.object(forKey: Keys.scrobbleMinSeconds) as? Double ?? 240
        self.syncedLyricsEnabled = defaults.object(forKey: Keys.syncedLyricsEnabled) as? Bool ?? true
        self.romanizationEnabled = defaults.object(forKey: Keys.romanizationEnabled) as? Bool ?? true
        self.keepMiniPlayerOnTop = defaults.object(forKey: Keys.keepMiniPlayerOnTop) as? Bool ?? false
        // Default on: the fork's pop-out has always floated on top; the toggle lets users turn it off.
        self.keepYouTubeVideoOnTop = defaults.object(forKey: Keys.keepYouTubeVideoOnTop) as? Bool ?? true
        self.showMenuBarExtra = defaults.object(forKey: Keys.showMenuBarExtra) as? Bool ?? true
        self.smartShuffleEnabled = defaults.object(forKey: Keys.smartShuffleEnabled) as? Bool ?? true
        // Property observers do not fire for assignments in init, so clamp persisted values here too.
        self.smartShuffleSuggestEveryN = Self.clamp(
            defaults.object(forKey: Keys.smartShuffleSuggestEveryN) as? Int ?? Self.smartShuffleSuggestEveryNDefault,
            to: Self.smartShuffleSuggestEveryNRange
        )
        self.smartShuffleBurst = Self.clamp(
            defaults.object(forKey: Keys.smartShuffleBurst) as? Int ?? Self.smartShuffleBurstDefault,
            to: Self.smartShuffleBurstRange
        )
        self.smartShuffleSuggestionsAhead = Self.clamp(
            defaults.object(forKey: Keys.smartShuffleSuggestionsAhead) as? Int ?? Self.smartShuffleSuggestionsAheadDefault,
            to: Self.smartShuffleSuggestionsAheadRange
        )
        self.ambientBackdropEnabled = defaults.object(forKey: Keys.ambientBackdropEnabled) as? Bool ?? true
        self.controlsOnVideoEnabled = defaults.object(forKey: Keys.controlsOnVideo) as? Bool ?? true
        self.forceOriginalAudioLanguage = defaults.object(forKey: Keys.forceOriginalAudioLanguage) as? Bool ?? false
        self.popOutVideoOnNavigateAway = defaults.object(forKey: Keys.popOutVideoOnNavigateAway) as? Bool ?? true
        self.keepPlayingVideoOnNavigateAway = defaults.object(forKey: Keys.keepPlayingVideoOnNavigateAway) as? Bool ?? false
        self.sponsorBlockEnabled = defaults.object(forKey: Keys.sponsorBlockEnabled) as? Bool ?? false
        self.sponsorBlockCategories = defaults.object(forKey: Keys.sponsorBlockCategories) as? [String] ?? ["sponsor", "selfpromo", "interaction"]
        self.adBlockEnabled = defaults.object(forKey: Keys.adBlockEnabled) as? Bool ?? false
        self.returnYouTubeDislikesEnabled = defaults.object(forKey: Keys.returnYouTubeDislikesEnabled) as? Bool ?? false
        self.dearrowEnabled = defaults.object(forKey: Keys.dearrowEnabled) as? Bool ?? false
        self.discordRichPresenceEnabled = defaults.object(forKey: Keys.discordRichPresenceEnabled) as? Bool ?? false
        self.hasCompletedInitialOnboarding = defaults.object(forKey: Keys.hasCompletedInitialOnboarding) as? Bool ?? false
        self.distractionFreeEnabled = defaults.object(forKey: Keys.distractionFreeEnabled) as? Bool ?? false
        self.youtubeAutoplayEnabled = defaults.object(forKey: Keys.youtubeAutoplayEnabled) as? Bool ?? false
        #if DEBUG
            self.useLegacyMacOS15UI = defaults.object(forKey: Keys.useLegacyMacOS15UI) as? Bool ?? false
        #endif

        self.mediaControlStyle = Self.enumSetting(from: defaults, key: Keys.mediaControlStyle, default: .nextPreviousTrack)
        self.playbackAudioQuality = Self.enumSetting(from: defaults, key: Keys.playbackAudioQuality, default: .auto)
        self.downloadAudioFormat = Self.enumSetting(from: defaults, key: Keys.downloadAudioFormat, default: .bestAudio)
        self.videoDownloadQuality = Self.enumSetting(from: defaults, key: Keys.videoDownloadQuality, default: .best)

        self.downloadDirectoryPath = defaults.string(forKey: Keys.downloadDirectoryPath) ?? Self.defaultDownloadDirectory.path
        self.customYtdlpPath = defaults.string(forKey: Keys.customYtdlpPath) ?? ""
        self.customFfmpegPath = defaults.string(forKey: Keys.customFfmpegPath) ?? ""
        self.maxConcurrentDownloads = defaults.object(forKey: Keys.maxConcurrentDownloads) as? Int ?? 3

        // Persist every choice, including `.off` — previously `.off` was
        // dropped on load and silently reverted to `.live` each launch.
        self.ambientBackdropStyle = Self.enumSetting(from: defaults, key: Keys.ambientBackdropStyle, default: .live)
        self.defaultLaunchPage = Self.enumSetting(from: defaults, key: Keys.defaultLaunchPage, default: .home)
        self.contentLanguage = Self.enumSetting(from: defaults, key: Keys.contentLanguage, default: .system)

        let musicEnabled = defaults.object(forKey: Keys.youTubeMusicEnabled) as? Bool ?? true
        self.youTubeMusicEnabled = musicEnabled

        if !musicEnabled {
            // Music disabled → always land on YouTube regardless of the saved source.
            self.appSource = .video
        } else if let rawValue = defaults.string(forKey: Keys.appSource),
                  let source = AppSource(rawValue: rawValue)
        {
            self.appSource = source
        } else {
            self.appSource = .music
        }

        if let hex = defaults.string(forKey: Keys.accentColorHex),
           let color = Self.color(fromHex: hex)
        {
            self.accentColor = color
        } else {
            self.accentColor = Self.defaultAccentColor
        }

        AppLocalization.setLanguage(self.contentLanguage.languageCode)

        // Persist migration from legacy lastFMEnabled key (must run after all properties initialized)
        if defaults.object(forKey: Keys.enabledServices) == nil,
           defaults.object(forKey: Keys.lastFMEnabled) != nil
        {
            defaults.set(self.enabledServices, forKey: Keys.enabledServices)
            defaults.removeObject(forKey: Keys.lastFMEnabled)
        }
    }

    // MARK: - Helpers

    private static func loadEnabledServices(from defaults: UserDefaults) -> [String: Bool] {
        if let stored = defaults.dictionary(forKey: Keys.enabledServices) as? [String: Bool] {
            return stored
        }
        if let legacyEnabled = defaults.object(forKey: Keys.lastFMEnabled) as? Bool {
            return ["Last.fm": legacyEnabled]
        }
        return [:]
    }

    private static func nonEmptyString(from defaults: UserDefaults, key: String, default defaultValue: String) -> String {
        let value = defaults.string(forKey: key)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? defaultValue : value
    }

    private static func decodeHotKeyBindings(from defaults: UserDefaults) -> [String: GlobalHotKeyBinding] {
        guard let data = defaults.data(forKey: Keys.globalHotKeyBindings),
              let decoded = try? JSONDecoder().decode([String: GlobalHotKeyBinding].self, from: data)
        else { return [:] }
        return decoded
    }

    private static func enumSetting<T: RawRepresentable>(
        from defaults: UserDefaults,
        key: String,
        default defaultValue: T
    ) -> T where T.RawValue == String {
        guard let rawValue = defaults.string(forKey: key),
              let value = T(rawValue: rawValue)
        else { return defaultValue }
        return value
    }

    // MARK: - Computed Properties

    /// Returns the page to navigate to on launch based on settings.
    var launchPage: LaunchPage {
        switch self.defaultLaunchPage {
        case .lastUsed:
            self.lastUsedPage
        default:
            self.defaultLaunchPage
        }
    }

    /// Returns the NavigationItem to use on app launch.
    var launchNavigationItem: NavigationItem {
        self.launchPage.navigationItem
    }
}
