import Foundation
import Testing
@testable import Facsimile

/// The Epson TM-m30III as its own printer.
/// docs/plans/2026-12-18-epson-tm-m30iii.md.
struct EpsonTmM30iiiTests {
    typealias P = CatProtocol.Profile

    @Test func theProfile() {
        #expect(P.tmm30iii.label == "TM-M30III")
        #expect(P.tmm30iii.dots == 576)
        #expect(P.tmm30iii.escPosOnly)
        #expect(P.tmm30iii.isReceipt)
        #expect(!P.tmm30iii.beeps)
        #expect(P.tmm30iii.storesBands)
        #expect(!P.tmm30iii.storesBandsByDefault)
        #expect(P.tmm30iii.rotatesByDefault)
        #expect(!P.tmm30iii.xonXoff)
        #expect(P.nt861.beeps)
        #expect(P.escpos80.beeps)
    }

    @Test func bluetoothNames() {
        #expect(P(name: "TM-m30III") == .nt861)
        #expect(P.modelName(advertised: "TM-m30III") == "NETUM NT-861")
        #expect(P(name: "TM-m30III_A1B2C3") == .tmm30iii)
        #expect(P(name: "TM-m30III-H_A1B2C3") == .tmm30iii)
        #expect(P.modelName(advertised: "TM-m30III_A1B2C3") == "EPSON TM-M30III")
        #expect(PrinterChoice(id: UUID(), name: "TM-m30III_A1B2C3").displayName == "EPSON TM-M30III")
        #expect(PrinterService.looksLikePrinter("TM-m30III_A1B2C3"))
        // The Low Energy side needs Epson's SDK: not listed.
        #expect(!PrinterService.looksLikePrinter("TM-m30III_A1B2C3-L"))
        #expect(!PrinterService.looksLikePrinter("TM-m30III-H_A1B2C3-L"))
        #expect(P.modelName(advertised: "TM-m30III_A1B2C3-L") == nil)
        #expect(PrinterMatch(name: "TM-m30III_A1B2C3-L", advertisesService: false).rank == .other)
        #expect(PrinterMatch(name: "TM-m30III_A1B2C3", advertisesService: false).rank == .model)
        #expect(P(name: "TM-m30III_") == .nt861)
    }

    @Test func cutOnBeepSetNeverBeeps() {
        let rows = PrintRows(rows: [UInt8](repeating: 0x55, count: 48 * 4), height: 4)
        let job = rows.escPosJob(for: .tmm30iii, cut: true, beep: true)
        #expect(!Self.contains(job, [0x1B, 0x42]))
        #expect(Array(job.suffix(7)) == [0x1B, 0x64, 0x03, 0x1D, 0x56, 0x42, 0x00])
        // GS v 0 unless STORE THEN PRINT is on.
        #expect(Array(job.prefix(5)) == [0x1B, 0x40, 0x1D, 0x76, 0x30])
        #expect(Array(rows.escPosJob(for: .tmm30iii, storeBands: true).prefix(5)) == [0x1B, 0x40, 0x1D, 0x28, 0x4C])
        // The NT-861 still beeps.
        #expect(Self.contains(rows.escPosJob(for: .nt861, beep: true), [0x1B, 0x42]))
    }

    @Test func savedDefaultsAndSettings() throws {
        let p = PrinterChoice(id: UUID(), name: "TM-m30III_A1B2C3", dialect: .escpos)
        #expect(p.profile == .tmm30iii)
        #expect(p.cut)
        #expect(!p.storeBands)
        #expect(p.rotate)
        let json = #"[{"id":"\#(UUID().uuidString)","name":"TM-m30III_A1B2C3","profile":"tmm30iii","cut":true,"beep":true}]"#
        let saved = try #require(PrinterBook.decode(Data(json.utf8)).first)
        #expect(saved.beep)
        #expect(!saved.storeBands)
        let rows = PrintRows(rows: [UInt8](repeating: 0x55, count: 48), height: 1)
        #expect(!Self.contains(rows.escPosJob(for: saved.profile, storeBands: saved.storeBands, rotate: saved.rotate, cut: saved.cut, beep: saved.beep), [0x1B, 0x42]))
        let note = MachineView.moreSettingsNote(.tmm30iii)
        #expect(note.contains("CUT"))
        #expect(!note.contains("BEEP"))
        #expect(note.contains("STORE THEN PRINT"))
        #expect(MachineView.moreSettingsNote(.nt861).contains("BEEP"))
    }

    @Test func savedProfilesAreKept() throws {
        let id = UUID()
        let json = #"[{"id":"\#(id.uuidString)","name":"TM-m30III_A1B2C3","profile":"nt861"}]"#
        let old = try #require(PrinterBook.decode(Data(json.utf8)).first)
        #expect(old.profile == .nt861)
        let again = PrinterBook.add([old], PrinterChoice(id: id, name: "TM-m30III_A1B2C3"))
        #expect(again.first?.profile == .nt861)
    }

    static func contains(_ a: [UInt8], _ s: [UInt8]) -> Bool {
        guard a.count >= s.count else { return false }
        return (0...(a.count - s.count)).contains { i in Array(a[i..<(i + s.count)]) == s }
    }
}
