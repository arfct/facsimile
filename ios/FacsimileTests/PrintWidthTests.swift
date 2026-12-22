import Foundation
import Testing
import UIKit
@testable import Facsimile

/// A fax prints from a drawing at the printer's own width (`PrintWidth`),
/// with the app's real renderer (the hosted app's WebView), never the
/// machine's 384-dot picture scaled up when its source was kept.
@MainActor
@Suite(.serialized)
struct PrintWidthTests {
    private func tempStore() -> FaxStore {
        FaxStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("print-width-\(UUID().uuidString)", isDirectory: true))
    }

    private static let heading = "Dinner at ours"
    private static let message = "Saturday, 7pm. Bring the good olive oil and nothing else. Reply by fax."

    /// A transmission as the server sends one: a sheet with its header,
    /// a heading, a message line, the `standard` form's bands and checks
    /// (with REPLY, the sender's link as a QR code) unless `form` is none,
    /// and with `photo`, the test photo in halftone.
    private func source(id: String, photo: Bool, form: FaxForm = .form("standard")) throws -> FaxSource {
        var photos: [FaxSource.Photo] = []
        var styles: [PhotoStyle] = []
        if photo {
            let url = try #require(Bundle(for: BundleToken.self).url(forResource: "bath", withExtension: "jpg", subdirectory: "photos"))
            photos.append(FaxSource.Photo(data: try Data(contentsOf: url), type: "image/jpeg"))
            styles.append(PhotoStyle(method: .halftone))
        }
        let html = Payload.html(form: form, re: Self.heading, message: Self.message, photos: styles, checks: ["urgent", "reply"])
        let t: [String: Any] = [
            "id": id, "ref": "FX-000218",
            "from": ["name": "Margot", "number": "+151****0188", "handle": "7K3M9QXA2F"],
            "to": ["name": "Nicholas", "number": "+141****0142"],
            "date": "2026-12-12T17:14:00.000Z", "pages": 1, "html": html, "photos": photos.count,
        ]
        return FaxSource(transmission: t, photos: photos)
    }

    /// Received as the app receives: drawn 384 wide for the roll, saved with
    /// (or, for a fax from before, without) its source.
    private func receive(_ source: FaxSource, id: String, into store: FaxStore, keep: Bool = true) async throws -> SavedFax {
        let r = try await FaxRenderer.shared.render(transmission: source.transmission, photos: source.dataURLs, dots: 384)
        return try store.saveFax(id: id, png: r.png, width: r.bitmap.width, height: r.bitmap.height, ref: "FX-SELF",
                                 from: nil, date: nil, source: keep ? source : nil)
    }

    private func direct(_ source: FaxSource, dots: Int) async throws -> PrintRows {
        PrintRows(bitmap: try await FaxRenderer.shared.render(transmission: source.transmission, photos: source.dataURLs, dots: dots).bitmap)
    }

    /// The rows of an ESC/POS job's GS v 0 blocks, read back out of its bytes.
    static func rasterRows(_ job: [UInt8]) -> PrintRows? {
        var rows: [UInt8] = []
        var width = 0, height = 0, i = 0
        while i + 8 <= job.count {
            if job[i] == 0x1D, job[i + 1] == 0x76, job[i + 2] == 0x30, job[i + 3] == 0x00 {
                let rowBytes = Int(job[i + 4]) | Int(job[i + 5]) << 8
                let lines = Int(job[i + 6]) | Int(job[i + 7]) << 8
                let end = i + 8 + rowBytes * lines
                guard end <= job.count else { return nil }
                rows += job[(i + 8)..<end]
                width = rowBytes * 8
                height += lines
                i = end
            } else {
                i += 1
            }
        }
        return height > 0 ? PrintRows(rows: rows, height: height, width: width) : nil
    }

    // MARK: Wider printers

    @Test func photoFaxPrintsFromA576Drawing() async throws {
        let store = tempStore()
        let src = try source(id: "pw-photo", photo: true)
        let fax = try await receive(src, id: "pw-photo", into: store)
        #expect(fax.width == 384)
        #expect(store.hasSource(id: fax.id))

        let rows = try #require(await PrintWidth.rows(for: fax, dots: 576, store: store))
        let native = try await direct(src, dots: 576)
        let old = try #require(PrintRows(contentsOf: store.imageURL(for: fax)))
        let oldWide = old.scaled(to: 576)
        #expect(rows.width == 576)
        #expect(rows == native)
        #expect(rows.rows != oldWide.rows)

        // The NT-861's job carries those rows as they are, not scaled.
        let job = rows.escPosJob(for: .nt861, cut: true)
        #expect(job == RasterJobs.receiptJob(rows: native.rows, rowBytes: 72, height: native.height, cut: true))
        let printed = try #require(Self.rasterRows(job))
        #expect(printed == native)
        #expect(printed.rows != oldWide.rows)
        // The TM-m30III and the 80 mm generic profile too.
        #expect(Self.rasterRows(rows.escPosJob(for: .tmm30iii)) == native)
        #expect(Self.rasterRows(rows.escPosJob(for: .escpos80)) == native)
        // Rotated: the native rows turned, not scaled ones.
        let turned = try #require(Self.rasterRows(rows.escPosJob(for: .nt861, rotate: true)))
        #expect(turned == native.rotated())

        // The picture: before (the job built from the 384 picture, as until now) and after.
        if let out = ProcessInfo.processInfo.environment["PRINT_WIDTH_OUT"] {
            let before = try #require(Self.rasterRows(old.escPosJob(for: .nt861)))
            #expect(before.width == 576)
            try write(before, to: out, name: "before-576.png")
            try write(printed, to: out, name: "after-576.png")
            try write(old, to: out, name: "roll-384.png")
            try write(native, to: out, name: "direct-576.png")
        }
    }

    @Test func textOnlyFaxPrintsFromA576Drawing() async throws {
        let store = tempStore()
        let src = try source(id: "pw-text", photo: false)
        let fax = try await receive(src, id: "pw-text", into: store)
        let rows = try #require(await PrintWidth.rows(for: fax, dots: 576, store: store))
        let native = try await direct(src, dots: 576)
        #expect(rows.width == 576)
        #expect(rows == native)
        let job = rows.escPosJob(for: .nt861)
        #expect(job == RasterJobs.receiptJob(rows: native.rows, rowBytes: 72, height: native.height))
        #expect(Self.rasterRows(job) == native)
        let scaled = try #require(PrintRows(contentsOf: store.imageURL(for: fax))).scaled(to: 576)
        #expect(Self.rasterRows(job)?.rows != scaled.rows)
        if let out = ProcessInfo.processInfo.environment["PRINT_WIDTH_OUT"] {
            let old = try #require(PrintRows(contentsOf: store.imageURL(for: fax)))
            try write(try #require(Self.rasterRows(old.escPosJob(for: .nt861))), to: out, name: "text-before-576.png")
            try write(try #require(Self.rasterRows(job)), to: out, name: "text-after-576.png")
            try write(old, to: out, name: "text-roll-384.png")
            try write(native, to: out, name: "text-direct-576.png")
        }
    }

    @Test func aDrawingIsKeptAndUsedAgain() async throws {
        let store = tempStore()
        let src = try source(id: "pw-keep", photo: false)
        let fax = try await receive(src, id: "pw-keep", into: store)
        var draws = 0
        let counting: PrintWidth.Render = { t, p, dots in
            draws += 1
            return try await PrintWidth.renderer(t, p, dots)
        }
        let first = try #require(await PrintWidth.rows(for: fax, dots: 576, store: store, render: counting))
        #expect(FileManager.default.fileExists(atPath: store.printRowsURL(id: fax.id, dots: 576).path))
        let second = try #require(await PrintWidth.rows(for: fax, dots: 576, store: store, render: counting))
        #expect(draws == 1)
        #expect(first == second)
        // The M02S, 512 dots, gets its own drawing.
        let m02s = try #require(await PrintWidth.rows(for: fax, dots: 512, store: store, render: counting))
        #expect(draws == 2)
        #expect(m02s.width == 512)
        #expect(Self.rasterRows(m02s.escPosJob(for: .m02s)) == m02s)
    }

    @Test func deletingAFaxDeletesItsSourceAndDrawings() async throws {
        let store = tempStore()
        let src = try source(id: "pw-gone", photo: true)
        let fax = try await receive(src, id: "pw-gone", into: store)
        _ = await PrintWidth.rows(for: fax, dots: 576, store: store)
        #expect(FileManager.default.fileExists(atPath: store.sourceFolder(id: fax.id).path))
        let restored = try #require(store.source(id: fax.id))
        #expect(restored.photos == src.photos)
        #expect(NSDictionary(dictionary: restored.transmission) == NSDictionary(dictionary: src.transmission))
        store.removeFax(id: fax.id)
        #expect(!FileManager.default.fileExists(atPath: store.sourceFolder(id: fax.id).path))
        #expect(!FileManager.default.fileExists(atPath: store.imageURL(for: fax).path))
        #expect(store.listFaxes().isEmpty)
    }

    // MARK: As before

    @Test func aFaxFromBeforeStillPrintsScaled() async throws {
        let store = tempStore()
        let src = try source(id: "pw-old", photo: true)
        let fax = try await receive(src, id: "pw-old", into: store, keep: false)
        #expect(!store.hasSource(id: fax.id))
        var draws = 0
        let counting: PrintWidth.Render = { t, p, dots in
            draws += 1
            return try await PrintWidth.renderer(t, p, dots)
        }
        let rows = try #require(await PrintWidth.rows(for: fax, dots: 576, store: store, render: counting))
        let old = try #require(PrintRows(contentsOf: store.imageURL(for: fax)))
        #expect(draws == 0)
        #expect(rows == old)
        #expect(rows.escPosJob(for: .nt861) == old.escPosJob(for: .nt861))
        #expect(Self.rasterRows(rows.escPosJob(for: .nt861))?.rows == old.scaled(to: 576).rows)
    }

    @Test func aDrawingThatFailsFallsBackToScaling() async throws {
        let store = tempStore()
        let src = try source(id: "pw-fail", photo: false)
        let fax = try await receive(src, id: "pw-fail", into: store)
        struct Broken: Error {}
        let rows = try #require(await PrintWidth.rows(for: fax, dots: 576, store: store, render: { _, _, _ in throw Broken() }))
        #expect(rows == PrintRows(contentsOf: store.imageURL(for: fax)))
        #expect(!FileManager.default.fileExists(atPath: store.printRowsURL(id: fax.id, dots: 576).path))
    }

    @Test func a384PrinterPrintsTheSavedPictureAsBefore() async throws {
        let store = tempStore()
        let src = try source(id: "pw-384", photo: true)
        let fax = try await receive(src, id: "pw-384", into: store)
        var draws = 0
        let rows = try #require(await PrintWidth.rows(for: fax, dots: 384, store: store, render: { _, _, _ in
            draws += 1
            throw CancellationError()
        }))
        let old = try #require(PrintRows(contentsOf: store.imageURL(for: fax)))
        #expect(draws == 0)
        #expect(rows == old)
        #expect(rows.width == 384)
        for profile in [CatProtocol.Profile.ctp500, .p1, .m02] {
            #expect(rows.job(for: profile) == old.job(for: profile))
            #expect(rows.escPosJob(for: profile) == old.escPosJob(for: profile))
        }
    }

    @Test func wideRowsPrintNarrowOnACatPrinter() throws {
        let wide = PrintRows(rows: [UInt8](repeating: 0xAA, count: 72 * 30), height: 30, width: 576)
        #expect(wide.narrow.width == 384)
        #expect(wide.catJob() == wide.narrow.catJob())
        #expect(wide.escPosJob(for: .ctp500) == wide.narrow.escPosJob())
    }

    @Test func printDotsFollowTheDialect() {
        let id = UUID()
        #expect(PrinterChoice(id: id, name: "NT-861", profile: .nt861, dialect: .escpos).printDots == 576)
        #expect(PrinterChoice(id: id, name: "NT-861", profile: .nt861).printDots == 576)
        #expect(PrinterChoice(id: id, name: "M02S", profile: .m02s, dialect: .escpos).printDots == 512)
        #expect(PrinterChoice(id: id, name: "Stone Printer", profile: .ctp500, dialect: .cat).printDots == 384)
        #expect(PrinterChoice(id: id, name: "M02 Pro", profile: .m02pro, dialect: .cat).printDots == 384)
    }

    // MARK: The test sheet

    @Test func theTestSheetIsDrawnAtThePrintersWidth() throws {
        let sheet = try #require(TestSheet.rows(machine: nil, dots: 576))
        #expect(sheet.width == 576)
        let job = sheet.escPosJob(for: .nt861)
        #expect(Self.rasterRows(job) == sheet)
        // Its fine pattern runs the whole head: the last dot of a row is drawn.
        let narrow = try #require(TestSheet.rows(machine: nil))
        #expect(narrow.width == 384)
    }

    // MARK: Kept drawings

    @Test func keptDrawingsRoundTrip() throws {
        let rows = PrintRows(rows: (0..<(72 * 40)).map { UInt8($0 % 251) }, height: 40, width: 576)
        let data = try #require(PrintWidth.encode(rows))
        #expect(PrintWidth.decode(data, width: 576) == rows)
        #expect(PrintWidth.decode(Data([1, 2, 3]), width: 576) == nil)
    }

    private func write(_ rows: PrintRows, to folder: String, name: String) throws {
        let dir = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let png = try #require(Threshold.png(rows.bitmap))
        try png.write(to: dir.appendingPathComponent(name))
    }
}

private final class BundleToken {}
