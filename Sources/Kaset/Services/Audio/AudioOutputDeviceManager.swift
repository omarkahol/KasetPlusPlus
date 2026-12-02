import CoreAudio
import Foundation
import Observation
import os

// MARK: - AudioOutputDevice

/// Represents an available macOS audio output device.
struct AudioOutputDevice: Identifiable, Equatable, Hashable, Sendable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let transportType: UInt32
    let isDefault: Bool
}

// MARK: - AudioOutputDeviceError

/// Errors thrown when querying or switching Core Audio output devices.
enum AudioOutputDeviceError: Error, Equatable, LocalizedError {
    case deviceNotFound(AudioDeviceID)
    case coreAudioFailure(OSStatus)

    var errorDescription: String? {
        switch self {
        case let .deviceNotFound(id):
            String(localized: "Audio output device \(id) was not found.")
        case let .coreAudioFailure(status):
            String(localized: "Failed to switch audio output device (status \(status)).")
        }
    }
}

// MARK: - AudioOutputDeviceBackend

/// Abstraction over Core Audio HAL device enumeration and default-output switching.
protocol AudioOutputDeviceBackend: AnyObject, Sendable {
    func fetchOutputDevices() -> [AudioOutputDevice]
    func defaultOutputDeviceID() -> AudioDeviceID?
    func setDefaultOutputDevice(_ deviceID: AudioDeviceID) throws
    func startObservingChanges(_ onChange: @escaping @Sendable () -> Void)
    func stopObservingChanges()
}

// MARK: - CoreAudioOutputDeviceBackend

/// Production Core Audio HAL implementation for enumerating and switching output devices.
final class CoreAudioOutputDeviceBackend: AudioOutputDeviceBackend, @unchecked Sendable {
    private let listenerLock = OSAllocatedUnfairLock<ListenerState>(initialState: ListenerState())

    private struct ListenerBlockBox: @unchecked Sendable {
        let block: AudioObjectPropertyListenerBlock
    }

    private struct ListenerState: Sendable {
        var onChange: (@Sendable () -> Void)?
        var devicesBlock: ListenerBlockBox?
        var defaultDeviceBlock: ListenerBlockBox?
    }

    deinit {
        self.stopObservingChanges()
    }

    func fetchOutputDevices() -> [AudioOutputDevice] {
        let defaultID = self.defaultOutputDeviceID()
        let deviceIDs = self.allAudioDeviceIDs()

        return deviceIDs.compactMap { deviceID in
            guard self.hasOutputStreams(deviceID: deviceID),
                  !self.isHiddenDevice(deviceID: deviceID),
                  let name = self.stringProperty(
                      deviceID: deviceID,
                      selector: kAudioDevicePropertyDeviceNameCFString
                  ),
                  !name.isEmpty
            else {
                return nil
            }
            let uid = self.stringProperty(
                deviceID: deviceID,
                selector: kAudioDevicePropertyDeviceUID
            ) ?? String(deviceID)
            guard !Self.isInternalAggregateDevice(name: name, uid: uid) else {
                return nil
            }
            let transportType = self.uint32Property(
                deviceID: deviceID,
                selector: kAudioDevicePropertyTransportType
            ) ?? 0
            return AudioOutputDevice(
                id: deviceID,
                uid: uid,
                name: name,
                transportType: transportType,
                isDefault: deviceID == defaultID
            )
        }
        .sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault {
                return lhs.isDefault
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    func defaultOutputDeviceID() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }

    func setDefaultOutputDevice(_ deviceID: AudioDeviceID) throws {
        var mutableID = deviceID
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            size,
            &mutableID
        )
        guard status == noErr else {
            throw AudioOutputDeviceError.coreAudioFailure(status)
        }
    }

    func startObservingChanges(_ onChange: @escaping @Sendable () -> Void) {
        self.stopObservingChanges()

        let devicesBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.listenerLock.withLock { $0.onChange }?()
        }
        let defaultDeviceBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.listenerLock.withLock { $0.onChange }?()
        }

        var devicesAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var defaultAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let systemID = AudioObjectID(kAudioObjectSystemObject)
        let devicesStatus = AudioObjectAddPropertyListenerBlock(
            systemID, &devicesAddress, nil, devicesBlock
        )
        let defaultStatus = AudioObjectAddPropertyListenerBlock(
            systemID, &defaultAddress, nil, defaultDeviceBlock
        )

        let devicesBox = devicesStatus == noErr ? ListenerBlockBox(block: devicesBlock) : nil
        let defaultBox = defaultStatus == noErr ? ListenerBlockBox(block: defaultDeviceBlock) : nil
        self.listenerLock.withLock { state in
            state.onChange = onChange
            state.devicesBlock = devicesBox
            state.defaultDeviceBlock = defaultBox
        }
    }

    func stopObservingChanges() {
        let blocks = self.listenerLock.withLock { state -> (ListenerBlockBox?, ListenerBlockBox?) in
            let existing = (state.devicesBlock, state.defaultDeviceBlock)
            state.onChange = nil
            state.devicesBlock = nil
            state.defaultDeviceBlock = nil
            return existing
        }

        let systemID = AudioObjectID(kAudioObjectSystemObject)
        if let devicesBlock = blocks.0?.block {
            var devicesAddress = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemID, &devicesAddress, nil, devicesBlock)
        }
        if let defaultDeviceBlock = blocks.1?.block {
            var defaultAddress = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemID, &defaultAddress, nil, defaultDeviceBlock)
        }
    }

    // MARK: - Private HAL Helpers

    private func allAudioDeviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        )
        guard sizeStatus == noErr, dataSize > 0 else { return [] }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: kAudioObjectUnknown, count: count)
        let dataStatus = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceIDs
        )
        guard dataStatus == noErr else { return [] }
        return deviceIDs.filter { $0 != kAudioObjectUnknown }
    }

    private func isHiddenDevice(deviceID: AudioDeviceID) -> Bool {
        (self.uint32Property(deviceID: deviceID, selector: kAudioDevicePropertyIsHidden) ?? 0) != 0
    }

    static func isInternalAggregateDevice(name: String, uid: String) -> Bool {
        name == "KasetPlus EQ Aggregate"
            || uid.hasPrefix("com.sertacozercan.Kaset.EQ.Aggregate.")
    }

    private func hasOutputStreams(deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        let status = AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize)
        return status == noErr && dataSize > 0
    }

    private func stringProperty(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfValue: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &cfValue)
        guard status == noErr, let str = cfValue?.takeRetainedValue() as String? else { return nil }
        return str
    }

    private func uint32Property(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        guard status == noErr else { return nil }
        return value
    }
}

// MARK: - AudioOutputDeviceManager

/// Manages enumerating macOS audio output devices and switching the active
/// system default output device from within Kaset.
@MainActor
@Observable
final class AudioOutputDeviceManager {
    static let shared = AudioOutputDeviceManager()

    private(set) var outputDevices: [AudioOutputDevice] = []
    private(set) var defaultDeviceID: AudioDeviceID?
    private(set) var lastError: String?

    var defaultDevice: AudioOutputDevice? {
        self.outputDevices.first { $0.id == self.defaultDeviceID }
            ?? self.outputDevices.first(where: \.isDefault)
    }

    private let backend: any AudioOutputDeviceBackend
    private let logger = DiagnosticsLogger.equalizer

    init(backend: any AudioOutputDeviceBackend = CoreAudioOutputDeviceBackend()) {
        self.backend = backend
        self.refreshDevices()
        self.backend.startObservingChanges { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshDevices()
            }
        }
    }

    deinit {
        self.backend.stopObservingChanges()
    }

    /// Refreshes the cached list of output devices and current default device ID.
    func refreshDevices() {
        self.outputDevices = self.backend.fetchOutputDevices()
        self.defaultDeviceID = self.backend.defaultOutputDeviceID()
    }

    /// Switches the active output device to `device`.
    func selectDevice(_ device: AudioOutputDevice) {
        self.selectDevice(id: device.id)
    }

    /// Switches the active output device by Core Audio `AudioDeviceID`.
    func selectDevice(id deviceID: AudioDeviceID) {
        guard let device = self.outputDevices.first(where: { $0.id == deviceID }) else {
            self.lastError = AudioOutputDeviceError.deviceNotFound(deviceID).localizedDescription
            return
        }
        NativeAudioPlayer.shared.setAudioOutputDevice(uid: device.uid)
        NativeVideoPlayer.shared.setAudioOutputDevice(uid: device.uid)
        do {
            try self.backend.setDefaultOutputDevice(deviceID)
            self.lastError = nil
            self.refreshDevices()
            EqualizerService.shared.handleDefaultOutputDeviceChange()
            self.logger.info("Switched audio output device to \(device.name) (\(deviceID))")
        } catch {
            self.lastError = error.localizedDescription
            self.logger.error("Failed to switch audio output device \(deviceID): \(error.localizedDescription)")
        }
    }
}
