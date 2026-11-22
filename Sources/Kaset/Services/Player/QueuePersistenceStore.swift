import Foundation

// MARK: - QueuePersistenceStore

/// Encapsulates `UserDefaults` persistence for the playback queue and session metadata,
/// including signature-based deduplication and legacy queue fallback.
@MainActor
final class QueuePersistenceStore {
    private static let savedQueueBaseKey = "kaset.saved.queue"
    private static let savedQueueIndexBaseKey = "kaset.saved.queueIndex"
    private static let savedPlaybackSessionBaseKey = "kaset.saved.playbackSession"

    var defaults: UserDefaults = .standard
    var keySuffix: String = ""
    var lastSavedSignature: Data?

    private var savedQueueKey: String {
        Self.savedQueueBaseKey + self.keySuffix
    }

    private var savedQueueIndexKey: String {
        Self.savedQueueIndexBaseKey + self.keySuffix
    }

    private var savedPlaybackSessionKey: String {
        Self.savedPlaybackSessionBaseKey + self.keySuffix
    }

    func setNamespace(_ namespace: String) {
        self.keySuffix = namespace.isEmpty ? "" : ".\(namespace)"
    }

    func hasPersistedPayload() -> Bool {
        self.defaults.data(forKey: self.savedQueueKey) != nil &&
            self.defaults.object(forKey: self.savedQueueIndexKey) != nil &&
            self.defaults.data(forKey: self.savedPlaybackSessionKey) != nil
    }

    /// Saves the queue and session if the encoded session signature changed.
    /// - Returns: `true` if data was written to `UserDefaults`, `false` if skipped as unchanged.
    func save(
        queue: [Song],
        currentIndex: Int,
        session: PlayerService.PersistedPlaybackSession
    ) throws -> Bool {
        let encoder = Self.makeEncoder()
        let queueData = try encoder.encode(queue)
        let sessionData = try encoder.encode(session)
        if self.lastSavedSignature == sessionData, self.hasPersistedPayload() {
            return false
        }

        self.defaults.set(queueData, forKey: self.savedQueueKey)
        self.defaults.set(currentIndex, forKey: self.savedQueueIndexKey)
        self.defaults.set(sessionData, forKey: self.savedPlaybackSessionKey)
        self.lastSavedSignature = sessionData
        return true
    }

    func loadSession() throws -> PlayerService.PersistedPlaybackSession? {
        guard let sessionData = self.defaults.data(forKey: self.savedPlaybackSessionKey) else {
            return nil
        }
        return try JSONDecoder().decode(PlayerService.PersistedPlaybackSession.self, from: sessionData)
    }

    func updateSession(
        _ transform: (PlayerService.PersistedPlaybackSession) -> PlayerService.PersistedPlaybackSession
    ) throws {
        guard let session = try self.loadSession() else { return }
        let updated = transform(session)
        let sessionData = try JSONEncoder().encode(updated)
        self.defaults.set(sessionData, forKey: self.savedPlaybackSessionKey)
        self.lastSavedSignature = nil
    }

    func loadLegacyQueue() throws -> (queue: [Song], index: Int)? {
        guard let queueData = self.defaults.data(forKey: self.savedQueueKey),
              let savedIndex = self.defaults.object(forKey: self.savedQueueIndexKey) as? Int
        else {
            return nil
        }
        let savedQueue = try JSONDecoder().decode([Song].self, from: queueData)
        return (savedQueue, savedIndex)
    }

    func removeSessionOnly() {
        self.defaults.removeObject(forKey: self.savedPlaybackSessionKey)
    }

    func removeAll() {
        self.defaults.removeObject(forKey: self.savedQueueKey)
        self.defaults.removeObject(forKey: self.savedQueueIndexKey)
        self.defaults.removeObject(forKey: self.savedPlaybackSessionKey)
        self.lastSavedSignature = nil
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}
