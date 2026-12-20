import Foundation

/// The IPP question asked on TCP 631 before any byte goes to a host's 9100
/// (#140): a standard laser or inkjet printer takes raw jobs on 9100 and
/// prints even the ESC/POS status question as a page of text, but it also
/// answers IPP Get-Printer-Attributes with the page formats it prints (PDF,
/// PostScript, PCL, PWG raster, URF). A receipt printer has no IPP, or
/// answers it with an error (the TM-m30III:
/// server-error-version-not-supported).
/// docs/plans/2026-12-13-network-printers.md.
///
/// The request and the reply are encoded by hand: only what the question needs.
enum Ipp {
    static let port: UInt16 = 631
    static let path = "/ipp/print"
    /// The whole question, connect and reply, is given this long.
    static let timeout = 1.0

    /// A page format no receipt printer takes.
    static let pageFormats: Set<String> = [
        "application/pdf", "application/postscript", "application/vnd.hp-pcl", "application/vnd.hp-pclxl",
        "image/pwg-raster", "image/urf", "application/pclm",
    ]

    /// What a Get-Printer-Attributes reply says.
    struct Answer: Equatable, Sendable {
        var status: UInt16
        var makeAndModel: String?
        var formats: [String]
    }

    /// The host and port as a URI or a Host header has them.
    private static func authority(_ host: String, _ port: UInt16) -> String {
        let h = host.contains(":") ? "[\(host)]" : host
        return port == Self.port ? h : "\(h):\(port)"
    }

    /// The IPP/1.1 Get-Printer-Attributes body asking for the make and model
    /// and the formats.
    static func request(host: String, port: UInt16 = port, requestId: UInt32 = 1) -> [UInt8] {
        var out: [UInt8] = []
        func u16(_ n: Int) { out += [UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)] }
        func attr(_ tag: UInt8, _ name: String, _ value: String) {
            let n = Array(name.utf8), v = Array(value.utf8)
            out.append(tag); u16(n.count); out += n; u16(v.count); out += v
        }
        out += [1, 1] // version 1.1
        u16(0x000B) // Get-Printer-Attributes
        u16(Int(requestId >> 16)); u16(Int(requestId & 0xFFFF))
        out.append(0x01) // operation-attributes-tag
        attr(0x47, "attributes-charset", "utf-8")
        attr(0x48, "attributes-natural-language", "en")
        attr(0x45, "printer-uri", "ipp://\(authority(host, port))\(path)")
        attr(0x44, "requested-attributes", "printer-make-and-model")
        attr(0x44, "", "document-format-supported")
        out.append(0x03) // end-of-attributes-tag
        return out
    }

    /// The HTTP POST carrying `request`.
    static func httpRequest(host: String, port: UInt16 = port) -> [UInt8] {
        let body = request(host: host, port: port)
        let head = "POST \(path) HTTP/1.1\r\nHost: \(authority(host, port))\r\nContent-Type: application/ipp\r\n"
            + "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        return Array(head.utf8) + body
    }

    /// An HTTP response's status code and body (Content-Length, chunked, or
    /// up to the close when `closed`); nil while it is incomplete or when it
    /// is not HTTP.
    static func parseHttp(_ raw: [UInt8], closed: Bool) -> (code: Int, body: [UInt8])? {
        guard let end = index(of: Array("\r\n\r\n".utf8), in: raw, from: 0) else { return nil }
        let lines = String(decoding: raw[..<end], as: UTF8.self).components(separatedBy: "\r\n")
        let parts = lines[0].split(separator: " ")
        guard parts.count >= 2, parts[0].hasPrefix("HTTP/"), let code = Int(parts[1]) else { return nil }
        var headers: [String: String] = [:]
        for l in lines.dropFirst() {
            guard let c = l.firstIndex(of: ":"), c != l.startIndex else { continue }
            headers[l[..<c].trimmingCharacters(in: .whitespaces).lowercased()] = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
        }
        let body = Array(raw[(end + 4)...])
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            return dechunk(body).map { (code, $0) }
        }
        if let n = headers["content-length"].flatMap({ Int($0) }) {
            return body.count >= n ? (code, Array(body.prefix(n))) : nil
        }
        return closed ? (code, body) : nil
    }

    private static func dechunk(_ b: [UInt8]) -> [UInt8]? {
        var out: [UInt8] = []
        var i = 0
        let crlf = Array("\r\n".utf8)
        while true {
            guard let eol = index(of: crlf, in: b, from: i) else { return nil }
            let line = String(decoding: b[i..<eol], as: UTF8.self)
            guard let size = Int((line.split(separator: ";").first ?? "").trimmingCharacters(in: .whitespaces), radix: 16) else { return nil }
            if size == 0 { return out }
            let start = eol + 2
            guard start + size + 2 <= b.count else { return nil }
            out += b[start..<(start + size)]
            i = start + size + 2
        }
    }

    private static func index(of needle: [UInt8], in a: [UInt8], from: Int) -> Int? {
        guard a.count >= needle.count, from <= a.count - needle.count else { return nil }
        outer: for i in from...(a.count - needle.count) {
            for j in needle.indices where a[i + j] != needle[j] { continue outer }
            return i
        }
        return nil
    }

    /// An IPP response's status, printer-make-and-model and
    /// document-format-supported; nil when it does not parse.
    static func parse(_ body: [UInt8]) -> Answer? {
        guard body.count >= 9 else { return nil }
        func u16(_ at: Int) -> Int { Int(body[at]) << 8 | Int(body[at + 1]) }
        let status = UInt16(u16(2))
        var i = 8
        var make: String?
        var formats: [String] = []
        var name = ""
        while i < body.count {
            let tag = body[i]
            i += 1
            if tag == 0x03 { return Answer(status: status, makeAndModel: make, formats: formats) }
            if tag < 0x10 { continue } // a group's delimiter
            guard i + 2 <= body.count else { return nil }
            let nameLen = u16(i); i += 2
            guard i + nameLen + 2 <= body.count else { return nil }
            if nameLen > 0 { name = String(decoding: body[i..<(i + nameLen)], as: UTF8.self) }
            i += nameLen
            let valueLen = u16(i); i += 2
            guard i + valueLen <= body.count else { return nil }
            let value = String(decoding: body[i..<(i + valueLen)], as: UTF8.self)
            i += valueLen
            switch name {
            case "printer-make-and-model": if make == nil, tag == 0x41 || tag == 0x42 { make = value }
            case "document-format-supported": if tag == 0x49 { formats.append(value) }
            default: break
            }
        }
        return nil
    }

    /// A standard printer: it answered successful-ok and prints a page
    /// format. An Epson TM- is a receipt printer whatever it answers.
    static func isStandardPrinter(_ a: Answer) -> Bool {
        let m = (a.makeAndModel ?? "").uppercased()
        if m.contains("EPSON") && m.contains("TM-") { return false }
        return a.status <= 0x00FF && a.formats.contains { pageFormats.contains($0.trimmingCharacters(in: .whitespaces).lowercased()) }
    }

    /// What each host answered, kept for the app's run: its make and model
    /// when it is a standard printer, "" when it is not.
    private static let verdicts = Verdicts()

    private final class Verdicts: @unchecked Sendable {
        private let lock = NSLock()
        private var map: [String: String] = [:]
        subscript(key: String) -> String? {
            get { lock.lock(); defer { lock.unlock() }; return map[key] }
            set { lock.lock(); map[key] = newValue; lock.unlock() }
        }
        func clear() { lock.lock(); map = [:]; lock.unlock() }
    }

    /// Forgets what each host answered (tests).
    static func forget() { verdicts.clear() }

    /// Asks `host` on `port` for its attributes. Its make and model (or
    /// `STANDARD PRINTER`) when it is a standard printer; nil when it is not
    /// or does not say (631 closed, no reply within `timeout`, an HTTP or IPP
    /// error, a reply that does not parse). A host that answered is
    /// remembered; one that did not is asked again next time.
    static func standardPrinter(host: String, port: UInt16 = port, connectTimeout: Double = timeout, timeout: Double = timeout) async -> String? {
        let key = "\(host)|\(port)"
        if let v = verdicts[key] { return v.isEmpty ? nil : v }
        guard let reply = await ask(host: host, port: port, connectTimeout: min(connectTimeout, timeout), timeout: timeout) else { return nil }
        var standard: String?
        if reply.code == 200, let a = parse(reply.body), isStandardPrinter(a) {
            let m = (a.makeAndModel ?? "").trimmingCharacters(in: .whitespaces)
            standard = m.isEmpty ? "STANDARD PRINTER" : m
        }
        verdicts[key] = standard ?? ""
        return standard
    }

    /// One POST on its own connection; the HTTP status and body, or nil with
    /// no complete reply in time.
    private static func ask(host: String, port: UInt16, connectTimeout: Double, timeout: Double) async -> (code: Int, body: [UInt8])? {
        let deadline = Date().addingTimeInterval(timeout)
        let link = TCPLink(host: host, port: port)
        defer { link.close() }
        do {
            try await link.open(timeout: connectTimeout)
            try await link.write(httpRequest(host: host, port: port), xon: false)
            return try await link.read(until: deadline) { raw, closed in parseHttp(raw, closed: closed) }
        } catch {
            return nil
        }
    }
}
