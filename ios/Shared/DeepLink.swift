import Foundation

/// A link to a person, as docs/plans/2026-12-12-deep-links.md ("The format")
/// describes it:
///
///     https://facsimile.fyi/to/<HANDLE>/<NAME>
///     facsimile://to/<HANDLE>/<NAME>
///
/// The scheme, the host and the kind are read case-insensitively. The handle
/// is 10 characters of Crockford base32, read with `I` and `L` as `1` and `O`
/// as `0`, and returned in upper case. The name is percent-decoded and
/// trimmed, kept as written otherwise, and cut to its first 32 characters
/// when longer (the limit `POST /stations` applies). A missing or empty name
/// is nil. Anything else (another host, another kind, a bad handle) is not a
/// link: `parse` returns nil and the app does nothing with it.
///
/// The fixtures both apps test against are in docs/fixtures/deep-links.json.
struct DeepLink: Sendable, Hashable, Identifiable {
    var handle: String
    var name: String?

    var id: String { handle }

    static let host = "facsimile.fyi"
    static let scheme = "facsimile"
    static let kind = "to"
    static let handleLength = 10
    static let nameLimit = 32
    /// Crockford base32: digits and letters without I, L, O and U.
    static let alphabet = Set("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    static func parse(_ string: String) -> DeepLink? {
        guard let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return parse(url)
    }

    static func parse(_ url: URL) -> DeepLink? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased() else { return nil }
        // Segments still percent-encoded, so an encoded `/` in a name stays in it.
        var segments = parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        switch scheme {
        case "https":
            guard parts.host?.lowercased() == host else { return nil }
        case Self.scheme:
            // `facsimile://to/…` puts the kind in the host.
            guard let kind = parts.host, !kind.isEmpty else { return nil }
            segments.insert(kind, at: 0)
        default:
            return nil
        }
        guard segments.count >= 2, segments[0].lowercased() == kind,
              let handle = normalize(handle: segments[1].removingPercentEncoding ?? segments[1]) else { return nil }
        let name = segments.count >= 3 ? clean(name: segments[2]) : nil
        return DeepLink(handle: handle, name: name)
    }

    /// The handle in upper case with Crockford's substitutions, or nil when
    /// it is not 10 characters of the alphabet.
    static func normalize(handle raw: String) -> String? {
        let upper = raw.uppercased()
            .replacingOccurrences(of: "I", with: "1")
            .replacingOccurrences(of: "L", with: "1")
            .replacingOccurrences(of: "O", with: "0")
        guard upper.count == handleLength, upper.allSatisfy({ alphabet.contains($0) }) else { return nil }
        return upper
    }

    static func clean(name raw: String) -> String? {
        let decoded = (raw.removingPercentEncoding ?? raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !decoded.isEmpty else { return nil }
        return String(decoded.prefix(nameLimit))
    }

    /// The printed form of this link.
    var url: URL {
        var s = "https://\(Self.host)/\(Self.kind)/\(handle)"
        if let name, let encoded = name.uppercased().addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) {
            s += "/" + encoded
        }
        return URL(string: s)!
    }
}
