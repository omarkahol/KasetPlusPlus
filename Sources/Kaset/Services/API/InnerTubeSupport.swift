import CryptoKit
import Foundation

/// Pure helpers shared by Kaset's InnerTube clients (YouTube Music and YouTube).
///
/// Kept deliberately small: `YTMusicClient` is not refactored onto this to
/// avoid touching the proven music path; `YouTubeClient` composes these from
/// day one.
enum InnerTubeSupport {
    /// Computes the `SAPISIDHASH` authorization value for an InnerTube request.
    ///
    /// The hash input embeds the request origin, so the value computed for
    /// `https://music.youtube.com` is NOT valid for `https://www.youtube.com`
    /// and vice versa — each client must pass its own origin.
    static func sapisidHash(sapisid: String, origin: String, timestamp: Int) -> String {
        let input = "\(timestamp) \(sapisid) \(origin)"
        let hash = Insecure.SHA1.hash(data: Data(input.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return "\(timestamp)_\(hash)"
    }

    /// The `client.utcOffsetMinutes` value for an InnerTube request: minutes offset
    /// from UTC, UTC-behind zones NEGATIVE (Los Angeles is `-420`). This matches what
    /// YouTube's own web client sends — its JS computes `-Date.getTimezoneOffset()`,
    /// and `TimeZone.secondsFromGMT()` already carries that opposite sign, so no
    /// negation is needed here.
    static func utcOffsetMinutes(for timeZone: TimeZone) -> Int {
        timeZone.secondsFromGMT() / 60
    }

    /// Normalizes a playlist ID by stripping any leading `"VL"` browse prefix.
    static func stripVLPrefix(_ id: String) -> String {
        id.hasPrefix("VL") ? String(id.dropFirst(2)) : id
    }

    /// Normalizes a playlist ID by ensuring a leading `"VL"` browse prefix.
    static func ensureVLPrefix(_ id: String) -> String {
        id.hasPrefix("VL") ? id : "VL\(id)"
    }

    /// Computes a cache scope string for an authenticated or guest InnerTube request.
    ///
    /// When `accountIdentity` is non-empty, returns `"account=<identity>;brand=<brand>"`.
    /// Otherwise falls back to `explicitScope` (when non-empty) or `<brand>`.
    static func cacheScope(
        authenticated: Bool,
        brandId: String?,
        explicitScope: String? = nil,
        accountIdentity: String? = nil
    ) -> String {
        guard authenticated else { return "guest" }
        let brand = (brandId?.isEmpty == false ? brandId : nil) ?? "primary"
        if let accountIdentity, !accountIdentity.isEmpty {
            return "account=\(accountIdentity);brand=\(brand)"
        }
        if let explicitScope, !explicitScope.isEmpty {
            return explicitScope
        }
        return brand
    }
}
