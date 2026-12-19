import CoreBluetooth
import CoreGraphics
import Foundation
import Testing
@testable import Facsimile

/// The encoders against CTP500-Print-Server's own output, written by
/// tools/printer-fixtures.py into tools/printer-fixtures/.
struct PrinterFixtureTests {
    struct Fixture: Decodable, CustomTestStringConvertible, Sendable {
        var name: String
        var height: Int
        var testDescription: String { name }
    }

    private final class Token {}

    static let folder: URL = {
        guard let url = Bundle(for: Token.self).url(forResource: "printer-fixtures", withExtension: nil) else {
            fatalError("printer-fixtures is not in the test bundle")
        }
        return url
    }()

    static let fixtures: [Fixture] = {
        let data = try! Data(contentsOf: folder.appendingPathComponent("fixtures.json"))
        return try! JSONDecoder().decode([Fixture].self, from: data)
    }()

    static func bytes(_ file: String) throws -> [UInt8] {
        [UInt8](try Data(contentsOf: folder.appendingPathComponent(file)))
    }

    @Test func allFixturesArePresent() {
        #expect(Self.fixtures.map(\.name) == ["blank", "black", "stripes", "checker", "edges", "rle48", "noise", "long"])
    }

    @Test(arguments: fixtures)
    func catJobMatchesReference(_ fixture: Fixture) throws {
        let rows = try Self.bytes("\(fixture.name).rows")
        let expected = try Self.bytes("\(fixture.name).cat")
        let job = try CatProtocol.buildJob(rows: rows, height: fixture.height, darkness: .normal, feedDots: 96)
        #expect(job.count == expected.count)
        #expect(job == expected, "first difference at \(job.indices.first { job[$0] != expected[$0] } ?? -1)")
        #expect(PrintRows(rows: rows, height: fixture.height).catJob() == expected)
    }

    @Test(arguments: fixtures)
    func p1JobMatchesReference(_ fixture: Fixture) throws {
        let rows = try Self.bytes("\(fixture.name).rows")
        let expected = try Self.bytes("\(fixture.name).p1")
        let job = try CatProtocol.buildP1Job(rows: rows, height: fixture.height, feedDots: 96)
        #expect(job.count == expected.count)
        #expect(job == expected, "first difference at \(job.indices.first { job[$0] != expected[$0] } ?? -1)")
        #expect(PrintRows(rows: rows, height: fixture.height).job(for: .p1) == expected)
    }

    /// The row whose run-length coding is exactly 48 bytes: BF on the
    /// CTP500, A2 on the P1.
    @Test func rle48IsBFOnCTP500AndA2OnP1() throws {
        let cat = CatProtocol.parsePackets(try Self.bytes("rle48.cat")).filter { $0.cmd == 0xA2 || $0.cmd == 0xBF }
        let p1 = CatProtocol.parsePackets(try Self.bytes("rle48.p1")).filter { $0.cmd == 0xA2 || $0.cmd == 0xBF }
        #expect(cat.first?.cmd == 0xBF)
        #expect(cat.first?.payload.count == 48)
        #expect(p1.map(\.cmd) == [0xA2])
    }

    /// The P1 job's order: A8, AF 5000, BE 00, BD 0A, the rows, A1 96, A8, A3.
    @Test(arguments: fixtures)
    func p1JobsParseBack(_ fixture: Fixture) throws {
        let job = try Self.bytes("\(fixture.name).p1")
        let (packets, consumed) = CatProtocol.parse(job)
        #expect(consumed == job.count)
        typealias P = CatProtocol.Packet
        #expect(Array(packets.prefix(4)) == [P(cmd: 0xA8, payload: [0]), P(cmd: 0xAF, payload: [0x88, 0x13]),
                                             P(cmd: 0xBE, payload: [0]), P(cmd: 0xBD, payload: [0x0A])])
        #expect(Array(packets.suffix(3)) == [P(cmd: 0xA1, payload: [96, 0]), P(cmd: 0xA8, payload: [0]),
                                             P(cmd: 0xA3, payload: [0])])
        #expect(packets.dropFirst(4).dropLast(3).allSatisfy { $0.cmd == 0xA2 || $0.cmd == 0xBF })
        #expect(packets.count == fixture.height + 7)
    }

    @Test(arguments: fixtures)
    func escPosJobMatchesReference(_ fixture: Fixture) throws {
        let rows = try Self.bytes("\(fixture.name).rows")
        let expected = try Self.bytes("\(fixture.name).escpos")
        #expect(try EscPos.buildJob(rows: rows, height: fixture.height, darkness: .normal, feed: 4) == expected)
    }

    /// What the app sends an ESC/POS printer is the reference's job.
    @Test(arguments: fixtures)
    func escPosJobFromRows(_ fixture: Fixture) throws {
        let rows = PrintRows(rows: try Self.bytes("\(fixture.name).rows"), height: fixture.height)
        #expect(rows.escPosJob() == (try Self.bytes("\(fixture.name).escpos")))
    }

    @Test func stateRequestMatchesReference() throws {
        #expect(CatProtocol.stateRequest() == (try Self.bytes("state-request.cat")))
    }

    /// Every packet of every job parses back, and nothing is left over.
    @Test(arguments: fixtures)
    func jobsParseBack(_ fixture: Fixture) throws {
        let job = try Self.bytes("\(fixture.name).cat")
        let (packets, consumed) = CatProtocol.parse(job)
        #expect(consumed == job.count)
        #expect(packets.first == CatProtocol.Packet(cmd: 0xA4, payload: [0x33]))
        #expect(packets.last == CatProtocol.Packet(cmd: 0xA3, payload: [0x00]))
        let rowPackets = packets.filter { $0.cmd == 0xA2 || $0.cmd == 0xBF }
        #expect(rowPackets.count == fixture.height + 96)
        // BD speed at the start, after every 200th row, then BD 00.
        let speeds = packets.filter { $0.cmd == 0xBD }.map(\.payload)
        #expect(speeds == [[20]] + Array(repeating: [20], count: (fixture.height + 96) / 200) + [[0]])
    }

    /// The fixture rows survive a trip through a PNG like the ones the app
    /// saves (8-bit grey, only 0 and 255, 384 wide).
    @Test(arguments: fixtures)
    func savedPNGPacksToTheSameRows(_ fixture: Fixture) throws {
        let rows = try Self.bytes("\(fixture.name).rows")
        let original = PrintRows(rows: rows, height: fixture.height)
        let png = try #require(Threshold.png(original.bitmap))
        let packed = try #require(PrintRows(png: png))
        #expect(packed == original)
    }
}

struct CatProtocolTests {
    @Test func crc8IsPolynomial07() {
        #expect(CatProtocol.crc8(Array("123456789".utf8)) == 0xF4)
        #expect(CatProtocol.crc8([UInt8]()) == 0)
    }

    /// The vectors in Dan's P1 notes.
    @Test(arguments: [
        ([0x00], 0x00), ([0x01, 0x00], 0x15), ([0x30, 0x00], 0xF9), ([0x48, 0x00], 0xF3),
        ([0x60, 0x00], 0xF5), ([0x00, 0x09, 0x26], 0x4F),
        ([0xA0, 0x00, 0x03, 0x33, 0x2E, 0x30, 0x2E, 0x34, 0x39, 0x00], 0x5E),
    ] as [([UInt8], UInt8)])
    func crc8MatchesP1Notes(_ payload: [UInt8], _ crc: UInt8) {
        #expect(CatProtocol.crc8(payload) == crc)
    }

    @Test func profileFromName() {
        #expect(CatProtocol.Profile(name: "P1-85F9") == .p1)
        #expect(CatProtocol.Profile(name: "p1-85f9") == .p1)
        #expect(CatProtocol.Profile(name: "CTP500") == .ctp500)
        #expect(CatProtocol.Profile(name: "P1") == .ctp500)
        #expect(CatProtocol.Profile(name: "MXW01") == .ctp500)
        #expect(CatProtocol.Profile.p1.label == "P1")
        #expect(CatProtocol.Profile.ctp500.label == "CTP500")
    }

    @Test func choiceKeepsItsProfile() throws {
        let id = UUID()
        let p1 = PrinterChoice(id: id, name: "P1-85F9")
        #expect(p1.profile == .p1)
        let back = try JSONDecoder().decode(PrinterChoice.self, from: JSONEncoder().encode(p1))
        #expect(back == p1)
        // Remembered before profiles: taken from the name.
        let old = Data(#"{"id":"\#(id.uuidString)","name":"P1-85F9"}"#.utf8)
        #expect(try JSONDecoder().decode(PrinterChoice.self, from: old).profile == .p1)
        let ctp = Data(#"{"id":"\#(id.uuidString)","name":"CTP500"}"#.utf8)
        #expect(try JSONDecoder().decode(PrinterChoice.self, from: ctp).profile == .ctp500)
        // A stored profile wins over the name.
        let stored = Data(#"{"id":"\#(id.uuidString)","name":"PRINTER","profile":"p1"}"#.utf8)
        #expect(try JSONDecoder().decode(PrinterChoice.self, from: stored).profile == .p1)
    }

    @Test func packetFraming() {
        #expect(CatProtocol.packet(0xA3, [0x00]) == [0x51, 0x78, 0xA3, 0x00, 0x01, 0x00, 0x00, 0x00, 0xFF])
        #expect(CatProtocol.packet(0xAF, [0xB0, 0x36]).prefix(6) == [0x51, 0x78, 0xAF, 0x00, 0x02, 0x00])
    }

    @Test func rowsUseRLEOnlyWhenShorter() {
        let blank = [UInt8](repeating: 0, count: 48)[...]
        #expect(CatProtocol.rle(blank) == [127, 127, 127, 3])
        let black = [UInt8](repeating: 0xFF, count: 48)[...]
        #expect(CatProtocol.rle(black) == [0xFF, 0xFF, 0xFF, 0x83])
        let checker = [UInt8](repeating: 0x55, count: 48)[...]
        #expect(CatProtocol.rle(checker) == nil)
    }

    @Test func lsbTableReversesBits() {
        #expect(CatProtocol.lsb[0x80] == 0x01)
        #expect(CatProtocol.lsb[0x01] == 0x80)
        #expect(CatProtocol.lsb[0xF0] == 0x0F)
        #expect(CatProtocol.lsb[0b1100_1010] == 0b0101_0011)
    }

    @Test func wrongRowCountThrows() {
        #expect(throws: CatProtocol.EncodeError.wrongLength(expected: 96, got: 95)) {
            try CatProtocol.buildJob(rows: [UInt8](repeating: 0, count: 95), height: 2)
        }
    }

    @Test func parseSkipsGarbageAndBadCRC() {
        let good = CatProtocol.packet(0xA3, [0x01, 0x1B, 0x28])
        var bad = CatProtocol.packet(0xA3, [0x00])
        bad[bad.count - 2] ^= 0xFF
        let stream: [UInt8] = [0x00, 0x51, 0x12] + bad + good + [0x51]
        let (packets, consumed) = CatProtocol.parse(stream)
        #expect(packets == [CatProtocol.Packet(cmd: 0xA3, payload: [0x01, 0x1B, 0x28])])
        // The trailing 0x51 may be the start of the next packet.
        #expect(consumed == stream.count - 1)
        #expect(CatProtocol.state(in: packets) == CatProtocol.State(flags: 0x01))
        #expect(CatProtocol.state(in: packets)?.blocking == true)
    }

    @Test func parseKeepsAPacketCutInTwo() {
        let reply = CatProtocol.packet(0xA3, [0x00, 0x0C, 0x28])
        let first = Array(reply.prefix(5))
        let (none, kept) = CatProtocol.parse(first)
        #expect(none.isEmpty)
        #expect(kept == 0)
        let (packets, consumed) = CatProtocol.parse(first + reply.dropFirst(5))
        #expect(packets.count == 1)
        #expect(consumed == reply.count)
        #expect(CatProtocol.state(in: packets)?.blocking == false)
    }

    @Test func flowControl() {
        let pause = CatProtocol.packet(0xAE, [0x10])
        let resume = CatProtocol.packet(0xAE, [0x00])
        #expect(CatProtocol.flowSignal(CatProtocol.parsePackets(pause)) == true)
        #expect(CatProtocol.flowSignal(CatProtocol.parsePackets(pause + resume)) == false)
        #expect(CatProtocol.flowSignal(CatProtocol.parsePackets(resume + pause)) == true)
        #expect(CatProtocol.flowSignal(CatProtocol.parsePackets(CatProtocol.stateRequest())) == nil)
    }
}

struct PrintRowsTests {
    /// Leftmost dot in the high bit, 1 for black.
    @Test func packsMSBLeftOneIsBlack() {
        var pixels = [UInt8](repeating: 255, count: 384 * 2)
        pixels[0] = 0          // row 0, x 0
        pixels[383] = 0        // row 0, x 383
        pixels[384 + 9] = 0    // row 1, x 9
        let rows = PrintRows(bitmap: Threshold.Bitmap(width: 384, height: 2, pixels: pixels))
        #expect(rows.height == 2)
        #expect(rows.rows.count == 96)
        #expect(rows.rows[0] == 0x80)
        #expect(rows.rows[47] == 0x01)
        #expect(rows.rows[48 + 1] == 0x40)
        #expect(rows.rows.filter { $0 != 0 }.count == 3)
    }

    /// A wider image is scaled to 384 dots, keeping its shape.
    @Test func scalesToPrinterWidth() throws {
        let bitmap = Threshold.Bitmap(width: 768, height: 200, pixels: [UInt8](repeating: 0, count: 768 * 200))
        let image = try #require(Threshold.cgImage(bitmap))
        let rows = try #require(PrintRows(image: image))
        #expect(rows.height == 100)
        #expect(rows.rows.allSatisfy { $0 == 0xFF })
    }
}

@MainActor
struct PrinterLinkTests {
    private func char(_ id: String) -> CBMutableCharacteristic {
        CBMutableCharacteristic(type: CBUUID(string: id), properties: [.writeWithoutResponse, .notify],
                                value: nil, permissions: [.writeable])
    }

    @Test func namesThatLookLikePrinters() {
        for name in ["Stone Printer", "CTP500", "CorePrint 12", "Core Print", "YHK-1234", "P1-85F9", "Mini Printer-AB"] {
            #expect(PrinterService.looksLikePrinter(name), "\(name)")
        }
        for name in [nil, "", "  ", "AirPods", "Living Room TV", "P1"] {
            #expect(!PrinterService.looksLikePrinter(name), "\(name ?? "nil")")
        }
    }

    @Test func likelyPrintersListFirst() {
        func found(_ name: String, service: Bool = false) -> PrinterService.Found {
            PrinterService.Found(id: UUID(), name: name, match: PrinterMatch(name: name, advertisesService: service))
        }
        let list = [found("AirPods"), found("Mini Printer"), found("Stone Printer"), found("Apple TV"),
                    found("GB03", service: true), found("CTP500"), found("M02 Pro")]
        #expect(list.sorted(by: PrinterService.listOrder).map(\.name)
            == ["CTP500", "M02 Pro", "Stone Printer", "GB03", "Mini Printer", "AirPods", "Apple TV"])
    }

    @Test func matchesNameTheModel() {
        let cases: [(String?, Bool, PrinterMatch.Rank, String?)] = [
            ("P1-85F9", false, .model, "P1"),
            ("M02S", false, .model, "M02S"),
            ("Phomemo M02 Pro", false, .model, "M02 PRO"),
            ("T02", false, .model, "M02"),
            ("TM-m30III", false, .model, "NT-861"),
            ("CTP-500", false, .model, "CTP500"),
            ("Stone Printer", false, .model, "CTP500"),
            ("GB03", true, .service, "PRINTS AS CTP500"),
            (nil, true, .service, "PRINTS AS CTP500"),
            ("YHK-1234", false, .name, "PRINTS AS CTP500"),
            ("AirPods", false, .other, nil),
            (nil, false, .other, nil),
        ]
        for (name, service, rank, caption) in cases {
            let m = PrinterMatch(name: name, advertisesService: service)
            #expect(m.rank == rank, "\(name ?? "nil")")
            #expect(m.caption == caption, "\(name ?? "nil")")
        }
    }

    @Test func prefersCatCharacteristics() throws {
        let uart = (PrinterService.uartService, [char("49535343-8841-43F4-A8D4-ECBE34729BB3"),
                                                  char("49535343-1E4D-4BD9-BA61-23C647249616")])
        let cat = (CBUUID(string: "AE30"), [char("AE01"), char("AE02")])
        let both = try #require(PrinterService.pick(in: [uart, cat]))
        #expect(both.write.uuid == CBUUID(string: "AE01"))
        #expect(both.notify.uuid == CBUUID(string: "AE02"))
        #expect(!both.uart)
    }

    @Test func fallsBackToTheUart() throws {
        let uart = (PrinterService.uartService, [char("49535343-1E4D-4BD9-BA61-23C647249616"),
                                                  char("49535343-8841-43F4-A8D4-ECBE34729BB3")])
        let link = try #require(PrinterService.pick(in: [uart]))
        #expect(link.write.uuid == PrinterService.uartWriteID)
        #expect(link.notify.uuid == PrinterService.uartNotifyID)
        #expect(link.uart)
        // AE30 without AE02 still falls through to the UART.
        let half = (CBUUID(string: "AE30"), [char("AE01")])
        #expect(try #require(PrinterService.pick(in: [half, uart])).uart)
        #expect(PrinterService.pick(in: [half]) == nil)
        #expect(PrinterService.pick(in: [(CBUUID(string: "180A"), [char("2A29")])]) == nil)
    }

    @Test func catPairAcrossServices() throws {
        // The P1: AE02 in one service, AE01 in the other.
        let a = (CBUUID(string: "AF30"), [char("AE02")])
        let b = (CBUUID(string: "AE30"), [char("AE01")])
        let link = try #require(PrinterService.pick(in: [a, b]))
        #expect(link.write.uuid == CBUUID(string: "AE01"))
        #expect(!link.uart)
    }

    @Test func choiceRemembersItsDialect() throws {
        let id = UUID()
        let stone = PrinterChoice(id: id, name: "Stone Printer", dialect: .escpos)
        let back = try JSONDecoder().decode(PrinterChoice.self, from: JSONEncoder().encode(stone))
        #expect(back == stone)
        #expect(back.dialect == .escpos)
        #expect(back.profile == .ctp500)
        let old = Data(#"{"id":"\#(id.uuidString)","name":"CTP500","profile":"ctp500"}"#.utf8)
        #expect(try JSONDecoder().decode(PrinterChoice.self, from: old).dialect == nil)
        #expect(PrinterDialect.cat.label == "CAT")
        #expect(PrinterDialect.escpos.label == "ESC/POS")
    }
}

/// Printing in the background: what a restore takes back, what prints when
/// the printer connects, and how long a background refresh waits for it.
@MainActor
struct BackgroundPrintingTests {
    private let printer = UUID()
    private let other = UUID()

    private func fax(_ id: String) -> SavedFax {
        SavedFax(id: id, width: 384, height: 100, receivedAt: Date(), file: "\(id).png")
    }

    @Test func restoreTakesBackPrintersThatAreOnConnectedOrConnecting() {
        for state in [CBPeripheralState.connected, .connecting] {
            let plan = PrinterService.restore(printers: [printer], restored: [(printer, state)])
            #expect(plan == PrinterService.Restore(adopt: [printer], release: []))
        }
    }

    @Test func restoreLeavesADisconnectedPrinterToAFreshConnect() {
        for state in [CBPeripheralState.disconnected, .disconnecting] {
            #expect(PrinterService.restore(printers: [printer], restored: [(printer, state)]).adopt.isEmpty)
        }
    }

    @Test func restoreTakesBackEachPrinterAndLetsGoOfEverythingElse() {
        let third = UUID()
        let plan = PrinterService.restore(printers: [printer, other], restored: [(other, .connected), (printer, .connecting), (third, .connected)])
        #expect(plan.adopt == [other, printer])
        #expect(plan.release == [third])
        let none = PrinterService.restore(printers: [], restored: [(printer, .connected), (other, .disconnected)])
        #expect(none == PrinterService.Restore(adopt: [], release: [printer]))
        #expect(PrinterService.restore(printers: [printer], restored: []) == PrinterService.Restore())
    }

    @Test func connectPrintsUnprintedOldestFirstSkippingThoseOnTheirWay() {
        let roll = ["a", "b", "c", "d"].map(fax)
        let list = Machine.toPrint(faxes: roll, unprinted: ["d", "b", "c"], sending: ["c"])
        #expect(list.map(\.id) == ["b", "d"])
        #expect(Machine.toPrint(faxes: roll, unprinted: [], sending: []).isEmpty)
        // An unprinted ID with no fax on the roll is not printed.
        #expect(Machine.toPrint(faxes: roll, unprinted: ["gone"], sending: []).isEmpty)
    }

    @Test func refreshWaitsWhileAJobIsGoing() {
        for status in [PrinterService.Status.idle, .waiting, .ready, .failed("X")] {
            #expect(Machine.keepsWaiting(status: status, busy: true, unprinted: false))
        }
        #expect(Machine.keepsWaiting(status: .connecting, busy: false, unprinted: false))
        #expect(Machine.keepsWaiting(status: .printing, busy: false, unprinted: false))
    }

    @Test func refreshWaitsForAStandingConnectOnlyWithFaxesToPrint() {
        #expect(Machine.keepsWaiting(status: .waiting, busy: false, unprinted: true))
        #expect(Machine.keepsWaiting(status: .failed("X"), busy: false, unprinted: true))
        #expect(!Machine.keepsWaiting(status: .waiting, busy: false, unprinted: false))
        #expect(!Machine.keepsWaiting(status: .failed("X"), busy: false, unprinted: false))
    }

    @Test func connectPollsFirstOutOfTheForegroundLongPoll() {
        #expect(Machine.pollsBriefly(claimed: true, longPolling: false))
        #expect(!Machine.pollsBriefly(claimed: true, longPolling: true))
        #expect(!Machine.pollsBriefly(claimed: false, longPolling: false))
        #expect(Push.mostOnConnect == 3)
    }

    @Test func refreshStopsWhenReadyAndIdleOrWithoutBluetooth() {
        #expect(!Machine.keepsWaiting(status: .ready, busy: false, unprinted: true))
        #expect(!Machine.keepsWaiting(status: .idle, busy: false, unprinted: true))
    }
}

struct AcknowledgedWriteTests {
    @Test @MainActor func chunkIsWhatIOSAllowsUpTo512() {
        #expect(PrinterService.ackedChunk(max: 600) == 512)
        #expect(PrinterService.ackedChunk(max: 244) == 244)
        #expect(PrinterService.ackedChunk(max: 0) == 20)
    }
}

/// The Phomemo M02 and NETUM NT-861 jobs, byte for byte, from
/// docs/plans/2026-12-13-phomemo-netum.md.
@MainActor
struct RasterJobTests {
    /// Two 384-dot rows: the leftmost dot of the first, the rightmost of the second.
    static let corners: PrintRows = {
        var rows = [UInt8](repeating: 0, count: 96)
        rows[0] = 0x80
        rows[95] = 0x01
        return PrintRows(rows: rows, height: 2)
    }()

    @Test func m02JobIsPhomemoFramedRaster() {
        let expected: [UInt8] = [0x1B, 0x40, 0x1B, 0x61, 0x01, 0x1F, 0x11, 0x02, 0x04,
                                 0x1D, 0x76, 0x30, 0x00, 0x30, 0x00, 0x02, 0x00]
            + [0x80] + [UInt8](repeating: 0, count: 47)
            + [UInt8](repeating: 0, count: 47) + [0x01]
            + [0x1B, 0x64, 0x02, 0x1B, 0x64, 0x02, 0x1F, 0x11, 0x08, 0x1F, 0x11, 0x0E, 0x1F, 0x11, 0x07, 0x1F, 0x11, 0x09]
        #expect(Self.corners.escPosJob(for: .m02) == expected)
    }

    /// 576 dots: the fax is scaled by 1.5 to three rows of 72 bytes, then
    /// fed and cut.
    @Test func nt861JobIsScaledAndCut() {
        let top = [0xC0] + [UInt8](repeating: 0, count: 71)
        let bottom = [UInt8](repeating: 0, count: 71) + [0x01]
        let expected: [UInt8] = [0x1B, 0x40, 0x1D, 0x76, 0x30, 0x00, 0x48, 0x00, 0x03, 0x00]
            + top + top + bottom
            + [0x1B, 0x64, 0x03, 0x1D, 0x56, 0x42, 0x00]
        #expect(Self.corners.escPosJob(for: .nt861) == expected)
    }

    @Test func blocksAreAtMost255Lines() {
        let job = PrintRows(rows: [UInt8](repeating: 0, count: 48 * 256), height: 256).escPosJob(for: .m02)
        #expect(job.count == 9 + 8 + 48 * 255 + 8 + 48 + 18)
        #expect(Array(job[9..<17]) == [0x1D, 0x76, 0x30, 0x00, 0x30, 0x00, 0xFF, 0x00])
        let second = 17 + 48 * 255
        #expect(Array(job[second..<(second + 8)]) == [0x1D, 0x76, 0x30, 0x00, 0x30, 0x00, 0x01, 0x00])
    }

    @Test func scalingKeepsAspect() {
        let same = Self.corners.scaled(to: 384)
        #expect(same.rows == Self.corners.rows && same.height == 2)
        let wide = Self.corners.scaled(to: 512)
        #expect(wide.height == 3)
        #expect(wide.rows.count == 64 * 3)
        let narrow = Self.corners.scaled(to: 192)
        #expect(narrow.height == 1)
        #expect(narrow.rows == [0x80] + [UInt8](repeating: 0, count: 23))
    }

    @Test func ctp500AndP1KeepTheReferenceEscPos() {
        #expect(Self.corners.escPosJob(for: .ctp500) == Self.corners.escPosJob())
        #expect(Self.corners.escPosJob(for: .p1) == Self.corners.escPosJob())
    }

    @Test func profilesFromNames() {
        typealias P = CatProtocol.Profile
        #expect(P(name: "M02") == .m02)
        #expect(P(name: "Mr.in_M02") == .m02)
        #expect(P(name: "T02") == .m02)
        #expect(P(name: "M02S") == .m02s)
        #expect(P(name: "M02 Pro") == .m02pro)
        #expect(P(name: "NT-861") == .nt861)
        #expect(P(name: "NETUM NT-H861") == .nt861)
        #expect(P(name: "TM-m30III") == .nt861)
        #expect(P(name: "Stone Printer") == .ctp500)
        #expect([P.m02, .m02s, .m02pro, .nt861].map(\.dots) == [384, 512, 576, 576])
        #expect(P.allCases.filter(\.escPosOnly) == [.m02, .m02s, .m02pro, .nt861, .tmm30iii, .escpos80])
        #expect(PrinterService.looksLikePrinter("M02"))
        #expect(PrinterService.looksLikePrinter("TM-m30III"))
    }

    private func char(_ id: String) -> CBMutableCharacteristic {
        CBMutableCharacteristic(type: CBUUID(string: id), properties: [.write, .notify], value: nil, permissions: [.writeable])
    }

    @Test func picksEscPosServices() throws {
        let phomemo = (CBUUID(string: "FF00"), [char("FF01"), char("FF02"), char("FF03")])
        let link = try #require(PrinterService.pickEscPos(in: [phomemo]))
        #expect(link.write.uuid == CBUUID(string: "FF02"))
        #expect(link.notify?.uuid == CBUUID(string: "FF01"))
        let generic = (CBUUID(string: "18F0"), [char("2AF1")])
        let g = try #require(PrinterService.pickEscPos(in: [generic]))
        #expect(g.write.uuid == CBUUID(string: "2AF1"))
        #expect(g.notify == nil)
        #expect(PrinterService.pickEscPos(in: [(CBUUID(string: "AE30"), [char("AE01"), char("AE02")])]) == nil)
    }
}
