import SwiftUI

// MARK: - OfflineBannerView

/// Non-destructive banner shown above already-loaded feeds when Offline Mode is
/// enabled or the network connection is unavailable, preserving cached content.
struct OfflineBannerView: View {
    @State private var networkMonitor = NetworkMonitor.shared
    @State private var settings = SettingsManager.shared
    var onRetry: (() -> Void)?

    private var isOffline: Bool {
        self.settings.isOfflineModeEnabled || !self.networkMonitor.isConnected
    }

    var body: some View {
        if self.isOffline {
            HStack(spacing: 10) {
                Image(systemName: self.settings.isOfflineModeEnabled ? "airplane" : "wifi.slash")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)

                Text(self.bannerMessage)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                Spacer(minLength: 8)

                if self.settings.isOfflineModeEnabled {
                    Button(String(localized: "Turn Off")) {
                        self.settings.isOfflineModeEnabled = false
                        self.onRetry?()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else if let onRetry {
                    Button(String(localized: "Retry")) {
                        onRetry()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .compatGlass(in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.horizontal, DetailContentLayout.horizontalInset)
            .padding(.top, 8)
        }
    }

    private var bannerMessage: String {
        if self.settings.isOfflineModeEnabled {
            String(localized: "Offline Mode is enabled. Showing loaded content.")
        } else {
            String(localized: "No internet connection. Showing loaded content.")
        }
    }
}

// MARK: - OfflineGatedContent

/// Wraps a feed/detail surface with consistent `NetworkMonitor` and `isOfflineModeEnabled` gating.
/// When content is already loaded (`hasContent == true`), preserves the content beneath a
/// non-destructive `OfflineBannerView`; otherwise displays a full `ErrorView`.
struct OfflineGatedContent<Content: View>: View {
    let hasContent: Bool
    var offlineModeMessage: String = .init(localized: "Turn off Offline Mode to browse.")
    let onRetry: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var networkMonitor = NetworkMonitor.shared
    @State private var settings = SettingsManager.shared

    var body: some View {
        if !self.hasContent, self.settings.isOfflineModeEnabled {
            ErrorView(
                title: String(localized: "Offline Mode Enabled"),
                message: self.offlineModeMessage
            ) {
                self.settings.isOfflineModeEnabled = false
                self.onRetry()
            }
        } else if !self.hasContent, !self.networkMonitor.isConnected {
            ErrorView(
                title: String(localized: "No Connection"),
                message: String(localized: "Please check your internet connection and try again.")
            ) {
                self.onRetry()
            }
        } else {
            VStack(spacing: 0) {
                OfflineBannerView(onRetry: self.onRetry)
                self.content()
            }
        }
    }
}
