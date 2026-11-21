import Foundation
import Observation

// MARK: - UbiquitousKeyValueStoring

/// Abstraction over `NSUbiquitousKeyValueStore` for testability.
@MainActor
protocol UbiquitousKeyValueStoring: AnyObject {
    func data(forKey aKey: String) -> Data?
    func set(_ aData: Data?, forKey aKey: String)
    @discardableResult
    func synchronize() -> Bool
}

// MARK: - NSUbiquitousKeyValueStore + UbiquitousKeyValueStoring

extension NSUbiquitousKeyValueStore: UbiquitousKeyValueStoring {}

// MARK: - ICloudSyncEnvelope

/// Timestamped wrapper used for conflict-safe iCloud KVS syncing.
struct ICloudSyncEnvelope<Payload: Codable>: Codable {
    let updatedAt: Date
    let deviceId: String
    let payload: Payload
}

// MARK: - SyncedSettingsSnapshot

/// Key `SettingsManager` preferences synced across devices via iCloud.
struct SyncedSettingsSnapshot: Codable, Equatable, Sendable {
    var crossfadeEnabled: Bool
    var crossfadeDuration: Double
    var loudnessNormalizationEnabled: Bool
    var lyricsTranslationLanguage: String
    var syncedLyricsEnabled: Bool
    var romanizationEnabled: Bool
    var playbackAudioQuality: String
    var contentLanguage: String
    var ambientBackdropEnabled: Bool
    var smartShuffleEnabled: Bool
    var showNowPlayingNotifications: Bool
}

// MARK: - ICloudSyncService

/// Synchronizes sidebar pins, favorites, EQ settings, and key app preferences via `NSUbiquitousKeyValueStore`.
@MainActor
@Observable
final class ICloudSyncService {
    static let shared = ICloudSyncService()

    enum StoreKeys {
        static let sidebarPins = "icloud.kaset.sidebarPins.v1"
        static let favorites = "icloud.kaset.favorites.v1"
        static let eqSettings = "icloud.kaset.eqSettings.v1"
        static let settings = "icloud.kaset.settings.v1"
    }

    private enum LocalTimestampKeys {
        static let sidebarPins = "icloud.localTimestamp.sidebarPins"
        static let favorites = "icloud.localTimestamp.favorites"
        static let eqSettings = "icloud.localTimestamp.eqSettings"
        static let settings = "icloud.localTimestamp.settings"
        static let deviceId = "icloud.deviceIdentifier"
    }

    /// Timestamp of the most recent completed sync pass.
    private(set) var lastSyncedAt: Date?

    /// Whether a sync pass is currently running.
    private(set) var isSyncing = false

    private let store: any UbiquitousKeyValueStoring
    private let defaults: UserDefaults
    private let settingsManager: SettingsManager
    private let sidebarPinsManager: SidebarPinnedItemsManager
    private let favoritesStore: FavoritesPersistenceStore
    private let favoritesScopeProvider: @MainActor () -> String
    private let eqSettingsReader: @MainActor () -> EQSettings
    private let eqSettingsWriter: @MainActor (EQSettings) -> Void
    private let now: () -> Date
    private let deviceId: String
    private let logger = DiagnosticsLogger.ui

    @ObservationIgnored private var externalChangeObserver: NSObjectProtocol?
    @ObservationIgnored private var settingsToggleObserver: NSObjectProtocol?

    private static var defaultFavoritesDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return appSupport.appendingPathComponent("Kaset", isDirectory: true)
    }

    init(
        store: any UbiquitousKeyValueStoring = NSUbiquitousKeyValueStore.default,
        defaults: UserDefaults = .standard,
        settingsManager: SettingsManager = .shared,
        sidebarPinsManager: SidebarPinnedItemsManager = .shared,
        favoritesStore: FavoritesPersistenceStore? = nil,
        favoritesScopeProvider: @escaping @MainActor () -> String = { "default" },
        eqSettingsReader: @escaping @MainActor () -> EQSettings = { EqualizerService.shared.settings },
        eqSettingsWriter: @escaping @MainActor (EQSettings) -> Void = { EqualizerService.shared.settings = $0 },
        now: @escaping () -> Date = Date.init,
        observeSystemNotifications: Bool = true
    ) {
        self.store = store
        self.defaults = defaults
        self.settingsManager = settingsManager
        self.sidebarPinsManager = sidebarPinsManager
        self.favoritesStore = favoritesStore ?? FavoritesPersistenceStore(storageDirectory: Self.defaultFavoritesDirectory)
        self.favoritesScopeProvider = favoritesScopeProvider
        self.eqSettingsReader = eqSettingsReader
        self.eqSettingsWriter = eqSettingsWriter
        self.now = now

        if let existingId = defaults.string(forKey: LocalTimestampKeys.deviceId), !existingId.isEmpty {
            self.deviceId = existingId
        } else {
            let generated = UUID().uuidString
            defaults.set(generated, forKey: LocalTimestampKeys.deviceId)
            self.deviceId = generated
        }

        if observeSystemNotifications {
            self.startObserving()
        }
    }

    /// Runs a full bidirectional sync pass if `iCloudSyncEnabled` is true.
    @discardableResult
    func syncNow() -> Bool {
        guard self.settingsManager.iCloudSyncEnabled, !self.isSyncing else { return false }

        self.isSyncing = true
        defer { self.isSyncing = false }

        _ = self.store.synchronize()

        self.syncSidebarPins()
        self.syncFavorites()
        self.syncEQSettings()
        self.syncPreferences()

        let didSync = self.store.synchronize()
        self.lastSyncedAt = self.now()
        return didSync
    }

    /// Pushes current local state to iCloud with a fresh timestamp (call after local mutations).
    func pushLocalChanges() {
        guard self.settingsManager.iCloudSyncEnabled else { return }
        let timestamp = self.now()

        self.writeEnvelope(self.sidebarPinsManager.items, forStoreKey: StoreKeys.sidebarPins, localTimestampKey: LocalTimestampKeys.sidebarPins, timestamp: timestamp)

        let scopeId = self.favoritesScopeProvider()
        let localFavorites = (try? self.favoritesStore.loadItems(for: scopeId)) ?? []
        self.writeEnvelope(localFavorites, forStoreKey: StoreKeys.favorites, localTimestampKey: LocalTimestampKeys.favorites, timestamp: timestamp)

        self.writeEnvelope(self.eqSettingsReader(), forStoreKey: StoreKeys.eqSettings, localTimestampKey: LocalTimestampKeys.eqSettings, timestamp: timestamp)
        self.writeEnvelope(self.currentSettingsSnapshot(), forStoreKey: StoreKeys.settings, localTimestampKey: LocalTimestampKeys.settings, timestamp: timestamp)

        _ = self.store.synchronize()
        self.lastSyncedAt = timestamp
    }

    // MARK: - Domain Sync

    private func syncSidebarPins() {
        let localTimestamp = self.localTimestamp(forKey: LocalTimestampKeys.sidebarPins)
        let localItems = self.sidebarPinsManager.items

        if let remote: ICloudSyncEnvelope<[SidebarPinnedItem]> = self.readEnvelope(forStoreKey: StoreKeys.sidebarPins) {
            if remote.updatedAt > localTimestamp {
                // Merge remote and local pins without losing items from either device when both changed.
                let merged = Self.mergeSidebarPins(local: localItems, remote: remote.payload, remoteIsNewer: true)
                self.sidebarPinsManager.applySyncedItems(merged)
                self.setLocalTimestamp(remote.updatedAt, forKey: LocalTimestampKeys.sidebarPins)
                if merged != remote.payload {
                    self.writeEnvelope(merged, forStoreKey: StoreKeys.sidebarPins, localTimestampKey: LocalTimestampKeys.sidebarPins, timestamp: self.now())
                }
            } else if localTimestamp > remote.updatedAt {
                self.writeEnvelope(localItems, forStoreKey: StoreKeys.sidebarPins, localTimestampKey: LocalTimestampKeys.sidebarPins, timestamp: localTimestamp)
            }
        } else if !localItems.isEmpty {
            self.writeEnvelope(localItems, forStoreKey: StoreKeys.sidebarPins, localTimestampKey: LocalTimestampKeys.sidebarPins, timestamp: self.now())
        }
    }

    private func syncFavorites() {
        let scopeId = self.favoritesScopeProvider()
        let localTimestamp = self.localTimestamp(forKey: LocalTimestampKeys.favorites)
        let localItems = (try? self.favoritesStore.loadItems(for: scopeId)) ?? []

        if let remote: ICloudSyncEnvelope<[FavoriteItem]> = self.readEnvelope(forStoreKey: StoreKeys.favorites) {
            if remote.updatedAt > localTimestamp {
                let merged = self.favoritesStore.mergeSyncedItems(remote.payload, for: scopeId)
                self.setLocalTimestamp(remote.updatedAt, forKey: LocalTimestampKeys.favorites)
                if merged.map(\.contentId) != remote.payload.map(\.contentId) {
                    self.writeEnvelope(merged, forStoreKey: StoreKeys.favorites, localTimestampKey: LocalTimestampKeys.favorites, timestamp: self.now())
                }
            } else if localTimestamp > remote.updatedAt {
                self.writeEnvelope(localItems, forStoreKey: StoreKeys.favorites, localTimestampKey: LocalTimestampKeys.favorites, timestamp: localTimestamp)
            }
        } else if !localItems.isEmpty {
            self.writeEnvelope(localItems, forStoreKey: StoreKeys.favorites, localTimestampKey: LocalTimestampKeys.favorites, timestamp: self.now())
        }
    }

    private func syncEQSettings() {
        let localTimestamp = self.localTimestamp(forKey: LocalTimestampKeys.eqSettings)
        let localEQ = self.eqSettingsReader()

        if let remote: ICloudSyncEnvelope<EQSettings> = self.readEnvelope(forStoreKey: StoreKeys.eqSettings) {
            if remote.updatedAt > localTimestamp {
                if remote.payload != localEQ {
                    self.eqSettingsWriter(remote.payload)
                }
                self.setLocalTimestamp(remote.updatedAt, forKey: LocalTimestampKeys.eqSettings)
            } else if localTimestamp > remote.updatedAt {
                self.writeEnvelope(localEQ, forStoreKey: StoreKeys.eqSettings, localTimestampKey: LocalTimestampKeys.eqSettings, timestamp: localTimestamp)
            }
        } else {
            self.writeEnvelope(localEQ, forStoreKey: StoreKeys.eqSettings, localTimestampKey: LocalTimestampKeys.eqSettings, timestamp: self.now())
        }
    }

    private func syncPreferences() {
        let localTimestamp = self.localTimestamp(forKey: LocalTimestampKeys.settings)
        let localSnapshot = self.currentSettingsSnapshot()

        if let remote: ICloudSyncEnvelope<SyncedSettingsSnapshot> = self.readEnvelope(forStoreKey: StoreKeys.settings) {
            if remote.updatedAt > localTimestamp {
                self.applySettingsSnapshot(remote.payload)
                self.setLocalTimestamp(remote.updatedAt, forKey: LocalTimestampKeys.settings)
            } else if localTimestamp > remote.updatedAt {
                self.writeEnvelope(localSnapshot, forStoreKey: StoreKeys.settings, localTimestampKey: LocalTimestampKeys.settings, timestamp: localTimestamp)
            }
        } else {
            self.writeEnvelope(localSnapshot, forStoreKey: StoreKeys.settings, localTimestampKey: LocalTimestampKeys.settings, timestamp: self.now())
        }
    }

    // MARK: - Helpers

    private static func mergeSidebarPins(
        local: [SidebarPinnedItem],
        remote: [SidebarPinnedItem],
        remoteIsNewer: Bool
    ) -> [SidebarPinnedItem] {
        let primary = remoteIsNewer ? remote : local
        let secondary = remoteIsNewer ? local : remote
        var seen = Set<String>()
        var merged: [SidebarPinnedItem] = []

        for item in primary + secondary where seen.insert(item.contentId).inserted {
            merged.append(item)
        }
        return merged
    }

    private func currentSettingsSnapshot() -> SyncedSettingsSnapshot {
        SyncedSettingsSnapshot(
            crossfadeEnabled: self.settingsManager.crossfadeEnabled,
            crossfadeDuration: self.settingsManager.crossfadeDuration,
            loudnessNormalizationEnabled: self.settingsManager.loudnessNormalizationEnabled,
            lyricsTranslationLanguage: self.settingsManager.lyricsTranslationLanguage,
            syncedLyricsEnabled: self.settingsManager.syncedLyricsEnabled,
            romanizationEnabled: self.settingsManager.romanizationEnabled,
            playbackAudioQuality: self.settingsManager.playbackAudioQuality.rawValue,
            contentLanguage: self.settingsManager.contentLanguage.rawValue,
            ambientBackdropEnabled: self.settingsManager.ambientBackdropEnabled,
            smartShuffleEnabled: self.settingsManager.smartShuffleEnabled,
            showNowPlayingNotifications: self.settingsManager.showNowPlayingNotifications
        )
    }

    private func applySettingsSnapshot(_ snapshot: SyncedSettingsSnapshot) {
        self.settingsManager.crossfadeEnabled = snapshot.crossfadeEnabled
        self.settingsManager.crossfadeDuration = snapshot.crossfadeDuration
        self.settingsManager.loudnessNormalizationEnabled = snapshot.loudnessNormalizationEnabled
        self.settingsManager.lyricsTranslationLanguage = snapshot.lyricsTranslationLanguage
        self.settingsManager.syncedLyricsEnabled = snapshot.syncedLyricsEnabled
        self.settingsManager.romanizationEnabled = snapshot.romanizationEnabled
        if let quality = SettingsManager.PlaybackAudioQuality(rawValue: snapshot.playbackAudioQuality) {
            self.settingsManager.playbackAudioQuality = quality
        }
        if let language = SettingsManager.ContentLanguage(rawValue: snapshot.contentLanguage) {
            self.settingsManager.contentLanguage = language
        }
        self.settingsManager.ambientBackdropEnabled = snapshot.ambientBackdropEnabled
        self.settingsManager.smartShuffleEnabled = snapshot.smartShuffleEnabled
        self.settingsManager.showNowPlayingNotifications = snapshot.showNowPlayingNotifications
    }

    private func readEnvelope<T: Codable>(forStoreKey key: String) -> ICloudSyncEnvelope<T>? {
        guard let data = self.store.data(forKey: key) else { return nil }
        do {
            return try JSONDecoder().decode(ICloudSyncEnvelope<T>.self, from: data)
        } catch {
            self.logger.error("Failed to decode iCloud envelope for \(key): \(error.localizedDescription)")
            return nil
        }
    }

    private func writeEnvelope(
        _ payload: some Codable,
        forStoreKey storeKey: String,
        localTimestampKey: String,
        timestamp: Date
    ) {
        let envelope = ICloudSyncEnvelope(updatedAt: timestamp, deviceId: self.deviceId, payload: payload)
        do {
            let data = try JSONEncoder().encode(envelope)
            self.store.set(data, forKey: storeKey)
            self.setLocalTimestamp(timestamp, forKey: localTimestampKey)
        } catch {
            self.logger.error("Failed to encode iCloud envelope for \(storeKey): \(error.localizedDescription)")
        }
    }

    private func localTimestamp(forKey key: String) -> Date {
        let interval = self.defaults.double(forKey: key)
        return interval > 0 ? Date(timeIntervalSince1970: interval) : .distantPast
    }

    private func setLocalTimestamp(_ date: Date, forKey key: String) {
        self.defaults.set(date.timeIntervalSince1970, forKey: key)
    }

    private func startObserving() {
        self.externalChangeObserver = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncNow()
            }
        }

        self.settingsToggleObserver = NotificationCenter.default.addObserver(
            forName: .iCloudSyncSettingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                if self?.settingsManager.iCloudSyncEnabled == true {
                    self?.syncNow()
                }
            }
        }
    }
}
