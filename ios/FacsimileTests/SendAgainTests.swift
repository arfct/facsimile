import Foundation
import Testing
import UIKit
@testable import Facsimile

/// SEND AGAIN (docs/plans/2026-12-29-forward-and-resend.md, step 1): a sent
/// fax posted again as it was, under new IDs. Requests go to a stand-in server on
/// 127.0.0.1.
@MainActor
@Suite(.serialized)
struct SendAgainTests {
    /// Not what `Payload` would write today: a payload rebuilt would differ.
    private let html = "<article data-form=\"stamp\"  data-checks=\"reply\">\n<h1>Bars &amp; caf\u{E9}</h1>\n<p>cafe\u{301} \u{1F4E0}</p><img src=\"photo:0\" data-dither=\"atkinson\"><img src=\"photo:1\">\n</article>\n"

    private let answer = #"{"ref":"FX-000002","transmissions":[]}"#

    /// `port` is the stand-in server's; none answers on port 1.
    private func tempStore(port: UInt16 = 1) throws -> FaxStore {
        let store = FaxStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("again-\(UUID().uuidString)", isDirectory: true))
        try store.saveConfig(MachineConfig(server: "http://127.0.0.1:\(port)", name: "Margot", number: "+15105550142",
                                           machineID: "m", token: "t", handle: "4M8RZT2KQB"))
        return store
    }

    /// A JPEG over 576 pixels wide: encoding it again would change it.
    private func jpeg(_ gray: CGFloat) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 700, height: 200), format: format).image { ctx in
            UIColor(white: gray, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 700, height: 200))
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 50, y: 50, width: 300, height: 100))
        }
        return try #require(image.jpegData(compressionQuality: 0.9))
    }

    /// Two recipients and two photos, kept as `Sender` keeps a fax.
    private func kept(in store: FaxStore, status: DeliveryStatus = .waiting) throws -> (fax: SentFax, jpegs: [Data]) {
        let jpegs = [try jpeg(0.9), try jpeg(0.5)]
        let fax = SentFax(id: "first", ref: "FX-000001", sentAt: Date(timeIntervalSince1970: 1_800_000_000),
                          from: Party(name: "MARGOT", number: nil, handle: nil), photos: 2,
                          recipients: [SentRecipient(to: "~7K3M9QXA2F", name: "Dan", status: status),
                                       SentRecipient(to: "+14155550188", name: "Theo", status: status)])
        try store.saveSent(fax, html: html, jpegs: jpegs)
        return (fax, jpegs)
    }

    private func composer(_ fax: SentFax, store: FaxStore, phone: (any PhonePrinters)? = nil) throws -> Composer {
        let source = try #require(store.sentSource(fax))
        return Composer(content: SharedContent(), attachment: FaxAttachment(source: source),
                        recipient: fax.recipients.first?.recipient, store: store, phone: phone)
    }

    // MARK: The offer

    @Test func offeredInEveryStateWhileTheSourceIsThere() throws {
        for status in DeliveryStatus.allCases {
            let store = try tempStore()
            let fax = try kept(in: store, status: status).fax
            #expect(store.hasSentSource(fax))
            #expect(store.sentSource(fax) != nil)
        }
    }

    @Test func notOfferedWhenTheSourceIsGone() throws {
        let store = try tempStore()
        let fax = try kept(in: store).fax
        try FileManager.default.removeItem(at: store.sentPhotoURL(fax, index: 1))
        #expect(!store.hasSentSource(fax))
        #expect(store.sentSource(fax) == nil)

        let other = try tempStore()
        let bare = try kept(in: other).fax
        try FileManager.default.removeItem(at: other.sentHTMLURL(bare))
        #expect(!other.hasSentSource(bare))
        #expect(other.sentSource(bare) == nil)
    }

    // MARK: TO

    @Test func recipientIsTheFirstAndCanBeChanged() throws {
        let store = try tempStore()
        // The last recipient faxed is not the one offered.
        store.rememberRecipient(Recipient(name: "June", number: "+14155550199"))
        let fax = try kept(in: store).fax
        let c = try composer(fax, store: store)
        #expect(c.recipient == Recipient(person: "7K3M9QXA2F", name: "Dan"))
        #expect(c.recipient?.address == "~7K3M9QXA2F")
        #expect(c.toLabel == "DAN ~7K3M9QXA2F")
        #expect(c.canSend)
        c.pick(try #require(fax.recipients[1].recipient))
        #expect(c.recipient == Recipient(name: "Theo", number: "+14155550188"))
    }

    // MARK: What is sent

    @Test func postsTheStoredBytesUnderNewIDs() async throws {
        let server = try await FakeIpp.api(answer)
        defer { server.stop() }
        let store = try tempStore(port: server.port)
        let (fax, jpegs) = try kept(in: store)
        let c = try composer(fax, store: store)
        c.pick(try #require(fax.recipients[1].recipient))
        await c.send()
        FaxLineSound.shared.stop()
        #expect(c.state == .sent(ref: "FX-000002"))

        let requests = server.calls
        try #require(requests.map(\.method) == ["PUT", "PUT", "POST"])
        #expect(requests.prefix(2).map(\.body) == jpegs)
        let body = try #require(try JSONSerialization.jsonObject(with: requests[2].body) as? [String: Any])
        // Compared as bytes: `==` on String takes the two ways to write é as one.
        #expect((body["html"] as? String).map { Data($0.utf8) } == Data(html.utf8))
        #expect(body["to"] as? [String] == ["+14155550188"])
        #expect(body["machines"] == nil)
        let photos = try #require(body["photos"] as? [String])
        #expect(requests.prefix(2).map(\.path) == photos.map { "/api/v1/photos/\($0)" })
        #expect(Set(photos).count == 2)
        let id = try #require(body["id"] as? String)
        #expect(UUID(uuidString: id) != nil)
        #expect(id != fax.id)

        // A record of its own; the first is as it was.
        let sent = store.listSent()
        #expect(sent.count == 2)
        #expect(sent.first { $0.id == fax.id } == fax)
        let again = try #require(sent.first { $0.id == id })
        #expect(again.ref == "FX-000002")
        #expect(again.recipients.map(\.to) == ["+14155550188"])
        #expect(try Data(contentsOf: store.sentHTMLURL(again)) == Data(html.utf8))
        #expect(store.sentSource(again)?.photos.map(\.data) == jpegs)
    }

    @Test func goesToAnotherMachineOfMine() async throws {
        let server = try await FakeIpp.api(answer)
        defer { server.stop() }
        let store = try tempStore(port: server.port)
        let c = try composer(try kept(in: store).fax, store: store)
        let config = try #require(c.config)
        c.pick(device: .machine(OwnMachine(id: "kitchen", name: "Kitchen", kind: "bridge", number: config.number)), config: config)
        await c.send()
        FaxLineSound.shared.stop()
        #expect(c.state == .sent(ref: "FX-000002"))
        let post = try #require(server.calls.last)
        let body = try #require(try JSONSerialization.jsonObject(with: post.body) as? [String: Any])
        #expect(body["machines"] as? [String] == ["kitchen"])
        #expect(body["to"] as? [String] == [config.number])
        #expect((body["html"] as? String).map { Data($0.utf8) } == Data(html.utf8))
    }

    @Test func aFailureKeepsNothing() async throws {
        let server = try await FakeIpp.api(#"{"error":"unclaimed"}"#, status: "404 Not Found")
        defer { server.stop() }
        let store = try tempStore(port: server.port)
        var fax = try kept(in: store).fax
        fax.photos = 0
        let c = try composer(fax, store: store)
        await c.send()
        #expect(c.state == .failed("NO MACHINE ANSWERS TO ~7K3M9QXA2F."))
        #expect(server.calls.map(\.path) == ["/api/v1/faxes"])
        #expect(store.listSent().count == 1)
    }

    @Test func printsHereWithNothingSent() async throws {
        let server = try await FakeIpp.api(answer)
        defer { server.stop() }
        let store = try tempStore(port: server.port)
        let (fax, jpegs) = try kept(in: store)
        let phone = StubPhone()
        let c = try composer(fax, store: store, phone: phone)
        let printer = MyselfDevice.printer(LocalPrinter(id: UUID(), name: "Kitchen", enabled: true))
        c.pick(device: printer, config: try #require(c.config))
        await c.send()
        #expect(c.state == .printed("PRINTED"))
        #expect(server.requests.isEmpty)
        #expect(phone.printed == [printer])
        let saved = try #require(phone.kept.first)
        let source = try #require(store.source(id: saved.id))
        #expect((source.transmission["html"] as? String).map { Data($0.utf8) } == Data(html.utf8))
        #expect(source.transmission["self"] as? Bool == true)
        #expect(source.photos == jpegs.map { FaxSource.Photo(data: $0, type: "image/jpeg") })
        // Not kept in SENT, as it was not sent.
        #expect(store.listSent().map(\.id) == [fax.id])
    }

    // MARK: What the sheet shows

    @Test func drawnAsItPrintsNow() throws {
        let store = try tempStore()
        let c = try composer(try kept(in: store).fax, store: store)
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        let t = CoverInput(composer: c).transmission(html: html, photos: 2, date: now)
        #expect(t["html"] as? String == html)
        #expect(t["photos"] as? Int == 2)
        #expect(t["date"] as? String == ISO8601DateFormatter().string(from: now))
        #expect((t["from"] as? [String: Any])?["name"] as? String == "MARGOT")
        #expect((t["to"] as? [String: Any])?["name"] as? String == "DAN")
        #expect((t["to"] as? [String: Any])?["number"] as? String == "~7K3M9QXA2F")
        #expect(t["self"] == nil)
        #expect(CoverInput(composer: c).transmission(html: html, photos: 2, isSelf: true, date: now)["self"] as? Bool == true)
    }

    @Test func drawsTheLockedFax() async throws {
        let store = try tempStore()
        let c = try composer(try kept(in: store).fax, store: store)
        await c.previews.draw(try #require(c.attachment), input: CoverInput(composer: c), isSelf: false)
        #expect(c.previews.attachedProblem == nil)
        let whole = try #require(c.previews.attached)
        #expect(Int(whole.size.width) == c.previews.dots)
        // To MYSELF it is the content alone, with no form: shorter.
        await c.previews.draw(try #require(c.attachment), input: CoverInput(composer: c), isSelf: true)
        #expect(try #require(c.previews.attached).size.height < whole.size.height)
    }
}

/// This phone's printers, recording what is kept and printed.
@MainActor
final class StubPhone: PhonePrinters {
    var localPrinters: [LocalPrinter] = []
    var nearbyPrinters: [NearbyPrinter] = []
    var searchingNearby = false
    var kept: [SavedFax] = []
    var printed: [MyselfDevice] = []

    func startNearby() {}
    func stopNearby() {}
    func keep(_ fax: SavedFax) { kept.append(fax) }
    func printSelf(_ fax: SavedFax, on device: MyselfDevice) async throws { printed.append(device) }
}

extension FakeIpp {
    /// The same stand-in on 127.0.0.1, answering the API: `body` to every request.
    static func api(_ body: String, status: String = "200 OK") async throws -> FakeIpp {
        try await FakeIpp(Array("HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8))
    }

    /// Each request's method, path, content type and body.
    var calls: [(method: String, path: String, type: String?, body: Data)] {
        requests.compactMap { bytes in
            let data = Data(bytes)
            guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
            let head = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let line = head[0].split(separator: " ")
            let type = head.first { $0.lowercased().hasPrefix("content-type: ") }.map { String($0.dropFirst(14)) }
            guard line.count > 1 else { return nil }
            return (String(line[0]), String(line[1]), type, Data(data[end.upperBound...]))
        }
    }
}
