import Foundation

// MARK: - YTMusicAPIKeyResolver

/// Resolves the YouTube Music web client's current Innertube API key without storing it in source.
@MainActor
final class YTMusicAPIKeyResolver {
    nonisolated static let environmentVariable = "KASET_YTMUSIC_API_KEY"
    nonisolated static let defaultWebClientURL = URL(string: "https://music.youtube.com")!

    private let session: URLSession
    private let environment: @Sendable (String) -> String?
    private let webClientURL: URL
    private var cachedAPIKey: String?
    private var resolveGeneration: UInt64 = 0
    private var inFlightResolve: (generation: UInt64, task: Task<String, any Error>)?

    init(
        session: URLSession = .shared,
        webClientURL: URL = defaultWebClientURL,
        environment: @escaping @Sendable (String) -> String? = { ProcessInfo.processInfo.environment[$0] }
    ) {
        self.session = session
        self.webClientURL = webClientURL
        self.environment = environment
    }

    /// Clears the cached API key so the next resolution fetches a fresh key.
    func invalidate() {
        self.cachedAPIKey = nil
        self.resolveGeneration &+= 1
        self.inFlightResolve = nil
    }

    func resolve(forceRefresh: Bool = false) async throws -> String {
        if forceRefresh {
            self.invalidate()
        } else if let cachedAPIKey {
            return cachedAPIKey
        }

        if let override = self.environment(Self.environmentVariable),
           !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            let trimmed = override.trimmingCharacters(in: .whitespacesAndNewlines)
            self.cachedAPIKey = trimmed
            return trimmed
        }

        let generation = self.resolveGeneration
        if let inFlightResolve, inFlightResolve.generation == generation {
            return try await inFlightResolve.task.value
        }

        let task = Task { [session, webClientURL] in
            try await Self.fetchAPIKey(session: session, webClientURL: webClientURL)
        }
        self.inFlightResolve = (generation: generation, task: task)

        do {
            let apiKey = try await task.value
            if self.resolveGeneration == generation {
                self.cachedAPIKey = apiKey
                self.inFlightResolve = nil
            }
            return apiKey
        } catch {
            if self.resolveGeneration == generation {
                self.inFlightResolve = nil
            }
            throw error
        }
    }

    private static func fetchAPIKey(session: URLSession, webClientURL: URL) async throws -> String {
        do {
            var request = URLRequest(url: webClientURL)
            request.setValue(APISessionConfiguration.userAgent, forHTTPHeaderField: "User-Agent")
            // The Innertube API key is public and needs no authentication. Do NOT send the user's
            // cookie jar for this fetch: a stale/partial consent cookie lands the request on the EU
            // consent interstitial (consent.youtube.com), whose HTML has no key, breaking every API
            // call with "Data Error". A cookieless request with a pre-accepted SOCS consent cookie
            // bypasses the consent wall and returns the real web client page.
            request.httpShouldHandleCookies = false
            request.setValue("SOCS=CAI", forHTTPHeaderField: "Cookie")
            let (data, response) = try await session.data(for: request)
            if let httpResponse = response as? HTTPURLResponse,
               !(200 ... 399).contains(httpResponse.statusCode)
            {
                throw YTMusicError.apiError(
                    message: "Could not load YouTube Music web client configuration",
                    code: httpResponse.statusCode
                )
            }

            guard let html = String(data: data, encoding: .utf8),
                  let apiKey = Self.extractInnertubeAPIKey(from: html)
            else {
                throw YTMusicError.parseError(message: "Could not resolve YouTube Music API configuration")
            }

            return apiKey
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw CancellationError()
        } catch let error as YTMusicError {
            throw error
        } catch {
            throw YTMusicError.networkError(underlying: error)
        }
    }

    static func extractInnertubeAPIKey(from html: String) -> String? {
        let pattern = #""INNERTUBE_API_KEY"\s*:\s*"([^"]+)""#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(
                  in: html,
                  range: NSRange(html.startIndex ..< html.endIndex, in: html)
              ),
              let range = Range(match.range(at: 1), in: html)
        else {
            return nil
        }
        return String(html[range])
    }
}
