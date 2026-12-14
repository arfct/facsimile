import Darwin
import Foundation
import Testing
@testable import Facsimile

/// The reader's address and discovery (docs/plans/2026-12-13-crosspoint.md, decision 6).
struct ReaderNetTests {
    @Test func parsesNamesAddressesAndPorts() {
        #expect(ReaderNet.parse(" http://CrossPoint.local/ ") == .init(host: "crosspoint.local"))
        #expect(ReaderNet.parse("10.0.5.219") == .init(host: "10.0.5.219"))
        #expect(ReaderNet.parse("http://10.0.5.219/api/status?x=1") == .init(host: "10.0.5.219"))
        #expect(ReaderNet.parse("192.168.1.9:8080") == .init(host: "192.168.1.9", port: 8080))
        #expect(ReaderNet.parse("[fd00::5]:81") == .init(host: "fd00::5", port: 81))
        #expect(ReaderNet.parse("fe80::1") == .init(host: "fe80::1"))
        for bad in ["", "  ", "10.0.5.219:0", "10.0.5.219:70000", "10.0.5.219:http", "user@10.0.5.219", "cross point.local", "a..local", "[fe80::1]x"] {
            #expect(ReaderNet.parse(bad) == nil, "\(bad)")
        }
    }

    @Test func urls() {
        #expect(ReaderNet.Endpoint(host: "10.0.5.219").url?.absoluteString == "http://10.0.5.219")
        #expect(ReaderNet.Endpoint(host: "10.0.5.219", port: 8080).url?.absoluteString == "http://10.0.5.219:8080")
        #expect(ReaderNet.Endpoint(host: "fd00::5", port: 81).text == "[fd00::5]:81")
        #expect(ReaderInstaller(host: "10.0.5.219").base?.absoluteString == "http://10.0.5.219")
        #expect(ReaderInstaller(host: "8.8.8.8").base == nil)
    }

    @Test func onlyLocalHosts() {
        for h in ["10.0.5.219", "172.16.0.1", "172.31.9.9", "192.168.0.10", "169.254.1.2", "crosspoint.local", "fe80::1", "fd12:3456::1"] {
            #expect(ReaderNet.isAllowedHost(h), "\(h)")
        }
        for h in ["8.8.8.8", "172.15.0.1", "172.32.0.1", "127.0.0.1", "100.71.227.20", "facsimile.fyi", ".local", "crosspoint.local.evil.com", "2001:db8::1", "::1", "256.1.1.1"] {
            #expect(!ReaderNet.isAllowedHost(h), "\(h)")
        }
    }

    @Test func discoveryReply() {
        #expect(ReaderNet.parseReply("crosspoint (on CrossPoint-Reader-9C96D5E2082C);81") == "CrossPoint-Reader-9C96D5E2082C")
        #expect(ReaderNet.parseReply("crosspoint (on picco);81\n") == "picco")
        #expect(ReaderNet.parseReply("hello") == nil)
        #expect(ReaderNet.parseReply("crosspoint (on x)") == nil)
        #expect(ReaderNet.parseReply("printer (on x);81") == nil)
    }

    @Test func statusIsAReader() {
        #expect(ReaderNet.isReaderStatus(Data(#"{"firmwareFamily":"crosspoint","ip":"10.0.5.219","mode":"STA","device":"picco"}"#.utf8)))
        #expect(!ReaderNet.isReaderStatus(Data(#"{"ok":true}"#.utf8)))
        #expect(!ReaderNet.isReaderStatus(Data("<html>".utf8)))
    }

    @Test func subnet() {
        let hosts = ReaderNet.subnetHosts("10.0.5.42")
        #expect(hosts.count == 253)
        #expect(hosts.first == "10.0.5.1" && hosts.last == "10.0.5.254")
        #expect(!hosts.contains("10.0.5.42"))
    }

    /// The sweep against a fake reader on loopback: it answers `hello` as CrossPoint does.
    @Test func sweepHearsAReader() throws {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        try #require(fd >= 0)
        defer { close(fd) }
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        try #require(bound == 0)
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        let port = UInt16(bigEndian: a.sin_port)
        let thread = Thread {
            var buf = [UInt8](repeating: 0, count: 64)
            var from = sockaddr_in()
            var flen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &flen) } }
            guard n > 0, String(decoding: buf[0..<n], as: UTF8.self) == "hello" else { return }
            let reply = Array("crosspoint (on picco);81".utf8)
            _ = withUnsafePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, reply, reply.count, 0, $0, flen) } }
        }
        thread.start()
        let replies = ReaderNet.sweep(["127.0.0.1"], seconds: 1, port: port)
        #expect(replies.count == 1)
        #expect(replies.first?.0 == "127.0.0.1")
        #expect(replies.first?.1 == "picco")
    }
}
