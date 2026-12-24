import AVFoundation
import Foundation
import MediaToolbox

// MARK: - NativeAudioPlayer

/// High-performance native audio player supporting local audio files, direct audio streams,
/// and gapless queue pre-buffering using AVPlayer.
@MainActor
final class NativeAudioPlayer: BaseAVPlayerController {
    static let shared = NativeAudioPlayer()

    private let samplePlayer = HLSAudioSamplePlayer()
    private var isUsingSamplePlayer = false
    private var outgoingPlayer: AVPlayer?
    private var outgoingSamplePlayer: HLSAudioSamplePlayer?
    private var crossfadeTask: Task<Void, Never>?
    private var hasFiredCrossfadeTrigger = false

    /// Configurable track-to-track audio crossfade.
    var crossfadeEnabled: Bool = false
    var crossfadeDuration: TimeInterval = 4.0

    private(set) var isPlaying: Bool = false {
        didSet {
            self.onStateChange?(self.isPlaying)
        }
    }

    var duration: TimeInterval {
        if self.isUsingSamplePlayer {
            return self.samplePlayer.duration
        }
        return self.avDuration
    }

    var currentTime: TimeInterval {
        if self.isUsingSamplePlayer {
            return self.samplePlayer.currentTime
        }
        return self.avCurrentTime
    }

    var volume: Float {
        get { self.storedVolume }
        set {
            let clamped = max(0.0, min(1.0, newValue))
            self.storedVolume = clamped
            self.applyEffectiveVolume()
        }
    }

    override func applyEffectiveVolume() {
        let target = self.effectiveVolume
        self.player?.volume = target
        self.samplePlayer.volume = target
    }

    override func setAudioOutputDevice(uid: String?) {
        super.setAudioOutputDevice(uid: uid)
        self.samplePlayer.audioOutputDeviceUniqueID = uid
    }

    // Callbacks for PlayerService integration
    var onProgressUpdate: (@MainActor (TimeInterval) -> Void)?
    var onDurationResolved: (@MainActor (TimeInterval) -> Void)?
    var onPlaybackEnded: (@MainActor () -> Void)?
    var onStateChange: (@MainActor (Bool) -> Void)?
    var onNearEnd: (@MainActor (TimeInterval) -> Void)?
    var onCrossfadeTrigger: (@MainActor () -> Void)?
    var onPlaybackFailed: (@MainActor (String?, (any Error)?) -> Void)?

    override private init() {
        super.init()
        self.setupSamplePlayerCallbacks()
    }

    private func setupSamplePlayerCallbacks() {
        self.samplePlayer.onProgressUpdate = { [weak self] seconds in
            guard let self, self.isUsingSamplePlayer else { return }
            self.onProgressUpdate?(seconds)
            self.checkCrossfadeTriggerIfNeeded(at: seconds)
        }
        self.samplePlayer.onDurationResolved = { [weak self] duration in
            guard let self, self.isUsingSamplePlayer else { return }
            self.onDurationResolved?(duration)
        }
        self.samplePlayer.onPlaybackEnded = { [weak self] in
            guard let self, self.isUsingSamplePlayer else { return }
            self.isPlaying = false
            self.onPlaybackEnded?()
        }
        self.samplePlayer.onNearEnd = { [weak self] seconds in
            guard let self, self.isUsingSamplePlayer else { return }
            self.onNearEnd?(seconds)
        }
        self.samplePlayer.onPlaybackFailed = { [weak self] videoId, error in
            guard let self, self.isUsingSamplePlayer else { return }
            self.stop()
            self.onPlaybackFailed?(videoId, error)
        }
        self.samplePlayer.onFallbackRequired = { [weak self] url, videoId in
            guard let self, self.isUsingSamplePlayer else { return }
            let keepPlaying = self.shouldBePlaying
            self.playWithAVPlayer(url: url, videoId: videoId, autoPlay: keepPlaying)
        }
    }

    // MARK: - Controls

    /// Starts playback of an audio URL (local file URL or direct remote stream URL).
    func play(url: URL, videoId: String? = nil, crossfade: Bool = false) {
        let canCrossfade = crossfade
            && self.crossfadeEnabled
            && self.isPlaying
            && (self.player != nil || self.isUsingSamplePlayer)
        let rampDuration = min(max(self.crossfadeDuration, 0.5), 12.0)

        if canCrossfade {
            self.detachCurrentPlayerForCrossfade()
        } else {
            self.stop()
        }

        self.hasFiredCrossfadeTrigger = false
        let initialVolume: Float = canCrossfade ? 0.0 : self.effectiveVolume

        if HLSAudioSamplePlayer.isHLSURL(url) {
            self.currentURL = url
            self.currentVideoId = videoId
            self.isUsingSamplePlayer = true
            self.shouldBePlaying = true
            self.samplePlayer.volume = initialVolume
            self.samplePlayer.play(url: url, videoId: videoId)
            self.isPlaying = true
            if canCrossfade {
                self.startCrossfadeRamp(duration: rampDuration)
            }
            return
        }
        self.playWithAVPlayer(url: url, videoId: videoId, initialVolume: initialVolume)
        if canCrossfade {
            self.startCrossfadeRamp(duration: rampDuration)
        }
    }

    private func playWithAVPlayer(
        url: URL,
        videoId: String?,
        initialVolume: Float? = nil,
        autoPlay: Bool = true
    ) {
        self.teardownActiveAVPlayer()
        self.currentURL = url
        self.currentVideoId = videoId
        self.hasFiredNearEnd = false
        self.isUsingSamplePlayer = false

        let playerItem = self.consumePreloadedItem(forVideoId: videoId) ?? AVPlayerItem(url: url)

        // Configure player item for low latency: buffer 1.5s so playback starts immediately,
        // and cap remote HLS bitrate so audio-only playback never stalls on high-resolution video segments.
        playerItem.preferredForwardBufferDuration = 1.5
        let scheme = url.scheme?.lowercased()
        let isRemoteURL = scheme == "https" || scheme == "http"
        if isRemoteURL {
            playerItem.preferredPeakBitRate = 450_000
        }

        let player = AVPlayer(playerItem: playerItem)
        player.automaticallyWaitsToMinimizeStalling = true
        player.volume = initialVolume ?? self.effectiveVolume
        player.audioOutputDeviceUniqueID = self.preferredAudioOutputDeviceUID
        self.player = player
        self.shouldBePlaying = autoPlay

        self.setupItemObservers(for: playerItem, in: player)

        if autoPlay {
            self.scheduleStartupTimeout(for: playerItem, in: player, url: url, timeoutSeconds: 6) { [weak self] in
                guard let self else { return }
                let failedVideoId = self.currentVideoId
                self.stop()
                self.onPlaybackFailed?(failedVideoId, URLError(.timedOut))
            }

            player.play()
            self.isPlaying = true
        } else {
            player.pause()
            self.isPlaying = false
        }
    }

    /// Convenience for local offline files.
    func play(fileURL: URL) {
        self.play(url: fileURL, videoId: nil)
    }

    /// Convenience for playing a DownloadItem.
    func play(item: DownloadManager.DownloadItem) {
        if let fileURL = DownloadManager.shared.fileURL(for: item.videoId) {
            self.play(url: fileURL, videoId: item.videoId)
        }
    }

    /// Preloads the next track into memory for gapless track transitions.
    func preloadNext(url: URL, videoId: String) {
        if HLSAudioSamplePlayer.isHLSURL(url) {
            Task {
                await HLSManifestCache.shared.prewarm(multivariantURL: url)
            }
            return
        }
        guard self.preloadedVideoId != videoId else { return }
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 1.5
        let scheme = url.scheme?.lowercased()
        if scheme == "https" || scheme == "http" {
            item.preferredPeakBitRate = 450_000
        }
        self.setPreload(item: item, videoId: videoId)
    }

    private func setupItemObservers(for playerItem: AVPlayerItem, in player: AVPlayer) {
        // Observe status (duration readiness and playback failure)
        self.durationObserver = playerItem.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            let status = item.status
            if status == .failed {
                let error = item.error
                Task { @MainActor [weak self] in
                    guard let self, self.player?.currentItem === item else { return }
                    let failedVideoId = self.currentVideoId
                    self.stop()
                    self.onPlaybackFailed?(failedVideoId, error)
                }
                return
            }
            guard status == .readyToPlay else { return }
            let duration = item.duration.seconds
            Task { @MainActor [weak self] in
                guard let self, self.player?.currentItem === item else { return }
                self.cancelStartupTimeout()
                if duration.isFinite, duration > 0 {
                    self.onDurationResolved?(duration)
                }
                self.attachSpectrumTap(to: item)
                if self.shouldBePlaying, let player = self.player, player.rate == 0 {
                    player.play()
                }
            }
        }

        self.installTimeControlStatusObserver(
            on: player,
            onPlaying: { [weak self] in
                self?.isPlaying = true
            },
            onPausedWhileStopped: { [weak self] in
                self?.isPlaying = false
            },
            onPausedWhileShouldBePlaying: { observedPlayer in
                if observedPlayer.currentItem?.status == .readyToPlay {
                    observedPlayer.play()
                }
            }
        )

        // Observe periodic time updates (every 200ms)
        let interval = CMTime(seconds: 0.2, preferredTimescale: 600)
        self.installPeriodicTimeObserver(on: player, interval: interval) { [weak self] seconds in
            guard let self else { return }
            self.onProgressUpdate?(seconds)

            // Check for 80% mark to trigger queue preloading
            let dur = self.duration
            if dur > 10, seconds / dur >= 0.8, !self.hasFiredNearEnd {
                self.hasFiredNearEnd = true
                self.onNearEnd?(seconds)
            }
            self.checkCrossfadeTriggerIfNeeded(at: seconds)
        }

        // Observe track completion
        self.installPlaybackEndObserver(for: playerItem) { [weak self] in
            guard let self else { return }
            self.isPlaying = false
            self.onPlaybackEnded?()
        }
    }

    /// Resumes playback.
    func resume() {
        self.shouldBePlaying = true
        if self.isUsingSamplePlayer {
            self.samplePlayer.resume()
            self.isPlaying = true
            return
        }
        guard let player = self.player else { return }
        player.play()
        self.isPlaying = true
    }

    /// Pauses playback.
    func pause() {
        self.shouldBePlaying = false
        if self.isUsingSamplePlayer {
            self.samplePlayer.pause()
            self.isPlaying = false
            return
        }
        guard let player = self.player else { return }
        player.pause()
        self.isPlaying = false
    }

    /// Toggles play/pause.
    func togglePlayPause() {
        if self.isPlaying {
            self.pause()
        } else {
            self.resume()
        }
    }

    /// Seeks to the specified position in seconds.
    func seek(to seconds: TimeInterval) {
        if self.isUsingSamplePlayer {
            self.samplePlayer.seek(to: seconds)
            return
        }
        guard let player = self.player else { return }
        let targetTime = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        player.seek(to: targetTime, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// Sets playback volume (0.0 to 1.0).
    func setVolume(_ volume: Double) {
        self.volume = Float(volume)
    }

    /// Stops playback and tears down observers.
    func stop() {
        self.shouldBePlaying = false
        self.stopCrossfade()
        if self.isUsingSamplePlayer {
            self.samplePlayer.stop()
            self.isUsingSamplePlayer = false
        }
        self.teardownActiveAVPlayer()
        self.currentURL = nil
        self.currentVideoId = nil
        self.isPlaying = false
        self.hasFiredNearEnd = false
        self.hasFiredCrossfadeTrigger = false
        AudioSpectrumService.resetLiveAudio()
    }

    // MARK: - Crossfade Helpers

    private func teardownActiveAVPlayer() {
        self.cancelStartupTimeout()
        self.removeAVObservers()
        self.player?.pause()
        self.player = nil
    }

    private func checkCrossfadeTriggerIfNeeded(at seconds: TimeInterval) {
        guard self.crossfadeEnabled, !self.hasFiredCrossfadeTrigger else { return }
        let fadeWindow = min(max(self.crossfadeDuration, 0.5), 12.0)
        let dur = self.duration
        guard dur > fadeWindow + 2.0, (dur - seconds) <= fadeWindow else { return }
        self.hasFiredCrossfadeTrigger = true
        self.onCrossfadeTrigger?()
    }

    private func detachCurrentPlayerForCrossfade() {
        self.stopCrossfade()
        self.cancelStartupTimeout()
        self.removeAVObservers()

        if self.isUsingSamplePlayer {
            // Stop sample player cleanly if incoming is also sample player (since samplePlayer is shared),
            // or let outgoing AVPlayer fade out.
            self.samplePlayer.stop()
            self.isUsingSamplePlayer = false
        } else if let current = self.player {
            self.outgoingPlayer = current
            self.player = nil
        }
    }

    private func startCrossfadeRamp(duration: TimeInterval) {
        self.crossfadeTask?.cancel()
        let steps = max(10, Int(duration * 30))
        let stepInterval = Duration.milliseconds(Int((duration / Double(steps)) * 1000))

        self.crossfadeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for step in 1 ... steps {
                try? await Task.sleep(for: stepInterval)
                guard !Task.isCancelled else { return }
                let t = Float(step) / Float(steps)
                let targetVol = self.effectiveVolume
                let incomingVol = targetVol * sin(t * (.pi / 2))
                let outgoingVol = targetVol * cos(t * (.pi / 2))

                self.outgoingPlayer?.volume = outgoingVol
                self.outgoingSamplePlayer?.volume = outgoingVol
                if self.isUsingSamplePlayer {
                    self.samplePlayer.volume = incomingVol
                } else {
                    self.player?.volume = incomingVol
                }
            }
            self.finishCrossfade()
        }
    }

    private func finishCrossfade() {
        self.outgoingPlayer?.pause()
        self.outgoingPlayer = nil
        self.outgoingSamplePlayer?.stop()
        self.outgoingSamplePlayer = nil
        self.applyEffectiveVolume()
    }

    private func stopCrossfade() {
        self.crossfadeTask?.cancel()
        self.crossfadeTask = nil
        self.outgoingPlayer?.pause()
        self.outgoingPlayer = nil
        self.outgoingSamplePlayer?.stop()
        self.outgoingSamplePlayer = nil
        self.applyEffectiveVolume()
    }

    // MARK: - Audio Spectrum Tap

    private func attachSpectrumTap(to playerItem: AVPlayerItem) {
        guard playerItem.audioMix == nil,
              let audioTrack = playerItem.tracks.first(where: { $0.assetTrack?.mediaType == .audio })?.assetTrack,
              let tap = SpectrumTapFactory.makeTap()
        else {
            return
        }

        let inputParams = AVMutableAudioMixInputParameters(track: audioTrack)
        inputParams.audioTapProcessor = tap
        let audioMix = AVMutableAudioMix()
        audioMix.inputParameters = [inputParams]
        playerItem.audioMix = audioMix
    }
}

// MARK: - SpectrumTapFactory

/// Non-isolated factory for `MTAudioProcessingTap` callbacks.
/// Keeping the C callbacks outside `@MainActor`-isolated `NativeAudioPlayer`
/// prevents Swift 6 from inserting main-queue executor assertions that crash
/// when MediaToolbox invokes `prepare`, `process`, or `finalize` on audio threads.
private enum SpectrumTapFactory {
    static func makeTap() -> MTAudioProcessingTap? {
        let context = SpectrumTapContext()
        let clientInfo = Unmanaged.passRetained(context).toOpaque()
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: clientInfo,
            init: { _, clientInfo, tapStorageOut in
                tapStorageOut.pointee = clientInfo
            },
            finalize: { tap in
                let storage = MTAudioProcessingTapGetStorage(tap)
                Unmanaged<SpectrumTapContext>.fromOpaque(storage).release()
            },
            prepare: { tap, _, processingFormat in
                let storage = MTAudioProcessingTapGetStorage(tap)
                let ctx = Unmanaged<SpectrumTapContext>.fromOpaque(storage).takeUnretainedValue()
                let asbd = processingFormat.pointee
                ctx.sampleRate = asbd.mSampleRate > 0 ? Float(asbd.mSampleRate) : 48000
                ctx.channelCount = asbd.mChannelsPerFrame
                ctx.isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
                ctx.isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
            },
            unprepare: nil,
            process: { tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
                let status = MTAudioProcessingTapGetSourceAudio(
                    tap,
                    numberFrames,
                    bufferListInOut,
                    flagsOut,
                    nil,
                    numberFramesOut
                )
                guard status == noErr else { return }
                let frames = Int(numberFramesOut.pointee)
                guard frames > 0 else { return }

                let storage = MTAudioProcessingTapGetStorage(tap)
                let ctx = Unmanaged<SpectrumTapContext>.fromOpaque(storage).takeUnretainedValue()
                guard ctx.isFloat else { return }

                let buffers = UnsafeMutableAudioBufferListPointer(bufferListInOut)
                if ctx.isNonInterleaved {
                    guard !buffers.isEmpty,
                          let left = buffers[0].mData?.bindMemory(to: Float.self, capacity: frames)
                    else {
                        return
                    }
                    let right: UnsafePointer<Float>? = buffers.count >= 2
                        ? UnsafePointer(buffers[1].mData?.bindMemory(to: Float.self, capacity: frames))
                        : nil
                    AudioSpectrumService.submitAudioSamples(
                        left: left,
                        right: right,
                        frameCount: frames,
                        sampleRate: ctx.sampleRate
                    )
                } else if ctx.channelCount == 2,
                          !buffers.isEmpty,
                          let interleaved = buffers[0].mData?.bindMemory(to: Float.self, capacity: frames * 2)
                {
                    AudioSpectrumService.submitInterleavedStereoSamples(
                        samples: interleaved,
                        frameCount: frames,
                        sampleRate: ctx.sampleRate
                    )
                } else if ctx.channelCount == 1,
                          !buffers.isEmpty,
                          let mono = buffers[0].mData?.bindMemory(to: Float.self, capacity: frames)
                {
                    AudioSpectrumService.submitAudioSamples(
                        left: mono,
                        right: nil,
                        frameCount: frames,
                        sampleRate: ctx.sampleRate
                    )
                }
            }
        )

        var tapOut: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects,
            &tapOut
        )
        guard status == noErr, let tap = tapOut else {
            Unmanaged<SpectrumTapContext>.fromOpaque(clientInfo).release()
            return nil
        }
        return tap
    }
}

// MARK: - SpectrumTapContext

private final class SpectrumTapContext {
    var sampleRate: Float = 48000
    var channelCount: UInt32 = 2
    var isFloat: Bool = true
    var isNonInterleaved: Bool = true
}
