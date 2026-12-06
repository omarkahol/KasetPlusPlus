import Accelerate
import Foundation
import Observation
import os
import QuartzCore

// MARK: - SpectrumSnapshot

/// Fixed-size, allocation-free snapshot of the 12-band FFT spectrum.
/// Stored as a 12-float tuple so reading/writing across threads never allocates.
struct SpectrumSnapshot: Sendable {
    // swiftlint:disable:next large_tuple
    var bands: (Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float) = (
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    )
    var timestamp: TimeInterval = 0

    func band(at index: Int) -> Float {
        switch index {
        case 0: self.bands.0
        case 1: self.bands.1
        case 2: self.bands.2
        case 3: self.bands.3
        case 4: self.bands.4
        case 5: self.bands.5
        case 6: self.bands.6
        case 7: self.bands.7
        case 8: self.bands.8
        case 9: self.bands.9
        case 10: self.bands.10
        case 11: self.bands.11
        default: 0
        }
    }

    mutating func setBand(_ value: Float, at index: Int) {
        switch index {
        case 0: self.bands.0 = value
        case 1: self.bands.1 = value
        case 2: self.bands.2 = value
        case 3: self.bands.3 = value
        case 4: self.bands.4 = value
        case 5: self.bands.5 = value
        case 6: self.bands.6 = value
        case 7: self.bands.7 = value
        case 8: self.bands.8 = value
        case 9: self.bands.9 = value
        case 10: self.bands.10 = value
        case 11: self.bands.11 = value
        default: break
        }
    }
}

// MARK: - AudioSpectrumAnalyzer

/// Real-time-safe 12-band FFT spectrum analyzer.
///
/// Pre-allocates all FFT and ring buffers in `init` so audio render threads
/// perform zero heap allocations and never block (using `withLockIfAvailable`).
final class AudioSpectrumAnalyzer: @unchecked Sendable {
    static let bandCount = 12
    static let fftSize = 1024
    private static let halfFFTSize = 512
    private static let log2FFTSize: vDSP_Length = 10
    private static let hopSize = 512

    private struct UncheckedSendablePointer<T>: @unchecked Sendable {
        let pointer: UnsafePointer<T>
    }

    private struct DSPState: @unchecked Sendable {
        let fftSetup: FFTSetup
        let ringBuffer: UnsafeMutablePointer<Float>
        let window: UnsafeMutablePointer<Float>
        let windowed: UnsafeMutablePointer<Float>
        let realPart: UnsafeMutablePointer<Float>
        let imagPart: UnsafeMutablePointer<Float>
        let magnitudes: UnsafeMutablePointer<Float>
        var writeIndex: Int = 0
        var samplesSinceFFT: Int = 0
        var filledCount: Int = 0
    }

    private let dspLock: OSAllocatedUnfairLock<DSPState>
    private let snapshotLock = OSAllocatedUnfairLock(initialState: SpectrumSnapshot())

    init?() {
        guard let fftSetup = vDSP_create_fftsetup(Self.log2FFTSize, FFTRadix(kFFTRadix2)) else {
            return nil
        }
        let ringBuffer = UnsafeMutablePointer<Float>.allocate(capacity: Self.fftSize)
        ringBuffer.initialize(repeating: 0, count: Self.fftSize)

        let window = UnsafeMutablePointer<Float>.allocate(capacity: Self.fftSize)
        window.initialize(repeating: 0, count: Self.fftSize)
        vDSP_hann_window(window, vDSP_Length(Self.fftSize), Int32(vDSP_HANN_NORM))

        let windowed = UnsafeMutablePointer<Float>.allocate(capacity: Self.fftSize)
        windowed.initialize(repeating: 0, count: Self.fftSize)

        let realPart = UnsafeMutablePointer<Float>.allocate(capacity: Self.halfFFTSize)
        realPart.initialize(repeating: 0, count: Self.halfFFTSize)

        let imagPart = UnsafeMutablePointer<Float>.allocate(capacity: Self.halfFFTSize)
        imagPart.initialize(repeating: 0, count: Self.halfFFTSize)

        let magnitudes = UnsafeMutablePointer<Float>.allocate(capacity: Self.halfFFTSize)
        magnitudes.initialize(repeating: 0, count: Self.halfFFTSize)

        let state = DSPState(
            fftSetup: fftSetup,
            ringBuffer: ringBuffer,
            window: window,
            windowed: windowed,
            realPart: realPart,
            imagPart: imagPart,
            magnitudes: magnitudes
        )
        self.dspLock = OSAllocatedUnfairLock(initialState: state)
    }

    deinit {
        self.dspLock.withLock { state in
            state.ringBuffer.deallocate()
            state.window.deallocate()
            state.windowed.deallocate()
            state.realPart.deallocate()
            state.imagPart.deallocate()
            state.magnitudes.deallocate()
            vDSP_destroy_fftsetup(state.fftSetup)
        }
    }

    /// Submits non-interleaved mono or stereo PCM samples from a real-time audio thread.
    /// Never allocates and never blocks.
    func submitSamples(
        left: UnsafePointer<Float>,
        right: UnsafePointer<Float>?,
        frameCount: Int,
        sampleRate: Float,
        timestamp: TimeInterval = CACurrentMediaTime()
    ) {
        guard frameCount > 0, sampleRate > 0 else { return }

        let leftBox = UncheckedSendablePointer(pointer: left)
        let rightBox = right.map { UncheckedSendablePointer(pointer: $0) }
        let computedSnapshot = self.dspLock.withLockIfAvailable { state -> SpectrumSnapshot? in
            let leftPtr = leftBox.pointer
            let rightPtr = rightBox?.pointer
            for i in 0 ..< frameCount {
                let sample: Float = if let rightPtr {
                    0.5 * (leftPtr[i] + rightPtr[i])
                } else {
                    leftPtr[i]
                }
                state.ringBuffer[state.writeIndex] = sample
                state.writeIndex = (state.writeIndex + 1) & (Self.fftSize - 1)
                if state.filledCount < Self.fftSize {
                    state.filledCount += 1
                }
                state.samplesSinceFFT += 1
            }

            if state.filledCount >= Self.fftSize, state.samplesSinceFFT >= Self.hopSize {
                state.samplesSinceFFT = 0
                return Self.computeSpectrum(
                    state: &state,
                    sampleRate: sampleRate,
                    timestamp: timestamp
                )
            }
            return nil
        }

        if case let .some(.some(snapshot)) = computedSnapshot {
            self.snapshotLock.withLockIfAvailable { current in
                current = snapshot
            }
        }
    }

    /// Submits interleaved stereo PCM samples from a real-time audio thread.
    /// Never allocates and never blocks.
    func submitInterleavedStereoSamples(
        samples: UnsafePointer<Float>,
        frameCount: Int,
        sampleRate: Float,
        timestamp: TimeInterval = CACurrentMediaTime()
    ) {
        guard frameCount > 0, sampleRate > 0 else { return }

        let samplesBox = UncheckedSendablePointer(pointer: samples)
        let computedSnapshot = self.dspLock.withLockIfAvailable { state -> SpectrumSnapshot? in
            let samplesPtr = samplesBox.pointer
            for i in 0 ..< frameCount {
                let base = i * 2
                let sample = 0.5 * (samplesPtr[base] + samplesPtr[base + 1])
                state.ringBuffer[state.writeIndex] = sample
                state.writeIndex = (state.writeIndex + 1) & (Self.fftSize - 1)
                if state.filledCount < Self.fftSize {
                    state.filledCount += 1
                }
                state.samplesSinceFFT += 1
            }

            if state.filledCount >= Self.fftSize, state.samplesSinceFFT >= Self.hopSize {
                state.samplesSinceFFT = 0
                return Self.computeSpectrum(
                    state: &state,
                    sampleRate: sampleRate,
                    timestamp: timestamp
                )
            }
            return nil
        }

        if case let .some(.some(snapshot)) = computedSnapshot {
            self.snapshotLock.withLockIfAvailable { current in
                current = snapshot
            }
        }
    }

    /// Reads the latest spectrum snapshot without blocking on contention.
    func latestSnapshot() -> SpectrumSnapshot? {
        self.snapshotLock.withLockIfAvailable { $0 }
    }

    /// Resets the ring buffer and latest snapshot.
    func reset() {
        self.dspLock.withLockIfAvailable { state in
            state.ringBuffer.initialize(repeating: 0, count: Self.fftSize)
            state.writeIndex = 0
            state.samplesSinceFFT = 0
            state.filledCount = 0
        }
        self.snapshotLock.withLockIfAvailable { current in
            current = SpectrumSnapshot()
        }
    }

    // MARK: - Private DSP

    private static func computeSpectrum(
        state: inout DSPState,
        sampleRate: Float,
        timestamp: TimeInterval
    ) -> SpectrumSnapshot {
        // Unwrap circular buffer into `windowed` starting at `writeIndex` (oldest sample).
        let tailCount = Self.fftSize - state.writeIndex
        if tailCount > 0 {
            state.windowed.update(from: state.ringBuffer + state.writeIndex, count: tailCount)
        }
        if state.writeIndex > 0 {
            (state.windowed + tailCount).update(from: state.ringBuffer, count: state.writeIndex)
        }

        // Apply Hann window in place.
        vDSP_vmul(state.windowed, 1, state.window, 1, state.windowed, 1, vDSP_Length(Self.fftSize))

        // Pack real samples into split complex format (even -> real, odd -> imag).
        var splitComplex = DSPSplitComplex(realp: state.realPart, imagp: state.imagPart)
        state.windowed.withMemoryRebound(to: DSPComplex.self, capacity: Self.halfFFTSize) { complexPtr in
            vDSP_ctoz(complexPtr, 2, &splitComplex, 1, vDSP_Length(Self.halfFFTSize))
        }

        // Perform forward real-to-complex FFT.
        vDSP_fft_zrip(state.fftSetup, &splitComplex, 1, Self.log2FFTSize, FFTDirection(kFFTDirection_Forward))

        // Compute squared magnitudes for bins 0 ..< halfFFTSize.
        vDSP_zvmags(&splitComplex, 1, state.magnitudes, 1, vDSP_Length(Self.halfFFTSize))

        // Scale factor for Hann-windowed real FFT amplitude: 1 / (N / 2)^2 = 4 / N^2
        let normScale: Float = 4.0 / Float(Self.fftSize * Self.fftSize)
        let binWidth = sampleRate / Float(Self.fftSize)
        let minDB: Float = -56.0
        let maxDB: Float = -6.0
        let dbRange = maxDB - minDB

        var snapshot = SpectrumSnapshot(timestamp: timestamp)
        var hasSignal = false

        for bandIndex in 0 ..< Self.bandCount {
            let lowHz = Self.bandEdge(at: bandIndex)
            let highHz = Self.bandEdge(at: bandIndex + 1)

            let lowBin = max(1, min(Self.halfFFTSize - 1, Int(floorf(lowHz / binWidth))))
            let highBin = max(lowBin, min(Self.halfFFTSize - 1, Int(ceilf(highHz / binWidth))))

            var peakPower: Float = 0
            var sumPower: Float = 0
            let binCount = highBin - lowBin + 1
            for bin in lowBin ... highBin {
                let power = state.magnitudes[bin] * normScale
                sumPower += power
                if power > peakPower {
                    peakPower = power
                }
            }
            // Blend average and peak power so narrow tonal peaks and broadband hits both read clearly.
            let avgPower = sumPower / Float(binCount)
            let blendedPower = 0.65 * avgPower + 0.35 * peakPower

            if blendedPower > 1e-10 {
                hasSignal = true
            }

            let db = 10.0 * log10f(max(blendedPower, 1e-9))
            // Gentle +1.5 dB/octave tilt above 1 kHz to balance musical treble roll-off.
            let centerHz = sqrtf(lowHz * highHz)
            let tiltDB: Float = centerHz > 1000 ? 1.5 * log2f(centerHz / 1000) : 0
            let normalized = (db + tiltDB - minDB) / dbRange
            let clamped = min(max(normalized, 0), 1)
            snapshot.setBand(clamped, at: bandIndex)
        }

        // If the buffer is pure digital silence, keep timestamp 0 so fallback can remain idle/inactive.
        if !hasSignal {
            snapshot.timestamp = 0
        }
        return snapshot
    }

    private static func bandEdge(at index: Int) -> Float {
        switch index {
        case 0: 40
        case 1: 66
        case 2: 109
        case 3: 180
        case 4: 296
        case 5: 488
        case 6: 804
        case 7: 1325
        case 8: 2184
        case 9: 3600
        case 10: 5934
        case 11: 9780
        case 12: 16000
        default: 16000
        }
    }
}

// MARK: - AudioSpectrumService

/// Observable main-actor service providing 12 normalized audio spectrum bands
/// (`0.0...1.0`) for the mini player soundbar.
///
/// Reads real-time FFT levels from ``EqualizerAudioEngine`` (when the EQ tap
/// is already running) or ``NativeAudioPlayer`` (`MTAudioProcessingTap` on
/// offline/downloaded tracks, which requires no macOS TCC permission). Never
/// triggers a Screen & System Audio Recording prompt on its own; falls back to
/// a smooth, musical animation driven by `isPlaying` when live audio is
/// unavailable.
@MainActor
@Observable
final class AudioSpectrumService {
    // swiftlint:disable:next modifier_order
    private nonisolated static let sharedAnalyzer = AudioSpectrumAnalyzer()
    static let shared = AudioSpectrumService(analyzer: AudioSpectrumService.sharedAnalyzer)
    static let bandCount = AudioSpectrumAnalyzer.bandCount

    /// Timeout after which live audio is considered inactive if no new non-silent
    /// FFT frames have arrived.
    static let liveAudioTimeout: TimeInterval = 0.25

    /// 12 normalized band levels in `0.0...1.0`.
    private(set) var bandLevels: [Float]

    /// `true` when real-time PCM samples from `EqualizerAudioEngine` or
    /// `NativeAudioPlayer` are actively driving ``bandLevels``.
    private(set) var isLiveAudioActive: Bool = false

    /// Whether any band still has visible energy (used to finish decay smoothly on pause).
    var hasActiveLevels: Bool {
        self.bandLevels.contains { $0 > 0.002 }
    }

    // swiftlint:disable:next modifier_order
    @ObservationIgnored private nonisolated let analyzer: AudioSpectrumAnalyzer?
    @ObservationIgnored private var updateTask: Task<Void, Never>?
    @ObservationIgnored private var consumerCount: Int = 0
    @ObservationIgnored private var isPlaying: Bool = false
    @ObservationIgnored private var lastStepTimestamp: TimeInterval?

    init(analyzer: AudioSpectrumAnalyzer? = AudioSpectrumAnalyzer()) {
        self.analyzer = analyzer
        self.bandLevels = Array(repeating: 0, count: Self.bandCount)
    }

    // MARK: - Real-Time Audio Tap Entry Points (nonisolated, RT-safe)

    /// Submits non-interleaved mono or stereo PCM samples from an audio render thread.
    nonisolated static func submitAudioSamples(
        left: UnsafePointer<Float>,
        right: UnsafePointer<Float>?,
        frameCount: Int,
        sampleRate: Float,
        timestamp: TimeInterval = CACurrentMediaTime()
    ) {
        self.sharedAnalyzer?.submitSamples(
            left: left,
            right: right,
            frameCount: frameCount,
            sampleRate: sampleRate,
            timestamp: timestamp
        )
    }

    /// Submits interleaved stereo PCM samples from an audio render thread.
    nonisolated static func submitInterleavedStereoSamples(
        samples: UnsafePointer<Float>,
        frameCount: Int,
        sampleRate: Float,
        timestamp: TimeInterval = CACurrentMediaTime()
    ) {
        self.sharedAnalyzer?.submitInterleavedStereoSamples(
            samples: samples,
            frameCount: frameCount,
            sampleRate: sampleRate,
            timestamp: timestamp
        )
    }

    /// Clears buffered live audio samples when playback stops.
    nonisolated static func resetLiveAudio() {
        self.sharedAnalyzer?.reset()
    }

    /// Instance-level sample submission helper for isolated unit tests.
    nonisolated func submitSamplesForTesting(
        left: UnsafePointer<Float>,
        right: UnsafePointer<Float>? = nil,
        frameCount: Int,
        sampleRate: Float,
        timestamp: TimeInterval
    ) {
        self.analyzer?.submitSamples(
            left: left,
            right: right,
            frameCount: frameCount,
            sampleRate: sampleRate,
            timestamp: timestamp
        )
    }

    // MARK: - Consumer Lifecycle

    /// Registers or unregisters a visible soundbar consumer.
    /// Reference-counted so view transitions don't prematurely stop the loop.
    func setConsumerActive(_ active: Bool, isPlaying: Bool) {
        if active {
            self.consumerCount += 1
            self.isPlaying = isPlaying
            self.ensureUpdateLoopIfNeeded()
        } else {
            self.consumerCount = max(0, self.consumerCount - 1)
            if self.consumerCount == 0 {
                self.stopUpdateLoop()
            }
        }
    }

    /// Updates playback state for active consumers.
    func setPlaybackState(isPlaying: Bool) {
        self.isPlaying = isPlaying
        if isPlaying {
            self.ensureUpdateLoopIfNeeded()
        }
    }

    // MARK: - Frame Stepping

    /// Advances ``bandLevels`` and ``isLiveAudioActive`` to `now`.
    /// Exposed internally so unit tests can step deterministically.
    func step(isPlaying: Bool, now: TimeInterval = CACurrentMediaTime()) {
        let dt: TimeInterval = if let last = self.lastStepTimestamp {
            min(max(now - last, 1.0 / 120.0), 0.1)
        } else {
            1.0 / 30.0
        }
        self.lastStepTimestamp = now

        let snapshot = self.analyzer?.latestSnapshot()
        let liveFresh = if let snapshot, snapshot.timestamp > 0 {
            (now - snapshot.timestamp) <= Self.liveAudioTimeout
        } else {
            false
        }

        let liveActive = isPlaying && liveFresh
        self.isLiveAudioActive = liveActive

        let attackAlpha = Float(1.0 - exp(-dt / 0.035))
        let releaseAlpha = Float(1.0 - exp(-dt / 0.140))

        var nextLevels = self.bandLevels
        for index in 0 ..< Self.bandCount {
            let target: Float = if !isPlaying {
                0
            } else if liveActive, let snapshot {
                snapshot.band(at: index)
            } else {
                Self.fallbackTarget(bandIndex: index, time: now)
            }

            let current = nextLevels[index]
            let alpha = target > current ? attackAlpha : releaseAlpha
            var updated = current + (target - current) * alpha
            if !isPlaying, updated < 0.002 {
                updated = 0
            }
            nextLevels[index] = min(max(updated, 0), 1)
        }
        self.bandLevels = nextLevels
    }

    // MARK: - Private Helpers

    private func ensureUpdateLoopIfNeeded() {
        guard self.consumerCount > 0, self.isPlaying || self.hasActiveLevels, self.updateTask == nil else { return }

        self.lastStepTimestamp = CACurrentMediaTime()
        self.updateTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                guard self.consumerCount > 0 else { break }
                self.step(isPlaying: self.isPlaying, now: CACurrentMediaTime())
                if !self.isPlaying, !self.hasActiveLevels {
                    break
                }
                try? await Task.sleep(for: .milliseconds(33))
            }
            self?.updateTask = nil
        }
    }

    private func stopUpdateLoop() {
        self.updateTask?.cancel()
        self.updateTask = nil
        self.lastStepTimestamp = nil
    }

    /// Generates a smooth, musical multi-harmonic fallback level for `bandIndex` at `time`.
    private static func fallbackTarget(bandIndex: Int, time: TimeInterval) -> Float {
        let idx = Double(bandIndex)
        // Bass-heavy envelope + mid groove + high shimmer
        let beat = 0.5 + 0.5 * sin(time * 3.8 - idx * 0.28)
        let groove = 0.5 + 0.5 * sin(time * 6.3 + idx * 0.65)
        let shimmer = 0.5 + 0.5 * cos(time * 9.7 - idx * 1.05)

        // Subtle arch weighting so center/bass bands feel fuller than extreme edges
        let centerDist = abs(idx - 4.5) / 6.5
        let spectralShape = 1.0 - 0.32 * centerDist

        let raw = (0.45 * beat + 0.35 * groove + 0.20 * shimmer) * spectralShape
        let clamped = min(max(raw, 0.10), 0.92)
        return Float(clamped)
    }
}
