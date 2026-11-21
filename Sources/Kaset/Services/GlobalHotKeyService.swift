import AppKit
import Carbon.HIToolbox
import Foundation
import Observation

extension Notification.Name {
    static let globalHotKeyOpenCommandBar = Notification.Name("com.sertacozercan.kaset.globalHotKeyOpenCommandBar")
}

// MARK: - GlobalHotKeyAction

/// Actions that can be triggered via system-wide global hotkeys.
enum GlobalHotKeyAction: String, CaseIterable, Identifiable, Codable, Sendable {
    case playPause
    case nextTrack
    case previousTrack
    case likeTrack
    case toggleLyrics
    case toggleMiniPlayer
    case openCommandBar

    var id: String {
        self.rawValue
    }

    var displayName: String {
        switch self {
        case .playPause: String(localized: "Play / Pause")
        case .nextTrack: String(localized: "Next Track")
        case .previousTrack: String(localized: "Previous Track")
        case .likeTrack: String(localized: "Like Current Track")
        case .toggleLyrics: String(localized: "Toggle Lyrics")
        case .toggleMiniPlayer: String(localized: "Toggle Mini Player")
        case .openCommandBar: String(localized: "Open Command Bar")
        }
    }
}

// MARK: - GlobalHotKeyBinding

/// Carbon key code and modifier flags for a global hotkey binding.
struct GlobalHotKeyBinding: Codable, Equatable, Hashable, Sendable {
    var keyCode: UInt32
    var modifiers: UInt32
}

// MARK: - GlobalHotKeyService

/// Registers and dispatches system-wide keyboard shortcuts using Carbon `RegisterEventHotKey`.
@MainActor
@Observable
final class GlobalHotKeyService {
    static let shared = GlobalHotKeyService()

    /// Default bindings used when the user has not customized an action.
    static let defaultBindings: [GlobalHotKeyAction: GlobalHotKeyBinding] = [
        .playPause: GlobalHotKeyBinding(keyCode: UInt32(kVK_ANSI_P), modifiers: UInt32(cmdKey | optionKey)),
        .nextTrack: GlobalHotKeyBinding(keyCode: UInt32(kVK_RightArrow), modifiers: UInt32(cmdKey | optionKey)),
        .previousTrack: GlobalHotKeyBinding(keyCode: UInt32(kVK_LeftArrow), modifiers: UInt32(cmdKey | optionKey)),
        .likeTrack: GlobalHotKeyBinding(keyCode: UInt32(kVK_ANSI_L), modifiers: UInt32(cmdKey | optionKey)),
        .toggleLyrics: GlobalHotKeyBinding(keyCode: UInt32(kVK_ANSI_Y), modifiers: UInt32(cmdKey | optionKey)),
        .toggleMiniPlayer: GlobalHotKeyBinding(keyCode: UInt32(kVK_ANSI_M), modifiers: UInt32(cmdKey | optionKey)),
        .openCommandBar: GlobalHotKeyBinding(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(cmdKey | optionKey)),
    ]

    /// Sentinel keyCode indicating the user explicitly cleared a shortcut.
    static let unboundKeyCode: UInt32 = .max

    /// Currently registered Carbon hotkey references keyed by numeric ID.
    @ObservationIgnored private var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    @ObservationIgnored private var actionByHotKeyID: [UInt32: GlobalHotKeyAction] = [:]
    @ObservationIgnored private var eventHandlerRef: EventHandlerRef?
    @ObservationIgnored private var settingsObserver: NSObjectProtocol?

    private let settingsManager: SettingsManager
    private let actionHandler: @MainActor (GlobalHotKeyAction) -> Void
    private let logger = DiagnosticsLogger.ui

    /// Signature `'KSET'` for Carbon EventHotKeyID.
    private static let hotKeySignature: OSType = 0x4B53_4554

    init(
        settingsManager: SettingsManager = .shared,
        actionHandler: (@MainActor (GlobalHotKeyAction) -> Void)? = nil,
        registerSystemHotKeys: Bool = true
    ) {
        self.settingsManager = settingsManager
        self.actionHandler = actionHandler ?? { action in
            Self.performDefaultAction(action)
        }

        if registerSystemHotKeys {
            self.installEventHandlerIfNeeded()
            self.reloadHotKeys()
            self.settingsObserver = NotificationCenter.default.addObserver(
                forName: .globalHotKeySettingsDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.reloadHotKeys()
                }
            }
        }
    }

    // MARK: - Binding Management

    /// Returns the effective binding for an action (custom override or default), or `nil` if cleared.
    func binding(for action: GlobalHotKeyAction) -> GlobalHotKeyBinding? {
        if let custom = self.settingsManager.globalHotKeyBindings[action.rawValue] {
            return custom.keyCode == Self.unboundKeyCode ? nil : custom
        }
        return Self.defaultBindings[action]
    }

    /// Sets a custom binding for an action and re-registers hotkeys.
    func setBinding(_ binding: GlobalHotKeyBinding, for action: GlobalHotKeyAction) {
        var updated = self.settingsManager.globalHotKeyBindings
        updated[action.rawValue] = binding
        self.settingsManager.globalHotKeyBindings = updated
    }

    /// Clears the binding for an action so it is unbound.
    func clearBinding(for action: GlobalHotKeyAction) {
        var updated = self.settingsManager.globalHotKeyBindings
        updated[action.rawValue] = GlobalHotKeyBinding(keyCode: Self.unboundKeyCode, modifiers: 0)
        self.settingsManager.globalHotKeyBindings = updated
    }

    /// Restores all global hotkey bindings to their defaults.
    func resetToDefaults() {
        self.settingsManager.globalHotKeyBindings = [:]
    }

    /// Dispatches an action (used by Carbon callback and unit tests).
    func trigger(action: GlobalHotKeyAction) {
        self.actionHandler(action)
    }

    // MARK: - Carbon Registration

    func reloadHotKeys() {
        self.unregisterAll()

        guard self.settingsManager.globalHotKeysEnabled else {
            return
        }

        self.installEventHandlerIfNeeded()

        for (index, action) in GlobalHotKeyAction.allCases.enumerated() {
            guard let binding = self.binding(for: action),
                  binding.keyCode != Self.unboundKeyCode
            else { continue }

            let hotKeyIDNumber = UInt32(index + 1)
            let hotKeyID = EventHotKeyID(signature: Self.hotKeySignature, id: hotKeyIDNumber)
            var hotKeyRef: EventHotKeyRef?

            let status = RegisterEventHotKey(
                binding.keyCode,
                binding.modifiers,
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &hotKeyRef
            )

            if status == noErr, let hotKeyRef {
                self.hotKeyRefs[hotKeyIDNumber] = hotKeyRef
                self.actionByHotKeyID[hotKeyIDNumber] = action
            } else {
                self.logger.error("Failed to register global hotkey for \(action.rawValue): OSStatus \(status)")
            }
        }
    }

    func unregisterAll() {
        for (_, ref) in self.hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        self.hotKeyRefs.removeAll()
        self.actionByHotKeyID.removeAll()
    }

    private func installEventHandlerIfNeeded() {
        guard self.eventHandlerRef == nil else { return }

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let callback: EventHandlerUPP = { _, event, _ in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard status == noErr else { return status }

            let numericID = hotKeyID.id
            Task { @MainActor in
                GlobalHotKeyService.shared.handleHotKeyPressed(id: numericID)
            }
            return noErr
        }

        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventSpec,
            nil,
            &self.eventHandlerRef
        )
        if status != noErr {
            self.logger.error("Failed to install Carbon hotkey event handler: OSStatus \(status)")
        }
    }

    private func handleHotKeyPressed(id: UInt32) {
        guard let action = self.actionByHotKeyID[id] else { return }
        self.trigger(action: action)
    }

    // MARK: - Default Action Dispatch

    private static func performDefaultAction(_ action: GlobalHotKeyAction) {
        switch action {
        case .playPause:
            Task { await PlayerService.shared?.playPause() }
        case .nextTrack:
            Task { await PlayerService.shared?.next() }
        case .previousTrack:
            Task { await PlayerService.shared?.previous() }
        case .likeTrack:
            PlayerService.shared?.likeCurrentTrack()
        case .toggleLyrics:
            PlayerService.shared?.showLyrics.toggle()
        case .toggleMiniPlayer:
            PlayerService.shared?.toggleMiniPlayerPanel()
        case .openCommandBar:
            NSApp.activate(ignoringOtherApps: true)
            NotificationCenter.default.post(name: .globalHotKeyOpenCommandBar, object: nil)
        }
    }

    // MARK: - Formatting & Key Conversion

    /// Converts AppKit modifier flags into Carbon modifier flags.
    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var carbon: UInt32 = 0
        if flags.contains(.command) {
            carbon |= UInt32(cmdKey)
        }
        if flags.contains(.option) {
            carbon |= UInt32(optionKey)
        }
        if flags.contains(.control) {
            carbon |= UInt32(controlKey)
        }
        if flags.contains(.shift) {
            carbon |= UInt32(shiftKey)
        }
        return carbon
    }

    /// Formats a `GlobalHotKeyBinding` into a human-readable shortcut string (e.g., `"⌘⌥P"`).
    static func displayString(for binding: GlobalHotKeyBinding) -> String {
        var result = ""
        if binding.modifiers & UInt32(controlKey) != 0 {
            result += "⌃"
        }
        if binding.modifiers & UInt32(optionKey) != 0 {
            result += "⌥"
        }
        if binding.modifiers & UInt32(shiftKey) != 0 {
            result += "⇧"
        }
        if binding.modifiers & UInt32(cmdKey) != 0 {
            result += "⌘"
        }
        result += Self.keyDisplayName(for: binding.keyCode)
        return result
    }

    // swiftlint:disable:next cyclomatic_complexity
    private static func keyDisplayName(for keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_ANSI_A: "A"
        case kVK_ANSI_B: "B"
        case kVK_ANSI_C: "C"
        case kVK_ANSI_D: "D"
        case kVK_ANSI_E: "E"
        case kVK_ANSI_F: "F"
        case kVK_ANSI_G: "G"
        case kVK_ANSI_H: "H"
        case kVK_ANSI_I: "I"
        case kVK_ANSI_J: "J"
        case kVK_ANSI_K: "K"
        case kVK_ANSI_L: "L"
        case kVK_ANSI_M: "M"
        case kVK_ANSI_N: "N"
        case kVK_ANSI_O: "O"
        case kVK_ANSI_P: "P"
        case kVK_ANSI_Q: "Q"
        case kVK_ANSI_R: "R"
        case kVK_ANSI_S: "S"
        case kVK_ANSI_T: "T"
        case kVK_ANSI_U: "U"
        case kVK_ANSI_V: "V"
        case kVK_ANSI_W: "W"
        case kVK_ANSI_X: "X"
        case kVK_ANSI_Y: "Y"
        case kVK_ANSI_Z: "Z"
        case kVK_ANSI_0: "0"
        case kVK_ANSI_1: "1"
        case kVK_ANSI_2: "2"
        case kVK_ANSI_3: "3"
        case kVK_ANSI_4: "4"
        case kVK_ANSI_5: "5"
        case kVK_ANSI_6: "6"
        case kVK_ANSI_7: "7"
        case kVK_ANSI_8: "8"
        case kVK_ANSI_9: "9"
        case kVK_Space: "Space"
        case kVK_Return: "↩"
        case kVK_Tab: "⇥"
        case kVK_Delete: "⌫"
        case kVK_Escape: "⎋"
        case kVK_LeftArrow: "←"
        case kVK_RightArrow: "→"
        case kVK_UpArrow: "↑"
        case kVK_DownArrow: "↓"
        case kVK_F1: "F1"
        case kVK_F2: "F2"
        case kVK_F3: "F3"
        case kVK_F4: "F4"
        case kVK_F5: "F5"
        case kVK_F6: "F6"
        case kVK_F7: "F7"
        case kVK_F8: "F8"
        case kVK_F9: "F9"
        case kVK_F10: "F10"
        case kVK_F11: "F11"
        case kVK_F12: "F12"
        default: "Key \(keyCode)"
        }
    }
}
