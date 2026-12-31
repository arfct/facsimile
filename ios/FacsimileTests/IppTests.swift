import Foundation
import Network
import Testing
@testable import Facsimile

/// The IPP question on 631 before anything goes to 9100 (#140). Fixtures
/// captured from an HP Color LaserJet M553 (10.0.1.120) on 2026-12-20.
enum IppFixtures {
    /// The M553's whole HTTP reply to `hpRequest`: chunked, successful-ok.
    static let hpResponse: [UInt8] = Array(Data(base64Encoded: "SFRUUC8xLjEgMjAwIE9LDQpTZXJ2ZXI6IFZpcmF0YS1FbVdlYi9SNl8yXzENClgtRnJhbWUtT3B0aW9uczogU0FNRU9SSUdJTg0KQ29ubmVjdGlvbjogY2xvc2UNClRyYW5zZmVyLUVuY29kaW5nOiBjaHVua2VkDQpDb250ZW50LVR5cGU6IGFwcGxpY2F0aW9uL2lwcA0KQ2FjaGUtQ29udHJvbDogbWF4LWFnZT0zNjAwLCBwdWJsaWMNCg0KMDAwMDAxN2MNCgEBAAAAAAABAUcAEmF0dHJpYnV0ZXMtY2hhcnNldAAFdXRmLThIABthdHRyaWJ1dGVzLW5hdHVyYWwtbGFuZ3VhZ2UAAmVuBEkAGWRvY3VtZW50LWZvcm1hdC1zdXBwb3J0ZWQACnRleHQvcGxhaW5JAAAAGGFwcGxpY2F0aW9uL29jdGV0LXN0cmVhbUkAAAAKaW1hZ2UvanBlZ0kAAAAWYXBwbGljYXRpb24vdm5kLmhwLVBDTEkAAAAYYXBwbGljYXRpb24vdm5kLmhwLVBDTFhMSQAAABZhcHBsaWNhdGlvbi9wb3N0c2NyaXB0SQAAAA9hcHBsaWNhdGlvbi9wZGZJAAAACWltYWdlL3VyZkkAAAAQaW1hZ2UvcHdnLXJhc3RlckkAAAAKaW1hZ2UvdGlmZkkAAAAQYXBwbGljYXRpb24vUENMbUEAFnByaW50ZXItbWFrZS1hbmQtbW9kZWwAFkhQIENvbG9yIExhc2VySmV0IE01NTMDDQowDQoNCg==")!)

    /// The request body the M553 answered, for `10.0.1.120`.
    static let hpRequest: [UInt8] = Array(Data(base64Encoded: "AQEACwAAAAEBRwASYXR0cmlidXRlcy1jaGFyc2V0AAV1dGYtOEgAG2F0dHJpYnV0ZXMtbmF0dXJhbC1sYW5ndWFnZQACZW5FAAtwcmludGVyLXVyaQAaaXBwOi8vMTAuMC4xLjEyMC9pcHAvcHJpbnREABRyZXF1ZXN0ZWQtYXR0cmlidXRlcwAWcHJpbnRlci1tYWtlLWFuZC1tb2RlbEQAAAAZZG9jdW1lbnQtZm9ybWF0LXN1cHBvcnRlZAM=")!)

    /// An IPP reply with `status`, `make` and `formats`, as HTTP with a
    /// Content-Length.
    static func reply(status: UInt16, make: String? = nil, formats: [String] = []) -> [UInt8] {
        var b: [UInt8] = []
        func u16(_ n: Int) { b += [UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)] }
        func attr(_ tag: UInt8, _ name: String, _ value: String) {
            b.append(tag); u16(name.utf8.count); b += Array(name.utf8); u16(value.utf8.count); b += Array(value.utf8)
        }
        u16(0x0101); u16(Int(status)); u16(0); u16(1)
        b.append(0x01)
        attr(0x47, "attributes-charset", "utf-8")
        attr(0x48, "attributes-natural-language", "en")
        if make != nil || !formats.isEmpty { b.append(0x04) }
        for (i, f) in formats.enumerated() { attr(0x49, i == 0 ? "document-format-supported" : "", f) }
        if let make { attr(0x41, "printer-make-and-model", make) }
        b.append(0x03)
        return Array("HTTP/1.1 200 OK\r\nContent-Type: application/ipp\r\nContent-Length: \(b.count)\r\n\r\n".utf8) + b
    }

    /// The TM-m30III's answer to every IPP version: server-error-version-not-supported.
    static let epsonResponse = reply(status: 0x0503)
}

/// A stand-in IPP server on 127.0.0.1: reads each request, answers
/// `response`, closes.
final class FakeIpp: @unchecked Sendable {
    let listener: NWListener
    let queue = DispatchQueue(label: "fake-ipp")
    let response: [UInt8]
    private let lock = NSLock()
    private var got: [[UInt8]] = []
    /// Answers waiting for `release`; nil when each goes at once.
    private var held: [@Sendable () -> Void]?
    var port: UInt16 { listener.port?.rawValue ?? 0 }
    var requests: [[UInt8]] { lock.lock(); defer { lock.unlock() }; return got }

    init(_ response: [UInt8]) async throws {
        self.response = response
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] c in self?.serve(c) }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let once = NetPrinterTests.OnceFlag()
            listener.stateUpdateHandler = { state in
                if case .ready = state, once.first() { cont.resume() }
            }
            listener.start(queue: queue)
        }
    }

    private func serve(_ c: NWConnection) {
        final class Box: @unchecked Sendable { var got: [UInt8] = [] }
        let box = Box()
        func whole() -> Bool {
            let text = String(decoding: box.got, as: UTF8.self)
            guard let end = text.range(of: "\r\n\r\n") else { return false }
            // A GET has no body and no length.
            let n = text.range(of: "Content-Length: ").flatMap { Int(text[$0.upperBound...].prefix { $0.isNumber }) } ?? 0
            return box.got.count >= text.utf8.distance(from: text.startIndex, to: end.upperBound) + n
        }
        func next() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
                guard let self else { return }
                if let data { box.got += data }
                if whole() || complete || error != nil {
                    let answer: @Sendable () -> Void = {
                        c.send(content: Data(self.response), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                            self.queue.asyncAfter(deadline: .now() + 0.1) { c.cancel() }
                        })
                    }
                    self.lock.lock()
                    self.got.append(box.got)
                    let waits = self.held != nil
                    self.held?.append(answer)
                    self.lock.unlock()
                    if !waits { answer() }
                } else {
                    next()
                }
            }
        }
        c.start(queue: queue)
        next()
    }

    /// Requests from now on wait for `release` for their answers.
    func hold() { lock.lock(); held = []; lock.unlock() }

    func release() {
        lock.lock()
        let answers = held ?? []
        held = nil
        lock.unlock()
        for answer in answers { answer() }
    }

    func stop() { listener.cancel() }
}

/// What the IPP reply says: no network.
struct IppParsingTests {
    @Test func theRequestIsTheOneTheM553Answered() {
        #expect(Ipp.request(host: "10.0.1.120") == IppFixtures.hpRequest)
        let http = String(decoding: Ipp.httpRequest(host: "10.0.1.120"), as: UTF8.self)
        #expect(http.hasPrefix("POST /ipp/print HTTP/1.1\r\nHost: 10.0.1.120\r\nContent-Type: application/ipp\r\n"))
        #expect(String(decoding: Ipp.request(host: "127.0.0.1", port: 6310), as: UTF8.self).contains("ipp://127.0.0.1:6310/ipp/print"))
        #expect(String(decoding: Ipp.request(host: "fe80::1"), as: UTF8.self).contains("ipp://[fe80::1]/ipp/print"))
    }

    @Test func theM553IsAStandardPrinter() throws {
        let reply = try #require(Ipp.parseHttp(IppFixtures.hpResponse, closed: false))
        #expect(reply.code == 200)
        let a = try #require(Ipp.parse(reply.body))
        #expect(a.status == 0)
        #expect(a.makeAndModel == "HP Color LaserJet M553")
        #expect(a.formats == ["text/plain", "application/octet-stream", "image/jpeg", "application/vnd.hp-PCL", "application/vnd.hp-PCLXL",
                              "application/postscript", "application/pdf", "image/urf", "image/pwg-raster", "image/tiff", "application/PCLm"])
        #expect(Ipp.isStandardPrinter(a))
        // Cut short: not yet a reply.
        #expect(Ipp.parseHttp(Array(IppFixtures.hpResponse.dropLast(7)), closed: false) == nil)
    }

    @Test func whatIsAStandardPrinter() throws {
        #expect(Ipp.isStandardPrinter(.init(status: 0, makeAndModel: "Brother HL-L2350DW", formats: ["image/urf"])))
        #expect(Ipp.isStandardPrinter(.init(status: 1, makeAndModel: nil, formats: ["APPLICATION/PDF"])))
        // An error, or only formats a receipt printer may also list.
        #expect(!Ipp.isStandardPrinter(.init(status: 0x0503, makeAndModel: "HP LaserJet", formats: ["application/pdf"])))
        #expect(!Ipp.isStandardPrinter(.init(status: 0, makeAndModel: "Star TSP143IV", formats: ["text/plain", "application/octet-stream", "image/jpeg"])))
        // An Epson TM- is a receipt printer.
        #expect(!Ipp.isStandardPrinter(.init(status: 0, makeAndModel: "EPSON TM-m30III", formats: ["application/pdf", "image/urf"])))
        #expect(Ipp.isStandardPrinter(.init(status: 0, makeAndModel: "EPSON ET-2850 Series", formats: ["image/pwg-raster"])))
        // Epson's answer parses to an error.
        let reply = try #require(Ipp.parseHttp(IppFixtures.epsonResponse, closed: false))
        #expect(Ipp.parse(reply.body)?.status == 0x0503)
        #expect(Ipp.parse([1, 1, 0]) == nil)
        #expect(Ipp.parseHttp(Array("garbage\r\n\r\n".utf8), closed: true) == nil)
    }
}

/// On the wire, in the serialized network suite: the verdicts are kept for
/// the app's run, so each test forgets them first.
extension NetPrinterTests {
    /// A port nothing listens on.
    func closedPort() async throws -> UInt16 {
        let fake = try await FakePrinter()
        let port = fake.port
        fake.stop()
        try await Task.sleep(for: .milliseconds(100))
        return port
    }

    @Test func theM553AnswersOverTheWire() async throws {
        Ipp.forget()
        let hp = try await FakeIpp(IppFixtures.hpResponse)
        defer { hp.stop() }
        #expect(await Ipp.standardPrinter(host: "127.0.0.1", port: hp.port) == "HP Color LaserJet M553")
        #expect(hp.requests.count == 1)
        #expect(String(decoding: hp.requests.first ?? [], as: UTF8.self).hasPrefix("POST /ipp/print HTTP/1.1\r\n"))
        // Remembered: no second question.
        #expect(await Ipp.standardPrinter(host: "127.0.0.1", port: hp.port) == "HP Color LaserJet M553")
        #expect(hp.requests.count == 1)
        let epson = try await FakeIpp(IppFixtures.epsonResponse)
        defer { epson.stop() }
        #expect(await Ipp.standardPrinter(host: "127.0.0.1", port: epson.port) == nil)
        let notFound = try await FakeIpp(Array("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n".utf8))
        defer { notFound.stop() }
        #expect(await Ipp.standardPrinter(host: "127.0.0.1", port: notFound.port) == nil)
        #expect(await Ipp.standardPrinter(host: "127.0.0.1", port: try await closedPort()) == nil)
    }

    @Test func aStandardPrinterGetsNothingOn9100() async throws {
        Ipp.forget()
        let hp = try await FakeIpp(IppFixtures.hpResponse)
        defer { hp.stop() }
        // A raw port that would take the job, as an HP's 9100 does.
        let raw = try await standardPrinter()
        defer { raw.stop() }
        let p = try await NetPrinter.probe(host: "127.0.0.1", port: raw.port, ippPort: hp.port)
        #expect(p.standard == "HP Color LaserJet M553")
        #expect(!p.answers)
        #expect(try await NetPrinter.search(["127.0.0.1"], port: raw.port, ippPort: hp.port) { _ in }.isEmpty)
        await #expect(throws: PrinterError.notReceiptPrinter) {
            try await NetPrinter.sendJob(host: "127.0.0.1", port: raw.port, job: [0x1B, 0x40], xon: false, ippPort: hp.port)
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(raw.accepted == 0)
    }

    @MainActor
    @Test func aStandardPrinterIsNotAdded() async throws {
        Ipp.forget()
        let hp = try await FakeIpp(IppFixtures.hpResponse)
        defer { hp.stop() }
        let raw = try await standardPrinter()
        defer { raw.stop() }
        let defaults = try #require(UserDefaults(suiteName: "net-\(UUID().uuidString)"))
        let service = PrinterService(defaults: defaults)
        await #expect(throws: PrinterError.standardPrinter("HP Color LaserJet M553")) {
            try await service.probe("127.0.0.1:\(raw.port)", ippPort: hp.port)
        }
        #expect(service.printers.isEmpty)
        #expect(raw.accepted == 0)
        #expect(PrinterError.standardPrinter("HP Color LaserJet M553").localizedDescription
            == "THIS IS A STANDARD PRINTER (HP COLOR LASERJET M553). FACSIMILE PRINTS ON RECEIPT PRINTERS ONLY.")
        #expect(PrintOnce.reason(PrinterError.standardPrinter("x")) == "NOT A RECEIPT PRINTER")
    }

    @Test func aReceiptPrinterThatAnswersIppWithAnErrorStillPrints() async throws {
        Ipp.forget()
        let ipp = try await FakeIpp(IppFixtures.epsonResponse)
        defer { ipp.stop() }
        let fake = try await FakePrinter(maker: "_EPSON\0", model: "_TM-m30III\0")
        defer { fake.stop() }
        let p = try await NetPrinter.probe(host: "127.0.0.1", port: fake.port, ippPort: ipp.port)
        #expect(p.standard == nil)
        #expect(p.profile == .tmm30iii)
        #expect(try await NetPrinter.search(["127.0.0.1"], port: fake.port, ippPort: ipp.port) { _ in }.map(\.profile) == [.tmm30iii])
        let job = job(storeBands: false)
        #expect(try await NetPrinter.sendJob(host: "127.0.0.1", port: fake.port, job: job, xon: false, ippPort: ipp.port) == .online)
        #expect(await fake.received(3).contains(NetPrinter.status + job))
        #expect(!ipp.requests.isEmpty)
    }

    @Test func aReceiptPrinterWithNoIppStillPrints() async throws {
        Ipp.forget()
        let closed = try await closedPort()
        let fake = try await FakePrinter()
        defer { fake.stop() }
        #expect(try await NetPrinter.probe(host: "127.0.0.1", port: fake.port, ippPort: closed).profile == .nt861)
        #expect(try await NetPrinter.search(["127.0.0.1"], port: fake.port, ippPort: closed) { _ in }.count == 1)
        let job = job(storeBands: true)
        #expect(try await NetPrinter.sendJob(host: "127.0.0.1", port: fake.port, job: job, xon: false, ippPort: closed) == .online)
        #expect(await fake.received(3).contains(NetPrinter.status + job))
    }

    @Test func anEpsonTmThatSaysItPrintsPdfIsStillAReceiptPrinter() async throws {
        Ipp.forget()
        let ipp = try await FakeIpp(IppFixtures.reply(status: 0, make: "EPSON TM-m30III", formats: ["application/pdf", "image/urf"]))
        defer { ipp.stop() }
        let fake = try await FakePrinter(maker: "_EPSON\0", model: "_TM-m30III\0")
        defer { fake.stop() }
        #expect(try await NetPrinter.probe(host: "127.0.0.1", port: fake.port, ippPort: ipp.port).answers)
    }
}
