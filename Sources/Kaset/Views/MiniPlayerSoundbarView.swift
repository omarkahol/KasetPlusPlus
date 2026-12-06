import SwiftUI

// MARK: - MiniPlayerSoundbarView

/// Rhythm-reactive 12-band audio spectrum visualizer for the mini player.
///
/// Renders with `Canvas` inside a `TimelineView` and automatically respects
/// `@Environment(\.accessibilityReduceMotion)` by switching to a calm static
/// waveform when reduced motion is enabled.
struct MiniPlayerSoundbarView: View {
    let isPlaying: Bool
    let barCount: Int
    let accentColor: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spectrumService = AudioSpectrumService.shared

    init(
        isPlaying: Bool,
        barCount: Int = 12,
        accentColor: Color = SettingsManager.shared.accentColor
    ) {
        self.isPlaying = isPlaying
        self.barCount = max(1, barCount)
        self.accentColor = accentColor
    }

    private var shouldAnimate: Bool {
        !self.reduceMotion && (self.isPlaying || self.spectrumService.hasActiveLevels)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !self.shouldAnimate)) { _ in
            Canvas { context, size in
                guard size.width > 0, size.height > 0 else { return }

                let levels = self.spectrumService.bandLevels
                let count = self.barCount
                let spacing = max(1.5, min(3.5, size.width / CGFloat(count * 3)))
                let totalSpacing = spacing * CGFloat(max(0, count - 1))
                let barWidth = max(1.5, (size.width - totalSpacing) / CGFloat(count))
                let totalWidth = barWidth * CGFloat(count) + totalSpacing
                let startX = max(0, (size.width - totalWidth) * 0.5)
                let minHeight = min(size.height, max(2.0, barWidth))

                for index in 0 ..< count {
                    let level = self.levelForBar(at: index, count: count, bandLevels: levels)
                    let barHeight = minHeight + CGFloat(level) * max(0, size.height - minHeight)
                    let x = startX + CGFloat(index) * (barWidth + spacing)
                    let y = (size.height - barHeight) * 0.5
                    let rect = CGRect(x: x, y: y, width: barWidth, height: barHeight)
                    let path = Path(roundedRect: rect, cornerRadius: barWidth * 0.5)
                    let opacity = (self.isPlaying || level > 0.01)
                        ? 0.55 + 0.45 * Double(level)
                        : 0.28
                    context.fill(path, with: .color(self.accentColor.opacity(opacity)))
                }
            }
        }
        .accessibilityHidden(true)
        .onAppear {
            self.spectrumService.setConsumerActive(true, isPlaying: self.isPlaying)
        }
        .onChange(of: self.isPlaying) { _, newValue in
            self.spectrumService.setPlaybackState(isPlaying: newValue)
        }
        .onDisappear {
            self.spectrumService.setConsumerActive(false, isPlaying: false)
        }
    }

    private func levelForBar(at index: Int, count: Int, bandLevels: [Float]) -> Float {
        if self.reduceMotion {
            guard self.isPlaying else { return 0 }
            let phase = Double(index + 1) / Double(count + 1)
            return Float(0.32 + 0.36 * sin(.pi * phase))
        }

        guard !bandLevels.isEmpty else { return 0 }
        if count == bandLevels.count {
            return bandLevels[index]
        }

        let position = Double(index) / Double(max(1, count - 1)) * Double(bandLevels.count - 1)
        let lower = Int(floor(position))
        let upper = min(bandLevels.count - 1, lower + 1)
        let fraction = Float(position - Double(lower))
        return bandLevels[lower] + (bandLevels[upper] - bandLevels[lower]) * fraction
    }
}
