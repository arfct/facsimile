import Foundation
import Testing
import UIKit
@testable import Facsimile

/// The compose sheet's inline fields: where they are and what is sent.
@MainActor
struct SheetFieldsTests {
    private func template(_ form: FaxForm) throws -> String {
        let folder = try #require(RendererPackage.bundledFolder)
        return try String(contentsOf: folder.appendingPathComponent("forms/\(form.id).html"), encoding: .utf8)
    }

    /// The bundled manifest's checks and RE line for each form say what its
    /// template has.
    @Test(arguments: RendererPackage.bundledFolder.flatMap(RendererPackage.manifest(in:))?.faxForms ?? [])
    func formsNameTheirTemplatesSlots(form: FaxForm) throws {
        let html = try template(form)
        let found = html.matches(of: /data-check="([a-z-]+)"/).map { String($0.1) }
        #expect(form.checks == found)
        #expect(form.printsRE == html.contains("data-slot=\"re\""))
    }

    @Test func noFormHasNoChecks() {
        #expect(FaxForm.none.checks.isEmpty)
        #expect(FaxForm.none.printsRE)
    }

    @Test func payloadCarriesTheFormsChecksInItsOrder() {
        let html = Payload.html(form: .form("standard"), re: nil, message: "Hi", photos: [], checks: ["reply", "urgent", "shred"])
        #expect(html.hasPrefix("<article data-form=\"standard\" data-checks=\"urgent reply\">"))
        #expect(Payload.html(form: .form("standard"), re: nil, message: "Hi", photos: []).hasPrefix("<article data-form=\"standard\">"))
        #expect(Payload.html(form: .form("light"), re: nil, message: "Hi", photos: [], checks: ["reply"]).hasPrefix("<article data-form=\"light\">"))
        #expect(Payload.html(form: .none, re: nil, message: "Hi", photos: [], checks: ["reply"]).hasPrefix("<article>\n"))
    }

    @Test func pageIsDrawnWithABlankREAndMessage() {
        let input = CoverInput(toName: "B", checks: ["reply", "keep"])
        let standard = input.html(form: .form("standard"))
        #expect(standard.contains("<h1>\(CoverInput.blankRE)</h1>"))
        #expect(standard.contains("data-checks=\"reply\""))
        #expect(standard.contains("<p>\(Payload.blank)</p>"))
        #expect(!input.html(form: .none).contains("<p>"))
        // No RE row to keep on a form without one, or on a sheet with no form.
        #expect(!input.html(form: .form("phone")).contains("<h1>"))
        #expect(!input.html(form: .none).contains("<h1>"))
    }

    @Test func aPageRedrawsOnlyForItsOwnChecks() {
        let a = CoverInput(toName: "B", checks: ["keep"])
        let b = CoverInput(toName: "B", checks: ["keep", "urgent"])
        #expect(a.narrowed(to: .form("stamp")) == b.narrowed(to: .form("stamp")))
        #expect(a.narrowed(to: .form("standard")) != b.narrowed(to: .form("standard")))
        #expect(a.narrowed(to: .form("light")).checks.isEmpty)
    }

    @Test func pagesNearTheOneShown() {
        let list = ["a", "b", "c", "d"].map { FaxForm(id: $0, label: $0) }
        let (a, b, c, d) = (list[0], list[1], list[2], list[3])
        #expect(CoverPreviews.near(a, in: list) == [a, b])
        #expect(CoverPreviews.near(b, in: list) == [b, c, a])
        #expect(CoverPreviews.near(d, in: list) == [d, c])
        // A form not in the list draws alone with the first.
        #expect(CoverPreviews.near(FaxForm(id: "x", label: "X"), in: list).first?.id == "x")
    }

    private func slot(y: Double, h: Double) -> SheetFields.Slot {
        SheetFields.Slot(box: .init(x: 8, y: y, w: 368, h: h), style: SheetFields.messageStyle)
    }

    @Test func contentLengthensTheSheet() {
        let f = SheetFields(width: 384, height: 500, message: slot(y: 300, h: 0))
        #expect(f.cut == 300)
        #expect(f.resume(content: 0) == 300)
        #expect(f.resume(content: 90) == 300)
        #expect(f.height(content: 0) == 500)
        #expect(f.height(content: 90) == 590)
    }

    /// A box with a minimum height fills before the sheet grows.
    @Test func contentFillsSlackFirst() {
        let f = SheetFields(width: 384, height: 500, message: slot(y: 300, h: 0), slack: 100)
        #expect(f.resume(content: 40) == 340)
        #expect(f.height(content: 40) == 500)
        #expect(f.height(content: 100) == 500)
        #expect(f.resume(content: 160) == 400)
        #expect(f.height(content: 160) == 560)
        // The line drawn in the box is not slack: the content takes its place first.
        let lined = SheetFields(width: 384, height: 500, message: slot(y: 300, h: 20), slack: 80)
        #expect(lined.resume(content: 20) == 320)
        #expect(lined.height(content: 20) == 500)
        #expect(lined.height(content: 160) == 560)
    }

    @Test func noMessageSlotIsAllTop() {
        let f = SheetFields(width: 384, height: 200)
        #expect(f.cut == 200)
        #expect(f.height(content: 50) == 250)
        #expect(f.fillRow(pixels: [UInt8](repeating: 255, count: 384 * 200), width: 384, height: 200) == nil)
    }

    @Test func boxesUnderTheMessageMoveWithIt() {
        let f = SheetFields(width: 384, height: 500, message: slot(y: 300, h: 4))
        let above = f.place(.init(x: 0, y: 120, w: 10, h: 10))
        let under = f.place(.init(x: 0, y: 350, w: 10, h: 10))
        #expect(above.part == .top && above.y == 120)
        #expect(under.part == .bottom && under.y == 46)
    }

    @Test func bareSheetIsThePaddingAlone() {
        let f = SheetFields.bare(dots: 384)
        #expect(f.width == 384 && f.height == 32)
        #expect(f.message?.box == .init(x: 8, y: 12, w: 368, h: 0))
        #expect(f.height(content: 100) == 132)
        #expect(f.re == nil && f.checks.isEmpty && f.to.isEmpty)
        let wide = SheetFields.bare(dots: 576)
        #expect(wide.message?.box == .init(x: 12, y: 18, w: 552, h: 0))
        #expect(wide.message?.style.line == 30)
    }

    /// Borders either side of the message carry down; lettering above it does not.
    @Test func fillRowKeepsWhatIsBlackAboveAndUnder() {
        let w = 8, h = 6
        var px = [UInt8](repeating: 255, count: w * h)
        func black(_ x: Int, _ y: Int) { px[y * w + x] = 0 }
        for y in 0..<h { black(0, y); black(7, y) }
        black(3, 1)
        black(5, 4)
        let f = SheetFields(width: 8, height: 6, message: .init(box: .init(x: 1, y: 2, w: 6, h: 2), style: SheetFields.messageStyle))
        #expect(f.fillRow(pixels: px, width: w, height: h) == [0, 255, 255, 255, 255, 255, 255, 0])
        let white = [UInt8](repeating: 255, count: w * h)
        #expect(f.fillRow(pixels: white, width: w, height: h) == nil)
    }

    @Test func decodesWhatThePageReports() throws {
        let json = """
        {"width":384,"height":420,"slack":96,"checks":[{"name":"urgent","label":"URGENT","box":{"x":8,"y":300,"w":180,"h":14},"on":true}],
         "to":[{"x":8,"y":120,"w":368,"h":22}],
         "message":{"box":{"x":16,"y":200,"w":352,"h":0},"style":{"size":13,"line":20,"weight":400,"mono":true,"white":false,"align":"left","upper":false}},
         "re":{"box":{"x":40,"y":160,"w":336,"h":20},"style":{"size":15,"line":20,"weight":700,"mono":true,"white":false,"align":"right","upper":true}}}
        """
        let f = try #require(SheetFields.decode(json))
        #expect(f.slack == 96)
        #expect(f.checks.first?.name == "urgent" && f.checks.first?.on == true)
        #expect(f.re?.style.align == "right")
        #expect(f.to.count == 1)
        #expect(SheetFields.decode("{}") == nil)
    }

    @Test func photoPrintsAtThePreviewsWidth() {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 600)).image { _ in }
        #expect(SheetPhoto.size(of: image, width: 384) == CGSize(width: 384, height: 256))
        #expect(SheetPhoto.size(of: image, width: 576) == CGSize(width: 576, height: 384))
    }

    /// What another app shared is the message to start with, and can be typed over.
    @Test func sharedTextStartsTheMessage() {
        let composer = Composer(content: SharedContent(text: "Hello", url: URL(string: "https://example.com/a")))
        #expect(composer.typed == composer.content.message)
        #expect(!composer.typed.isEmpty)
        composer.typed = "Changed"
        #expect(composer.message == "Changed")
        composer.toggle(check: "reply")
        #expect(composer.checks == ["reply"])
        composer.toggle(check: "reply")
        #expect(composer.checks.isEmpty)
    }
}
