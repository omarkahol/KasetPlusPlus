import FoundationModels
import os
import SwiftUI
#if canImport(Translation)
    import Translation
#endif

// MARK: - LyricsView

/// Right sidebar panel displaying lyrics for the current track.
@available(macOS 26.0, *)
struct LyricsView: View {
    @Environment(PlayerService.self) private var playerService
    @Environment(SyncedLyricsService.self) private var syncedLyricsService

    let client: any YTMusicClientProtocol
    var showsHeader = true
    var preferredWidth: CGFloat? = 280

    @State private var lastLoadedVideoId: String?
    @State private var isLoadingFallback = false

    // AI explanation state
    @State private var lyricsSummary: LyricsSummary?
    @State private var partialSummary: LyricsSummary.PartiallyGenerated?
    @State private var isExplaining = false
    @State private var showExplanation = false
    @State private var explanationError: String?

    // Translation state
    @State private var translationService = LyricsTranslationService.shared
    @State private var settings = SettingsManager.shared
    @State private var activeTranslationTask: Task<Void, Never>?
    #if canImport(Translation)
        @State private var translationConfiguration: TranslationSession.Configuration?
    #endif

    // Latin alphabet (transliteration) state
    @State private var showLatinAlphabet = false
    @State private var isLoadingLatinTransliteration = false
    @State private var onlineTransliterations: [String: String] = [:]
    @State private var romanizationService = RomanizationService()
    @State private var activeTransliterationTask: Task<Void, Never>?

    private let logger = DiagnosticsLogger.ai

    /// Namespace for glass effect morphing.
    @Namespace private var lyricsNamespace

    var body: some View {
        CompatGlassContainer(spacing: 0) {
            VStack(spacing: 0) {
                if self.showsHeader {
                    self.headerView

                    Divider()
                        .opacity(0.3)
                }

                // Content
                self.contentView
            }
            .frame(width: self.preferredWidth)
            .compatGlass(interactive: true, in: .rect(cornerRadius: 20))
            .compatGlassID("lyricsPanel", in: self.lyricsNamespace)
        }
        .compatGlassTransition(.materialize)
        .onChange(of: self.playerService.currentTrack?.videoId) { _, newVideoId in
            if let videoId = newVideoId, videoId != lastLoadedVideoId {
                // Reset explanation, translation, & transliteration state when track changes
                self.activeTranslationTask?.cancel()
                self.activeTranslationTask = nil
                self.activeTransliterationTask?.cancel()
                self.activeTransliterationTask = nil
                self.lyricsSummary = nil
                self.partialSummary = nil
                self.showExplanation = false
                self.explanationError = nil
                self.isLoadingLatinTransliteration = false
                self.onlineTransliterations = [:]
                self.translationService.resetForTrackChange()
                #if canImport(Translation)
                    self.translationConfiguration = nil
                #endif
                Task {
                    await self.loadLyrics(for: videoId)
                }
            }
        }
        .onChange(of: self.settings.lyricsTranslationLanguage) { _, _ in
            guard self.translationService.isTranslationVisible,
                  let videoId = self.playerService.currentTrack?.videoId,
                  self.syncedLyricsService.currentLyrics.isAvailable
            else { return }
            self.startTranslation(for: videoId)
        }
        .task {
            if let videoId = playerService.currentTrack?.videoId {
                await self.loadLyrics(for: videoId)
            }
        }
        .onChange(of: self.syncedLyricsService.currentLyrics) { _, newLyrics in
            self.updateLyricsPolling(for: newLyrics)
        }
        .onChange(of: self.playerService.isPlayingOfflineTrack) { _, _ in
            self.updateLyricsPolling(for: self.syncedLyricsService.currentLyrics)
        }
        .onDisappear {
            self.activeTranslationTask?.cancel()
            self.activeTranslationTask = nil
            self.activeTransliterationTask?.cancel()
            self.activeTransliterationTask = nil
            SingletonPlayerWebView.shared.stopLyricsPoll()
        }
        .onAppear {
            self.updateLyricsPolling(for: self.syncedLyricsService.currentLyrics)
        }
        #if canImport(Translation)
        .translationTask(self.translationConfiguration) { session in
            guard let videoId = self.playerService.currentTrack?.videoId else { return }
            let lines = self.currentLyricLineTexts()
            guard !lines.isEmpty else { return }
            await self.translationService.translateLines(
                lines,
                videoId: videoId,
                targetLanguage: self.settings.lyricsTranslationLanguage,
                using: session
            )
        }
        #endif
    }

    private func updateLyricsPolling(for result: LyricResult) {
        self.playerService.currentLyricsLineIndex = nil
        self.playerService.currentLyricsDisplayTimeMs = nil
        if case let .synced(synced) = result, !self.playerService.isPlayingOfflineTrack {
            SingletonPlayerWebView.shared.startLyricsPoll(lineRanges: synced.bridgeLineRanges)
        } else {
            SingletonPlayerWebView.shared.stopLyricsPoll()
        }
    }

    // MARK: - Header

    private var headerView: some View {
        HStack {
            Text(String(localized: "Lyrics"))
                .font(.headline)
                .foregroundStyle(.primary)
            Spacer()

            // Latin alphabet toggle button (shown when lyrics contain non-Latin text)
            if self.syncedLyricsService.currentLyrics.isAvailable, self.currentLyricsHasNonLatinText {
                Button {
                    self.handleLatinAlphabetTap()
                } label: {
                    if self.isLoadingLatinTransliteration {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.6)
                            .frame(width: 12, height: 12)
                    } else {
                        Image(systemName: "textformat.abc")
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(self.showLatinAlphabet ? Color.accentColor : .secondary)
                .help(self.showLatinAlphabet
                    ? String(localized: "Show original alphabet")
                    : String(localized: "Show lyrics in Latin alphabet"))
                .accessibilityLabel(self.showLatinAlphabet
                    ? String(localized: "Show original alphabet")
                    : String(localized: "Show lyrics in Latin alphabet"))
                .accessibilityIdentifier(AccessibilityID.Lyrics.latinToggleButton)
            }

            // Translate button
            if self.syncedLyricsService.currentLyrics.isAvailable {
                Button {
                    self.handleTranslateTap()
                } label: {
                    if self.translationService.isTranslating {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.6)
                            .frame(width: 12, height: 12)
                    } else {
                        Image(systemName: "translate")
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(self.translationService.isTranslationVisible ? Color.accentColor : .secondary)
                .help(String(localized: "Translate lyrics"))
                .accessibilityLabel(self.translationService.isTranslationVisible
                    ? String(localized: "Hide lyrics translation")
                    : String(localized: "Translate lyrics"))
                .accessibilityIdentifier(AccessibilityID.Lyrics.translateButton)
                .disabled(self.translationService.isTranslating)
            }

            // Explain button (AI-powered)
            if self.syncedLyricsService.currentLyrics.isAvailable {
                Button {
                    if self.showExplanation {
                        self.showExplanation = false
                    } else if self.lyricsSummary != nil {
                        self.showExplanation = true
                    } else {
                        Task {
                            await self.explainLyrics()
                        }
                    }
                } label: {
                    if self.isExplaining {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.6)
                            .frame(width: 10, height: 10)
                    } else {
                        Image(systemName: self.showExplanation ? "sparkles.rectangle.stack.fill" : "sparkles")
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(self.showExplanation ? .purple : .secondary)
                .help(String(localized: "Explain lyrics with AI"))
                .accessibilityLabel(self.showExplanation ? String(localized: "Hide lyrics explanation") : String(localized: "Explain lyrics with AI"))
                .requiresIntelligence()
                .disabled(self.isExplaining)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    // MARK: - Content

    @ViewBuilder private var contentView: some View {
        if self.playerService.currentTrack == nil {
            self.noTrackPlayingView
        } else if self.syncedLyricsService.isLoading || self.isLoadingFallback {
            self.loadingView
        } else {
            switch self.syncedLyricsService.currentLyrics {
            case let .synced(synced):
                self.syncedLyricsContentView(synced)
            case let .plain(plain):
                self.plainLyricsContentView(plain)
            case .unavailable:
                self.noLyricsView
            }
        }
    }

    private var loadingView: some View {
        VStack(spacing: 16) {
            ProgressView()
                .controlSize(.regular)
                .frame(width: 20, height: 20)
            Text("Loading lyrics...", comment: "Lyrics panel loading state")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func syncedLyricsContentView(_ synced: SyncedLyrics) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // AI Explanation section (streaming or complete)
            if self.isExplaining || self.showExplanation || self.explanationError != nil {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if self.isExplaining, let partial = partialSummary {
                            self.streamingExplanationSection(partial)
                        } else if self.showExplanation, let summary = lyricsSummary {
                            self.explanationSection(summary)
                        } else if let error = explanationError {
                            self.errorSection(error) {
                                self.explanationError = nil
                                Task {
                                    await self.explainLyrics()
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: 200)
                Divider().opacity(0.3)
            }

            // Translation error banner
            if let translationError = self.translationService.translationError {
                self.errorSection(translationError) {
                    self.translationService.translationError = nil
                    if let videoId = self.playerService.currentTrack?.videoId {
                        self.startTranslation(for: videoId)
                    }
                }
                Divider().opacity(0.3)
            }

            let isOffline = self.playerService.isPlayingOfflineTrack
            let offlineTimeMs = isOffline ? Int(self.playerService.progress * 1000) : 0
            let displayTimeMs = isOffline
                ? offlineTimeMs
                : self.playerService.currentLyricsDisplayTimeMs
            let currentLineIndex = isOffline
                ? synced.currentLineIndex(at: offlineTimeMs)
                : self.playerService.currentLyricsLineIndex

            SyncedLyricsDisplayView(
                lyrics: synced,
                currentLineIndex: currentLineIndex,
                displayTimeMs: displayTimeMs,
                translatedLines: self.currentTranslatedLines(count: synced.lines.count),
                latinLines: self.currentLatinLines(for: synced.lines.map(\.text)),
                showLatinAlphabet: self.showLatinAlphabet,
                onSeek: { timeMs in
                    Task { await self.playerService.seek(to: Double(timeMs) / 1000.0) }
                }
            )
            .background(Color.clear)
        }
    }

    private func plainLyricsContentView(_ lyrics: Lyrics) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // AI Explanation section (streaming or complete)
                if self.isExplaining, let partial = partialSummary {
                    self.streamingExplanationSection(partial)
                    Divider()
                        .padding(.vertical, 12)
                } else if self.showExplanation, let summary = lyricsSummary {
                    self.explanationSection(summary)
                    Divider()
                        .padding(.vertical, 12)
                } else if let error = explanationError {
                    self.errorSection(error) {
                        self.explanationError = nil
                        Task {
                            await self.explainLyrics()
                        }
                    }
                    Divider()
                        .padding(.vertical, 12)
                }

                // Translation error banner
                if let translationError = self.translationService.translationError {
                    self.errorSection(translationError) {
                        self.translationService.translationError = nil
                        if let videoId = self.playerService.currentTrack?.videoId {
                            self.startTranslation(for: videoId)
                        }
                    }
                    Divider()
                        .padding(.vertical, 12)
                }

                // Lyrics text
                let plainLines = lyrics.text.components(separatedBy: .newlines)
                let translatedLines = self.currentTranslatedLines(count: plainLines.count)
                let latinLines = self.currentLatinLines(for: plainLines)
                let showLineByLine = (self.translationService.isTranslationVisible && !translatedLines.isEmpty)
                    || (self.showLatinAlphabet && !latinLines.isEmpty)
                if showLineByLine {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(plainLines.indices, id: \.self) { index in
                            VStack(alignment: .leading, spacing: 2) {
                                let primaryLine = self.showLatinAlphabet
                                    ? (latinLines[index] ?? plainLines[index])
                                    : plainLines[index]
                                Text(primaryLine)
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(.primary)
                                if let translated = translatedLines[index], !translated.isEmpty {
                                    Text(translated)
                                        .font(.system(size: 13, weight: .regular))
                                        .foregroundStyle(Color.accentColor.opacity(0.9))
                                }
                            }
                        }
                    }
                    .textSelection(.enabled)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 20)
                } else {
                    Text(lyrics.text)
                        .font(.system(size: 15, weight: .medium))
                        .lineSpacing(8)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 20)
                }

                // Source attribution
                if let source = lyrics.source {
                    Divider()
                        .padding(.horizontal, 16)

                    Text(source)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                }
            }
        }
    }

    private func explanationSection(_ summary: LyricsSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // Mood
            HStack(spacing: 8) {
                Image(systemName: "heart.circle.fill")
                    .foregroundStyle(.pink)
                Text(summary.mood.capitalized)
                    .font(.subheadline.weight(.medium))
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)

            // Themes
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(summary.themes, id: \.self) { theme in
                        Text(theme)
                            .font(.caption)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.purple.opacity(0.2))
                            .clipShape(Capsule())
                    }
                }
                .padding(.horizontal, 16)
            }

            // Explanation
            Text(summary.explanation)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
        }
        .background(.purple.opacity(0.05))
    }

    /// Shows partial content as it streams in from the AI.
    private func streamingExplanationSection(_ partial: LyricsSummary.PartiallyGenerated) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // Mood (shows when available)
            HStack(spacing: 8) {
                Image(systemName: "heart.circle.fill")
                    .foregroundStyle(.pink)
                if let mood = partial.mood {
                    Text(mood.capitalized)
                        .font(.subheadline.weight(.medium))
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.6)
                        .frame(width: 10, height: 10)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)

            // Themes (shows as they arrive)
            if let themes = partial.themes, !themes.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(themes, id: \.self) { theme in
                            Text(theme)
                                .font(.caption)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(.purple.opacity(0.2))
                                .clipShape(Capsule())
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }

            // Explanation (shows progressively)
            if let explanation = partial.explanation {
                Text(explanation)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.6)
                        .frame(width: 10, height: 10)
                    Text(String(localized: "Analyzing..."))
                        .font(.subheadline)
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
        }
        .background(.purple.opacity(0.05))
    }

    /// Shows error state with a contextual retry action.
    private func errorSection(_ message: String, onRetry: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            Button(String(localized: "Retry"), action: onRetry)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(16)
        .background(.orange.opacity(0.05))
    }

    private var noLyricsView: some View {
        VStack(spacing: 12) {
            Image(systemName: "music.note")
                .font(.system(size: 40))
                .foregroundStyle(.tertiary)

            Text(String(localized: "No Lyrics Available"))
                .font(.headline)
                .foregroundStyle(.secondary)

            Text("There aren't any lyrics available for this song.", comment: "Lyrics unavailable message")
                .font(.subheadline)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var noTrackPlayingView: some View {
        VStack(spacing: 12) {
            Image(systemName: "play.circle")
                .font(.system(size: 40))
                .foregroundStyle(.tertiary)

            Text(String(localized: "No Song Playing"))
                .font(.headline)
                .foregroundStyle(.secondary)

            Text("Play a song to view its lyrics here.", comment: "No song playing lyrics message")
                .font(.subheadline)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Data Loading

    @MainActor
    private func loadLyrics(for videoId: String) async {
        self.lastLoadedVideoId = videoId
        self.isLoadingFallback = false

        guard let track = playerService.currentTrack else { return }

        // Don't search if it's not the current track anymore
        guard track.videoId == videoId else { return }

        let info = LyricsSearchInfo(
            title: track.title,
            artist: track.artistsDisplay,
            album: track.album?.title,
            duration: track.duration,
            videoId: track.videoId
        )

        if SettingsManager.shared.syncedLyricsEnabled {
            await self.syncedLyricsService.fetchLyrics(for: info)
        } else {
            self.syncedLyricsService.currentLyrics = .unavailable
            self.syncedLyricsService.activeProvider = nil
        }

        guard self.lastLoadedVideoId == videoId, self.playerService.currentTrack?.videoId == videoId else { return }

        // As a fallback to provide plain lyrics
        if case .unavailable = self.syncedLyricsService.currentLyrics {
            self.isLoadingFallback = true
            defer {
                if self.lastLoadedVideoId == videoId {
                    self.isLoadingFallback = false
                }
            }

            var youTubeMusicLyrics: Lyrics?
            do {
                youTubeMusicLyrics = try await self.client.getLyrics(videoId: videoId)
            } catch {
                DiagnosticsLogger.api.error("Failed to load plain lyrics fallback: \(error.localizedDescription)")
            }

            guard self.lastLoadedVideoId == videoId,
                  self.playerService.currentTrack?.videoId == videoId
            else { return }

            // YouTube Music first, then free third-party plain-text providers (Lyrics.ovh).
            await self.syncedLyricsService.resolvePlainFallback(
                youTubeMusicLyrics: youTubeMusicLyrics,
                info: info
            )
        }

        guard self.lastLoadedVideoId == videoId,
              self.playerService.currentTrack?.videoId == videoId,
              self.syncedLyricsService.currentLyrics.isAvailable
        else { return }

        if self.showLatinAlphabet {
            self.startOnlineTransliterationIfNeeded(for: videoId)
        }

        if self.translationService.isTranslationVisible {
            self.startTranslation(for: videoId)
        }
    }

    private func explainLyrics() async {
        guard self.syncedLyricsService.currentLyrics.isAvailable,
              let track = playerService.currentTrack
        else { return }

        self.isExplaining = true
        self.explanationError = nil
        self.partialSummary = nil
        self.logger.info("Explaining lyrics for: \(track.title)")

        let promptVersion = FoundationModelsPromptVersion.current
        let instructions = FoundationModelsPromptLibrary.lyricsExplanationInstructions(
            version: promptVersion
        )
        self.logger.debug("Using Foundation Models lyrics prompt version \(promptVersion.logDescription)")

        guard let session = FoundationModelsService.shared.createAnalysisSession(instructions: instructions) else {
            self.logger.warning("Apple Intelligence not available for lyrics explanation")
            self.explanationError = "Apple Intelligence is not available"
            self.isExplaining = false
            return
        }

        var textToExplain: String
        switch self.syncedLyricsService.currentLyrics {
        case let .synced(synced):
            textToExplain = synced.lines.map(\.text).joined(separator: "\n")
        case let .plain(plain):
            textToExplain = plain.text
        case .unavailable:
            return
        }

        textToExplain = await FoundationModelsService.shared.fittedPromptContent(
            context: "lyrics explanation",
            instructions: instructions,
            content: textToExplain,
            generationSchema: LyricsSummary.generationSchema
        ) { fittedLyrics in
            FoundationModelsPromptLibrary.lyricsExplanationPrompt(
                trackTitle: track.title,
                artistsDisplay: track.artistsDisplay,
                lyrics: fittedLyrics,
                version: promptVersion
            )
        }

        let prompt = FoundationModelsPromptLibrary.lyricsExplanationPrompt(
            trackTitle: track.title,
            artistsDisplay: track.artistsDisplay,
            lyrics: textToExplain,
            version: promptVersion
        )

        do {
            // Use streaming for progressive UI updates
            let stream = session.streamResponse(
                to: prompt,
                generating: LyricsSummary.self
            )

            for try await snapshot in stream {
                // Extract partial content from snapshot for streaming UI updates
                self.partialSummary = snapshot.content
            }

            // Stream complete - convert final partial to complete summary
            if let final = self.partialSummary,
               let mood = final.mood,
               let themes = final.themes,
               let explanation = final.explanation
            {
                self.lyricsSummary = LyricsSummary(
                    themes: themes,
                    mood: mood,
                    explanation: explanation
                )
                self.showExplanation = true
                self.logger.info("Generated lyrics explanation: mood=\(mood), themes=\(themes.joined(separator: ", "))")
            }
        } catch {
            if let message = AIErrorHandler.handleAndMessage(error, context: "lyrics explanation") {
                self.explanationError = message
            }
        }

        self.partialSummary = nil
        self.isExplaining = false
    }
}

// MARK: - Translation & Transliteration Helpers

@available(macOS 26.0, *)
private extension LyricsView {
    static var canUseOnDeviceTranslation: Bool {
        #if canImport(Translation)
            true
        #else
            false
        #endif
    }

    var currentLyricsHasNonLatinText: Bool {
        self.currentLyricLineTexts().contains { ScriptDetector.containsNonLatinLetters($0) }
    }

    func handleLatinAlphabetTap() {
        self.showLatinAlphabet.toggle()
        if self.showLatinAlphabet, let videoId = self.playerService.currentTrack?.videoId {
            self.startOnlineTransliterationIfNeeded(for: videoId)
        } else {
            self.activeTransliterationTask?.cancel()
            self.activeTransliterationTask = nil
            self.isLoadingLatinTransliteration = false
        }
    }

    func startOnlineTransliterationIfNeeded(for videoId: String) {
        let lines = self.currentLyricLineTexts()
        let abjadLines = lines.filter { ScriptDetector.prefersOnlineVocalizedTransliteration($0) }
        guard !abjadLines.isEmpty,
              NetworkMonitor.shared.isConnected,
              !self.settings.isOfflineModeEnabled
        else { return }

        self.activeTransliterationTask?.cancel()
        self.isLoadingLatinTransliteration = true
        self.activeTransliterationTask = Task {
            let fetched = await self.translationService.fetchOnlineTransliterations(for: abjadLines)
            guard !Task.isCancelled, self.playerService.currentTrack?.videoId == videoId else { return }
            for (source, latin) in fetched {
                self.onlineTransliterations[source] = latin
            }
            self.isLoadingLatinTransliteration = false
        }
    }

    func currentLatinLines(for lines: [String]) -> [Int: String] {
        guard self.showLatinAlphabet else { return [:] }
        var result: [Int: String] = [:]
        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let onlineOverride = self.onlineTransliterations[trimmed]
                ?? self.translationService.cachedTransliteration(for: trimmed)
            if let romanized = self.romanizationService.romanize(line, onlineOverride: onlineOverride) {
                result[index] = romanized
            }
        }
        return result
    }

    func handleTranslateTap() {
        if self.translationService.isTranslationVisible {
            self.activeTranslationTask?.cancel()
            self.activeTranslationTask = nil
            self.translationService.hideTranslation()
            return
        }

        guard let videoId = self.playerService.currentTrack?.videoId else { return }
        self.startTranslation(for: videoId)
    }

    func startTranslation(for videoId: String) {
        self.activeTranslationTask?.cancel()
        self.activeTranslationTask = Task {
            await self.translateCurrentLyrics(for: videoId)
        }
    }

    func translateCurrentLyrics(for videoId: String) async {
        let targetLanguage = self.settings.lyricsTranslationLanguage
        if self.translationService.hasCachedTranslation(for: videoId, targetLanguage: targetLanguage) {
            self.translationService.translationError = nil
            self.translationService.isTranslationVisible = true
            return
        }

        if NetworkMonitor.shared.isConnected, !self.settings.isOfflineModeEnabled {
            let lines = self.currentLyricLineTexts()
            guard !lines.isEmpty else { return }
            let outcome = await self.translationService.translateLinesOnline(
                lines,
                videoId: videoId,
                targetLanguage: targetLanguage,
                allowOnDeviceFallback: Self.canUseOnDeviceTranslation
            )
            switch outcome {
            case .succeeded, .cancelled:
                return
            case .fallbackToOnDevice:
                break
            }
        }

        self.triggerOnDeviceTranslation(targetLanguage: targetLanguage)
    }

    func triggerOnDeviceTranslation(targetLanguage: String) {
        #if canImport(Translation)
            let desiredTarget = Locale.Language(identifier: targetLanguage)
            if self.translationConfiguration == nil
                || self.translationConfiguration?.target != desiredTarget
            {
                self.translationConfiguration = LyricsTranslationService.makeConfiguration(targetLanguage: targetLanguage)
            } else {
                self.translationConfiguration?.invalidate()
            }
        #else
            self.translationService.translationError = String(localized: "Translation is not supported on this system.")
        #endif
    }

    func currentLyricLineTexts() -> [String] {
        switch self.syncedLyricsService.currentLyrics {
        case let .synced(synced):
            synced.lines.map(\.text)
        case let .plain(plain):
            plain.text.components(separatedBy: .newlines)
        case .unavailable:
            []
        }
    }

    func currentTranslatedLines(count: Int) -> [Int: String] {
        guard self.translationService.isTranslationVisible,
              let videoId = self.playerService.currentTrack?.videoId
        else { return [:] }

        let targetLanguage = self.settings.lyricsTranslationLanguage
        var result: [Int: String] = [:]
        for index in 0 ..< count {
            if let translated = self.translationService.translatedLine(
                for: videoId,
                lineIndex: index,
                targetLanguage: targetLanguage
            ) {
                result[index] = translated
            }
        }
        return result
    }
}

@available(macOS 26.0, *)
#Preview {
    let authService = AuthService()
    let client = YTMusicClient(authService: authService, webKitManager: .shared)
    LyricsView(client: client)
        .environment(PlayerService())
        .frame(height: 600)
}
