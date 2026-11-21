import Foundation
import Testing
@testable import KasetPlus

// MARK: - MockUbiquitousKeyValueStore

@MainActor
private final class MockUbiquitousKeyValueStore: UbiquitousKeyValueStoring {
    var storage: [String: Data] = [:]
    var synchronizeCallCount = 0

    func data(forKey aKey: String) -> Data? {
        self.storage[aKey]
    }

    func set(_ aData: Data?, forKey aKey: String) {
        self.storage[aKey] = aData
    }

    func synchronize() -> Bool {
        self.synchronizeCallCount += 1
        return true
    }
}

// MARK: - ICloudSyncServiceTests

@MainActor
@Suite("ICloudSyncService")
struct ICloudSyncServiceTests {
    private func makeDefaults() -> (UserDefaults, String) {
        let suiteName = "ICloudSyncServiceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    @Test("syncNow is a no-op when iCloudSyncEnabled is false")
    func disabledGuard() {
        let (defaults, suiteName) = self.makeDefaults()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("ICloudTests-\(UUID().uuidString)", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let settings = SettingsManager(defaults: defaults)
        settings.iCloudSyncEnabled = false
        let store = MockUbiquitousKeyValueStore()
        let pins = SidebarPinnedItemsManager(skipLoad: true)
        let favStore = FavoritesPersistenceStore(storageDirectory: tempDir)

        let service = ICloudSyncService(
            store: store,
            defaults: defaults,
            settingsManager: settings,
            sidebarPinsManager: pins,
            favoritesStore: favStore,
            eqSettingsReader: { .flat },
            eqSettingsWriter: { _ in },
            observeSystemNotifications: false
        )

        #expect(service.syncNow() == false)
        #expect(store.synchronizeCallCount == 0)
    }

    @Test("Pushes local state and pulls newer remote state with conflict-safe timestamping")
    func pushAndPullSync() throws {
        let (defaultsA, suiteA) = self.makeDefaults()
        let (defaultsB, suiteB) = self.makeDefaults()
        let tempDirA = FileManager.default.temporaryDirectory.appendingPathComponent("ICloudA-\(UUID().uuidString)", isDirectory: true)
        let tempDirB = FileManager.default.temporaryDirectory.appendingPathComponent("ICloudB-\(UUID().uuidString)", isDirectory: true)
        defer {
            defaultsA.removePersistentDomain(forName: suiteA)
            defaultsB.removePersistentDomain(forName: suiteB)
            try? FileManager.default.removeItem(at: tempDirA)
            try? FileManager.default.removeItem(at: tempDirB)
        }

        let sharedCloudStore = MockUbiquitousKeyValueStore()
        var currentTime = Date(timeIntervalSince1970: 1_000_000)

        // Device A setup
        let settingsA = SettingsManager(defaults: defaultsA)
        settingsA.crossfadeEnabled = true
        settingsA.crossfadeDuration = 7.5
        settingsA.lyricsTranslationLanguage = "fr"
        let pinsA = SidebarPinnedItemsManager(skipLoad: true)
        let playlist = Playlist(id: "PL_SYNC", title: "Synced Playlist", description: nil, thumbnailURL: nil, trackCount: 5, author: nil)
        pinsA.add(.from(playlist))
        let favStoreA = FavoritesPersistenceStore(storageDirectory: tempDirA)
        let song = Song(id: "S1", title: "Fav Song", artists: [], album: nil, duration: 120, thumbnailURL: nil, videoId: "S1")
        favStoreA.write([.from(song)], for: "default")
        var eqA = EQSettings.flat
        eqA.isEnabled = true

        let serviceA = ICloudSyncService(
            store: sharedCloudStore,
            defaults: defaultsA,
            settingsManager: settingsA,
            sidebarPinsManager: pinsA,
            favoritesStore: favStoreA,
            eqSettingsReader: { eqA },
            eqSettingsWriter: { eqA = $0 },
            now: { currentTime },
            observeSystemNotifications: false
        )
        serviceA.pushLocalChanges()

        // Device B pulls from sharedCloudStore
        currentTime = currentTime.addingTimeInterval(10)
        let settingsB = SettingsManager(defaults: defaultsB)
        let pinsB = SidebarPinnedItemsManager(skipLoad: true)
        let favStoreB = FavoritesPersistenceStore(storageDirectory: tempDirB)
        var eqB = EQSettings.flat

        let serviceB = ICloudSyncService(
            store: sharedCloudStore,
            defaults: defaultsB,
            settingsManager: settingsB,
            sidebarPinsManager: pinsB,
            favoritesStore: favStoreB,
            eqSettingsReader: { eqB },
            eqSettingsWriter: { eqB = $0 },
            now: { currentTime },
            observeSystemNotifications: false
        )

        #expect(serviceB.syncNow() == true)
        #expect(settingsB.crossfadeEnabled == true)
        #expect(settingsB.crossfadeDuration == 7.5)
        #expect(settingsB.lyricsTranslationLanguage == "fr")
        #expect(pinsB.items.count == 1)
        #expect(pinsB.items.first?.title == "Synced Playlist")
        #expect(eqB.isEnabled == true)
        let loadedFavsB = try favStoreB.loadItems(for: "default")
        #expect(loadedFavsB?.count == 1)
        #expect(loadedFavsB?.first?.title == "Fav Song")
    }
}
