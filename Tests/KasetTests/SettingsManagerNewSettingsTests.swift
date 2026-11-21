import Foundation
import Testing
@testable import KasetPlus

// MARK: - SettingsManagerNewSettingsTests

@MainActor
@Suite("SettingsManager New Settings")
struct SettingsManagerNewSettingsTests {
    private func makeIsolatedDefaults() -> (UserDefaults, String) {
        let suiteName = "SettingsManagerNewSettingsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    @Test("Default values for crossfade, loudness, translation, iCloud sync, and hotkeys")
    func defaultValues() {
        let (defaults, suiteName) = self.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = SettingsManager(defaults: defaults)
        #expect(manager.crossfadeEnabled == false)
        #expect(manager.crossfadeDuration == 4.0)
        #expect(manager.loudnessNormalizationEnabled == false)
        #expect(manager.lyricsTranslationLanguage == "en")
        #expect(manager.iCloudSyncEnabled == true)
        #expect(manager.globalHotKeysEnabled == false)
        #expect(manager.globalHotKeyBindings.isEmpty)
        #expect(!SettingsManager.supportedTranslationLanguages.isEmpty)
    }

    @Test("Crossfade duration is clamped to 1...12 both on set and on init")
    func crossfadeDurationClamping() {
        let (defaults, suiteName) = self.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = SettingsManager(defaults: defaults)
        manager.crossfadeDuration = 0.2
        #expect(manager.crossfadeDuration == 1.0)

        manager.crossfadeDuration = 25.0
        #expect(manager.crossfadeDuration == 12.0)

        manager.crossfadeDuration = 6.5
        #expect(manager.crossfadeDuration == 6.5)

        // Simulate out-of-range persisted value before init
        defaults.set(99.0, forKey: SettingsManager.Keys.crossfadeDuration)
        let reloaded = SettingsManager(defaults: defaults)
        #expect(reloaded.crossfadeDuration == 12.0)
    }

    @Test("Persists new settings across SettingsManager instances")
    func persistenceRoundTrip() {
        let (defaults, suiteName) = self.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = SettingsManager(defaults: defaults)
        manager.crossfadeEnabled = true
        manager.crossfadeDuration = 8.0
        manager.loudnessNormalizationEnabled = true
        manager.lyricsTranslationLanguage = "ja"
        manager.iCloudSyncEnabled = false
        manager.globalHotKeysEnabled = true
        manager.globalHotKeyBindings = [
            GlobalHotKeyAction.playPause.rawValue: GlobalHotKeyBinding(keyCode: 35, modifiers: 256),
        ]

        let reloaded = SettingsManager(defaults: defaults)
        #expect(reloaded.crossfadeEnabled == true)
        #expect(reloaded.crossfadeDuration == 8.0)
        #expect(reloaded.loudnessNormalizationEnabled == true)
        #expect(reloaded.lyricsTranslationLanguage == "ja")
        #expect(reloaded.iCloudSyncEnabled == false)
        #expect(reloaded.globalHotKeysEnabled == true)
        #expect(reloaded.globalHotKeyBindings[GlobalHotKeyAction.playPause.rawValue] == GlobalHotKeyBinding(keyCode: 35, modifiers: 256))
    }
}
