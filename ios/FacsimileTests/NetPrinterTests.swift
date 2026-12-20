import Foundation
import Network
import Testing
@testable import Facsimile

/// Network printers: raw ESC/POS on TCP 9100.
/// docs/plans/2026-12-13-network-printers.md.
@Suite(.serialized)
struct NetPrinterTests {
    /// A stand-in printer on 127.0.0.1: answers DLE EOT 1 with `status`
    /// (none when nil) and GS I 66/67 as the NT-861 does; keeps what each
    /// connection sent.
    final class FakePrinter: @unchecked Sendable {
        let listener: NWListener
        let queue = DispatchQueue(label: "fake-printer")
        private let lock = NSLock()
        private var done: [[UInt8]] = []
        private var acceptedCount = 0
        /// Connections taken, finished or not.
        var accepted: Int { lock.lock(); defer { lock.unlock() }; return acceptedCount }
        let status: UInt8?
        let maker: [UInt8]
        let model: [UInt8]
        var port: UInt16 { listener.port?.rawValue ?? 0 }

        init(status: UInt8? = 0x16, maker: String = "_ZYWELL\0", model: String = "_P80-Serials\0") async throws {
            self.status = status
            self.maker = Array(maker.utf8)
            self.model = Array(model.utf8)
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            listener = try NWListener(using: params)
            listener.newConnectionHandler = { [weak self] c in self?.serve(c) }
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                let once = OnceFlag()
                listener.stateUpdateHandler = { state in
                    if case .ready = state, once.first() { cont.resume() }
                }
                listener.start(queue: queue)
            }
        }

        private func serve(_ c: NWConnection) {
            final class Box: @unchecked Sendable { var got: [UInt8] = []; var answered = 0 }
            let box = Box()
            lock.lock(); acceptedCount += 1; lock.unlock()
            func next() {
                c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
                    guard let self else { return }
                    if let data { box.got += data }
                    var i = box.answered
                    var reply: [UInt8] = []
                    while i + 3 <= box.got.count {
                        let q = Array(box.got[i..<i + 3])
                        if q == NetPrinter.status { if let s = self.status { reply.append(s) }; i += 3; box.answered = i }
                        else if q == NetPrinter.maker { reply += self.maker; i += 3; box.answered = i }
                        else if q == NetPrinter.model { reply += self.model; i += 3; box.answered = i }
                        else { box.answered = box.got.count; break }
                    }
                    if !reply.isEmpty { c.send(content: Data(reply), completion: .idempotent) }
                    if complete || error != nil {
                        self.lock.lock(); self.done.append(box.got); self.lock.unlock()
                        c.cancel()
                    } else {
                        next()
                    }
                }
            }
            c.start(queue: queue)
            next()
        }

        func received(_ n: Int) async -> [[UInt8]] {
            let until = Date().addingTimeInterval(5)
            while Date() < until {
                let d = snapshot()
                if d.count >= n { return d }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return snapshot()
        }

        private func snapshot() -> [[UInt8]] {
            lock.lock(); defer { lock.unlock() }
            return done
        }

        func stop() { listener.cancel() }
    }

    final class OnceFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func first() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
    }

    func job(storeBands: Bool) -> [UInt8] {
        let rows = (0..<(PrintRows.rowBytes * 40)).map { $0 % 7 == 0 ? UInt8(0xFF) : 0 }
        return PrintRows(rows: rows, height: 40).escPosJob(for: .nt861, storeBands: storeBands)
    }

    // Framing: what the printer gets.

    @Test func aJobArrivesByteForByteAfterTheStatus() async throws {
        for store in [true, false] {
            let fake = try await FakePrinter()
            defer { fake.stop() }
            let job = job(storeBands: store)
            let status = try await NetPrinter.sendJob(host: "127.0.0.1", port: fake.port, job: job, xon: true)
            #expect(status == .online)
            let got = await fake.received(1)
            #expect(got.count == 1)
            #expect(got.first == NetPrinter.status + job)
            #expect(job.starts(with: [0x1B, 0x40]))
        }
    }

    @Test func offlineSendsNothingButTheQuestion() async throws {
        let fake = try await FakePrinter(status: 0x1E)
        defer { fake.stop() }
        await #expect(throws: PrinterError.notReady) {
            try await NetPrinter.sendJob(host: "127.0.0.1", port: fake.port, job: job(storeBands: true), xon: false)
        }
        #expect(await fake.received(1).first == NetPrinter.status)
    }

    @Test func noStatusReplyStillPrintsWhenTheMakerAnswers() async throws {
        let fake = try await FakePrinter(status: nil)
        defer { fake.stop() }
        let job = job(storeBands: false)
        #expect(try await NetPrinter.sendJob(host: "127.0.0.1", port: fake.port, job: job, xon: false) == .none)
        #expect(await fake.received(1).first == NetPrinter.status + NetPrinter.maker + job)
    }

    /// A standard printer's raw port: takes the connection, answers nothing.
    func standardPrinter() async throws -> FakePrinter {
        try await FakePrinter(status: nil, maker: "", model: "")
    }

    @Test func aPrinterThatAnswersNothingGetsNoJob() async throws {
        let fake = try await standardPrinter()
        defer { fake.stop() }
        await #expect(throws: PrinterError.notReceiptPrinter) {
            try await NetPrinter.sendJob(host: "127.0.0.1", port: fake.port, job: job(storeBands: false), xon: false)
        }
        #expect(await fake.received(1).first == NetPrinter.status + NetPrinter.maker)
    }

    @Test func theSearchSkipsAPrinterThatAnswersNothing() async throws {
        let silent = try await standardPrinter()
        defer { silent.stop() }
        #expect(try await NetPrinter.search(["127.0.0.1"], port: silent.port) { _ in }.isEmpty)
        let real = try await FakePrinter()
        defer { real.stop() }
        #expect(try await NetPrinter.search(["127.0.0.1"], port: real.port) { _ in }.map(\.profile) == [.nt861])
    }

    @Test func anAnswerToAnyQuestionIsAReceiptPrinter() {
        #expect(!NetPrinter.Probe(host: "h", port: 9100, status: .none).answers)
        #expect(NetPrinter.Probe(host: "h", port: 9100, status: .online).answers)
        #expect(NetPrinter.Probe(host: "h", port: 9100, status: .offline).answers)
        #expect(NetPrinter.Probe(host: "h", port: 9100, status: .none, maker: "ZYWELL").answers)
        #expect(NetPrinter.Probe(host: "h", port: 9100, status: .none, model: "P80-Serials").answers)
    }

    @MainActor
    @Test func anAddressThatAnswersNothingIsNotAdded() async throws {
        let fake = try await standardPrinter()
        defer { fake.stop() }
        let defaults = try #require(UserDefaults(suiteName: "net-\(UUID().uuidString)"))
        let service = PrinterService(defaults: defaults)
        await #expect(throws: PrinterError.notReceiptPrinter) {
            try await service.probe("127.0.0.1:\(fake.port)")
        }
        #expect(service.printers.isEmpty)
    }

    @Test func eachJobHasItsOwnConnection() async throws {
        let fake = try await FakePrinter()
        defer { fake.stop() }
        let a = job(storeBands: true), b = job(storeBands: false)
        _ = try await NetPrinter.sendJob(host: "127.0.0.1", port: fake.port, job: a, xon: false)
        _ = try await NetPrinter.sendJob(host: "127.0.0.1", port: fake.port, job: b, xon: false)
        let got = await fake.received(2)
        #expect(got.count == 2)
        #expect(Set(got) == Set([NetPrinter.status + a, NetPrinter.status + b]))
    }

    @Test func noPrinterThrows() async throws {
        let fake = try await FakePrinter()
        let port = fake.port
        fake.stop()
        try await Task.sleep(for: .milliseconds(100))
        await #expect(throws: PrinterError.self) {
            try await NetPrinter.sendJob(host: "127.0.0.1", port: port, job: [0x1B, 0x40], xon: false, connectTimeout: 1)
        }
    }

    @Test func theProbeNamesTheNt861() async throws {
        let fake = try await FakePrinter()
        defer { fake.stop() }
        let p = try await NetPrinter.probe(host: "127.0.0.1", port: fake.port)
        #expect(p.status == .online)
        #expect(p.maker == "ZYWELL")
        #expect(p.model == "P80-Serials")
        #expect(p.profile == .nt861)
        #expect(p.address == "127.0.0.1:\(fake.port)")
        #expect(await fake.received(1).first == NetPrinter.status + NetPrinter.maker + NetPrinter.model)
        let other = try await FakePrinter(maker: "EPSON", model: "TM-T88V")
        defer { other.stop() }
        #expect(try await NetPrinter.probe(host: "127.0.0.1", port: other.port).profile == .escpos80)
    }

    @Test func theProbeNamesTheTmM30iii() async throws {
        let fake = try await FakePrinter(maker: "_EPSON\0", model: "_TM-m30III\0")
        defer { fake.stop() }
        let p = try await NetPrinter.probe(host: "127.0.0.1", port: fake.port)
        #expect(p.maker == "EPSON")
        #expect(p.model == "TM-m30III")
        #expect(p.profile == .tmm30iii)
        #expect(NetPrinter.name(for: p.profile) == "TM-M30III")
    }

    // Parsing.

    @Test func statusParses() {
        #expect(NetPrinter.parseStatus([0x16]) == .online)
        #expect(NetPrinter.parseStatus([0x12]) == .online)
        #expect(NetPrinter.parseStatus([0x1E]) == .offline)
        #expect(NetPrinter.parseStatus([0x1A]) == .offline)
        #expect(NetPrinter.parseStatus([]) == .none)
        #expect(NetPrinter.parseStatus([0x00, 0xFF]) == .none)
    }

    @Test func identityParses() {
        #expect(NetPrinter.parseIdentity(Array("_ZYWELL\0".utf8)) == "ZYWELL")
        #expect(NetPrinter.parseIdentity(Array("P80-Serials".utf8)) == "P80-Serials")
        #expect(NetPrinter.parseIdentity(Array(" P80-Serials\r\n".utf8)) == "P80-Serials")
        #expect(NetPrinter.parseIdentity([]) == nil)
        #expect(NetPrinter.parseIdentity(Array("_\0".utf8)) == nil)
        #expect(NetPrinter.profile(maker: "ZYWELL", model: nil) == .nt861)
        #expect(NetPrinter.profile(maker: nil, model: "P80-Serials") == .nt861)
        #expect(NetPrinter.profile(maker: nil, model: nil) == .escpos80)
        #expect(NetPrinter.profile(maker: "EPSON", model: "TM-T20") == .escpos80)
        #expect(NetPrinter.profile(maker: "EPSON", model: "TM-m30III") == .tmm30iii)
        #expect(NetPrinter.profile(maker: "EPSON", model: "TM-m30III-H") == .tmm30iii)
        #expect(NetPrinter.profile(maker: "ZYWELL", model: "P80-Serials") == .nt861)
        #expect(CatProtocol.Profile.escpos80.dots == 576)
        #expect(CatProtocol.Profile.nt861.rotatesByDefault)
        #expect(!CatProtocol.Profile.escpos80.rotatesByDefault)
    }

    @Test func theSubnetIsEveryOtherHostOfTheSlash24() {
        let hosts = NetPrinter.subnetHosts("10.0.5.20")
        #expect(hosts.count == 253)
        #expect(hosts.first == "10.0.5.1")
        #expect(hosts.last == "10.0.5.254")
        #expect(!hosts.contains("10.0.5.20"))
        #expect(hosts.contains("10.0.5.35"))
        #expect(NetPrinter.subnetHosts("192.168.1.0").count == 254)
        #expect(NetPrinter.subnetHosts("fe80::1").isEmpty)
        #expect(NetPrinter.subnetHosts("10.0.5").isEmpty)
        #expect(NetPrinter.subnetHosts("10.0.5.300").isEmpty)
        #expect(NetPrinter.sortKey("10.0.5.9") < NetPrinter.sortKey("10.0.5.35"))
    }

    @Test func addressesParse() {
        func pair(_ s: String) -> String? { NetPrinter.parseAddress(s).map { "\($0.host)|\($0.port)" } }
        #expect(pair("10.0.5.35") == "10.0.5.35|9100")
        #expect(pair(" 10.0.5.35:9101 ") == "10.0.5.35|9101")
        #expect(pair("printer.local") == "printer.local|9100")
        #expect(pair("fe80::1") == "fe80::1|9100")
        #expect(pair("[fe80::1]:9200") == "fe80::1|9200")
        #expect(pair("") == nil)
        #expect(pair("10.0.5.35:0") == nil)
        #expect(pair("10.0.5.35:70000") == nil)
        #expect(pair("10.0.5.35:abc") == nil)
        #expect(pair(":9100") == nil)
        #expect(pair("http://10.0.5.35") == nil)
        #expect(NetPrinter.formatAddress(host: "10.0.5.35", port: 9100) == "10.0.5.35:9100")
        #expect(NetPrinter.formatAddress(host: "fe80::1", port: 9100) == "[fe80::1]:9100")
    }

    // Persistence.

    @Test func networkPrintersKeepInTheBook() throws {
        let net = PrinterChoice(id: UUID(), name: "NT-861", profile: .nt861, dialect: .escpos, transport: .network, address: "10.0.5.35:9100")
        let ble = PrinterChoice(id: UUID(), name: "M02 Pro", dialect: .escpos)
        let list = [ble, net]
        let back = PrinterBook.decode(try #require(PrinterBook.encode(list)))
        #expect(back == list)
        #expect(back[1].transport == .network)
        #expect(back[1].address == "10.0.5.35:9100")
        #expect(net.rotate)
        #expect(net.storeBands)
        // A list saved before network printers decodes as Bluetooth.
        let id = UUID()
        let old = Data(#"[{"id":"\#(id.uuidString)","name":"M02 Pro","profile":"m02pro","dialect":"escpos","enabled":true,"storeBands":false,"rotate":true}]"#.utf8)
        let decoded = PrinterBook.decode(old)
        #expect(decoded.count == 1)
        #expect(decoded.first?.transport == .ble)
        #expect(decoded.first?.address == nil)
        #expect(decoded.first?.rotate == true)
    }

    @MainActor
    @Test func theServiceAddsAndMovesANetworkPrinter() throws {
        let defaults = try #require(UserDefaults(suiteName: "net-\(UUID().uuidString)"))
        let service = PrinterService(defaults: defaults)
        let probe = NetPrinter.Probe(host: "10.0.5.35", port: 9100, status: .online, maker: "ZYWELL", model: "P80-Serials")
        let id = service.addNetwork(probe)
        #expect(service.addNetwork(probe) == id)
        #expect(service.printers.count == 1)
        let p = try #require(service.printer(id))
        #expect(p.name == "NT-861")
        #expect(p.profile == .nt861)
        #expect(p.isNetwork)
        #expect(p.rotate)
        #expect(service.setAddress(id, "10.0.5.36"))
        #expect(service.printer(id)?.address == "10.0.5.36:9100")
        #expect(!service.setAddress(id, "not an address/"))
        // Read back from the same defaults.
        let again = PrinterService(defaults: defaults)
        #expect(again.printer(id)?.address == "10.0.5.36:9100")
        #expect(again.printer(id)?.transport == .network)
    }

    @MainActor
    @Test func theServiceAddsATmM30iii() throws {
        let defaults = try #require(UserDefaults(suiteName: "net-\(UUID().uuidString)"))
        let service = PrinterService(defaults: defaults)
        let probe = NetPrinter.Probe(host: "10.0.5.41", port: 9100, status: .online, maker: "EPSON", model: "TM-m30III")
        let p = try #require(service.printer(service.addNetwork(probe)))
        #expect(p.name == "TM-M30III")
        #expect(p.profile == .tmm30iii)
        #expect(p.cut)
        #expect(!p.storeBands)
        #expect(p.rotate)
    }
}
