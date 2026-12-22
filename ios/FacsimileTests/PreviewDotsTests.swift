import Foundation
import Testing
import UIKit
@testable import Facsimile

/// The FAX sheet draws its previews (form pages and photos) at the default
/// machine's width: the default printer's dots, or the machine's own width
/// for ON SCREEN (`PreviewDots`).
@MainActor
@Suite(.serialized)
struct PreviewDotsTests {
    private func tempStore() -> FaxStore {
        FaxStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("preview-dots-\(UUID().uuidString)", isDirectory: true))
    }

    private func config(width: Int = 384) -> MachineConfig {
        MachineConfig(server: "http://localhost:8791", name: "M", number: "+15550100142", width: width)
    }

    @Test func theRule() {
        #expect(PreviewDots.of(printer: 576, machine: config()) == 576)
        #expect(PreviewDots.of(printer: 512, machine: config()) == 512)
        #expect(PreviewDots.of(printer: 384, machine: config()) == 384)
        // ON SCREEN, or no printer: the machine's own width.
        #expect(PreviewDots.of(printer: nil, machine: config()) == 384)
        #expect(PreviewDots.of(printer: nil, machine: config(width: 576)) == 576)
        // Before setup.
        #expect(PreviewDots.of(printer: nil, machine: nil) == 384)
        #expect(PreviewDots.of(printer: 0, machine: nil) == 384)
    }

    @Test func theDefaultPrintersDots() {
        let nt = PrinterChoice(id: UUID(), name: "NT-861", profile: .nt861, dialect: .escpos)
        let m02s = PrinterChoice(id: UUID(), name: "M02S", profile: .m02s, dialect: .escpos)
        let cat = PrinterChoice(id: UUID(), name: "M02 Pro", profile: .m02pro, dialect: .cat)
        let list = [nt, m02s, cat]
        #expect(PrinterBook.defaultPrinter(list, nt.id) == DefaultPrinter(id: nt.id, dots: 576))
        #expect(PrinterBook.defaultPrinter(list, m02s.id)?.dots == 512)
        #expect(PrinterBook.defaultPrinter(list, cat.id)?.dots == 384)
        #expect(PrinterBook.defaultPrinter(list, nil) == nil)
        #expect(PrinterBook.defaultPrinter(list, UUID()) == nil)
    }

    @Test func theStoreKeepsTheDefault() {
        let store = tempStore()
        #expect(store.previewDots() == 384)
        let id = UUID()
        store.saveDefaultPrinter(DefaultPrinter(id: id, dots: 576))
        #expect(store.loadDefaultPrinter() == DefaultPrinter(id: id, dots: 576))
        #expect(store.previewDots() == 576)
        store.saveDefaultPrinter(nil)
        #expect(store.loadDefaultPrinter() == nil)
        #expect(store.previewDots() == 384)
        // Nothing saved, nothing to remove.
        store.saveDefaultPrinter(nil)
        #expect(store.previewDots() == 384)
    }

    /// The app writes the default to the app group at launch and whenever the
    /// list or the default changes.
    @Test func theAppPublishesTheDefault() throws {
        let store = tempStore()
        try store.saveConfig(config())
        let defaults = try #require(UserDefaults(suiteName: "preview-dots-\(UUID().uuidString)"))
        let nt = PrinterChoice(id: UUID(), name: "NT-861", profile: .nt861, dialect: .escpos)
        defaults.set(PrinterBook.encode([nt]), forKey: PrinterBook.key)
        defaults.set(nt.id.uuidString, forKey: PrinterBook.defaultKey)
        let machine = Machine(store: store, printer: PrinterService(defaults: defaults))
        #expect(store.previewDots() == 576)
        machine.printer.setDefault(nil)
        #expect(store.previewDots() == 384)
        machine.printer.setDefault(nt.id)
        #expect(store.previewDots() == 576)
        machine.printer.update(nt.id) { $0.dialect = .cat }
        #expect(store.previewDots() == 384)
        machine.printer.update(nt.id) { $0.dialect = .escpos }
        machine.printer.remove(nt.id)
        #expect(store.previewDots() == 384)
    }

    @Test func theSheetTakesTheWidthWhenItOpens() throws {
        let store = tempStore()
        try store.saveConfig(config())
        store.saveDefaultPrinter(DefaultPrinter(id: UUID(), dots: 576))
        #expect(Composer(content: SharedContent(text: "Hi"), store: store).previews.dots == 576)
        store.saveDefaultPrinter(nil)
        #expect(Composer(content: SharedContent(text: "Hi"), store: store).previews.dots == 384)
    }

    /// Each form page is drawn by the real renderer at the sheet's dots, with
    /// its fields in those dots; photos are dithered at them.
    @Test(arguments: [576, 384])
    func pagesAndPhotosAreDrawnAtTheDots(_ dots: Int) async throws {
        let previews = CoverPreviews(dots: dots)
        let input = CoverInput(toName: "NICHOLAS", toNumber: "+141****0142", fromName: "MARGOT", fromNumber: "+151****0188")
        previews.show(.form("standard"), input: input)
        var waited = 0
        while previews.sheets[.form("standard")] == nil && !previews.failed.contains(.form("standard")) && waited < 300 {
            try await Task.sleep(for: .milliseconds(100))
            waited += 1
        }
        let sheet = try #require(previews.sheets[.form("standard")])
        #expect(sheet.fields.width == Double(dots))
        let top = try #require(sheet.top?.cgImage)
        #expect(top.width == dots)
        let message = try #require(sheet.fields.message)
        #expect(message.box.x + message.box.w <= Double(dots))
        // The message's Integer Roboto Flex 13 at 384 is 20 at 576.
        #expect(message.style.pixel == SheetFields.pixelSize(board: 13, dots: dots))

        #expect(CoverSheet(bare: dots).fields.width == Double(dots))

        let photo = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 600)).image { ctx in
            UIColor.gray.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
        }
        let attached = SharedContent.Photo(source: photo)
        #expect(previews.dots(of: attached) == nil)
        waited = 0
        while previews.dots(of: attached) == nil && waited < 100 {
            try await Task.sleep(for: .milliseconds(100))
            waited += 1
        }
        let dithered = try #require(previews.dots(of: attached)?.cgImage)
        #expect(dithered.width == dots)
        #expect(dithered.height == dots * 2 / 3)
    }
}
