import AppKit
import Carbon.HIToolbox
import SwiftUI

// MARK: - GeneralSettingsView

/// Settings view for general app preferences.
struct GeneralSettingsView: View {
    @Environment(AuthService.self) private var authService
    @State private var settings = SettingsManager.shared
    @State private var iCloudSync = ICloudSyncService.shared
    @State private var hotKeyService = GlobalHotKeyService.shared
    @State private var recordingAction: GlobalHotKeyAction?
    @State private var cacheSize: String = .init(localized: "Calculating...")
    @State private var isClearing = false
    @State private var signOutFailurePresented = false

    /// The updater service for managing app updates.
    var updaterService: UpdaterService

    var body: some View {
        @Bindable var updater = self.updaterService

        Form {
            // MARK: - Account Section

            Section {
                // Account status
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "Account"))
                            .font(.headline)
                        Text(self.accountStatusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if self.authService.state.isLoggedIn {
                        Button(String(localized: "Sign Out")) {
                            Task {
                                if await self.authService.signOut() == false {
                                    self.signOutFailurePresented = true
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text(String(localized: "Account"))
            }

            // MARK: - Behavior Section

            Section {
                // Show YouTube Music (feature request #8: YouTube-only mode)
                Toggle(String(localized: "Show YouTube Music"), isOn: self.$settings.youTubeMusicEnabled)
                    .help(String(localized: "Show the YouTube Music experience and its source toggle. Turn this off to use Kaset++ for YouTube only."))

                // Haptic Feedback
                Toggle("Haptic Feedback", isOn: self.$settings.hapticFeedbackEnabled)
                    .help(String(localized: "Provide tactile feedback for actions on Force Touch trackpads"))

                // Show Menu Bar Extra
                Toggle(String(localized: "Show Menu Bar Extra"), isOn: self.$settings.showMenuBarExtra)
                    .help(String(localized: "Display a player icon and popover in the macOS menu bar."))

                // Default Launch Page — every option is a YouTube Music page, and
                // YouTube-only mode always opens YouTube, so hide it when Music is
                // disabled (feature request #8).
                if self.settings.youTubeMusicEnabled {
                    Picker(String(localized: "Default Page on Launch"), selection: self.$settings.defaultLaunchPage) {
                        ForEach(SettingsManager.LaunchPage.allCases) { page in
                            Text(page.displayName).tag(page)
                        }
                    }
                }
            } header: {
                Text(String(localized: "Behavior"))
            }

            // MARK: - Appearance Section

            Section {
                HStack {
                    ColorPicker(
                        String(localized: "Accent Color"),
                        selection: self.$settings.accentColor,
                        supportsOpacity: false
                    )
                    if self.settings.isUsingCustomAccent {
                        Spacer()
                        Button(String(localized: "Reset")) {
                            self.settings.resetAccentColor()
                        }
                    }
                }
                .help(String(localized: "Choose the accent color used across the app's buttons, highlights, and controls."))
            } header: {
                Text(String(localized: "Appearance"))
            }

            // MARK: - Privacy Section

            Section {
                Toggle(String(localized: "Share anonymous diagnostics"), isOn: self.$settings.telemetryEnabled)
            } header: {
                Text(String(localized: "Privacy"))
            } footer: {
                Text(String(localized: "When something breaks while loading data from YouTube, Kaset++ sends an anonymous report — no account, no personal data, no listening history — so it can be fixed quickly. You can turn this off at any time."))
            }

            // MARK: - Language Section

            Section {
                // Content Language
                Picker(String(localized: "Content Language"), selection: self.$settings.contentLanguage) {
                    ForEach(SettingsManager.ContentLanguage.allCases) { language in
                        Text(language.displayName).tag(language)
                    }
                }
                .help(String(localized: "Choose the language for content and search results from YouTube Music"))
            } header: {
                Text(String(localized: "Language"))
            }

            // MARK: - Storage Section

            Section {
                // Image Cache
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "Image Cache"))
                        Text(self.cacheSize)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(self.isClearing ? String(localized: "Clearing...") : String(localized: "Clear Cache")) {
                        Task {
                            await self.clearCache()
                        }
                    }
                    .disabled(self.isClearing)
                }
                .padding(.vertical, 4)
            } header: {
                Text(String(localized: "Storage"))
            }

            // MARK: - iCloud Sync Section

            Section {
                Toggle(String(localized: "Sync with iCloud"), isOn: self.$settings.iCloudSyncEnabled)
                    .help(String(localized: "Sync pinned sidebar items, favorites, equalizer settings, and preferences across your Macs via iCloud."))

                if self.settings.iCloudSyncEnabled {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "iCloud Status"))
                            if let lastSynced = self.iCloudSync.lastSyncedAt {
                                Text("Last synced: \(lastSynced, format: .relative(presentation: .named))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text(String(localized: "Ready to sync"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button(self.iCloudSync.isSyncing ? String(localized: "Syncing...") : String(localized: "Sync Now")) {
                            self.iCloudSync.syncNow()
                        }
                        .disabled(self.iCloudSync.isSyncing)
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text(String(localized: "iCloud Sync"))
            }

            // MARK: - Global Keyboard Shortcuts Section

            Section {
                Toggle(String(localized: "Enable Global Keyboard Shortcuts"), isOn: self.$settings.globalHotKeysEnabled)
                    .help(String(localized: "Trigger playback, lyrics, mini player, and the command bar even when Kaset++ is in the background."))

                if self.settings.globalHotKeysEnabled {
                    ForEach(GlobalHotKeyAction.allCases) { action in
                        HStack {
                            Text(action.displayName)
                            Spacer()
                            HotKeyRecorderButton(
                                binding: self.hotKeyService.binding(for: action),
                                isRecording: self.recordingAction == action,
                                onStartRecording: {
                                    self.recordingAction = action
                                },
                                onCapture: { binding in
                                    self.hotKeyService.setBinding(binding, for: action)
                                    self.recordingAction = nil
                                },
                                onCancel: {
                                    self.recordingAction = nil
                                },
                                onClear: {
                                    self.hotKeyService.clearBinding(for: action)
                                    if self.recordingAction == action {
                                        self.recordingAction = nil
                                    }
                                }
                            )
                        }
                    }

                    HStack {
                        Spacer()
                        Button(String(localized: "Reset Shortcuts to Defaults")) {
                            self.recordingAction = nil
                            self.hotKeyService.resetToDefaults()
                        }
                        .buttonStyle(.link)
                        .controlSize(.small)
                    }
                }
            } header: {
                Text(String(localized: "Global Shortcuts"))
            }

            #if DEBUG

                // MARK: - Debug Section

                Section {
                    Toggle(String(localized: "Use Legacy macOS 15 UI"), isOn: self.$settings.useLegacyMacOS15UI)
                        .help(String(localized: "Force macOS 15 fallback views and materials while running on macOS 26+ for compatibility debugging"))

                    Text(String(localized: "Disables Liquid Glass, the Command Bar, and Apple Intelligence UI surfaces until toggled off."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text(String(localized: "Debug"))
                }
            #endif

            // MARK: - Updates Section

            Section {
                Toggle("Automatically check for updates", isOn: $updater.automaticChecksEnabled)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "Software Update"))
                        if let lastCheck = self.updaterService.lastUpdateCheckDate {
                            Text("Last checked: \(lastCheck, format: .relative(presentation: .named))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text(String(localized: "Never checked"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button(String(localized: "Check Now")) {
                        self.updaterService.checkForUpdates()
                    }
                    .disabled(!self.updaterService.canCheckForUpdates)
                }
                .padding(.vertical, 4)
            } header: {
                Text(String(localized: "Updates"))
            }

            // MARK: - About Section

            Section {
                HStack {
                    Text(String(localized: "Version"))
                    Spacer()
                    Text(self.appVersion)
                        .foregroundStyle(.secondary)
                }

                Link(destination: URL(string: "https://github.com/omarkahol/KasetPlusPlus")!) {
                    HStack {
                        Text("Kaset++ GitHub")
                        Spacer()
                        Image(systemName: "arrow.up.forward.square")
                            .foregroundStyle(.secondary)
                    }
                }

                Link(destination: URL(string: "https://github.com/sozercan/kaset")!) {
                    HStack {
                        Text(String(localized: "Original Kaset"))
                        Spacer()
                        Image(systemName: "arrow.up.forward.square")
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text(String(localized: "About"))
            }
        }
        .formStyle(.grouped)
        .alert(
            String(localized: "Sign Out Incomplete"),
            isPresented: self.$signOutFailurePresented
        ) {
            Button(String(localized: "Retry")) {
                Task {
                    self.signOutFailurePresented = await self.authService.signOut() == false
                }
            }
            Button(String(localized: "OK"), role: .cancel) {}
        } message: {
            Text(
                "Kaset could not remove saved sign-in data. Try signing out again before quitting.",
                comment: "Sign-out durable storage failure message"
            )
        }
        .frame(minWidth: 400, minHeight: 300)
        .localizedNavigationTitle("General")
        .task {
            await self.updateCacheSize()
        }
    }

    // MARK: - Computed Properties

    private var accountStatusText: String {
        self.authService.state.isLoggedIn ? String(localized: "Signed in to YouTube") : String(localized: "Not signed in")
    }

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? version : "\(version) (\(build))"
    }

    // MARK: - Actions

    private func updateCacheSize() async {
        let size = await ImageCache.shared.diskCacheSize()
        self.cacheSize = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    private func clearCache() async {
        self.isClearing = true
        await ImageCache.shared.clearAllCaches()
        await self.updateCacheSize()
        self.isClearing = false
    }
}

// MARK: - HotKeyRecorderButton

private struct HotKeyRecorderButton: View {
    let binding: GlobalHotKeyBinding?
    let isRecording: Bool
    let onStartRecording: () -> Void
    let onCapture: (GlobalHotKeyBinding) -> Void
    let onCancel: () -> Void
    let onClear: () -> Void

    @State private var eventMonitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            Button {
                if self.isRecording {
                    self.onCancel()
                } else {
                    self.onStartRecording()
                }
            } label: {
                Text(self.buttonTitle)
                    .font(.system(.caption, design: .monospaced).weight(.medium))
                    .frame(minWidth: 96)
            }
            .buttonStyle(.bordered)
            .tint(self.isRecording ? .accentColor : nil)

            if self.binding != nil {
                Button {
                    self.onClear()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(String(localized: "Clear shortcut"))
            }
        }
        .onChange(of: self.isRecording) { _, recording in
            if recording {
                self.startMonitoring()
            } else {
                self.stopMonitoring()
            }
        }
        .onDisappear {
            self.stopMonitoring()
        }
    }

    private var buttonTitle: String {
        if self.isRecording {
            return String(localized: "Press Keys…")
        }
        if let binding = self.binding {
            return GlobalHotKeyService.displayString(for: binding)
        }
        return String(localized: "Not Set")
    }

    private func startMonitoring() {
        self.stopMonitoring()
        self.eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            if Int(event.keyCode) == kVK_Escape {
                self.onCancel()
                return nil
            }
            let modifiers = GlobalHotKeyService.carbonModifiers(from: event.modifierFlags)
            // Require at least one modifier key (Cmd, Option, Control, or Shift)
            guard modifiers != 0 else { return nil }
            let captured = GlobalHotKeyBinding(keyCode: UInt32(event.keyCode), modifiers: modifiers)
            self.onCapture(captured)
            return nil
        }
    }

    private func stopMonitoring() {
        if let monitor = self.eventMonitor {
            NSEvent.removeMonitor(monitor)
            self.eventMonitor = nil
        }
    }
}
