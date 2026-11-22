import Foundation

// MARK: - YTMusicError

/// Unified error type for YouTube Music operations.
enum YTMusicError: LocalizedError {
    /// Authentication has expired or is invalid.
    case authExpired
    /// No authentication credentials available.
    case notAuthenticated
    /// Network request failed.
    case networkError(underlying: Error)
    /// Failed to parse API response.
    case parseError(message: String)
    /// API returned an error.
    case apiError(message: String, code: Int?)
    /// Playback error.
    case playbackError(message: String)
    /// Invalid input provided to an operation.
    case invalidInput(String)
    /// Unknown error.
    case unknown(message: String)

    var errorDescription: String? {
        switch self {
        case .authExpired:
            return String(localized: "Your session has expired. Please sign in again.")
        case .notAuthenticated:
            return String(localized: "You're not signed in. Please sign in to continue.")
        case let .networkError(underlying):
            return String(localized: "Network error: \(underlying.localizedDescription)")
        case let .parseError(message):
            return String(localized: "Failed to parse response: \(message)")
        case let .apiError(message, code):
            if let code {
                return String(localized: "API error (\(code)): \(message)")
            }
            return String(localized: "API error: \(message)")
        case let .playbackError(message):
            return String(localized: "Playback error: \(message)")
        case let .invalidInput(message):
            return String(localized: "Invalid input: \(message)")
        case let .unknown(message):
            return message
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .authExpired, .notAuthenticated:
            String(localized: "Sign in to your YouTube Music account.")
        case .networkError:
            String(localized: "Check your internet connection and try again.")
        case .parseError, .apiError:
            String(localized: "Try again. If the problem persists, the service may be temporarily unavailable.")
        case .playbackError:
            String(localized: "Try playing a different track.")
        case .invalidInput:
            String(localized: "Please check the input and try again.")
        case .unknown:
            String(localized: "Try again later.")
        }
    }

    /// Whether this error should trigger a re-authentication flow.
    var requiresReauth: Bool {
        switch self {
        case .authExpired, .notAuthenticated:
            true
        default:
            false
        }
    }

    /// Whether this error can be resolved by retrying the operation.
    /// Retryable errors are typically transient (network, server issues).
    /// Non-retryable errors require user action (auth) or indicate permanent failure (parse errors).
    var isRetryable: Bool {
        switch self {
        case .authExpired, .notAuthenticated:
            // Auth errors need user to re-login, not retry
            return false
        case .networkError:
            // Network issues are often transient
            return true
        case let .apiError(_, code):
            // Server errors (5xx) are retryable, client errors (4xx) usually aren't
            if let code {
                return code >= 500
            }
            return true
        case .parseError:
            // Parse errors won't be fixed by retrying
            return false
        case .playbackError:
            // Playback errors might be transient
            return true
        case .invalidInput:
            // Invalid input won't be fixed by retrying
            return false
        case .unknown:
            // Unknown errors might be transient
            return true
        }
    }

    /// User-friendly title for displaying in error UI.
    var userFriendlyTitle: String {
        switch self {
        case .authExpired, .notAuthenticated:
            String(localized: "Authentication Required")
        case .networkError:
            String(localized: "Connection Error")
        case .apiError:
            String(localized: "Server Error")
        case .parseError:
            String(localized: "Data Error")
        case .playbackError:
            String(localized: "Playback Error")
        case .invalidInput:
            String(localized: "Invalid Input")
        case .unknown:
            String(localized: "Error")
        }
    }

    /// User-friendly message for displaying in error UI.
    var userFriendlyMessage: String {
        switch self {
        case .authExpired:
            String(localized: "Your session has expired. Please sign in again.")
        case .notAuthenticated:
            String(localized: "Please sign in to access this content.")
        case .networkError:
            String(localized: "Unable to connect. Please check your internet connection.")
        case let .apiError(_, code):
            if let code {
                String(localized: "Something went wrong (Error \(code)).")
            } else {
                String(localized: "Something went wrong. Please try again.")
            }
        case .parseError:
            String(localized: "Unable to load content. Please try again.")
        case .playbackError:
            String(localized: "Unable to play this track. Try a different one.")
        case let .invalidInput(message):
            message
        case let .unknown(message):
            message
        }
    }
}

// MARK: CustomDebugStringConvertible

/// Make the underlying error's description accessible for logging
extension YTMusicError: CustomDebugStringConvertible {
    var debugDescription: String {
        switch self {
        case let .networkError(underlying):
            "YTMusicError.networkError(\(underlying))"
        default:
            self.errorDescription ?? String(describing: self)
        }
    }
}
