import Foundation
import Testing
import UIKit
@testable import Facsimile

/// FORWARD, and SEND AGAIN under a cover (docs/plans/2026-12-29-forward-and-resend.md,
/// step 3). Requests go to a stand-in server on 127.0.0.1. The payload itself
/// is `AttachedPayloadTests`.
@MainActor
@Suite(.serialized)
struct ForwardTests {
    private let html = "<article data-form=\"stamp\"><h1>Dinner</h1><p>Saturday.</p><img src=\"photo:0\" data-dither=\"dbs\"><img src=\"photo:1\"></article>"
    private let answer = #"{"ref":"FX-000009","transmissions":[]}"#
    private let june = Recipient(name: "June", number: "+15555550199")

    /// `port` is the stand-in server's; none answers on port 1.
    private func tempStore(port: UInt16 = 1) throws -> FaxStore {
        let store = FaxStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("forward-\(UUID().uuidString)", isDirectory: true))
        try store.saveConfig(MachineConfig(server: "http://127.0.0.1:\(port)", name: "Nicholas", number: "+15555550142",
                                           machineID: "m", token: "t", handle: "9QXA27K3MF"))
        return store
    }

    private func image(_ gray: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 700, height: 200), format: format).image { ctx in
            UIColor(white: gray, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 700, height: 200))
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 50, y: 50, width: 300, height: 100))
        }
    }

    /// A received fax, its first photo a PNG.
    private func received(html: String? = nil, photos: Int = 2) throws -> FaxSource {
        let all = try (0..<photos).map { n in
            let image = image(0.9 - CGFloat(n) / 10)
            return n == 0 ? FaxSource.Photo(data: try #require(image.pngData()), type: "image/png")
                : FaxSource.Photo(data: try #require(image.jpegData(compressionQuality: 0.9)), type: "image/jpeg")
        }
        return FaxSource(transmission: [
            "id": "t1", "ref": "FX-000218", "date": "2026-12-12T17:14:00.000Z",
            "from": ["name": "MARGOT", "number": SentStatus.mask("+15555550188"), "handle": "7K3M9QXA2F"],
            "to": ["name": "NICHOLAS", "number": SentStatus.mask("+15555550142"), "handle": "9QXA27K3MF"],
            "html": html ?? self.html, "photos": photos,
        ], photos: all)
    }

    private func composer(_ source: FaxSource, kind: AttachedPayload.Kind = .forward, store: FaxStore,
                          phone: (any PhonePrinters)? = nil) -> Composer {
        Composer(content: SharedContent(), attachment: FaxAttachment(kind, source: source), store: store, phone: phone)
    }

    private func body(_ call: (method: String, path: String, type: String?, body: Data)?) throws -> [String: Any] {
        let data = try #require(call).body
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: The offer, and TO

    @Test func offeredOnlyWithItsSource() throws {
        let store = try tempStore()
        try store.saveFax(id: "new", png: Data([1]), width: 384, height: 10, ref: nil, from: nil, date: nil, source: received())
        try store.saveFax(id: "old", png: Data([1]), width: 384, height: 10, ref: nil, from: nil, date: nil)
        #expect(store.hasSource(id: "new"))
        #expect(!store.hasSource(id: "old"))
    }

    @Test func toStartsEmpty() async throws {
        let store = try tempStore()
        store.rememberRecipient(june)
        let c = composer(try received(), store: store)
        #expect(c.recipient == nil)
        #expect(c.toLabel == nil)
        #expect(!c.canSend)
        await c.send()
        #expect(c.state == .editing)
        c.pick(june)
        #expect(c.canSend)
        // A fax typed or sent again still opens on the last recipient.
        #expect(composer(try received(), kind: .again, store: store).recipient == june)
        #expect(Composer(content: SharedContent(), store: store).recipient == june)
    }

    // MARK: What is sent

    @Test func postsTheAttachedPayload() async throws {
        let server = try await FakeIpp.api(answer)
        defer { server.stop() }
        let store = try tempStore(port: server.port)
        let source = try received()
        let c = composer(source, store: store)
        c.pick(june)
        await c.send()
        FaxLineSound.shared.stop()
        #expect(c.state == .sent(ref: "FX-000009"))

        let calls = server.calls
        try #require(calls.map(\.method) == ["PUT", "PUT", "POST"])
        // Unchanged, each as its own type.
        #expect(calls.prefix(2).map(\.body) == source.photos.map(\.data))
        #expect(calls.prefix(2).map(\.type) == ["image/png", "image/jpeg"])
        let body = try body(calls.last)
        let sent = try #require(body["html"] as? String)
        #expect(sent.hasPrefix("<article></article><article data-attached=\"forward\" data-form=\"stamp\" data-from=\"MARGOT\""))
        #expect(sent.contains("data-from-number=\"\(SentStatus.mask("+15555550188"))\""))
        #expect(!sent.contains("5555550"))
        #expect(body["to"] as? [String] == [june.number])

        // Kept whole, so SEND AGAIN posts the same bytes and types.
        let kept = try #require(store.listSent().first)
        #expect(kept.photoTypes == ["image/png", "image/jpeg"])
        let again = try #require(store.sentSource(kept))
        #expect(again.photos == source.photos)
        let content = try FaxAttachment(.again, source: again).content()
        #expect(content.html == sent)
        #expect(content.photos == source.photos)
    }

    @Test func aCoverGoesFirstWithItsPhotos() async throws {
        let server = try await FakeIpp.api(answer)
        defer { server.stop() }
        let store = try tempStore(port: server.port)
        let source = try received()
        let c = composer(source, store: store)
        c.pick(june)
        c.addCover()
        c.re = "DINNER"
        c.typed = "You should come too."
        c.content.photos = [.init(source: image(0.2))]
        await c.send()
        FaxLineSound.shared.stop()
        #expect(c.state == .sent(ref: "FX-000009"))
        let calls = server.calls
        try #require(calls.count == 4)
        #expect(calls.prefix(3).map(\.type) == ["image/jpeg", "image/png", "image/jpeg"])
        #expect(calls[1].body == source.photos[0].data)
        #expect(calls[2].body == source.photos[1].data)
        let sent = try #require(try body(calls.last)["html"] as? String)
        let articles = sent.components(separatedBy: "<article data-attached=")
        try #require(articles.count == 2)
        let form = try #require(c.form.dataForm)
        #expect(articles[0].hasPrefix("<article data-form=\"\(form)\">"))
        #expect(articles[0].contains("<h1>DINNER</h1>"))
        #expect(articles[0].contains("photo:0"))
        #expect(articles[1].contains("<img src=\"photo:1\" data-dither=\"dbs\"><img src=\"photo:2\">"))
    }

    @Test func sendAgainUnderACover() throws {
        let store = try tempStore()
        let source = try received()
        let c = composer(source, kind: .again, store: store)
        // As step 1, until there is a cover with something in it.
        #expect(try c.outgoing().html == html)
        c.addCover()
        #expect(try c.outgoing().html.contains("<article data-attached=\"again\""))
        c.form = .none
        #expect(c.coverIsEmpty)
        #expect(try c.outgoing().html == html)
        c.typed = "Again."
        #expect(try c.outgoing().html.hasPrefix("<article>\n<p>Again.</p>\n</article><article data-attached=\"again\""))
        c.removeCover()
        #expect(try c.outgoing().html == html)
        #expect(try c.outgoing().photos == source.photos)
    }

    @Test func tooLargeIsNotSent() async throws {
        let server = try await FakeIpp.api(answer)
        defer { server.stop() }
        let store = try tempStore(port: server.port)
        let c = composer(try received(html: "<article><p>\(String(repeating: "W", count: 16_300))</p></article>"), store: store)
        c.pick(june)
        await c.send()
        FaxLineSound.shared.stop()
        #expect(c.state == .failed("NOT SENT. ATTACHED FAX OVER 16 KB"))
        #expect(server.calls.isEmpty)
        #expect(store.listSent().isEmpty)
    }

    // MARK: The cover

    @Test func addAndRemoveCover() throws {
        let c = composer(try received(), store: try tempStore())
        #expect(!c.hasCover)
        #expect(!c.hasSheet)
        c.addCover()
        #expect(c.hasSheet)
        #expect(c.form == FaxForm.all.first { $0 != .none })
        c.form = .none
        c.typed = "Kept."
        c.removeCover()
        #expect(!c.hasSheet)
        #expect(try c.outgoing().html.hasPrefix("<article></article>"))
        // As it was left, NONE included.
        c.addCover()
        #expect(c.form == .none)
        #expect(c.typed == "Kept.")
    }

    @Test func photosShareTheLimit() throws {
        let store = try tempStore()
        for (attached, limit) in [(0, 4), (4, 4), (5, 3), (7, 1), (8, 0)] {
            let c = composer(try received(photos: attached), store: store)
            #expect(c.photosLeft == limit)
        }
        let c = composer(try received(photos: 6), store: store)
        c.content.photos = [.init(source: image(0.2))]
        #expect(c.photosLeft == 1)
        #expect(Composer(content: SharedContent(), store: store).photosLeft == 4)
    }

    // MARK: What the sheet shows

    /// Under the cover the sheet shows the very rows that print.
    @Test func drawnAsItPrints() async throws {
        let c = composer(try received(), store: try tempStore())
        c.pick(june)
        c.addCover()
        c.typed = "You should come too."
        #expect(CoverInput(composer: c).pages == 2)
        let key = AttachedKey(composer: c)
        #expect(key.covered)
        await c.previews.draw(try #require(c.attachment), input: key.input, isSelf: false, covered: true)
        #expect(c.previews.attachedProblem == nil)
        let shown = try #require(c.previews.attached)

        func bitmap(_ t: [String: Any], _ photos: [String]) async throws -> Threshold.Bitmap {
            try await FaxRenderer.shared.render(transmission: t, photos: photos, dots: c.previews.dots).bitmap
        }
        let content = try c.outgoing()
        let whole = try await bitmap(CoverInput(composer: c).transmission(html: content.html, photos: content.photos.count, date: c.previews.date),
                                     content.dataURLs)
        let rows = Int(shown.size.height), width = whole.width
        #expect(rows > 100 && rows < whole.height)
        let cg = try #require(shown.cgImage)
        let drawn = try #require(Threshold.bitmap(from: cg, width: width, height: rows))
        #expect(drawn.pixels == Array(whole.pixels.suffix(rows * width)))

        // The cover's header line, with its page of pages.
        let cover = try await bitmap(CoverInput(composer: c).transmission(form: c.form, date: c.previews.date), [])
        let head = 24 * width
        #expect(cover.pixels.prefix(head).contains(0))
        #expect(Array(cover.pixels.prefix(head)) == Array(whole.pixels.prefix(head)))
    }

    @Test func aChainCountsItsPages() throws {
        let chain = html + "<article data-attached=\"forward\" data-from=\"IRIS\"><p>First.</p></article>"
        #expect(FaxAttachment(.forward, source: try received(html: chain)).pages == 2)
        #expect(FaxAttachment(.forward, source: try received()).pages == 1)
    }

    // MARK: MYSELF

    @Test func printsHereWithNoHeader() async throws {
        let store = try tempStore()
        let phone = StubPhone()
        let source = try received()
        let c = composer(source, store: store, phone: phone)
        c.addCover()
        c.typed = "Milk."
        c.pick(device: .onScreen, config: try #require(c.config))
        await c.send()
        #expect(c.state == .printed("PRINTED"))
        let saved = try #require(phone.kept.first)
        let kept = try #require(store.source(id: saved.id))
        #expect(kept.transmission["self"] as? Bool == true)
        #expect((kept.transmission["html"] as? String)?.hasPrefix("<article>\n<p>Milk.</p>") == true)
        #expect(kept.photos == source.photos)
        // The same to somebody else has two header lines and the label more.
        var other = kept.transmission
        other["self"] = nil
        let headed = try await FaxRenderer.shared.render(transmission: other, photos: kept.dataURLs)
        #expect(saved.height < headed.bitmap.height)
        #expect(store.listSent().isEmpty)
    }
}
