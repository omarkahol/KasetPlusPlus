import Foundation
import os

// MARK: - InnerTubeAuthPolicy

enum InnerTubeAuthPolicy {
    case optional
    case required
}

// MARK: - InnerTubeAuthHeaders

struct InnerTubeAuthHeaders {
    let headers: [String: String]
    let authenticated: Bool
    let authIdentityGeneration: UInt64?
    let allowsGuestAuthentication: Bool
}

// MARK: - InnerTubeClientProfile

struct InnerTubeClientProfile {
    let clientName: String
    let clientVersion: String
    let origin: String
    let baseURL: String
    let includeExperiments: Bool
    let logLabel: String
    let telemetryPrefix: String?
}

// MARK: - InnerTubeAuthProvider

/// Builds and validates InnerTube authentication headers for a specific origin.
@MainActor
final class InnerTubeAuthProvider {
    private let authService: AuthService
    private let webKitManager: WebKitManager
    private let origin: String
    private let cookieDomain: String
    private let logLabel: String
    private let logger = DiagnosticsLogger.api

    init(
        authService: AuthService,
        webKitManager: WebKitManager,
        origin: String,
        cookieDomain: String = "youtube.com",
        logLabel: String
    ) {
        self.authService = authService
        self.webKitManager = webKitManager
        self.origin = origin
        self.cookieDomain = cookieDomain
        self.logLabel = logLabel
    }

    func canUseAuthenticatedSession(allowGuestAuthentication: Bool) -> Bool {
        self.authService.hasPersonalAccount
            || (allowGuestAuthentication
                && self.authService.state.isLoggedIn
                && self.authService.isGuestModeEnabled)
    }

    func validateAuthIdentity(
        authenticated: Bool,
        generation: UInt64?,
        allowGuestAuthentication: Bool = false
    ) throws {
        guard authenticated else { return }
        guard let generation,
              generation == self.authService.accountIdentityGeneration,
              self.canUseAuthenticatedSession(allowGuestAuthentication: allowGuestAuthentication)
        else {
            throw CancellationError()
        }
    }

    func buildRequestHeaders(
        authPolicy: InnerTubeAuthPolicy,
        allowGuestAuthentication: Bool = false
    ) async throws -> InnerTubeAuthHeaders {
        let canAuthenticate = self.canUseAuthenticatedSession(allowGuestAuthentication: allowGuestAuthentication)
        if canAuthenticate {
            let authIdentityGeneration = self.authService.accountIdentityGeneration
            do {
                let headers = try await self.buildAuthHeaders()
                try self.validateAuthIdentity(
                    authenticated: true,
                    generation: authIdentityGeneration,
                    allowGuestAuthentication: allowGuestAuthentication
                )
                return InnerTubeAuthHeaders(
                    headers: headers,
                    authenticated: true,
                    authIdentityGeneration: authIdentityGeneration,
                    allowsGuestAuthentication: allowGuestAuthentication
                )
            } catch {
                if error is CancellationError {
                    throw error
                }
                try self.validateAuthIdentity(
                    authenticated: true,
                    generation: authIdentityGeneration,
                    allowGuestAuthentication: allowGuestAuthentication
                )
                self.authService.sessionExpired(ifIdentityGenerationMatches: authIdentityGeneration)
                throw YTMusicError.authExpired
            }
        } else if authPolicy == .required {
            throw YTMusicError.notAuthenticated
        }

        return InnerTubeAuthHeaders(
            headers: self.buildUnauthenticatedHeaders(),
            authenticated: false,
            authIdentityGeneration: nil,
            allowsGuestAuthentication: false
        )
    }

    func handleSessionExpired(ifIdentityGenerationMatches generation: UInt64) {
        self.authService.sessionExpired(ifIdentityGenerationMatches: generation)
    }

    private func buildAuthHeaders() async throws -> [String: String] {
        // Snapshot cookies once per request; deriving the cookie header and SAPISID from
        // the same snapshot avoids repeated WebKit cookie-store enumerations during API fanout.
        let authMaterial = await self.webKitManager.authMaterial(for: self.cookieDomain)
        self.logger.debug(
            "Building \(self.logLabel) auth headers - total cookies: \(authMaterial.totalCookieCount), \(self.cookieDomain) cookies: \(authMaterial.domainCookieCount)"
        )

        guard let cookieHeader = authMaterial.cookieHeader else {
            self.logger.error("No cookies found for \(self.cookieDomain) domain")
            throw YTMusicError.notAuthenticated
        }

        guard let sapisid = authMaterial.sapisid else {
            self.logger.error("SAPISID cookie not found or expired")
            throw YTMusicError.authExpired
        }

        let timestamp = Int(Date().timeIntervalSince1970)
        let sapisidhash = InnerTubeSupport.sapisidHash(
            sapisid: sapisid,
            origin: self.origin,
            timestamp: timestamp
        )

        return [
            "Cookie": cookieHeader,
            "Authorization": "SAPISIDHASH \(sapisidhash)",
            "Origin": self.origin,
            "Referer": self.origin,
            "Content-Type": "application/json",
            // Kaset's account model is primary + brand accounts: selection is
            // expressed via context.user.onBehalfOfUser (brandIdProvider), not
            // the authuser index.
            "X-Goog-AuthUser": "0",
            "X-Origin": self.origin,
        ]
    }

    private func buildUnauthenticatedHeaders() -> [String: String] {
        [
            "Origin": self.origin,
            "Referer": self.origin,
            "Content-Type": "application/json",
        ]
    }
}

// MARK: - SendableJSONDictionary

/// Transfers freshly deserialized Foundation JSON dictionaries across actor boundaries
/// under Swift 6 strict concurrency.
struct SendableJSONDictionary: @unchecked Sendable {
    let value: [String: Any]
}

// MARK: - InnerTubeTransport

/// Shared transport, context building, and in-flight read coalescing for InnerTube clients.
@MainActor
final class InnerTubeTransport {
    private struct Waiter: Sendable {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }

    @MainActor
    private final class InFlightRequest<Value> {
        let id = UUID()
        let generation: Int
        var task: Task<Void, Never>?
        var waiters: [Waiter] = []
        var result: Result<Value, Error>?

        init(generation: Int) {
            self.generation = generation
        }
    }

    let profile: InnerTubeClientProfile
    let authProvider: InnerTubeAuthProvider
    let session: URLSession
    private let logger = DiagnosticsLogger.api
    private var inFlightJSONRequests: [String: InFlightRequest<[String: Any]>] = [:]
    private var inFlightDataRequests: [String: InFlightRequest<Data>] = [:]

    init(
        profile: InnerTubeClientProfile,
        authProvider: InnerTubeAuthProvider,
        session: URLSession
    ) {
        self.profile = profile
        self.authProvider = authProvider
        self.session = session
    }

    func clearInFlightRequests() {
        self.inFlightJSONRequests.removeAll()
        self.inFlightDataRequests.removeAll()
    }

    /// Executes an InnerTube JSON request with shared cache-ticket fencing,
    /// optional retry, and in-flight read coalescing.
    func request(
        _ endpoint: String,
        body: [String: Any],
        cache: APICache,
        ttl: TimeInterval? = nil,
        retry: Bool = true,
        bypassCache: Bool = false,
        authPolicy: InnerTubeAuthPolicy,
        allowGuestAuthentication: Bool = false,
        brandId: String? = nil,
        cacheKeyPrefix: String = "",
        cacheScope: @MainActor (_ authenticated: Bool) -> String,
        perform: (@MainActor (_ endpoint: String, _ fullBody: [String: Any], _ requestAuth: InnerTubeAuthHeaders) async throws -> [String: Any])? = nil
    ) async throws -> [String: Any] {
        // Capture cache generation and logical request order before any auth or
        // network await so stale responses cannot win after reentrant work.
        let cacheGeneration = cache.generation
        let cacheWriteTicket = ttl.flatMap { _ in
            cache.prepareWrite(cacheGeneration: cacheGeneration)
        }
        defer {
            if let cacheWriteTicket {
                cache.finishWrite(cacheWriteTicket)
            }
        }

        let requestAuth = try await self.authProvider.buildRequestHeaders(
            authPolicy: authPolicy,
            allowGuestAuthentication: allowGuestAuthentication
        )

        var fullBody = body
        fullBody["context"] = self.buildContext(
            authenticated: requestAuth.authenticated,
            brandId: brandId
        )

        let cacheKey: String? = ttl.map { _ in
            let scope = cacheScope(requestAuth.authenticated)
            return APICache.stableCacheKey(
                endpoint: cacheKeyPrefix + endpoint,
                body: fullBody,
                brandId: scope
            )
        }

        if let cacheKey {
            self.logger.debug("Request \(cacheKeyPrefix)\(endpoint): cacheKey=\(cacheKey)")
            if !bypassCache, let cached = cache.get(key: cacheKey) {
                self.logger.debug("Cache hit for \(cacheKeyPrefix)\(endpoint)")
                return cached
            }
        }

        let executeNetworkRequest: @MainActor () async throws -> [String: Any] = { [self] in
            let cacheWrite = cacheKey.flatMap { key in
                cacheWriteTicket.flatMap { cache.beginWrite(for: key, ticket: $0) }
            }
            let performRequest = perform ?? { endpoint, fullBody, requestAuth in
                try await self.performRequest(endpoint, fullBody: fullBody, requestAuth: requestAuth)
            }
            let json: [String: Any] = if retry {
                try await RetryPolicy.default.execute {
                    try await performRequest(endpoint, fullBody, requestAuth)
                }
            } else {
                try await performRequest(endpoint, fullBody, requestAuth)
            }

            if let ttl, let cacheKey, let cacheWrite {
                cache.setIfCurrent(
                    key: cacheKey,
                    data: json,
                    ttl: ttl,
                    reservation: cacheWrite
                )
            }
            return json
        }

        if let cacheKey, !bypassCache {
            return try await self.coalesceJSONRequest(
                cacheKey: cacheKey,
                generation: cacheGeneration,
                operation: executeNetworkRequest
            )
        }

        return try await executeNetworkRequest()
    }

    private struct UncheckedKeyPath<Root, Value>: @unchecked Sendable {
        let keyPath: ReferenceWritableKeyPath<Root, Value>
    }

    /// Coalesces identical concurrent cacheable JSON read requests by cache key.
    func coalesceJSONRequest(
        cacheKey: String,
        generation: Int,
        operation: @MainActor @escaping () async throws -> [String: Any]
    ) async throws -> [String: Any] {
        try await self.coalesceRequest(
            cacheKey: cacheKey,
            generation: generation,
            storage: UncheckedKeyPath(keyPath: \.inFlightJSONRequests),
            operation: operation
        )
    }

    /// Coalesces identical concurrent cacheable raw-data read requests by cache key.
    func coalesceDataRequest(
        cacheKey: String,
        generation: Int,
        operation: @MainActor @escaping () async throws -> Data
    ) async throws -> Data {
        try await self.coalesceRequest(
            cacheKey: cacheKey,
            generation: generation,
            storage: UncheckedKeyPath(keyPath: \.inFlightDataRequests),
            operation: operation
        )
    }

    private func coalesceRequest<Value>(
        cacheKey: String,
        generation: Int,
        storage: UncheckedKeyPath<InnerTubeTransport, [String: InFlightRequest<Value>]>,
        operation: @MainActor @escaping () async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()

        let entry: InFlightRequest<Value>
        if let existing = self[keyPath: storage.keyPath][cacheKey], existing.generation == generation {
            self.logger.debug("Coalescing in-flight \(self.profile.logLabel) request for key \(cacheKey)")
            entry = existing
        } else {
            let newEntry = InFlightRequest<Value>(generation: generation)
            self[keyPath: storage.keyPath][cacheKey] = newEntry
            entry = newEntry

            newEntry.task = Task { @MainActor in
                let result: Result<Value, Error>
                do {
                    result = try await .success(operation())
                } catch {
                    result = .failure(error)
                }

                if self[keyPath: storage.keyPath][cacheKey]?.id == newEntry.id {
                    self[keyPath: storage.keyPath].removeValue(forKey: cacheKey)
                }
                newEntry.result = result
                let waiters = newEntry.waiters
                newEntry.waiters.removeAll()
                for waiter in waiters {
                    waiter.continuation.resume()
                }
            }
        }

        if entry.result == nil {
            let waiterID = UUID()
            try await withTaskCancellationHandler {
                try await self.awaitEntry(entry, waiterID: waiterID, cacheKey: cacheKey, storage: storage)
            } onCancel: {
                Task { @MainActor in
                    self.cancelWaiter(id: waiterID, for: entry, cacheKey: cacheKey, storage: storage)
                }
            }
        }
        try Task.checkCancellation()
        guard let result = entry.result else {
            throw CancellationError()
        }
        return try result.get()
    }

    private func awaitEntry<Value>(
        _ entry: InFlightRequest<Value>,
        waiterID: UUID,
        cacheKey: String,
        storage: UncheckedKeyPath<InnerTubeTransport, [String: InFlightRequest<Value>]>
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            if Task.isCancelled {
                continuation.resume(throwing: CancellationError())
                self.cancelInFlightEntryIfAbandoned(entry, cacheKey: cacheKey, storage: storage)
                return
            }
            if entry.result != nil {
                continuation.resume()
                return
            }
            entry.waiters.append(Waiter(id: waiterID, continuation: continuation))
        }
    }

    private func cancelWaiter<Value>(
        id waiterID: UUID,
        for entry: InFlightRequest<Value>,
        cacheKey: String,
        storage: UncheckedKeyPath<InnerTubeTransport, [String: InFlightRequest<Value>]>
    ) {
        guard let index = entry.waiters.firstIndex(where: { $0.id == waiterID }) else {
            return
        }
        let waiter = entry.waiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
        self.cancelInFlightEntryIfAbandoned(entry, cacheKey: cacheKey, storage: storage)
    }

    private func cancelInFlightEntryIfAbandoned<Value>(
        _ entry: InFlightRequest<Value>,
        cacheKey: String,
        storage: UncheckedKeyPath<InnerTubeTransport, [String: InFlightRequest<Value>]>
    ) {
        guard entry.waiters.isEmpty, entry.result == nil else {
            return
        }
        if self[keyPath: storage.keyPath][cacheKey]?.id == entry.id {
            self[keyPath: storage.keyPath].removeValue(forKey: cacheKey)
        }
        entry.task?.cancel()
    }

    /// Builds the standard InnerTube `context` dictionary.
    func buildContext(authenticated: Bool, brandId: String?) -> [String: Any] {
        var userDict: [String: Any] = [
            "lockedSafetyMode": false,
        ]

        // Add brand account ID only when this request is actually authenticated.
        // Signed-out requests must look like a normal public web request and must
        // not carry a stale delegated identity in the body.
        if authenticated, let brandId {
            userDict["onBehalfOfUser"] = brandId
        }

        var clientDict: [String: Any] = [
            "clientName": self.profile.clientName,
            "clientVersion": self.profile.clientVersion,
            "hl": SettingsManager.shared.contentLanguage.apiLanguageCode,
            "gl": SettingsManager.shared.contentLanguage.apiRegionCode,
            "browserName": "Safari",
            "browserVersion": "17.0",
            "osName": "Macintosh",
            "osVersion": "10_15_7",
            "platform": "DESKTOP",
            "userAgent": APISessionConfiguration.userAgent,
            "utcOffsetMinutes": InnerTubeSupport.utcOffsetMinutes(for: .current),
        ]

        if self.profile.includeExperiments {
            clientDict["experimentIds"] = []
            clientDict["experimentsToken"] = ""
        }

        return [
            "client": clientDict,
            "user": userDict,
        ]
    }

    static func parseOffMain<T: Sendable>(
        _ data: [String: Any],
        parse: @Sendable @escaping ([String: Any]) throws -> T
    ) async throws -> T {
        let box = SendableJSONDictionary(value: data)
        return try await Task.detached(priority: .userInitiated) {
            try parse(box.value)
        }.value
    }

    func performRequest(
        _ endpoint: String,
        fullBody: [String: Any],
        requestAuth: InnerTubeAuthHeaders,
        queryItems: [URLQueryItem] = [URLQueryItem(name: "prettyPrint", value: "false")]
    ) async throws -> [String: Any] {
        let data = try await self.performRequestData(
            endpoint,
            fullBody: fullBody,
            requestAuth: requestAuth,
            queryItems: queryItems
        )

        let parsed = try await Task.detached(priority: .userInitiated) { () -> SendableJSONDictionary? in
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }
            return SendableJSONDictionary(value: json)
        }.value

        guard let json = parsed?.value else {
            if let telemetryPrefix = self.profile.telemetryPrefix {
                Telemetry.report("\(telemetryPrefix).parse_fail", ["endpoint": endpoint])
            }
            throw YTMusicError.parseError(message: "Response is not a JSON object")
        }
        return json
    }

    func performRequestData(
        _ endpoint: String,
        fullBody: [String: Any],
        requestAuth: InnerTubeAuthHeaders,
        queryItems: [URLQueryItem] = [URLQueryItem(name: "prettyPrint", value: "false")]
    ) async throws -> Data {
        let authenticated = requestAuth.authenticated
        let authIdentityGeneration = requestAuth.authIdentityGeneration
        let allowGuestAuthentication = requestAuth.allowsGuestAuthentication

        try self.authProvider.validateAuthIdentity(
            authenticated: authenticated,
            generation: authIdentityGeneration,
            allowGuestAuthentication: allowGuestAuthentication
        )

        var components = URLComponents(string: "\(self.profile.baseURL)/\(endpoint)")
        components?.queryItems = queryItems
        guard let url = components?.url else {
            throw YTMusicError.unknown(message: "Invalid API URL for endpoint: \(endpoint)")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = authenticated

        for (key, value) in requestAuth.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        request.httpBody = try JSONSerialization.data(withJSONObject: fullBody)

        self.logger.debug("Making \(self.profile.logLabel) request to \(endpoint)")

        let result = try await Self.performNetworkRequest(request: request, session: self.session)
        try self.authProvider.validateAuthIdentity(
            authenticated: authenticated,
            generation: authIdentityGeneration,
            allowGuestAuthentication: allowGuestAuthentication
        )

        switch result {
        case let .success(data):
            return data
        case let .authError(statusCode):
            self.logger.error("\(self.profile.logLabel) auth error: HTTP \(statusCode)")
            if authenticated {
                if let authIdentityGeneration {
                    self.authProvider.handleSessionExpired(ifIdentityGenerationMatches: authIdentityGeneration)
                }
                throw YTMusicError.authExpired
            }
            throw YTMusicError.notAuthenticated
        case let .httpError(statusCode):
            self.logger.error("\(self.profile.logLabel) API error: HTTP \(statusCode)")
            if let telemetryPrefix = self.profile.telemetryPrefix {
                Telemetry.report("\(telemetryPrefix).http_error", ["endpoint": endpoint, "code": "\(statusCode)"])
            }
            throw YTMusicError.apiError(message: "HTTP \(statusCode)", code: statusCode)
        case let .networkError(error):
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            throw YTMusicError.networkError(underlying: error)
        }
    }

    // MARK: - Nonisolated Network Helper

    private enum NetworkResult {
        case success(Data)
        case authError(statusCode: Int)
        case httpError(statusCode: Int)
        case networkError(Error)
    }

    // swiftformat:disable:next modifierOrder
    nonisolated private static func performNetworkRequest(
        request: URLRequest,
        session: URLSession
    ) async throws -> NetworkResult {
        let maxRateLimitRetries = 2

        for attempt in 0 ... maxRateLimitRetries {
            do {
                let (data, response) = try await session.data(for: request)

                guard let httpResponse = response as? HTTPURLResponse else {
                    return .networkError(URLError(.badServerResponse))
                }

                if httpResponse.statusCode == 401 || httpResponse.statusCode == 403 {
                    return .authError(statusCode: httpResponse.statusCode)
                }

                if httpResponse.statusCode == 429 {
                    if attempt < maxRateLimitRetries {
                        let delay = Self.rateLimitDelay(from: httpResponse, attempt: attempt)
                        try await Task.sleep(for: .seconds(delay))
                        continue
                    }
                    return .httpError(statusCode: 429)
                }

                guard (200 ... 299).contains(httpResponse.statusCode) else {
                    return .httpError(statusCode: httpResponse.statusCode)
                }

                return .success(data)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch {
                return .networkError(error)
            }
        }

        return .httpError(statusCode: 429)
    }

    // swiftlint:disable:next modifier_order
    private nonisolated static func rateLimitDelay(from response: HTTPURLResponse, attempt: Int) -> TimeInterval {
        if let retryAfter = response.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           let seconds = TimeInterval(retryAfter),
           seconds > 0
        {
            return min(max(seconds, 0.5), 30.0)
        }
        return min(2.0 * pow(2.0, Double(attempt)), 30.0)
    }
}
