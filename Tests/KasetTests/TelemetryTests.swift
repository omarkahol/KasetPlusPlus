import Foundation
import Testing
@testable import KasetPlus

// MARK: - TelemetryTests

@Suite(.serialized, .tags(.service))
@MainActor
struct TelemetryTests {
    private actor RequestRecorder {
        private(set) var requests: [URLRequest] = []

        func append(_ request: URLRequest) {
            self.requests.append(request)
        }
    }

    @Test("Report does nothing when telemetry is disabled")
    func reportNoOpsWhenDisabled() async throws {
        defer { Telemetry.resetForTesting() }

        let recorder = RequestRecorder()
        Telemetry.configureForTesting(
            isEnabled: { false },
            baseURL: { URL(string: "https://example.com") },
            transport: { request in
                await recorder.append(request)
                return (Data(), URLResponse())
            }
        )

        Telemetry.report("ytm.parse_fail", ["endpoint": "browse"])
        try await Task.sleep(for: .milliseconds(50))

        #expect(await recorder.requests.isEmpty)
    }

    @Test("Report debounces per event and endpoint")
    func reportDebouncesPerEventAndEndpoint() async throws {
        defer { Telemetry.resetForTesting() }

        let recorder = RequestRecorder()
        var currentDate = Date(timeIntervalSince1970: 1000)

        Telemetry.configureForTesting(
            isEnabled: { true },
            baseURL: { URL(string: "https://example.com") },
            now: { currentDate },
            transport: { request in
                await recorder.append(request)
                return (Data(), URLResponse())
            }
        )

        Telemetry.report("ytm.parse_fail", ["endpoint": "browse"])
        Telemetry.report("ytm.parse_fail", ["endpoint": "browse"])
        Telemetry.report("ytm.parse_fail", ["endpoint": "search"])

        currentDate = currentDate.addingTimeInterval(Telemetry.debounce + 1)
        Telemetry.report("ytm.parse_fail", ["endpoint": "browse"])

        try await Task.sleep(for: .milliseconds(100))

        let requests = await recorder.requests
        #expect(requests.count == 3)

        let first = try #require(requests.first)
        #expect(first.url?.absoluteString == "https://example.com/telemetry")
        #expect(first.httpMethod == "POST")
        #expect(first.timeoutInterval == Telemetry.requestTimeout)
        #expect(first.value(forHTTPHeaderField: "X-Kaset-Telemetry") == "1")
        #expect(first.value(forHTTPHeaderField: "Content-Type") == "application/json")
    }
}
