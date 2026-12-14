import Darwin
import Foundation

/// The CrossPoint reader on the network (docs/plans/2026-12-13-crosspoint.md,
/// decision 6): the address typed or found, and discovery. The reader's
/// discovery listener answers `hello` on UDP 8134 with
/// `crosspoint (on <hostname>);<ws port>`, from its own address.
///
/// Discovery is a unicast sweep of the Wi-Fi /24, not a broadcast: sending to
/// a broadcast address needs the com.apple.developer.networking.multicast
/// entitlement, which this app does not have. Unicast UDP to the local
/// network needs only the Local Network permission (NSLocalNetworkUsageDescription).
enum ReaderNet {
    static let httpPort = 80
    static let discoveryPort: UInt16 = 8134
    static let defaultHost = "crosspoint.local"

    struct Endpoint: Equatable, Sendable {
        var host: String
        var port: Int = ReaderNet.httpPort

        /// For the field and the URL: `host`, `host:port`, `[v6]:port`.
        var text: String {
            let h = host.contains(":") ? "[\(host)]" : host
            return port == ReaderNet.httpPort ? h : "\(h):\(port)"
        }

        var url: URL? {
            var c = URLComponents()
            c.scheme = "http"
            c.host = host.contains(":") ? "[\(host.replacingOccurrences(of: "%", with: "%25"))]" : host
            if port != ReaderNet.httpPort { c.port = port }
            return c.url
        }
    }

    /// The reader's address from what was typed: a name or an IPv4 or IPv6
    /// address, with or without `:port`, `http://` and a path. Lower case.
    /// Nil when it is not an address.
    static func parse(_ raw: String) -> Endpoint? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = s.range(of: "://") { s = String(s[r.upperBound...]) }
        if let i = s.firstIndex(where: { "/?#".contains($0) }) { s = String(s[..<i]) }
        s = s.trimmingCharacters(in: .whitespaces).lowercased()
        guard !s.isEmpty, !s.contains(where: { $0.isWhitespace || $0 == "@" }) else { return nil }
        func port(_ p: Substring) -> Int? {
            guard let n = Int(p), (1...65535).contains(n) else { return nil }
            return n
        }
        if s.hasPrefix("[") {
            guard let end = s.firstIndex(of: "]"), s.distance(from: s.startIndex, to: end) >= 2 else { return nil }
            let host = String(s[s.index(after: s.startIndex)..<end])
            let rest = s[s.index(after: end)...]
            var p = httpPort
            if !rest.isEmpty {
                guard rest.hasPrefix(":"), let n = port(rest.dropFirst()) else { return nil }
                p = n
            }
            guard host.allSatisfy({ $0.isHexDigit || ":.%".contains($0) || $0.isLetter || $0.isNumber }) else { return nil }
            return Endpoint(host: host, port: p)
        }
        let colons = s.filter { $0 == ":" }.count
        if colons > 1 {
            guard s.allSatisfy({ $0.isHexDigit || ":.%".contains($0) }) else { return nil }
            return Endpoint(host: s)
        }
        var host = s
        var p = httpPort
        if colons == 1 {
            let parts = s.split(separator: ":", omittingEmptySubsequences: false)
            guard let n = port(parts[1]) else { return nil }
            host = String(parts[0])
            p = n
        }
        guard !host.isEmpty, !host.hasPrefix("."), !host.hasSuffix("."), !host.contains("..") else { return nil }
        guard host.allSatisfy({ ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "." }) else { return nil }
        return Endpoint(host: host, port: p)
    }

    /// An IPv4 address literal's four numbers; nil for anything else.
    static func ipv4(_ host: String) -> [Int]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var n: [Int] = []
        for p in parts {
            guard !p.isEmpty, p.count <= 3, p.allSatisfy(\.isNumber), let v = Int(p), (0...255).contains(v) else { return nil }
            n.append(v)
        }
        return n
    }

    static func isLocalV4(_ n: [Int]) -> Bool {
        n[0] == 10 || (n[0] == 172 && (16...31).contains(n[1])) || (n[0] == 192 && n[1] == 168) || (n[0] == 169 && n[1] == 254)
    }

    /// A host the app may install on: a private (RFC 1918) or link-local
    /// IPv4 address, a unique-local or link-local IPv6 address, or a
    /// `.local` name. Keeps the reader's token on this Wi-Fi network.
    static func isAllowedHost(_ host: String) -> Bool {
        if let n = ipv4(host) { return isLocalV4(n) }
        if host.contains(":") {
            let first = host.split(separator: "%").first.map(String.init)?.split(separator: ":", omittingEmptySubsequences: false).first ?? ""
            guard !first.isEmpty, let word = Int(first, radix: 16) else { return false }
            return word & 0xFE00 == 0xFC00 || word & 0xFFC0 == 0xFE80
        }
        return host.hasSuffix(".local") && host.count > ".local".count
    }

    /// The reader's name from a discovery reply; nil when it is not one.
    static func parseReply(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("crosspoint (on "), let close = t.range(of: ");", options: .backwards) else { return nil }
        let port = t[close.upperBound...]
        guard !port.isEmpty, port.allSatisfy(\.isNumber) else { return nil }
        return String(t[t.index(t.startIndex, offsetBy: 15)..<close.lowerBound])
    }

    /// Whether `GET /api/status` came from a CrossPoint reader.
    static func isReaderStatus(_ data: Data) -> Bool {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
        return o["firmwareFamily"] != nil || (o["version"] != nil && o["pluginApi"] != nil)
    }

    /// Every address of `own`'s /24 but its own.
    static func subnetHosts(_ own: String) -> [String] {
        guard let n = ipv4(own) else { return [] }
        return (1...254).filter { $0 != n[3] }.map { "\(n[0]).\(n[1]).\(n[2]).\($0)" }
    }

    /// A reader that answered discovery and `GET /api/status`.
    struct Found: Equatable, Sendable {
        var host: String
        var name: String?
    }

    /// Looks for readers in File Transfer on this Wi-Fi network: `hello` to
    /// UDP 8134 at every address of the /24, replies collected for two
    /// seconds, each sender asked `GET /api/status`. crosspoint.local is
    /// tried when none answers.
    static func discover(seconds: Double = 2) async -> [Found] {
        guard let own = NetPrinter.localIPv4(), let n = ipv4(own), isLocalV4(n) else {
            Log.machine.info("Reader discovery: no Wi-Fi address")
            return await byName()
        }
        let replies = await Task.detached { sweep(subnetHosts(own), seconds: seconds) }.value
        Log.machine.info("Reader discovery from \(own, privacy: .public): \(replies.count) replies")
        var found: [Found] = []
        for (host, name) in replies where await isReader(Endpoint(host: host)) {
            found.append(Found(host: host, name: name))
        }
        if found.isEmpty { return await byName() }
        Log.machine.info("Reader discovery found \(found.map(\.host).joined(separator: ", "), privacy: .public)")
        return found
    }

    private static func byName() async -> [Found] {
        await isReader(Endpoint(host: defaultHost)) ? [Found(host: defaultHost, name: nil)] : []
    }

    static func isReader(_ endpoint: Endpoint) async -> Bool {
        guard let url = endpoint.url?.appendingPathComponent("api/status") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        guard let (data, response) = try? await ReaderInstaller.session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return false }
        return isReaderStatus(data)
    }

    /// `hello` to each of `hosts` on one UDP socket, then the replies that
    /// come back within `seconds`: sender address to reader name, in order.
    static func sweep(_ hosts: [String], seconds: Double, port: UInt16 = discoveryPort) -> [(String, String)] {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        let hello = Array("hello".utf8)
        for h in hosts {
            var a = sockaddr_in()
            a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            a.sin_family = sa_family_t(AF_INET)
            a.sin_port = port.bigEndian
            guard inet_pton(AF_INET, h, &a.sin_addr) == 1 else { continue }
            _ = withUnsafePointer(to: &a) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, hello, hello.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
        }
        var out: [(String, String)] = []
        let deadline = Date().addingTimeInterval(seconds)
        var buf = [UInt8](repeating: 0, count: 256)
        while true {
            let left = deadline.timeIntervalSinceNow
            if left <= 0 { break }
            var tv = timeval(tv_sec: Int(left), tv_usec: Int32((left - floor(left)) * 1_000_000))
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let got = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &len) }
            }
            if got <= 0 { break }
            var ip = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &from.sin_addr, &ip, socklen_t(ip.count))
            let host = String(cString: ip)
            guard let name = parseReply(String(decoding: buf[0..<got], as: UTF8.self)),
                  !out.contains(where: { $0.0 == host }) else { continue }
            out.append((host, name))
        }
        return out
    }
}
