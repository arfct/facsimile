import Foundation
import Testing
import UIKit
@testable import Facsimile

/// The phone shows a sheet in SD, or in HD with HD PREVIEWS on (`PreviewDots`).
@MainActor
@Suite(.serialized)
struct PreviewDotsTests {
    private func tempStore() -> FaxStore {
        FaxStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("preview-dots-\(UUID().uuidString)", isDirectory: true))
    }

    @Test func sdUnlessTurnedOn() {
        let store = tempStore()
        #expect(!store.hdPreviews && store.previewDots == 384)
        store.saveHDPreviews(true)
        #expect(store.hdPreviews && store.previewDots == 576)
        store.saveHDPreviews(false)
        #expect(!store.hdPreviews && store.previewDots == 384)
    }

    /// A 576-dot default printer no longer widens the sheet.
    @Test func theDefaultPrinterDoesNotSetTheDots() throws {
        let store = tempStore()
        let defaults = try #require(UserDefaults(suiteName: "preview-dots-\(UUID().uuidString)"))
        let nt = PrinterChoice(id: UUID(), name: "NT-861", profile: .nt861, dialect: .escpos)
        defaults.set(PrinterBook.encode([nt]), forKey: PrinterBook.key)
        defaults.set(nt.id.uuidString, forKey: PrinterBook.defaultKey)
        let machine = Machine(store: store, printer: PrinterService(defaults: defaults))
        #expect(Composer(content: SharedContent(text: "Hi"), store: store).previews.dots == 384)
        machine.setHDPreviews(true)
        #expect(Composer(content: SharedContent(text: "Hi"), store: store).previews.dots == 576)
        // Kept for the next launch.
        #expect(Machine(store: store, printer: PrinterService(defaults: defaults)).hdPreviews)
    }

    /// Rows drawn for a printer show as the dots they were packed from.
    @Test func packedRowsUnpack() {
        var pixels = [UInt8](repeating: 255, count: 576 * 2)
        for i in [0, 9, 575, 576 + 300] { pixels[i] = 0 }
        let bitmap = Threshold.Bitmap(width: 576, height: 2, pixels: pixels)
        #expect(PrintRows(bitmap: bitmap).bitmap.pixels == pixels)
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
