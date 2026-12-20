import Foundation
import Testing
@testable import Facsimile

/// The TM-m30III's name on the network, STORE THEN PRINT on by default, and
/// its whole-fax GS 8 L blocks. docs/plans/2026-12-18-epson-tm-m30iii.md.
struct EpsonStoreAndNameTests {
    typealias P = CatProtocol.Profile

    static func net(_ profile: P, name: String? = nil) -> PrinterChoice {
        PrinterChoice(id: UUID(), name: name ?? NetPrinter.name(for: profile), profile: profile, dialect: .escpos,
                      transport: .network, address: "10.0.5.185:9100")
    }

    static func decode(_ json: String) throws -> PrinterChoice {
        try #require(PrinterBook.decode(Data(json.utf8)).first)
    }

    @Test func aNetworkPrinterShowsItsModel() throws {
        // Saved as `TM-M30III`, which read as a Bluetooth name is the NETUM's.
        #expect(Self.net(.tmm30iii).displayName == "EPSON TM-M30III")
        #expect(Self.net(.nt861).displayName == "NETUM NT-861")
        #expect(Self.net(.escpos80).displayName == "ESC/POS PRINTER")
        // An entry saved before this build, read back.
        let saved = try Self.decode(#"[{"id":"\#(UUID().uuidString)","name":"TM-M30III","profile":"tmm30iii","dialect":"escpos","transport":"network","address":"10.0.5.185:9100"}]"#)
        #expect(saved.displayName == "EPSON TM-M30III")
        // Bluetooth names keep their rules.
        #expect(PrinterChoice(id: UUID(), name: "TM-m30III").displayName == "NETUM NT-861")
        #expect(PrinterChoice(id: UUID(), name: "TM-m30III_A1B2C3").displayName == "EPSON TM-M30III")
        #expect(PrinterChoice(id: UUID(), name: "TM-m30III", profile: .tmm30iii).displayName == "EPSON TM-M30III")
        #expect(PrinterChoice(id: UUID(), name: "M02 Pro").displayName == "PHOMEMO M02 PRO")
        #expect(PrinterChoice(id: UUID(), name: "Stone Printer").displayName == "Stone Printer")
    }

    @Test func storeThenPrintStartsOnForTheEpson() {
        #expect(P.tmm30iii.storesBandsByDefault)
        #expect(P.nt861.storesBandsByDefault)
        for p in [P.m02, .m02s, .m02pro, .ctp500, .p1, .escpos80] { #expect(!p.storesBandsByDefault) }
        #expect(Self.net(.tmm30iii).storeBands)
        #expect(!Self.net(.tmm30iii).storeBandsSet)
    }

    @Test func savedEpsonsTurnOn() throws {
        // Saved before `storeBandsSet` on the old default (off): on, as asked.
        let old = try Self.decode(#"[{"id":"\#(UUID().uuidString)","name":"TM-M30III","profile":"tmm30iii","transport":"network","storeBands":false}]"#)
        #expect(old.storeBands)
        #expect(!old.storeBandsSet)
        // An NT-861 saved off before then was switched off by hand: kept.
        let nt = try Self.decode(#"[{"id":"\#(UUID().uuidString)","name":"NT-861","profile":"nt861","storeBands":false}]"#)
        #expect(!nt.storeBands)
        #expect(nt.storeBandsSet)
        // Switched off by hand since: kept, and round trips.
        var off = Self.net(.tmm30iii)
        off.storeBands = false
        off.storeBandsSet = true
        #expect(PrinterBook.decode(PrinterBook.encode([off])) == [off])
        // Saved since, never set by hand: as saved.
        let unset = try Self.decode(#"[{"id":"\#(UUID().uuidString)","name":"TM-M30III","profile":"tmm30iii","transport":"network","storeBands":true,"storeBandsSet":false}]"#)
        #expect(unset.storeBands)
        #expect(!unset.storeBandsSet)
        // Adding again keeps it.
        var again = Self.net(.tmm30iii)
        again.id = off.id
        #expect(PrinterBook.add([off], again).first?.storeBandsSet == true)
    }

    @Test func aNetworkEpsonSavedAsTheNetumIsReidentified() throws {
        var old = Self.net(.nt861)
        old.rotate = false
        old.cut = false
        old.enabled = false
        let now = try #require(PrinterBook.reidentify(old, maker: "EPSON", model: "TM-m30III"))
        #expect(now.profile == .tmm30iii)
        #expect(now.name == "TM-M30III")
        #expect(now.displayName == "EPSON TM-M30III")
        #expect(!now.rotate)
        #expect(!now.cut)
        #expect(!now.enabled)
        #expect(now.id == old.id)
        #expect(now.address == old.address)
        #expect(now.storeBands)
        // STORE THEN PRINT set by hand stays.
        var set = old
        set.storeBands = false
        set.storeBandsSet = true
        #expect(PrinterBook.reidentify(set, maker: "EPSON", model: "TM-m30III")?.storeBands == false)
        // A generic entry becomes the Epson; an Epson entry that answers ZYWELL becomes the NT-861.
        #expect(PrinterBook.reidentify(Self.net(.escpos80), maker: "EPSON", model: "TM-m30III-H")?.profile == .tmm30iii)
        let nt = try #require(PrinterBook.reidentify(Self.net(.tmm30iii), maker: "ZYWELL", model: "P80-Serials"))
        #expect(nt.profile == .nt861)
        #expect(nt.name == "NT-861")
        // Nothing to change: the same model, no answer, another maker, or Bluetooth.
        #expect(PrinterBook.reidentify(Self.net(.tmm30iii), maker: "EPSON", model: "TM-m30III") == nil)
        #expect(PrinterBook.reidentify(Self.net(.nt861), maker: nil, model: nil) == nil)
        #expect(PrinterBook.reidentify(Self.net(.nt861), maker: "EPSON", model: "TM-T20") == nil)
        #expect(PrinterBook.reidentify(PrinterChoice(id: UUID(), name: "TM-m30III"), maker: "EPSON", model: "TM-m30III") == nil)
    }

    @Test func gs8lBlockBytes() {
        // 16 dots (2 bytes a row), 3 rows: p = 10 + 6.
        let rows: [UInt8] = [1, 2, 3, 4, 5, 6]
        let expected: [UInt8] = [0x1D, 0x38, 0x4C, 16, 0, 0, 0, 0x30, 0x70, 0x30, 0x01, 0x01, 0x31, 16, 0, 3, 0]
            + rows + [0x1D, 0x28, 0x4C, 0x02, 0x00, 0x30, 0x32]
        #expect(RasterJobs.storedBlocks(rows: rows, rowBytes: 2, height: 3) == expected)
        // A full block: p = 10 + 2048 × 72 = 147,466 = 0x00024010.
        let full = RasterJobs.storedBlocks(rows: [UInt8](repeating: 0, count: 72 * 2048), rowBytes: 72, height: 2048)
        #expect(Array(full.prefix(7)) == [0x1D, 0x38, 0x4C, 0x0A, 0x40, 0x02, 0x00])
        #expect(full.count == 17 + 72 * 2048 + 7)
    }

    @Test func theEpsonJobSplitsAtEpsonStoredRows() {
        #expect(RasterJobs.epsonStoredRows == 2048)
        let h = 2250
        let image = (0..<(72 * h)).map { UInt8($0 % 251) }
        let fax = PrintRows(rows: image, height: h, width: 576)
        let job = fax.escPosJob(for: .tmm30iii, storeBands: true)
        let expected = RasterJobs.receiptHeader
            + Self.block(Array(image[0..<(72 * 2048)]), 2048)
            + Self.block(Array(image[(72 * 2048)...]), h - 2048)
            + RasterJobs.receiptFooter
        #expect(job == expected)
        #expect(Self.count(job, [0x1D, 0x38, 0x4C]) == 2)
        #expect(Self.count(job, [0x1D, 0x76, 0x30]) == 0)
        // Turned 180° whole before it is split.
        let turned = fax.escPosJob(for: .tmm30iii, storeBands: true, rotate: true)
        let whole = RasterJobs.rotate180(rows: image, rowBytes: 72, height: h, dots: 576)
        #expect(turned == RasterJobs.receiptJob(rows: whole, rowBytes: 72, height: h, encoding: .storedBlocks))
        // No cut: the other footer.
        #expect(Array(fax.escPosJob(for: .tmm30iii, storeBands: true, cut: false).suffix(3)) == RasterJobs.receiptFooterNoCut)
    }

    @Test func theNetumKeepsGsLBandsAndTheRestGsV0() {
        let h = 2250
        let fax = PrintRows(rows: [UInt8](repeating: 0, count: 72 * h), height: h, width: 576)
        let nt = fax.escPosJob(for: .nt861, storeBands: true)
        #expect(Self.count(nt, [0x1D, 0x38, 0x4C]) == 0)
        // 904 + 904 + 442 rows: three GS ( L fn 112 and three fn 50.
        #expect(Self.count(nt, [0x1D, 0x28, 0x4C]) == 6)
        #expect(Self.count(nt, RasterJobs.printStored) == 3)
        #expect(RasterJobs.bandRows(rowBytes: 72) == 904)
        for p in [P.m02, .m02s, .m02pro, .escpos80] {
            let rows = PrintRows(rows: [UInt8](repeating: 0, count: (p.dots / 8) * 300), height: 300, width: p.dots)
            let job = rows.escPosJob(for: p, storeBands: true)
            #expect(Self.count(job, [0x1D, 0x38, 0x4C]) == 0)
            #expect(Self.count(job, [0x1D, 0x28, 0x4C]) == 0)
            #expect(Self.count(job, [0x1D, 0x76, 0x30]) == 2)
        }
        for p in [P.ctp500, .p1] { #expect(RasterJobs.encoding(for: p, storeBands: true) == .legacy) }
    }

    /// GS 8 L of 2048 rows printed garbage on the NT-861 (2026-12-20): it
    /// and the generic profile never get it.
    @Test func theNetumAndGenericNeverGetGs8L() {
        for h in [1, 128, 904, 2048, 2250, 4100] {
            let fax = PrintRows(rows: [UInt8](repeating: 0x38, count: 72 * h), height: h, width: 576)
            for p in [P.nt861, .escpos80] {
                for store in [true, false] { for rotate in [true, false] { for cut in [true, false] {
                    let job = fax.escPosJob(for: p, storeBands: store, rotate: rotate, cut: cut)
                    #expect(Self.count(job, [0x1D, 0x38, 0x4C]) == 0, "\(p) \(h)")
                } } }
            }
        }
        #expect(RasterJobs.encoding(for: .nt861, storeBands: true) == .storedBands)
        #expect(RasterJobs.encoding(for: .escpos80, storeBands: true) == .legacy)
    }

    static func block(_ data: [UInt8], _ lines: Int) -> [UInt8] {
        let p = UInt32(10 + data.count)
        return [0x1D, 0x38, 0x4C, UInt8(p & 0xFF), UInt8((p >> 8) & 0xFF), UInt8((p >> 16) & 0xFF), UInt8(p >> 24),
                0x30, 0x70, 0x30, 0x01, 0x01, 0x31, 0x40, 0x02, UInt8(lines & 0xFF), UInt8(lines >> 8)]
            + data + RasterJobs.printStored
    }

    static func count(_ a: [UInt8], _ s: [UInt8]) -> Int {
        guard a.count >= s.count else { return 0 }
        var n = 0
        var i = 0
        while i <= a.count - s.count {
            if a[i] == s[0] && Array(a[i..<(i + s.count)]) == s { n += 1 }
            i += 1
        }
        return n
    }
}
