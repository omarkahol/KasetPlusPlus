import Foundation

// MARK: - PlaybackBridgeEventQueue

@MainActor
final class PlaybackBridgeEventQueue {
    private typealias Operation = @MainActor () async -> Void

    private var activeDocumentGeneration: UInt64?
    private var pendingOperations: [Operation] = []
    private var workerTask: Task<Void, Never>?
    private var workerID: UInt64 = 0

    func enqueue(
        documentGeneration: UInt64,
        operation: @escaping @MainActor () async -> Void
    ) {
        if self.activeDocumentGeneration != documentGeneration {
            self.cancelAll()
            self.activeDocumentGeneration = documentGeneration
        }

        self.pendingOperations.append(operation)
        guard self.workerTask == nil else { return }
        self.startWorker()
    }

    func cancelAll() {
        self.workerID &+= 1
        self.workerTask?.cancel()
        self.workerTask = nil
        self.pendingOperations.removeAll()
        self.activeDocumentGeneration = nil
    }

    func waitUntilIdle() async {
        await self.workerTask?.value
    }

    private func startWorker() {
        self.workerID &+= 1
        let workerID = self.workerID
        self.workerTask = Task { @MainActor [weak self] in
            await self?.drainOperations(workerID: workerID)
        }
    }

    private func drainOperations(workerID: UInt64) async {
        defer {
            if self.workerID == workerID {
                self.pendingOperations.removeAll()
                self.workerTask = nil
            }
        }

        while self.workerID == workerID,
              !Task.isCancelled,
              !self.pendingOperations.isEmpty
        {
            let operation = self.pendingOperations.removeFirst()
            await operation()
        }
    }
}
