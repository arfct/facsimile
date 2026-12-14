import Foundation

/// The code a CrossPoint reader shows to be paired, and the link its QR code
/// opens (docs/plans/2026-12-13-reader-pairing.md, decisions 5 and 6):
///
///     https://facsimile.fyi/r/<CODE>
///     facsimile://r/<CODE>
///
/// A code is 8 characters from `ABCDEFGHJKLMNPQRSTUVWXYZ23456789`, shown as
/// `XXXX-XXXX`. Typed or linked, it is read in any case, with spaces and
/// hyphens ignored. The scheme, host and kind are read in any case, as
/// `DeepLink` reads them. Anything else is not a code: nil.
struct ReaderCode: Sendable, Hashable, Identifiable {
    /// The 8 characters, upper case, no hyphen.
    var value: String

    var id: String { value }

    static let kind = "r"
    static let length = 8
    static let alphabet = Set("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")

    init?(_ raw: String) {
        let cleaned = raw.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        guard cleaned.count == Self.length, cleaned.allSatisfy({ Self.alphabet.contains($0) }) else { return nil }
        value = cleaned
    }

    /// `XXXX-XXXX`, as the reader shows it and the server is sent it.
    var display: String { "\(value.prefix(4))-\(value.suffix(4))" }

    static func parse(_ string: String) -> ReaderCode? {
        guard let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return parse(url)
    }

    static func parse(_ url: URL) -> ReaderCode? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased() else { return nil }
        var segments = parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        switch scheme {
        case "https":
            guard parts.host?.lowercased() == DeepLink.host else { return nil }
        case DeepLink.scheme:
            // `facsimile://r/…` puts the kind in the host.
            guard let kind = parts.host, !kind.isEmpty else { return nil }
            segments.insert(kind, at: 0)
        default:
            return nil
        }
        guard segments.count == 2, segments[0].lowercased() == kind else { return nil }
        return ReaderCode(segments[1].removingPercentEncoding ?? segments[1])
    }
}

/// A reader step that failed, in words for the page.
enum ReaderFailure: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self { case .message(let text): text }
    }
}
