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
        #expect(Self.fixtures.map(\.name) == ["blank", "black", "stripes", "checker", "edges", "noise", "long"])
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
    func escPosJobMatchesReference(_ fixture: Fixture) throws {
        let rows = try Self.bytes("\(fixture.name).rows")
        let expected = try Self.bytes("\(fixture.name).escpos")
        #expect(try EscPos.buildJob(rows: rows, height: fixture.height, darkness: .normal, feed: 4) == expected)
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
