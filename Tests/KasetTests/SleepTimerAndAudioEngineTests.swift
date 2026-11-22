import AudioToolbox
import Foundation
import Testing
@testable import KasetPlus

// MARK: - SleepTimerAndAudioEngineTests

@Suite(.tags(.service))
@MainActor
struct SleepTimerAndAudioEngineTests {
    @Test("EqualizerAudioEngine applies settings, loudness gain, and detects audio thread-safely")
    func equalizerAudioEngineSnapshotAndRender() {
        let engine = EqualizerAudioEngine()
        #expect(!engine.hasObservedAudio)

        var settings = EQSettings.flat
        settings.isEnabled = true
        settings.preampDB = -3.0
        engine.apply(settings: settings)
        engine.setLoudnessNormalizationGain(db: -6.0)

        let frames = 64
        var inputLeft = [Float](repeating: 0.0, count: frames)
        var inputRight = [Float](repeating: 0.0, count: frames)
        var outputLeft = [Float](repeating: 0.0, count: frames)
        var outputRight = [Float](repeating: 0.0, count: frames)

        let render = { (inL: UnsafeMutablePointer<Float>, inR: UnsafeMutablePointer<Float>, outL: UnsafeMutablePointer<Float>, outR: UnsafeMutablePointer<Float>) in
            let byteCount = UInt32(frames * MemoryLayout<Float>.size)
            let inList = AudioBufferList.allocate(maximumBuffers: 2)
            let outList = AudioBufferList.allocate(maximumBuffers: 2)
            defer {
                free(inList.unsafeMutablePointer)
                free(outList.unsafeMutablePointer)
            }
            inList[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: byteCount, mData: inL)
            inList[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: byteCount, mData: inR)
            outList[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: byteCount, mData: outL)
            outList[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: byteCount, mData: outR)
            engine.performRender(
                inputBuffers: inList.unsafePointer,
                frameCount: UInt32(frames),
                outputBuffers: outList.unsafeMutablePointer
            )
        }

        // Silent buffers keep hasObservedAudio == false.
        inputLeft.withUnsafeMutableBufferPointer { inL in
            inputRight.withUnsafeMutableBufferPointer { inR in
                outputLeft.withUnsafeMutableBufferPointer { outL in
                    outputRight.withUnsafeMutableBufferPointer { outR in
                        guard let bInL = inL.baseAddress, let bInR = inR.baseAddress,
                              let bOutL = outL.baseAddress, let bOutR = outR.baseAddress else { return }
                        render(bInL, bInR, bOutL, bOutR)
                    }
                }
            }
        }
        #expect(!engine.hasObservedAudio)

        // Non-zero samples mark hasObservedAudio == true and attenuate by preamp + loudness gain.
        inputLeft = [Float](repeating: 0.5, count: frames)
        inputRight = [Float](repeating: 0.5, count: frames)
        inputLeft.withUnsafeMutableBufferPointer { inL in
            inputRight.withUnsafeMutableBufferPointer { inR in
                outputLeft.withUnsafeMutableBufferPointer { outL in
                    outputRight.withUnsafeMutableBufferPointer { outR in
                        guard let bInL = inL.baseAddress, let bInR = inR.baseAddress,
                              let bOutL = outL.baseAddress, let bOutR = outR.baseAddress else { return }
                        render(bInL, bInR, bOutL, bOutR)
                    }
                }
            }
        }
        #expect(engine.hasObservedAudio)
        #expect(outputLeft[frames - 1] > 0 && outputLeft[frames - 1] < 0.5)
    }

    @Test("BaseAVPlayerController computes effectiveVolume with loudness normalization")
    func baseAVPlayerControllerLoudnessNormalization() {
        let controller = BaseAVPlayerController()
        controller.storedVolume = 0.8
        controller.loudnessNormalizationEnabled = false
        controller.loudnessGainDB = -6.0
        #expect(controller.effectiveVolume == 0.8)

        controller.loudnessNormalizationEnabled = true
        let expected = Float(0.8 * pow(10.0, -6.0 / 20.0))
        #expect(abs(controller.effectiveVolume - expected) < 0.001)

        // Clamped to 1.0 even with positive gain.
        controller.loudnessGainDB = 12.0
        #expect(controller.effectiveVolume == 1.0)
    }

    @Test("SleepTimerService starts and stops minutes and endOfTrack modes")
    func sleepTimerStartAndStop() {
        let timer = SleepTimerService.shared
        timer.stop()
        #expect(!timer.isActive)
        #expect(timer.mode == .off)

        timer.start(mode: .minutes(10))
        #expect(timer.isActive)
        #expect(timer.mode == .minutes(10))
        #expect(timer.remainingSeconds > 0)

        timer.start(mode: .endOfTrack)
        #expect(timer.isActive)
        #expect(timer.mode == .endOfTrack)

        timer.stop()
        #expect(!timer.isActive)
        #expect(timer.mode == .off)
    }

    @Test("QueuePersistenceStore saves, deduplicates, loads, and clears sessions")
    func queuePersistenceStoreLifecycle() throws {
        let suiteName = "com.kaset.test.QueuePersistenceStore.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = QueuePersistenceStore()
        store.defaults = defaults
        store.setNamespace("unit")

        let song = Song(id: "s1", title: "Track 1", artists: [], videoId: "v1")
        let session = PlayerService.PersistedPlaybackSession(
            queue: [song],
            entrySources: nil,
            currentIndex: 0,
            currentVideoId: "v1",
            progress: 12,
            duration: 180,
            ownerScope: "authenticated",
            shuffleMode: .off,
            preShuffleQueue: nil,
            preShuffleEntrySources: nil,
            preShuffleActiveIndex: nil,
            preShuffleEntryIndices: nil
        )

        #expect(try store.save(queue: [song], currentIndex: 0, session: session) == true)
        #expect(store.hasPersistedPayload())
        // Identical signature skips redundant write.
        #expect(try store.save(queue: [song], currentIndex: 0, session: session) == false)

        let loaded = try store.loadSession()
        #expect(loaded?.currentVideoId == "v1")
        #expect(loaded?.progress == 12)

        store.removeAll()
        #expect(!store.hasPersistedPayload())
        #expect(try store.loadSession() == nil)
    }
}
