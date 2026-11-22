import CoreAudio
import Foundation
import os
import Testing
@testable import KasetPlus

// MARK: - AudioOutputDeviceManagerTests

@Suite(.tags(.service))
@MainActor
struct AudioOutputDeviceManagerTests {
    private final class MockAudioOutputDeviceBackend: AudioOutputDeviceBackend, @unchecked Sendable {
        struct State {
            var devices: [AudioOutputDevice]
            var defaultID: AudioDeviceID?
            var setCalls: [AudioDeviceID] = []
            var shouldThrowOnSet: Bool = false
            var onChange: (@Sendable () -> Void)?
            var didStopObserving: Bool = false
        }

        private let state: OSAllocatedUnfairLock<State>

        init(devices: [AudioOutputDevice], defaultID: AudioDeviceID?) {
            self.state = OSAllocatedUnfairLock(initialState: State(devices: devices, defaultID: defaultID))
        }

        var setCalls: [AudioDeviceID] {
            self.state.withLock { $0.setCalls }
        }

        var didStopObserving: Bool {
            self.state.withLock { $0.didStopObserving }
        }

        func setShouldThrowOnSet(_ shouldThrow: Bool) {
            self.state.withLock { $0.shouldThrowOnSet = shouldThrow }
        }

        func simulateDeviceListChange(devices: [AudioOutputDevice], defaultID: AudioDeviceID?) {
            let callback = self.state.withLock { state -> (@Sendable () -> Void)? in
                state.devices = devices
                state.defaultID = defaultID
                return state.onChange
            }
            callback?()
        }

        func fetchOutputDevices() -> [AudioOutputDevice] {
            self.state.withLock { state in
                state.devices.map { device in
                    AudioOutputDevice(
                        id: device.id,
                        uid: device.uid,
                        name: device.name,
                        transportType: device.transportType,
                        isDefault: device.id == state.defaultID
                    )
                }
            }
        }

        func defaultOutputDeviceID() -> AudioDeviceID? {
            self.state.withLock { $0.defaultID }
        }

        func setDefaultOutputDevice(_ deviceID: AudioDeviceID) throws {
            try self.state.withLock { state in
                state.setCalls.append(deviceID)
                if state.shouldThrowOnSet {
                    throw AudioOutputDeviceError.coreAudioFailure(-1)
                }
                state.defaultID = deviceID
            }
        }

        func startObservingChanges(_ onChange: @escaping @Sendable () -> Void) {
            self.state.withLock { $0.onChange = onChange }
        }

        func stopObservingChanges() {
            self.state.withLock { state in
                state.onChange = nil
                state.didStopObserving = true
            }
        }
    }

    private static let builtIn = AudioOutputDevice(
        id: 10,
        uid: "BuiltInSpeakerDevice",
        name: "MacBook Pro Speakers",
        transportType: kAudioDeviceTransportTypeBuiltIn,
        isDefault: true
    )

    private static let headphones = AudioOutputDevice(
        id: 20,
        uid: "BluetoothHeadphones",
        name: "AirPods Pro",
        transportType: kAudioDeviceTransportTypeBluetooth,
        isDefault: false
    )

    @Test("Initializes with enumerated devices and default device")
    func initializesWithDevices() {
        let backend = MockAudioOutputDeviceBackend(
            devices: [Self.builtIn, Self.headphones],
            defaultID: Self.builtIn.id
        )
        let manager = AudioOutputDeviceManager(backend: backend)

        #expect(manager.outputDevices.count == 2)
        #expect(manager.defaultDeviceID == Self.builtIn.id)
        #expect(manager.defaultDevice?.name == "MacBook Pro Speakers")
        #expect(manager.lastError == nil)
    }

    @Test("Switching device updates default device ID and clears error")
    func selectDeviceSwitchesDefault() {
        let backend = MockAudioOutputDeviceBackend(
            devices: [Self.builtIn, Self.headphones],
            defaultID: Self.builtIn.id
        )
        let manager = AudioOutputDeviceManager(backend: backend)

        manager.selectDevice(Self.headphones)

        #expect(backend.setCalls == [Self.headphones.id])
        #expect(manager.defaultDeviceID == Self.headphones.id)
        #expect(manager.defaultDevice?.id == Self.headphones.id)
        #expect(manager.lastError == nil)
    }

    @Test("Selecting an unknown device records an error without calling backend")
    func selectUnknownDeviceRecordsError() {
        let backend = MockAudioOutputDeviceBackend(
            devices: [Self.builtIn],
            defaultID: Self.builtIn.id
        )
        let manager = AudioOutputDeviceManager(backend: backend)

        manager.selectDevice(id: 999)

        #expect(backend.setCalls.isEmpty)
        #expect(manager.lastError != nil)
        #expect(manager.defaultDeviceID == Self.builtIn.id)
    }

    @Test("Backend failure surfaces error and preserves previous default")
    func backendFailureSurfacesError() {
        let backend = MockAudioOutputDeviceBackend(
            devices: [Self.builtIn, Self.headphones],
            defaultID: Self.builtIn.id
        )
        backend.setShouldThrowOnSet(true)
        let manager = AudioOutputDeviceManager(backend: backend)

        manager.selectDevice(Self.headphones)

        #expect(manager.defaultDeviceID == Self.builtIn.id)
        #expect(manager.lastError != nil)
    }

    @Test("Hardware change notification refreshes device list")
    func hardwareChangeRefreshesDevices() async {
        let backend = MockAudioOutputDeviceBackend(
            devices: [Self.builtIn],
            defaultID: Self.builtIn.id
        )
        let manager = AudioOutputDeviceManager(backend: backend)
        #expect(manager.outputDevices.count == 1)

        backend.simulateDeviceListChange(
            devices: [Self.builtIn, Self.headphones],
            defaultID: Self.headphones.id
        )
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(20))

        #expect(manager.outputDevices.count == 2)
        #expect(manager.defaultDeviceID == Self.headphones.id)
    }
}
