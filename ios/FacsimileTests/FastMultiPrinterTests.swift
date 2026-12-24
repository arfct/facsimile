import CoreBluetooth
import Foundation
import Testing
@testable import Facsimile

/// Stored bands, write pacing and the job line: docs/plans/2026-12-13-fast-multi-printer.md.
struct FastPrintingTests {
    @Test func bandRowsFitTheBuffer() {
        #expect(RasterJobs.storedBandBytes == 65_520)
        #expect(RasterJobs.bandRows(rowBytes: 72) == 904)
        #expect(RasterJobs.bandRows(rowBytes: 64) == 1016)
        #expect(RasterJobs.bandRows(rowBytes: 48) == 1360)
        // Every band fits one GS ( L: p = 10 + data ≤ 65,535.
        for rowBytes in [1, 48, 64, 72, 255] {
            #expect(10 + RasterJobs.bandRows(rowBytes: rowBytes) * rowBytes <= 0xFFFF)
        }
        #expect(RasterJobs.bandRows(rowBytes: 72, bufferBytes: 100) == 8)
    }

    /// Three 16-dot rows in bands of two: store 2 rows, print, store 1 row, print.
    @Test func storedBandsAreByteExact() {
        let rows: [UInt8] = [0xFF, 0x00, 0x80, 0x01, 0xAA, 0x55]
        let expected: [UInt8] =
            [0x1D, 0x28, 0x4C, 0x0E, 0x00, 0x30, 0x70, 0x30, 0x01, 0x01, 0x31, 0x10, 0x00, 0x02, 0x00]
            + [0xFF, 0x00, 0x80, 0x01]
            + RasterJobs.bandGuard + [0x1D, 0x28, 0x4C, 0x02, 0x00, 0x30, 0x32]
            + [0x1D, 0x28, 0x4C, 0x0C, 0x00, 0x30, 0x70, 0x30, 0x01, 0x01, 0x31, 0x10, 0x00, 0x01, 0x00]
            + [0xAA, 0x55]
            + RasterJobs.bandGuard + [0x1D, 0x28, 0x4C, 0x02, 0x00, 0x30, 0x32]
        #expect(RasterJobs.storedBands(rows: rows, rowBytes: 2, height: 3, bandRows: 2) == expected)
    }

    /// A full 576-dot band: p = 10 + 904 × 72 = 65,098 = 0xFE4A, y = 904 = 0x0388;
    /// 96 rows left: p = 6,922 = 0x1B0A.
    @Test func aFullNt861BandHeader() {
        let job = RasterJobs.storedBands(rows: [UInt8](repeating: 0, count: 72 * 1000), rowBytes: 72, height: 1000)
        #expect(Array(job[0..<15]) == [0x1D, 0x28, 0x4C, 0x4A, 0xFE, 0x30, 0x70, 0x30, 0x01, 0x01, 0x31, 0x40, 0x02, 0x88, 0x03])
        let second = 15 + 904 * 72 + 512 + 7
        #expect(Array(job[(second - 7)..<second]) == RasterJobs.printStored)
        #expect(Array(job[second..<(second + 15)]) == [0x1D, 0x28, 0x4C, 0x0A, 0x1B, 0x30, 0x70, 0x30, 0x01, 0x01, 0x31, 0x40, 0x02, 0x60, 0x00])
        #expect(job.count == 2 * (15 + 512 + 7) + 1000 * 72)
    }

    /// CUT off feeds 7 lines and does not cut; BEEP adds ESC B 2 2 at the end.
    @Test func cutAndBeepEndTheReceiptJob() {
        let rows = [UInt8](repeating: 0xF0, count: 72 * 3)
        let body = RasterJobs.storedBands(rows: rows, rowBytes: 72, height: 3)
        #expect(RasterJobs.receiptJob(rows: rows, rowBytes: 72, height: 3, encoding: .storedBands, cut: false)
                == RasterJobs.receiptHeader + body + [0x1B, 0x64, 0x07])
        #expect(RasterJobs.receiptJob(rows: rows, rowBytes: 72, height: 3, encoding: .storedBands, beep: true)
                == RasterJobs.receiptHeader + body + [0x1B, 0x64, 0x03, 0x1D, 0x56, 0x42, 0x00, 0x1B, 0x42, 0x02, 0x02])
        let fax = PrintRows(rows: [UInt8](repeating: 0x0F, count: PrintRows.rowBytes * 4), height: 4)
        #expect(fax.escPosJob(for: .nt861, storeBands: true, cut: false, beep: true).suffix(7) == [0x1B, 0x64, 0x07, 0x1B, 0x42, 0x02, 0x02])
        #expect(fax.escPosJob(for: .escpos80, cut: false).suffix(3) == [0x1B, 0x64, 0x07])
        // Other models ignore both.
        #expect(fax.escPosJob(for: .m02, cut: false, beep: true) == fax.escPosJob(for: .m02))
    }

    @Test func storedBandsOnlyWhereTheModelTakesThem() {
        #expect(RasterJobs.encoding(for: .nt861, storeBands: true) == .storedBands)
        #expect(RasterJobs.encoding(for: .nt861, storeBands: false) == .legacy)
        #expect(RasterJobs.encoding(for: .tmm30iii, storeBands: true) == .storedBlocks)
        #expect(RasterJobs.Encoding.storedBlocks.rawValue == "stored-blocks")
        #expect(RasterJobs.encoding(for: .tmm30iii, storeBands: false) == .legacy)
        for p in [CatProtocol.Profile.m02, .m02s, .m02pro, .ctp500, .p1, .escpos80] {
            #expect(RasterJobs.encoding(for: p, storeBands: true) == .legacy)
        }
        let rows = [UInt8](repeating: 0xF0, count: 72 * 3)
        let stored = RasterJobs.receiptJob(rows: rows, rowBytes: 72, height: 3, encoding: .storedBands)
        #expect(stored == RasterJobs.receiptHeader + RasterJobs.storedBands(rows: rows, rowBytes: 72, height: 3) + RasterJobs.receiptFooter)
        #expect(RasterJobs.receiptJob(rows: rows, rowBytes: 72, height: 3) == RasterJobs.receiptHeader + RasterJobs.raster(rows: rows, rowBytes: 72, height: 3) + RasterJobs.receiptFooter)
        #expect(PrinterChoice(id: UUID(), name: "TM-m30III").storeBands)
        #expect(!PrinterChoice(id: UUID(), name: "M02").storeBands)
    }

    @Test func pacingPerProfile() {
        // His NT-861: 2AF1, write and write without response.
        #expect(PrinterPacing.choose(profile: .nt861, withoutResponse: true, withResponse: true, escPosLink: true) == .acknowledged)
        #expect(PrinterPacing.choose(profile: .nt861, withoutResponse: true, withResponse: false, escPosLink: true) == .fast)
        #expect(PrinterPacing.choose(profile: .m02, withoutResponse: true, withResponse: true, escPosLink: true) == .fast)
        #expect(PrinterPacing.choose(profile: .m02, withoutResponse: false, withResponse: true, escPosLink: true) == .acknowledged)
        // The CTP500 and P1 keep their paths.
        #expect(PrinterPacing.choose(profile: .ctp500, withoutResponse: true, withResponse: false, escPosLink: false) == .paced)
        #expect(PrinterPacing.choose(profile: .ctp500, withoutResponse: true, withResponse: true, escPosLink: true) == .acknowledged)
        #expect(PrinterPacing.choose(profile: .p1, withoutResponse: true, withResponse: true, escPosLink: false) == .paced)
    }

    @Test func xonXoffTheLastWins() {
        #expect(xonXoff([0x00, 0x12]) == nil)
        #expect(xonXoff([0x13]) == true)
        #expect(xonXoff([0x13, 0x11]) == false)
        #expect(xonXoff([0x11, 0x00, 0x13]) == true)
        #expect(CatProtocol.Profile.nt861.xonXoff)
        #expect(!CatProtocol.Profile.m02.xonXoff)
    }

    @Test func theJobLine() {
        #expect(jobLine(name: "NT-861", bytes: 162_345, rows: 2250, encoding: "stored-bands", path: "fast writes", seconds: 4.02)
            == "Job NT-861: 162345 bytes, 2250 rows, stored-bands, fast writes, 4.02 s, 40.4 KB/s")
        #expect(jobLine(name: "X", bytes: 0, rows: 0, encoding: "legacy", path: "paced writes", seconds: 0)
            == "Job X: 0 bytes, 0 rows, legacy, paced writes, 0.00 s, 0.0 KB/s")
    }
}

/// More than one printer: the list, its storage, the migration and the fan-out.
@MainActor
struct MultiPrinterTests {
    let netum = PrinterChoice(id: UUID(), name: "TM-m30III", dialect: .escpos)
    let stone = PrinterChoice(id: UUID(), name: "Stone Printer", dialect: .cat)
    let m02 = PrinterChoice(id: UUID(), name: "M02 Pro", enabled: false)

    @Test func theListRoundTrips() {
        let list = [netum, stone, m02]
        #expect(PrinterBook.decode(PrinterBook.encode(list)) == list)
        #expect(PrinterBook.decode(nil).isEmpty)
        #expect(PrinterBook.decode(Data("nope".utf8)).isEmpty)
    }

    @Test func aPrinterFromBeforeTheListIsOn() throws {
        let old = Data(#"{"id":"6F1D0C2A-0000-4000-8000-000000000001","name":"TM-m30III"}"#.utf8)
        let p = try JSONDecoder().decode(PrinterChoice.self, from: old)
        #expect(p.enabled)
        #expect(p.storeBands)
        #expect(p.profile == .nt861)
    }

    @Test func addingKeepsOrderAndReplacesTheSamePrinter() {
        var list = PrinterBook.add(PrinterBook.add([], netum), stone)
        #expect(list == [netum, stone])
        var off = netum
        off.enabled = false
        list[0] = off
        var renamed = netum
        renamed.name = "NT-861"
        list = PrinterBook.add(list, renamed)
        #expect(list.count == 2)
        #expect(list[0].name == "NT-861")
        #expect(!list[0].enabled)
        #expect(PrinterBook.remove(list, netum.id) == [stone])
    }

    @Test func theOnePrinterIsMigratedWithWhatWaitsForIt() {
        let (list, queues) = PrinterBook.migrate(stone, unprinted: ["f1", "f2", "f1"])
        #expect(list == [stone])
        #expect(queues.of(stone.id) == ["f1", "f2"])
        #expect(PrinterBook.migrate(nil, unprinted: ["f1"]).list.isEmpty)
    }

    @Test func serviceMigratesTheSavedPrinter() throws {
        let defaults = try #require(UserDefaults(suiteName: "migrate-\(UUID().uuidString)"))
        defaults.set(try JSONEncoder().encode(stone), forKey: PrinterBook.legacyKey)
        let service = PrinterService(defaults: defaults)
        #expect(service.printers.map(\.id) == [stone.id])
        #expect(service.migrated?.id == stone.id)
        #expect(defaults.data(forKey: PrinterBook.legacyKey) == nil)
        // The next launch reads the list.
        let again = PrinterService(defaults: defaults)
        #expect(again.printers.map(\.id) == [stone.id])
        #expect(again.migrated == nil)
    }

    @Test func machineMovesUnprintedFaxesToTheMigratedPrintersQueue() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = FaxStore(root: root)
        store.saveUnprinted(["gone"])
        let defaults = try #require(UserDefaults(suiteName: "machine-\(UUID().uuidString)"))
        defaults.set(try JSONEncoder().encode(stone), forKey: PrinterBook.legacyKey)
        let machine = Machine(store: store, printer: PrinterService(defaults: defaults))
        // No fax on the roll: nothing queued, and the old file is emptied.
        #expect(machine.jobs.jobs.isEmpty)
        #expect(store.hasJobs)
        #expect(store.hasQueues)
        #expect(store.loadUnprinted().isEmpty)
    }

    @Test func theOldQueuesHeldAFaxForEveryPrinterThatWasOn() {
        let printers = [netum, stone, m02]
        let q = PrintQueues().add("f1", to: printers).add("f2", to: printers)
        #expect(q.of(netum.id) == ["f1", "f2"])
        #expect(q.of(stone.id) == ["f1", "f2"])
        #expect(q.of(m02.id).isEmpty)
        #expect(q.count(printers: printers) == 4)
        #expect(q.add("f1", to: printers) == q)
        #expect(q.unprinted(printers: printers) == ["f1", "f2"])
    }

    @Test func onePrinterFailingLeavesTheOthers() {
        let printers = [netum, stone]
        var q = PrintQueues().add("f1", to: printers)
        q = q.done("f1", on: netum.id)
        #expect(q.of(netum.id).isEmpty)
        #expect(q.of(stone.id) == ["f1"])
        #expect(q.waits("f1", printers: printers))
        var off = stone
        off.enabled = false
        #expect(!q.waits("f1", printers: [netum, off]))
        #expect(q.unprinted(printers: [netum, off]).isEmpty)
        q = q.done("f1", on: stone.id)
        #expect(q.waiting.isEmpty)
    }

    @Test func queuesRoundTripAndDrop() throws {
        let q = PrintQueues().add("f1", to: [netum, stone])
        #expect(try JSONDecoder().decode(PrintQueues.self, from: JSONEncoder().encode(q)) == q)
        #expect(q.drop(stone.id).of(stone.id).isEmpty)
        #expect(q.drop(stone.id).of(netum.id) == ["f1"])
    }

    @Test func machineRowsSayModelAndState() {
        #expect(MachineView.statusText(.ready, enabled: false) == "OFF")
        #expect(MachineView.statusText(.waiting, waiting: 2) == "NOT IN RANGE, 2 WAITING")
    }
}
