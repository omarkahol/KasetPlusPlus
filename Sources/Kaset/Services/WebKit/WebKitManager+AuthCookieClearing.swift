import Foundation
import WebKit

// MARK: - AuthCookieOperationFence

struct AuthCookieOperationFence {
    private(set) var generation: UInt64 = 0

    mutating func invalidate() {
        self.generation &+= 1
    }

    func isCurrent(_ expectedGeneration: UInt64) -> Bool {
        expectedGeneration == self.generation
    }
}

// MARK: - LiveAuthCookieClearResult

struct LiveAuthCookieClearResult: Equatable {
    let didClear: Bool
    let usedCookieStoreFallback: Bool
}

// MARK: - LiveAuthCookieStoreClearer

@MainActor
enum LiveAuthCookieStoreClearer {
    struct Operations {
        let readCookies: @MainActor () async -> [HTTPCookie]
        let deleteCookie: @MainActor (HTTPCookie) async -> Void
        let removeAllCookies: (@MainActor () async -> Void)?
        let shouldContinue: (@MainActor () -> Bool)?

        init(
            readCookies: @escaping @MainActor () async -> [HTTPCookie],
            deleteCookie: @escaping @MainActor (HTTPCookie) async -> Void,
            removeAllCookies: (@MainActor () async -> Void)? = nil,
            shouldContinue: (@MainActor () -> Bool)? = nil
        ) {
            self.readCookies = readCookies
            self.deleteCookie = deleteCookie
            self.removeAllCookies = removeAllCookies
            self.shouldContinue = shouldContinue
        }
    }

    static func clear(
        maximumDeletePasses: Int = 3,
        operations: Operations
    ) async -> LiveAuthCookieClearResult {
        for _ in 0 ..< max(maximumDeletePasses, 0) {
            guard operations.shouldContinue?() ?? true else {
                return LiveAuthCookieClearResult(didClear: false, usedCookieStoreFallback: false)
            }
            let cookies = await operations.readCookies()
            for cookie in cookies where KeychainCookieStorage.isLoginSessionCookie(cookie) {
                await operations.deleteCookie(cookie)
            }
            guard operations.shouldContinue?() ?? true else {
                return LiveAuthCookieClearResult(didClear: false, usedCookieStoreFallback: false)
            }
            let remainingCookies = await operations.readCookies()
            if !remainingCookies.contains(where: KeychainCookieStorage.isLoginSessionCookie) {
                return LiveAuthCookieClearResult(
                    didClear: true,
                    usedCookieStoreFallback: false
                )
            }
            await Task.yield()
        }

        guard operations.shouldContinue?() ?? true,
              let removeAllCookies = operations.removeAllCookies
        else {
            return LiveAuthCookieClearResult(didClear: false, usedCookieStoreFallback: false)
        }

        await removeAllCookies()
        let remainingCookies = await operations.readCookies()
        return LiveAuthCookieClearResult(
            didClear: !remainingCookies.contains(where: KeychainCookieStorage.isLoginSessionCookie),
            usedCookieStoreFallback: true
        )
    }
}
