import Foundation
import Testing
@testable import KasetPlus

/// Tests for `InnerTubeTransport`.
@Suite("InnerTubeTransport", .tags(.api))
@MainActor
struct InnerTubeTransportTests {
    private static let testProfile = InnerTubeClientProfile(
        clientName: "WEB_REMIX",
        clientVersion: "1.20260101.01.00",
        origin: "https://music.youtube.com",
        baseURL: "https://music.youtube.com/youtubei/v1",
        includeExperiments: true,
        logLabel: "TestTransport",
        telemetryPrefix: nil
    )

    private static func makeTransport(
        session: URLSession,
        authService: AuthService = AuthService(webKitManager: MockWebKitManager())
    ) -> InnerTubeTransport {
        let authProvider = InnerTubeAuthProvider(
            authService: authService,
            webKitManager: WebKitManager.shared,
            origin: Self.testProfile.origin,
            logLabel: Self.testProfile.logLabel
        )
        return InnerTubeTransport(
            profile: Self.testProfile,
            authProvider: authProvider,
            session: session
        )
    }

    nonisolated static func makeResponse(
        url: URL,
        statusCode: Int,
        headers: [String: String] = ["Content-Type": "application/json"]
    ) throws -> HTTPURLResponse {
        try #require(
            HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: nil,
                headerFields: headers
            )
        )
    }

    @Test("performRequest decodes JSON object on 200 OK")
    func performRequestDecodesJSON() async throws {
        let session = MockURLProtocol.makeMockSession { request in
            let url = try #require(request.url)
            let response = try Self.makeResponse(url: url, statusCode: 200)
            return (response, Data(#"{"status":"ok","count":3}"#.utf8))
        }
        defer { MockURLProtocol.reset(session: session) }

        let transport = Self.makeTransport(session: session)
        let auth = InnerTubeAuthHeaders(
            headers: ["Content-Type": "application/json"],
            authenticated: false,
            authIdentityGeneration: nil,
            allowsGuestAuthentication: false
        )

        let json = try await transport.performRequest("browse", fullBody: [:], requestAuth: auth)
        #expect(json["status"] as? String == "ok")
        #expect(json["count"] as? Int == 3)
    }

    @Test("performRequest throws parseError when response is not a JSON object")
    func performRequestNonObjectThrowsParseError() async throws {
        let session = MockURLProtocol.makeMockSession { request in
            let url = try #require(request.url)
            let response = try Self.makeResponse(url: url, statusCode: 200)
            return (response, Data(#"[1, 2, 3]"#.utf8))
        }
        defer { MockURLProtocol.reset(session: session) }

        let transport = Self.makeTransport(session: session)
        let auth = InnerTubeAuthHeaders(
            headers: [:],
            authenticated: false,
            authIdentityGeneration: nil,
            allowsGuestAuthentication: false
        )

        await #expect(throws: YTMusicError.self) {
            _ = try await transport.performRequest("browse", fullBody: [:], requestAuth: auth)
        }
    }

    @Test("performRequestData throws notAuthenticated on 401 when unauthenticated")
    func performRequestData401Unauthenticated() async throws {
        let session = MockURLProtocol.makeMockSession { request in
            let url = try #require(request.url)
            let response = try Self.makeResponse(url: url, statusCode: 401)
            return (response, Data())
        }
        defer { MockURLProtocol.reset(session: session) }

        let transport = Self.makeTransport(session: session)
        let auth = InnerTubeAuthHeaders(
            headers: [:],
            authenticated: false,
            authIdentityGeneration: nil,
            allowsGuestAuthentication: false
        )

        do {
            _ = try await transport.performRequestData("browse", fullBody: [:], requestAuth: auth)
            Issue.record("Expected YTMusicError.notAuthenticated")
        } catch YTMusicError.notAuthenticated {
            // Expected
        }
    }

    @Test("performRequestData throws apiError on 500")
    func performRequestData500() async throws {
        let session = MockURLProtocol.makeMockSession { request in
            let url = try #require(request.url)
            let response = try Self.makeResponse(url: url, statusCode: 500)
            return (response, Data())
        }
        defer { MockURLProtocol.reset(session: session) }

        let transport = Self.makeTransport(session: session)
        let auth = InnerTubeAuthHeaders(
            headers: [:],
            authenticated: false,
            authIdentityGeneration: nil,
            allowsGuestAuthentication: false
        )

        do {
            _ = try await transport.performRequestData("browse", fullBody: [:], requestAuth: auth)
            Issue.record("Expected YTMusicError.apiError")
        } catch let YTMusicError.apiError(_, code) {
            #expect(code == 500)
        }
    }

    @Test("performRequestData retries HTTP 429 and succeeds")
    func performRequestDataRetries429() async throws {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func next() -> Int {
                self.lock.withLock {
                    self.value += 1
                    return self.value
                }
            }
        }

        let counter = Counter()
        let session = MockURLProtocol.makeMockSession { request in
            let url = try #require(request.url)
            let attempt = counter.next()
            if attempt == 1 {
                let response = try Self.makeResponse(
                    url: url,
                    statusCode: 429,
                    headers: ["Retry-After": "0.5"]
                )
                return (response, Data())
            }
            let response = try Self.makeResponse(url: url, statusCode: 200)
            return (response, Data(#"{"ok":true}"#.utf8))
        }
        defer { MockURLProtocol.reset(session: session) }

        let transport = Self.makeTransport(session: session)
        let auth = InnerTubeAuthHeaders(
            headers: [:],
            authenticated: false,
            authIdentityGeneration: nil,
            allowsGuestAuthentication: false
        )

        let json = try await transport.performRequest("browse", fullBody: [:], requestAuth: auth)
        #expect(json["ok"] as? Bool == true)
        #expect(counter.next() == 3) // 2 attempts made + 1 from this assertion
    }

    @Test("request with retry false does not retry on HTTP 500")
    func requestWithRetryFalseDoesNotRetry() async throws {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            var count = 0
            func increment() {
                self.lock.withLock { self.count += 1 }
            }
        }

        let counter = Counter()
        let session = MockURLProtocol.makeMockSession { request in
            counter.increment()
            let url = try #require(request.url)
            let response = try Self.makeResponse(url: url, statusCode: 500)
            return (response, Data())
        }
        defer { MockURLProtocol.reset(session: session) }

        let transport = Self.makeTransport(session: session)
        let cache = APICache()

        await #expect(throws: YTMusicError.self) {
            _ = try await transport.request(
                "playlist/create",
                body: ["title": "New"],
                cache: cache,
                ttl: nil,
                retry: false,
                authPolicy: .optional,
                cacheScope: { _ in "guest" }
            )
        }
        #expect(counter.count == 1)
    }

    @Test("request coalesces concurrent identical cacheable reads and caches response")
    func requestCoalescesAndCaches() async throws {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            var count = 0
            func increment() {
                self.lock.withLock { self.count += 1 }
            }
        }

        let counter = Counter()
        let session = MockURLProtocol.makeMockSession { request in
            counter.increment()
            let url = try #require(request.url)
            let response = try Self.makeResponse(url: url, statusCode: 200)
            return (response, Data(#"{"title":"Home"}"#.utf8))
        }
        defer { MockURLProtocol.reset(session: session) }

        let transport = Self.makeTransport(session: session)
        let cache = APICache()

        let firstTask = Task { @MainActor in
            let response = try await transport.request(
                "browse",
                body: ["browseId": "FEmusic_home"],
                cache: cache,
                ttl: 60,
                authPolicy: .optional,
                cacheScope: { _ in "guest" }
            )
            return response["title"] as? String
        }
        let secondTask = Task { @MainActor in
            let response = try await transport.request(
                "browse",
                body: ["browseId": "FEmusic_home"],
                cache: cache,
                ttl: 60,
                authPolicy: .optional,
                cacheScope: { _ in "guest" }
            )
            return response["title"] as? String
        }

        let (t1, t2) = try await (firstTask.value, secondTask.value)
        #expect(t1 == "Home")
        #expect(t2 == "Home")
        #expect(counter.count == 1)

        // Third call should hit the cache without a network request.
        let r3 = try await transport.request(
            "browse",
            body: ["browseId": "FEmusic_home"],
            cache: cache,
            ttl: 60,
            authPolicy: .optional,
            cacheScope: { _ in "guest" }
        )
        #expect(r3["title"] as? String == "Home")
        #expect(counter.count == 1)
    }

    @Test("buildContext includes onBehalfOfUser only when authenticated with brandId")
    func buildContextBrandId() {
        let session = MockURLProtocol.makeMockSession()
        defer { MockURLProtocol.reset(session: session) }
        let transport = Self.makeTransport(session: session)

        let guestContext = transport.buildContext(authenticated: false, brandId: "brand-123")
        let guestUser = guestContext["user"] as? [String: Any]
        #expect(guestUser?["onBehalfOfUser"] == nil)

        let authContext = transport.buildContext(authenticated: true, brandId: "brand-123")
        let authUser = authContext["user"] as? [String: Any]
        #expect(authUser?["onBehalfOfUser"] as? String == "brand-123")

        let client = authContext["client"] as? [String: Any]
        #expect(client?["clientName"] as? String == "WEB_REMIX")
        #expect(client?["experimentIds"] != nil)
    }
}
