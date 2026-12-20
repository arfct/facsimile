import Foundation
import Network

/// How a printer is reached.
enum PrinterTransport: String, Codable, Sendable {
    /// Bluetooth Low Energy: the printer's ID is its peripheral's.
    case ble
    /// Raw ESC/POS on TCP (9100): `PrinterChoice.address` is `host:port`.
    case network

    var label: String {
        switch self {
        case .ble: "LOW ENERGY"
        case .network: "NETWORK"
        }
    }
}

/// Receipt printers on the network: raw ESC/POS on TCP 9100, as the NETUM
/// NT-861 takes it over Ethernet (devices/netum-nt-861/README.md).
/// docs/plans/2026-12-13-network-printers.md.
///
/// One connection per job: open, ask the status, write the job, close.
enum NetPrinter {
    static let port: UInt16 = 9100
    /// Connect timeout for a job or an address typed in.
    static let connectTimeout = 4.0
    /// Connect timeout for each host in the subnet search.
    static let searchConnectTimeout = 0.6
    /// Hosts tried at once in the search (each is asked IPP on 631 first, so
    /// 64 keep it near 5 s).
    static let searchParallel = 64
    /// How long a status reply is waited for.
    static let statusTimeout = 1.5
    /// How long each `GS I` reply is waited for.
    static let identityTimeout = 0.8
    /// What one TCP write takes.
    static let chunk = 16_384

    /// DLE EOT 1: transmit printer status.
    static let status: [UInt8] = [0x10, 0x04, 0x01]
    /// GS I 66: the maker (`ZYWELL` on the NT-861).
    static let maker: [UInt8] = [0x1D, 0x49, 66]
    /// GS I 67: the model (`P80-Serials` on the NT-861).
    static let model: [UInt8] = [0x1D, 0x49, 67]
    /// The path in the job log line.
    static let pathLabel = "network"

    enum Status: Equatable, Sendable {
        case online, offline, none

        var label: String {
            switch self {
            case .online: "ONLINE"
            case .offline: "OFFLINE"
            case .none: "NO STATUS"
            }
        }
    }

    /// DLE EOT 1's reply, Epson's printer status `0xx1xx10`: bit 3 set is
    /// offline (cover open, paper out, an error). Nothing that fits: none.
    static func parseStatus(_ reply: [UInt8]) -> Status {
        guard let b = reply.last(where: { $0 & 0x93 == 0x12 }) else { return .none }
        return b & 0x08 != 0 ? .offline : .online
    }

    /// A `GS I` reply as text: Epson's `_` … `NUL` wrapping or bare text,
    /// trimmed; nil when empty.
    static func parseIdentity(_ reply: [UInt8]) -> String? {
        var bytes = ArraySlice(reply)
        if let nul = bytes.firstIndex(of: 0) { bytes = bytes[..<nul] }
        if bytes.first == UInt8(ascii: "_") { bytes = bytes.dropFirst() }
        let text = String(decoding: bytes.filter { (0x20...0x7E).contains($0) }, as: UTF8.self)
            .trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    /// ZYWELL or P80 is the NT-861; EPSON with a TM-m30III model (the
    /// TM-m30III-H too) the TM-m30III; anything else answering on 9100 a
    /// generic 80 mm printer.
    static func profile(maker: String?, model: String?) -> CatProtocol.Profile {
        let m = "\(maker ?? "") \(model ?? "")".uppercased()
        if m.contains("ZYWELL") || m.contains("P80") { return .nt861 }
        if (maker ?? "").uppercased().contains("EPSON") && (model ?? "").uppercased().contains("TM-M30III") { return .tmm30iii }
        return .escpos80
    }

    /// The name a found printer gets.
    static func name(for profile: CatProtocol.Profile) -> String {
        switch profile {
        case .nt861: "NT-861"
        case .tmm30iii: "TM-M30III"
        default: "ESC/POS PRINTER"
        }
    }

    /// `host`, `host:port` or `[v6]:port` to host and port; nil when it is
    /// not an address.
    static func parseAddress(_ text: String) -> (host: String, port: UInt16)? {
        let s = text.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty, !s.contains(where: { $0.isWhitespace || $0 == "/" }) else { return nil }
        if s.hasPrefix("[") {
            guard let end = s.firstIndex(of: "]"), s.distance(from: s.startIndex, to: end) >= 2 else { return nil }
            let host = String(s[s.index(after: s.startIndex)..<end])
            let rest = s[s.index(after: end)...]
            if rest.isEmpty { return (host, port) }
            guard rest.hasPrefix(":"), let p = portOf(rest.dropFirst()) else { return nil }
            return (host, p)
        }
        let colons = s.filter { $0 == ":" }.count
        if colons != 1 { return (s, port) } // a bare name, IPv4 or IPv6
        let parts = s.split(separator: ":", omittingEmptySubsequences: false)
        guard !parts[0].isEmpty, let p = portOf(parts[1]) else { return nil }
        return (String(parts[0]), p)
    }

    private static func portOf(_ s: Substring) -> UInt16? {
        guard let n = Int(s), (1...65535).contains(n) else { return nil }
        return UInt16(n)
    }

    /// The stored address: `host:port`.
    static func formatAddress(host: String, port: UInt16) -> String {
        host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }

    /// Every other host of `own`'s /24 (a wider or narrower mask is held to
    /// the /24), `.1` to `.254`.
    static func subnetHosts(_ own: String) -> [String] {
        let parts = own.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ $0.map { (0...255).contains($0) } ?? false }) else { return [] }
        let base = parts.prefix(3).map { String($0!) }.joined(separator: ".")
        return (1...254).filter { $0 != parts[3] }.map { "\(base).\($0)" }
    }

    /// Orders dotted addresses by number.
    static func sortKey(_ host: String) -> UInt64 {
        let parts = host.split(separator: ".").compactMap { UInt64($0) }
        guard parts.count == 4 else { return .max }
        return parts.reduce(0) { $0 * 256 + $1 }
    }

    /// What answered at an address.
    struct Probe: Equatable, Sendable, Identifiable {
        var host: String
        var port: UInt16
        var status: Status
        var maker: String?
        var model: String?
        /// Its make and model when it said over IPP it is a standard printer:
        /// nothing was asked on 9100.
        var standard: String?
        var profile: CatProtocol.Profile { NetPrinter.profile(maker: maker, model: model) }
        var address: String { NetPrinter.formatAddress(host: host, port: port) }
        var id: String { address }
        /// It answered the status or a `GS I` question, so it speaks
        /// ESC/POS. A standard printer's raw port (9100 on most office laser
        /// and inkjet printers) answers neither, and prints ESC/POS as text.
        var answers: Bool { standard == nil && (status != .none || maker != nil || model != nil) }
    }

    /// Asks `host` over IPP (`Ipp.standardPrinter`, on `ippPort`) first: a
    /// standard printer is returned as one (`Probe.standard`) and nothing is
    /// sent to `port`. Otherwise connects, asks status and `GS I 66`/`67`,
    /// closes. Throws when it does not take a connection. Nothing but those
    /// three questions is sent.
    static func probe(host: String, port: UInt16 = port, connectTimeout: Double = connectTimeout, ippPort: UInt16 = Ipp.port) async throws -> Probe {
        if let standard = await Ipp.standardPrinter(host: host, port: ippPort, connectTimeout: connectTimeout) {
            return Probe(host: host, port: port, status: .none, standard: standard)
        }
        let link = TCPLink(host: host, port: port)
        defer { link.close() }
        try await link.open(timeout: connectTimeout)
        let status = parseStatus(try await link.request(Self.status, timeout: statusTimeout))
        let maker = parseIdentity(try await link.request(Self.maker, timeout: identityTimeout))
        let model = parseIdentity(try await link.request(Self.model, timeout: identityTimeout))
        return Probe(host: host, port: port, status: status, maker: maker, model: model)
    }

    /// A host that says over IPP it is a standard printer throws
    /// `notReceiptPrinter` with nothing sent to `port`. Otherwise one job on
    /// one connection: DLE EOT 1 first (OFFLINE throws, nothing
    /// more is sent). With no reply, `GS I 66` is asked: no reply to that
    /// either throws `notReceiptPrinter` and the job is not sent, because a
    /// standard printer on 9100 would print it as text. Then every byte of
    /// `job`, then close.
    /// `onJob` runs just before the job's first byte: until then nothing has
    /// reached the printer.
    static func sendJob(host: String, port: UInt16, job: [UInt8], xon: Bool,
                        connectTimeout: Double = connectTimeout, ippPort: UInt16 = Ipp.port,
                        onJob: (@Sendable () async -> Void)? = nil) async throws -> Status {
        if await Ipp.standardPrinter(host: host, port: ippPort, connectTimeout: connectTimeout) != nil {
            throw PrinterError.notReceiptPrinter
        }
        let link = TCPLink(host: host, port: port)
        try await link.open(timeout: connectTimeout)
        do {
            let status = parseStatus(try await link.request(Self.status, timeout: statusTimeout))
            if status == .offline { throw PrinterError.notReady }
            if status == .none, parseIdentity(try await link.request(Self.maker, timeout: identityTimeout)) == nil {
                throw PrinterError.notReceiptPrinter
            }
            await onJob?()
            try await link.write(job, xon: xon)
            await link.finish()
            return status
        } catch {
            link.close()
            throw error
        }
    }

    /// Each of `hosts`, `searchParallel` at a time: IPP on `ippPort` first,
    /// and a standard printer is left out with nothing sent to `port`; then
    /// TCP 9100, and each that connects is asked what it is, and only those
    /// that answer are found. Throws only when the local network is not
    /// allowed.
    static func search(_ hosts: [String], port: UInt16 = port, ippPort: UInt16 = Ipp.port, onFound: @escaping @Sendable (Probe) async -> Void) async throws -> [Probe] {
        try await withThrowingTaskGroup(of: Probe?.self) { group in
            var found: [Probe] = []
            var next = 0
            func add() {
                guard next < hosts.count else { return }
                let h = hosts[next]
                next += 1
                group.addTask {
                    do {
                        return try await probe(host: h, port: port, connectTimeout: searchConnectTimeout, ippPort: ippPort)
                    } catch PrinterError.localNetworkDenied {
                        throw PrinterError.localNetworkDenied
                    } catch {
                        return nil
                    }
                }
            }
            for _ in 0..<searchParallel { add() }
            while let r = try await group.next() {
                if let r, r.answers {
                    found.append(r)
                    await onFound(r)
                }
                add()
            }
            return found
        }
    }

    /// This phone's IPv4 address on Wi-Fi (`en0`), or on any other
    /// non-loopback interface that is up (the Simulator's Mac); nil with none.
    static func localIPv4() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        var best: String?
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let a = p {
            defer { p = a.pointee.ifa_next }
            let flags = Int32(a.pointee.ifa_flags)
            guard let sa = a.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            let name = String(cString: a.pointee.ifa_name)
            if name == "en0" { return ip }
            if best == nil, name.hasPrefix("en") { best = ip }
        }
        return best
    }
}

/// One TCP connection to a network printer, for one job or one probe.
final class TCPLink: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "com.artifact.facsimile.printer-tcp")
    private let lock = NSLock()
    private var inbox: [UInt8] = []
    private var peerClosed = false
    private var paused = false
    private var denied = false

    private func setDenied() {
        lock.lock(); denied = true; lock.unlock()
    }

    private var wasDenied: Bool {
        lock.lock()
        defer { lock.unlock() }
        return denied
    }

    init(host: String, port: UInt16) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        let params = NWParameters(tls: nil, tcp: tcp)
        connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? 9100, using: params)
    }

    /// Opens within `timeout`. A refused connection fails at once; a local
    /// network iOS does not allow (or has not been answered yet) waits for
    /// the timeout, then throws `localNetworkDenied`.
    func open(timeout: Double) async throws {
        let once = Once()
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    once.run { cont.resume() }
                    self.receive()
                case .waiting(let error):
                    if Self.isDenied(error, self.connection.currentPath) {
                        self.setDenied()
                    } else if case .posix(let code) = error, code == .ECONNREFUSED || code == .EHOSTUNREACH || code == .ENETUNREACH {
                        once.run { cont.resume(throwing: PrinterError.noPrinterAtAddress) }
                    }
                case .failed(let error):
                    let d = self.wasDenied || Self.isDenied(error, self.connection.currentPath)
                    once.run { cont.resume(throwing: d ? PrinterError.localNetworkDenied : PrinterError.noPrinterAtAddress) }
                case .cancelled:
                    once.run { cont.resume(throwing: PrinterError.noPrinterAtAddress) }
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                let d = self?.wasDenied ?? false
                once.run { cont.resume(throwing: d ? PrinterError.localNetworkDenied : PrinterError.noPrinterAtAddress) }
            }
        }
    }

    /// Local network privacy: iOS reports a denied (or not yet answered)
    /// local network as a policy denial.
    private static func isDenied(_ error: NWError, _ path: NWPath?) -> Bool {
        if path?.unsatisfiedReason == .localNetworkDenied { return true }
        if case .dns(let code) = error, code == -65570 { return true } // kDNSServiceErr_PolicyDenied
        return false
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, complete, error in
            guard let self else { return }
            self.lock.lock()
            if let data, !data.isEmpty {
                self.inbox.append(contentsOf: data)
                if let flow = xonXoff(Array(data)) { self.paused = flow }
            }
            if complete || error != nil { self.peerClosed = true }
            let more = !self.peerClosed
            self.lock.unlock()
            if more { self.receive() }
        }
    }

    private func take() -> [UInt8] {
        lock.lock()
        defer { lock.unlock() }
        let got = inbox
        inbox = []
        return got
    }

    private var isPaused: Bool {
        lock.lock()
        defer { lock.unlock() }
        return paused
    }

    private func resume() {
        lock.lock(); paused = false; lock.unlock()
    }

    private var isPeerClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return peerClosed
    }

    private func send(_ bytes: [UInt8]) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: Data(bytes), completion: .contentProcessed { error in
                if error != nil { cont.resume(throwing: PrinterError.disconnected) } else { cont.resume() }
            })
        }
    }

    /// Sends `command` and reads what comes back for up to `timeout`,
    /// ending early 250 ms after the reply stops.
    func request(_ command: [UInt8], timeout: Double) async throws -> [UInt8] {
        _ = take()
        try await send(command)
        var reply: [UInt8] = []
        let deadline = Date().addingTimeInterval(timeout)
        var lastAt: Date?
        while Date() < deadline {
            let got = take()
            if !got.isEmpty {
                reply += got
                lastAt = Date()
            } else if let lastAt, Date().timeIntervalSince(lastAt) > 0.25 {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        return reply
    }

    /// Reads until `complete` makes something of what came (told whether the
    /// peer has closed), the peer closes, or `deadline`; nil with nothing
    /// complete by then.
    func read<T>(until deadline: Date, _ complete: ([UInt8], Bool) -> T?) async throws -> T? {
        var got: [UInt8] = []
        while Date() < deadline {
            got += take()
            let closed = isPeerClosed
            if closed { got += take() }
            if let done = complete(got, closed) { return done }
            if closed { return nil }
            try await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    /// The whole job in `NetPrinter.chunk` writes; TCP paces them. With
    /// `xon`, the printer's XOFF holds sending until its XON (20 s at most).
    func write(_ bytes: [UInt8], xon: Bool) async throws {
        resume()
        var i = 0
        var pausedSince: Date?
        while i < bytes.count {
            if xon, isPaused {
                let since = pausedSince ?? Date()
                pausedSince = since
                if Date().timeIntervalSince(since) > 20 { throw PrinterError.stalled }
                try await Task.sleep(for: .milliseconds(5))
                continue
            }
            pausedSince = nil
            let end = min(i + NetPrinter.chunk, bytes.count)
            try await send(Array(bytes[i..<end]))
            i = end
        }
    }

    /// Ends the job: our side closes after the last byte, the printer's
    /// close (or 3 s) is waited for, then the connection goes.
    func finish() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in cont.resume() })
        }
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, !isPeerClosed {
            try? await Task.sleep(for: .milliseconds(20))
        }
        close()
    }

    func close() {
        connection.cancel()
    }
}

/// Runs its block the first time only.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func run(_ block: () -> Void) {
        lock.lock()
        let first = !done
        done = true
        lock.unlock()
        if first { block() }
    }
}
