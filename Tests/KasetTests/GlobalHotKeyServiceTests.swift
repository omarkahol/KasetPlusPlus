import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
@testable import KasetPlus

// MARK: - GlobalHotKeyServiceTests

@MainActor
@Suite("GlobalHotKeyService")
struct GlobalHotKeyServiceTests {
    private func makeDefaults() -> (UserDefaults, String) {
        let suiteName = "GlobalHotKeyServiceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    @Test("All 7 actions have default bindings and display strings")
    func defaultBindings() {
        let (defaults, suiteName) = self.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = SettingsManager(defaults: defaults)
        let service = GlobalHotKeyService(
            settingsManager: settings,
            registerSystemHotKeys: false
        )

        for action in GlobalHotKeyAction.allCases {
            let binding = service.binding(for: action)
            #expect(binding != nil)
            if let binding {
                #expect(!GlobalHotKeyService.displayString(for: binding).isEmpty)
            }
        }
        #expect(GlobalHotKeyAction.allCases.count == 7)
    }

    @Test("Custom binding, clearing, and resetToDefaults persist via SettingsManager")
    func customBindingLifecycle() {
        let (defaults, suiteName) = self.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = SettingsManager(defaults: defaults)
        let service = GlobalHotKeyService(
            settingsManager: settings,
            registerSystemHotKeys: false
        )

        let custom = GlobalHotKeyBinding(keyCode: UInt32(kVK_Space), modifiers: UInt32(cmdKey | shiftKey))
        service.setBinding(custom, for: .playPause)
        #expect(service.binding(for: .playPause) == custom)
        #expect(GlobalHotKeyService.displayString(for: custom) == "⇧⌘Space")

        service.clearBinding(for: .playPause)
        #expect(service.binding(for: .playPause) == nil)

        service.resetToDefaults()
        #expect(service.binding(for: .playPause) == GlobalHotKeyService.defaultBindings[.playPause])
    }

    @Test("Trigger dispatches expected action and carbonModifiers converts AppKit flags")
    func triggerAndModifierConversion() {
        let (defaults, suiteName) = self.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = SettingsManager(defaults: defaults)
        var triggered: [GlobalHotKeyAction] = []
        let service = GlobalHotKeyService(
            settingsManager: settings,
            actionHandler: { action in
                triggered.append(action)
            },
            registerSystemHotKeys: false
        )

        service.trigger(action: .openCommandBar)
        service.trigger(action: .toggleLyrics)
        #expect(triggered == [.openCommandBar, .toggleLyrics])

        let carbon = GlobalHotKeyService.carbonModifiers(from: [.command, .option])
        #expect(carbon == UInt32(cmdKey | optionKey))
    }
}
