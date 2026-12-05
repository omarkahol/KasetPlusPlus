import SwiftUI

// MARK: - PlayerBarPlayPauseButton

/// Shared Play/Pause transport button used by both `PlayerBar` and `YouTubePlayerBar`.
struct PlayerBarPlayPauseButton: View {
    let isPlaying: Bool
    var isDisabled = false
    var accessibilityID: String?
    var glassID: String?
    var namespace: Namespace.ID?
    let action: () -> Void

    var body: some View {
        let button = PlayerBarIconButton(
            action: self.action,
            accessibilityID: self.accessibilityID,
            accessibilityLabel: self.isPlaying ? String(localized: "Pause") : String(localized: "Play")
        ) {
            Image(systemName: self.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 20, weight: .regular))
                .frame(width: 12, height: 20)
                .foregroundStyle(.primary)
                .contentTransition(.symbolEffect(.replace))
        }
        .disabled(self.isDisabled)

        if let glassID, let namespace {
            button.compatGlassID(glassID, in: namespace)
        } else {
            button
        }
    }
}

// MARK: - PlayerBarVolumeControl

/// Shared volume icon button + popover overlay used by `PlayerBar` and `YouTubePlayerBar`.
struct PlayerBarVolumeControl: View {
    @Binding var volumeValue: Double
    @Binding var isAdjustingVolume: Bool
    @Binding var showsVolumeOverlay: Bool
    let currentVolume: Double
    let accent: Color
    var accessibilityID: String?
    var sliderAccessibilityIdentifier: String?
    let onSetVolume: (Double) -> Void

    static func volumeIcon(for volume: Double) -> String {
        if volume == 0 {
            "speaker.slash.fill"
        } else if volume < 0.5 {
            "speaker.wave.1.fill"
        } else {
            "speaker.wave.2.fill"
        }
    }

    static func repeatIcon(for mode: PlayerService.RepeatMode) -> String {
        mode == .one ? "repeat.1" : "repeat"
    }

    private var displayedVolume: Double {
        self.isAdjustingVolume ? self.volumeValue : self.currentVolume
    }

    private var iconName: String {
        Self.volumeIcon(for: self.displayedVolume)
    }

    var body: some View {
        PlayerBarIconButton(
            action: self.toggleOverlay,
            accessibilityID: self.accessibilityID,
            accessibilityLabel: String(localized: "Volume"),
            accessibilityValue: "\(Int(self.displayedVolume * 100))%"
        ) {
            Image(systemName: self.iconName)
                .font(.system(size: 15, weight: .regular))
                .frame(width: 10, height: 15)
                .foregroundStyle(.primary)
                .contentTransition(.symbolEffect(.replace))
        }
        .playerBarVolumeOverlay(isPresented: self.$showsVolumeOverlay) {
            PlayerBarVolumeOverlay(
                value: self.$volumeValue,
                isAdjusting: self.$isAdjustingVolume,
                volumeIcon: self.iconName,
                accent: self.accent,
                accessibilityIdentifier: self.sliderAccessibilityIdentifier,
                onSetVolume: self.onSetVolume
            )
        }
    }

    private func toggleOverlay() {
        HapticService.toggle()
        if !self.showsVolumeOverlay {
            self.volumeValue = self.currentVolume
        }
        withAnimation(AppAnimation.quick) {
            self.showsVolumeOverlay.toggle()
        }
    }
}

// MARK: - AudioOutputDevicePickerMenu

/// Native macOS audio output device switcher menu using `AudioOutputDeviceManager`.
struct AudioOutputDevicePickerMenu: View {
    var iconSize: CGFloat = 15
    @State private var deviceManager = AudioOutputDeviceManager.shared

    var body: some View {
        Menu {
            if self.deviceManager.outputDevices.isEmpty {
                Text(String(localized: "No output devices found"))
            } else {
                ForEach(self.deviceManager.outputDevices) { device in
                    Button {
                        self.deviceManager.selectDevice(device)
                    } label: {
                        HStack {
                            Text(device.name)
                            if device.isDefault {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "hifispeaker")
                .font(.system(size: self.iconSize, weight: .regular))
                .foregroundStyle(.primary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(String(localized: "Audio Output Device"))
        .accessibilityLabel(String(localized: "Audio Output Device"))
    }
}
