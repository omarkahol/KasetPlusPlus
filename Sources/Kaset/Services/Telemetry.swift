import Foundation

/// Anonymous, fire-and-forget breakage telemetry.
///
/// It exists to answer one question fast: *did an app update or a YouTube-side
/// change break parsing/playback in the wild?* When the shared API request path
/// hits an unexpected failure (a response that no longer parses, or an
/// unexpected HTTP status), we ping the fork's Worker so the maintainer sees it
/// in Workers Logs within minutes instead of via user reports.
///
/// What we send: an event name, a small string detail (e.g. the endpoint), the
/// app version/build, the macOS version, and a random per-install id. **No
/// account, no PII, no content.** Users can turn it off in Settings
/// (`SettingsManager.telemetryEnabled`); the id is a throwaway UUID, not a
/// device identifier.
@MainActor
enum Telemetry {
    static let requestTimeout: TimeInterval = 10
    static let resourceTimeout: TimeInterval = 15

    private static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = Telemetry.requestTimeout
        configuration.timeoutIntervalForResource = Telemetry.resourceTimeout
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration)
    }()

    /// Reuses the same Worker URL resolved by `SupportManager` by default.
    private static var baseURLProvider: @MainActor () -> URL? = {
        SupportManager.workerBaseURL
    }

    private static var isEnabledProvider: @MainActor () -> Bool = {
        SettingsManager.shared.telemetryEnabled
    }

    private static var nowProvider: @MainActor () -> Date = Date.init

    private static var installIDProvider: @MainActor () -> String = {
        Self.defaultInstallID
    }

    private static var transport: @Sendable (URLRequest) async throws -> (Data, URLResponse) = { request in
        try await Self.defaultSession.data(for: request)
    }

    /// Anonymous, stable-per-install id (a throwaway UUID — not the device).
    private static let defaultInstallID: String = {
        let key = "telemetry.installID"
        let defaults = UserDefaults.standard
        if let existing = defaults.string(forKey: key) {
            return existing
        }
        let id = UUID().uuidString
        defaults.set(id, forKey: key)
        return id
    }()

    /// Last time each debounce key was sent, so an outage doesn't flood the endpoint.
    private static var lastSent: [String: Date] = [:]
    static let debounce: TimeInterval = 60

    /// Reports a breakage event. No-ops when telemetry is disabled or the same
    /// event/endpoint pair fired within the debounce window. Never blocks the caller.
    static func report(_ event: String, _ detail: [String: String] = [:]) {
        guard self.isEnabledProvider(), let base = baseURLProvider() else { return }

        let debounceKey = "\(event):\(detail["endpoint"] ?? "")"
        let now = Self.nowProvider()
        if let previous = self.lastSent[debounceKey], now.timeIntervalSince(previous) < Self.debounce {
            return
        }
        self.lastSent[debounceKey] = now

        let info = Bundle.main.infoDictionary
        let payload: [String: Any] = [
            "event": event,
            "detail": detail,
            "app": "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))",
            "os": ProcessInfo.processInfo.operatingSystemVersionString,
            "id": Self.installIDProvider(),
        ]
        guard let httpBody = try? JSONSerialization.data(withJSONObject: payload) else { return }

        var request = URLRequest(url: base.appendingPathComponent("telemetry"))
        request.httpMethod = "POST"
        request.timeoutInterval = Self.requestTimeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "X-Kaset-Telemetry")
        request.httpBody = httpBody

        let send = Self.transport
        Task.detached { _ = try? await send(request) }
    }

    static func configureForTesting(
        isEnabled: @escaping @MainActor () -> Bool,
        baseURL: @escaping @MainActor () -> URL?,
        now: @escaping @MainActor () -> Date = Date.init,
        installID: @escaping @MainActor () -> String = { "test-install-id" },
        transport: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)
    ) {
        self.lastSent.removeAll()
        self.isEnabledProvider = isEnabled
        self.baseURLProvider = baseURL
        self.nowProvider = now
        self.installIDProvider = installID
        self.transport = transport
    }

    static func resetForTesting() {
        self.lastSent.removeAll()
        self.isEnabledProvider = { SettingsManager.shared.telemetryEnabled }
        self.baseURLProvider = { SupportManager.workerBaseURL }
        self.nowProvider = Date.init
        self.installIDProvider = { Self.defaultInstallID }
        self.transport = { request in
            try await Self.defaultSession.data(for: request)
        }
    }
}
