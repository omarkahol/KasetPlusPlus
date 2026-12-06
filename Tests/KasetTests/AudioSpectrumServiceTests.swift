import Foundation
import SwiftUI
import Testing
@testable import KasetPlus

// MARK: - AudioSpectrumServiceTests

@Suite(.tags(.service))
@MainActor
struct AudioSpectrumServiceTests {
    @Test("Initial state has 12 zeroed bands and inactive live audio")
    func initialState() {
        let service = AudioSpectrumService()
        #expect(service.bandLevels.count == 12)
        #expect(service.bandLevels.allSatisfy { $0 == 0 })
        #expect(!service.isLiveAudioActive)
        #expect(!service.hasActiveLevels)
    }

    @Test("Fallback animation produces normalized non-zero bands when playing without live tap")
    func fallbackAnimationWhenPlaying() {
        let service = AudioSpectrumService()

        for stepIndex in 1 ... 15 {
            service.step(isPlaying: true, now: 100.0 + Double(stepIndex) * 0.033)
        }

        #expect(!service.isLiveAudioActive)
        #expect(service.hasActiveLevels)
        #expect(service.bandLevels.count == 12)
        #expect(service.bandLevels.allSatisfy { $0 >= 0 && $0 <= 1 })
        #expect(service.bandLevels.contains { $0 > 0.05 })
    }

    @Test("Pausing decays all bands cleanly back to zero")
    func pauseDecaysToZero() {
        let service = AudioSpectrumService()

        for stepIndex in 1 ... 12 {
            service.step(isPlaying: true, now: 200.0 + Double(stepIndex) * 0.033)
        }
        #expect(service.hasActiveLevels)

        // Step forward while paused until exponential release settles.
        for stepIndex in 1 ... 45 {
            service.step(isPlaying: false, now: 201.0 + Double(stepIndex) * 0.05)
        }

        #expect(!service.isLiveAudioActive)
        #expect(!service.hasActiveLevels)
        #expect(service.bandLevels.allSatisfy { $0 == 0 })
    }

    @Test("Live FFT analysis activates live mode and peaks in expected frequency band")
    func liveFFTAnalysis1kHzTone() {
        let analyzer = AudioSpectrumAnalyzer()
        #expect(analyzer != nil)
        let service = AudioSpectrumService(analyzer: analyzer)

        let sampleRate: Float = 48000
        let frameCount = 1024
        var samples = [Float](repeating: 0, count: frameCount)
        for i in 0 ..< frameCount {
            samples[i] = 0.5 * sinf(2 * .pi * 1000 * Float(i) / sampleRate)
        }

        let timestamp = 500.0
        samples.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            service.submitSamplesForTesting(
                left: base,
                right: base,
                frameCount: frameCount,
                sampleRate: sampleRate,
                timestamp: timestamp
            )
        }

        for stepIndex in 1 ... 10 {
            service.step(isPlaying: true, now: timestamp + Double(stepIndex) * 0.015)
        }

        #expect(service.isLiveAudioActive)
        #expect(service.bandLevels.allSatisfy { $0 >= 0 && $0 <= 1 })
        // Band 6 spans 804...1325 Hz, so a 1 kHz tone should dominate over low bass & top treble.
        #expect(service.bandLevels[6] > 0.5)
        #expect(service.bandLevels[6] > service.bandLevels[0])
        #expect(service.bandLevels[6] > service.bandLevels[11])
    }

    @Test("Live FFT analysis separates bass tone from treble")
    func liveFFTAnalysisBassTone() {
        let analyzer = AudioSpectrumAnalyzer()
        #expect(analyzer != nil)
        let service = AudioSpectrumService(analyzer: analyzer)

        let sampleRate: Float = 48000
        let frameCount = 1024
        var samples = [Float](repeating: 0, count: frameCount)
        for i in 0 ..< frameCount {
            samples[i] = 0.5 * sinf(2 * .pi * 140 * Float(i) / sampleRate)
        }

        let timestamp = 600.0
        samples.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            service.submitSamplesForTesting(
                left: base,
                right: nil,
                frameCount: frameCount,
                sampleRate: sampleRate,
                timestamp: timestamp
            )
        }

        for stepIndex in 1 ... 10 {
            service.step(isPlaying: true, now: timestamp + Double(stepIndex) * 0.015)
        }

        #expect(service.isLiveAudioActive)
        // Band 2 spans 109...180 Hz.
        #expect(service.bandLevels[2] > 0.4)
        #expect(service.bandLevels[2] > service.bandLevels[10])
    }

    @Test("Interleaved stereo samples feed analyzer and activate live mode")
    func interleavedStereoAnalysis() throws {
        let analyzer = try #require(AudioSpectrumAnalyzer())
        let service = AudioSpectrumService(analyzer: analyzer)

        let sampleRate: Float = 48000
        let frameCount = 1024
        var interleaved = [Float](repeating: 0, count: frameCount * 2)
        for i in 0 ..< frameCount {
            let value = 0.4 * sinf(2 * .pi * 440 * Float(i) / sampleRate)
            interleaved[i * 2] = value
            interleaved[i * 2 + 1] = value
        }

        let timestamp = 700.0
        interleaved.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            analyzer.submitInterleavedStereoSamples(
                samples: base,
                frameCount: frameCount,
                sampleRate: sampleRate,
                timestamp: timestamp
            )
        }

        for stepIndex in 1 ... 8 {
            service.step(isPlaying: true, now: timestamp + Double(stepIndex) * 0.015)
        }

        #expect(service.isLiveAudioActive)
        // Band 4 spans 296...488 Hz.
        #expect(service.bandLevels[4] > 0.4)
    }

    @Test("Live audio expires to fallback after timeout and reset clears live state")
    func liveAudioTimeoutAndReset() throws {
        let analyzer = try #require(AudioSpectrumAnalyzer())
        let service = AudioSpectrumService(analyzer: analyzer)

        let sampleRate: Float = 48000
        let frameCount = 1024
        let samples = (0 ..< frameCount).map { 0.5 * sinf(2 * .pi * 1000 * Float($0) / sampleRate) }
        let timestamp = 800.0

        samples.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            service.submitSamplesForTesting(
                left: base,
                right: base,
                frameCount: frameCount,
                sampleRate: sampleRate,
                timestamp: timestamp
            )
        }

        service.step(isPlaying: true, now: timestamp + 0.05)
        #expect(service.isLiveAudioActive)

        // Advance beyond liveAudioTimeout.
        service.step(isPlaying: true, now: timestamp + AudioSpectrumService.liveAudioTimeout + 0.1)
        #expect(!service.isLiveAudioActive)

        // Re-submit and verify reset clears it immediately.
        samples.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            service.submitSamplesForTesting(
                left: base,
                right: base,
                frameCount: frameCount,
                sampleRate: sampleRate,
                timestamp: timestamp + 1.0
            )
        }
        service.step(isPlaying: true, now: timestamp + 1.05)
        #expect(service.isLiveAudioActive)

        analyzer.reset()
        service.step(isPlaying: true, now: timestamp + 1.08)
        #expect(!service.isLiveAudioActive)
    }

    @Test("Digital silence does not mark live audio as active")
    func silenceDoesNotActivateLiveAudio() {
        let service = AudioSpectrumService()
        let silence = [Float](repeating: 0, count: 1024)
        let timestamp = 900.0

        silence.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            service.submitSamplesForTesting(
                left: base,
                right: base,
                frameCount: 1024,
                sampleRate: 48000,
                timestamp: timestamp
            )
        }

        service.step(isPlaying: true, now: timestamp + 0.05)
        #expect(!service.isLiveAudioActive)
    }

    @Test("MiniPlayerSoundbarView initializes with default and custom parameters")
    func soundbarViewInit() {
        let defaultView = MiniPlayerSoundbarView(isPlaying: true)
        #expect(defaultView.isPlaying)
        #expect(defaultView.barCount == 12)

        let customView = MiniPlayerSoundbarView(isPlaying: false, barCount: 8, accentColor: .pink)
        #expect(!customView.isPlaying)
        #expect(customView.barCount == 8)
    }
}
