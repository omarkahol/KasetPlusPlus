# Feature backlog — to review together

Notes for features discussed on 2026-07-21. Telemetry + localization tooling shipped on
`feature/telemetry-and-loc-tooling`, and items 1–3 below have since been implemented.

---

## 1. Offline music downloads — ✅ Implemented

Implemented via `DownloadManager` (`Sources/Kaset/Services/DownloadManager.swift`),
`YouTubeDownloadService` (`Sources/Kaset/Services/YouTubeDownloadService.swift`), and local
`AVPlayer` playback integration (`NativeAudioPlayer` / `NativeVideoPlayer`).

**Original notes:** playback today runs through a hidden WebView
(YouTube/InnerTube stream). Playing a *local* file is a completely different
path (AVPlayer) that has to integrate with the queue, Now Playing, scrobbling,
and the mini-player. `YouTubeDownloadService` (yt-dlp) already fetches *video*
files, so the download half is mostly there; the missing half is a **local
playback engine + a "Downloaded" library**.

**Sketch:**
- Reuse `YouTubeDownloadService` to grab audio-only (`-f bestaudio`, m4a).
- Store under Application Support `Kaset/Downloads/<videoId>.m4a` + a small JSON
  index (title, artist, artwork, duration).
- Add an `AVPlayer`-backed source to `PlaybackArbiter` so a downloaded track
  plays locally instead of via WebView. This is the real work.
- A "Downloaded" section in the library; a download button on the track menu.

**Open questions for us:** ToS/legal stance (it's YouTube content); storage caps
/ eviction; do we download *audio* or reuse existing video files? Start with
"download audio + play locally for tracks already saved", skip playlists v1.

## 2. Menu-bar Now Playing — ✅ Implemented

Implemented using `MenuBarExtra(isInserted: self.$settings.showMenuBarExtra)` in
`Sources/Kaset/KasetApp.swift`, backed by `SettingsManager.showMenuBarExtra` and
toggled via "Show Menu Bar Extra" in `Sources/Kaset/Views/GeneralSettingsView.swift`.

## 3. iCloud sync of settings/queue — ✅ Implemented

Implemented via `ICloudSyncService` (`Sources/Kaset/Services/ICloudSyncService.swift`)
using `NSUbiquitousKeyValueStore` to synchronize sidebar pins, favorites, EQ settings,
and key app preferences (`SettingsManager.iCloudSyncEnabled`). Note that distribution
signing still requires an Apple Developer iCloud entitlement/container.

**Queue:** skipped for v1 (large, changes constantly, and cross-device queue sync is finicky).

## 4. Community translation platform — use a service, don't build one

Building a translate-and-auto-PR web app is a lot (GitHub token, PR creation,
UI). The lazy, correct answer is an existing OSS-tier service that already does
String Catalog + GitHub:
- **Crowdin** (free for OSS) or **Weblate** (free hosted for libre projects).
- Connect the repo, point it at `Localizable.xcstrings`, and it opens PRs when
  translators submit. Contributors get a web UI; you review PRs.

**What I already shipped to help:** `Scripts/check-localization.py` reports
per-language coverage and which `String(localized:)` keys are missing from the
catalog (currently 80). Run it in CI to stop new English-only strings from
shipping. **Your move:** pick Crowdin vs Weblate and create the project (needs
your account) — then I wire the config + a CI check.
