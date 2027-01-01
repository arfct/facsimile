import Foundation
import Testing
@testable import Facsimile

/// The machines in FAX NUMBER: the default, its migration, and ROTATE.
/// docs/plans/2026-12-13-fast-multi-printer.md, "Machines".
struct MachinesTests {
    let netum = PrinterChoice(id: UUID(), name: "TM-m30III", dialect: .escpos)
    let stone = PrinterChoice(id: UUID(), name: "Stone Printer", dialect: .cat, enabled: false)
    let m02 = PrinterChoice(id: UUID(), name: "M02 Pro")

    // The default.

    @Test func aNewInstallDefaultsToOnScreen() {
        #expect(PrinterBook.defaultOf(nil, []) == nil)
        #expect(PrinterBook.encodeDefault(nil) == "on-screen")
        #expect(PrinterBook.defaultOf(PrinterBook.onScreen, [netum]) == nil)
    }

    @Test func migrationMakesTheFirstPrinterThatIsOnTheDefault() {
        #expect(PrinterBook.defaultOf(nil, [stone, netum, m02]) == netum.id)
        #expect(PrinterBook.defaultOf(nil, [stone]) == nil)
    }

    @Test func aStoredPrinterIsKeptAndAGoneOneFallsBackToOnScreen() {
        #expect(PrinterBook.defaultOf(m02.id.uuidString, [netum, m02]) == m02.id)
        #expect(PrinterBook.defaultOf(UUID().uuidString, [netum, m02]) == nil)
        #expect(PrinterBook.encodeDefault(m02.id) == m02.id.uuidString)
    }

    @Test func theDefaultGetsEveryFaxAndOthersOnlyWhenOn() {
        var off = m02
        off.enabled = false
        let list = [netum, stone, off]
        #expect(PrinterBook.receivers(list, nil).map(\.id) == [netum.id])
        #expect(PrinterBook.receivers(list, stone.id).map(\.id) == [netum.id, stone.id])
    }

    @MainActor @Test func theServiceMigratesAndKeepsTheDefaultOn() throws {
        let suite = "machines-\(UUID().uuidString)"
        let d = try #require(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        d.set(try JSONEncoder().encode([stone, netum]), forKey: PrinterBook.key)
        let service = PrinterService(defaults: d)
        #expect(service.defaultMachine == netum.id)
        #expect(d.string(forKey: PrinterBook.defaultKey) == netum.id.uuidString)
        // The default cannot be turned off; making another the default turns it on.
        service.setEnabled(netum.id, false)
        #expect(service.printer(netum.id)?.enabled == true)
        service.setDefault(stone.id)
        #expect(service.printer(stone.id)?.enabled == true)
        // Giving the default to ON SCREEN leaves the printer on.
        service.setDefault(nil)
        #expect(service.defaultMachine == nil)
        #expect(service.printer(stone.id)?.enabled == true)
        service.setDefault(stone.id)
        // Removing the default falls back to ON SCREEN.
        service.remove(stone.id)
        #expect(service.defaultMachine == nil)
        #expect(d.string(forKey: PrinterBook.defaultKey) == "on-screen")
    }

    @MainActor @Test func aNewServiceDefaultsToOnScreen() throws {
        let suite = "machines-\(UUID().uuidString)"
        let d = try #require(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        #expect(PrinterService(defaults: d).defaultMachine == nil)
        #expect(d.string(forKey: PrinterBook.defaultKey) == "on-screen")
    }

    @Test func theRowSaysModelAndState() {
        var off = m02
        off.enabled = false
        #expect(MachineView.brief(off, status: .idle, isDefault: false, waiting: 0) == "M02 PRO, OFF")
        #expect(MachineView.brief(off, status: .idle, isDefault: true, waiting: 0) == "M02 PRO, NOT CONNECTED")
        #expect(MachineView.brief(netum, status: .waiting, isDefault: false, waiting: 2).hasSuffix("2 WAITING"))
    }

    // ROTATE.

    @Test func rotateIsOnForTheM02FamilyAndTheNt861() {
        #expect(PrinterChoice(id: UUID(), name: "M02 Pro").rotate)
        #expect(PrinterChoice(id: UUID(), name: "M02S").rotate)
        #expect(PrinterChoice(id: UUID(), name: "M02").rotate)
        #expect(PrinterChoice(id: UUID(), name: "NT-861").rotate)
        #expect(PrinterChoice(id: UUID(), name: "TM-m30III").rotate)
        #expect(!PrinterChoice(id: UUID(), name: "Stone Printer").rotate)
        #expect(!PrinterChoice(id: UUID(), name: "P1").rotate)
    }

    @Test func rotateRoundTripsAndDefaultsByModel() throws {
        var a = m02
        a.rotate = false
        var b = netum
        b.rotate = true
        let list = [a, b]
        #expect(try JSONDecoder().decode([PrinterChoice].self, from: JSONEncoder().encode(list)) == list)
        let old = #"[{"id":"\#(UUID().uuidString)","name":"M02 Pro"},{"id":"\#(UUID().uuidString)","name":"NT-861"}]"#
        let decoded = try JSONDecoder().decode([PrinterChoice].self, from: Data(old.utf8))
        #expect(decoded.map(\.rotate) == [true, true])
    }

    /// An NT-861 saved before CUT with ROTATE off turns it on; one saved
    /// since keeps what was chosen.
    @Test func anNt861SavedBeforeCutTakesTheNewRotate() throws {
        let before = #"[{"id":"\#(UUID().uuidString)","name":"TM-m30III","profile":"nt861","rotate":false}]"#
        let old = try JSONDecoder().decode([PrinterChoice].self, from: Data(before.utf8))
        #expect(old.first?.rotate == true)
        #expect(old.first?.cut == true)
        #expect(old.first?.beep == false)
        let since = #"[{"id":"\#(UUID().uuidString)","name":"TM-m30III","profile":"nt861","rotate":false,"cut":false,"beep":true}]"#
        let kept = try JSONDecoder().decode([PrinterChoice].self, from: Data(since.utf8))
        #expect(kept.first?.rotate == false)
        #expect(kept.first?.cut == false)
        #expect(kept.first?.beep == true)
    }

    @Test func cutAndBeepRoundTripAndSurviveAddingAgain() throws {
        var a = netum
        a.cut = false
        a.beep = true
        #expect(try JSONDecoder().decode([PrinterChoice].self, from: JSONEncoder().encode([a])) == [a])
        let again = PrinterBook.add([a], PrinterChoice(id: a.id, name: a.name))
        #expect(again.first?.cut == false)
        #expect(again.first?.beep == true)
    }

    @Test func rotatingWholeBytesIsByteExact() {
        #expect(RasterJobs.rotate180(rows: [0x80, 0x01, 0x0F, 0xF0], rowBytes: 2, height: 2) == [0x0F, 0xF0, 0x80, 0x01])
        #expect(RasterJobs.rotate180(rows: [0x80, 0, 0, 0, 0, 0], rowBytes: 2, height: 3) == [0, 0, 0, 0, 0, 0x01])
    }

    @Test func rotatingWithPaddingKeepsThePaddingWhite() {
        #expect(RasterJobs.rotate180(rows: [0x80, 0, 0, 0], rowBytes: 2, height: 2, dots: 12) == [0, 0, 0, 0x10])
        #expect(RasterJobs.rotate180(rows: [0, 0x10, 0, 0], rowBytes: 2, height: 2, dots: 12) == [0, 0, 0x80, 0])
    }

    @Test func rotatingTwiceIsTheSame() {
        let rows = (0..<(72 * 5)).map { UInt8(truncatingIfNeeded: $0 * 37 + 11) }
        #expect(RasterJobs.rotate180(rows: RasterJobs.rotate180(rows: rows, rowBytes: 72, height: 5), rowBytes: 72, height: 5) == rows)
    }

    @Test func aRotatedJobIsTheJobOfTheRotatedImage() {
        var rows = [UInt8](repeating: 0, count: PrintRows.rowBytes * 40)
        rows[0] = 0xC0
        rows[rows.count / 2 + 3] = 0x5A
        let fax = PrintRows(rows: rows, height: 40)
        let turned = fax.rotated()
        #expect(turned.rows.last == 0x03)
        for profile in [CatProtocol.Profile.p1, .ctp500, .m02, .m02pro, .nt861] {
            for bands in [false, true] {
                let plain = fax.escPosJob(for: profile, storeBands: bands)
                let rotated = fax.escPosJob(for: profile, storeBands: bands, rotate: true)
                #expect(plain.count == rotated.count)
                #expect(plain != rotated)
                // Same width: rotating then scaling is the same image, so the same job.
                if profile.dots == PrintRows.dots {
                    #expect(turned.escPosJob(for: profile, storeBands: bands) == rotated)
                }
            }
        }
    }
}
