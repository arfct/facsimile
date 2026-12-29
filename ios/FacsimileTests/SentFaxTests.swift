import Foundation
import Testing
@testable import Facsimile

struct SentFaxTests {
    private func tempStore() -> FaxStore {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sent-\(UUID().uuidString)", isDirectory: true)
        return FaxStore(root: url)
    }

    private func fax(_ id: String, at: Date, photos: Int = 0, recipients: [SentRecipient]? = nil) -> SentFax {
        SentFax(id: id, ref: "FX-\(id)", sentAt: at, from: Party(name: "MARGOT", number: "+151****0142", handle: "4M8RZT2KQB"),
                photos: photos, recipients: recipients ?? [SentRecipient(to: "+14155550188", name: "Dan", status: .waiting)])
    }

    @Test func savesAndListsWithFiles() throws {
        let store = tempStore()
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        try store.saveSent(fax("b", at: t.addingTimeInterval(60), photos: 2), html: "<article><p>two</p></article>", jpegs: [Data([1]), Data([2])])
        try store.saveSent(fax("a", at: t), html: "<article><p>one</p></article>", jpegs: [])
        let list = store.listSent()
        #expect(list.map(\.id) == ["a", "b"])
        #expect(list[1].photos == 2)
        #expect(store.sentHTML(list[1]) == "<article><p>two</p></article>")
        #expect(try Data(contentsOf: store.sentPhotoURL(list[1], index: 1)) == Data([2]))
        #expect(list[0].recipients.first?.status == .waiting)
        #expect(!list[0].isRendered)
    }

    @Test func updateKeepsOneRecord() throws {
        let store = tempStore()
        var f = fax("x", at: Date())
        try store.saveSent(f, html: "<article></article>", jpegs: [])
        f.width = 384
        f.height = 500
        f.recipients[0].status = .ok
        try store.updateSent(f)
        let list = store.listSent()
        #expect(list.count == 1)
        #expect(list[0].isRendered)
        // DELIVERED: every transmission done, the receipts still to ask.
        #expect(list[0].isDelivered)
        #expect(!list[0].isSettled)
    }

    @Test func prunesOldestPastTheLimit() throws {
        let store = tempStore()
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        for i in 0..<5 {
            try store.saveSent(fax("f\(i)", at: t.addingTimeInterval(Double(i)), photos: 1), html: "<article></article>", jpegs: [Data([9])], limit: 3)
        }
        let list = store.listSent()
        #expect(list.map(\.id) == ["f2", "f3", "f4"])
        #expect(!FileManager.default.fileExists(atPath: store.sentPhotoURL(fax("f0", at: t), index: 0).path))
        #expect(!FileManager.default.fileExists(atPath: store.sentHTMLURL(fax("f1", at: t)).path))
        try store.removeAllSent()
        #expect(store.listSent().isEmpty)
    }

    @Test func initialStatusFromSendResponse() {
        let response = [APIClient.RecipientResult(to: "+14155550188", status: 201, error: nil),
                        APIClient.RecipientResult(to: "~7K3M9QXA2F", status: 404, error: "unclaimed")]
        let r = SentStatus.initial(addresses: ["+14155550188", "~7k3m9qxa2f"], names: ["Dan"], response: response)
        #expect(r.map(\.status) == [.waiting, .unclaimed])
        #expect(r[0].name == "Dan")
        #expect(r[1].name == nil)
        // A repeated send has no recipients: all waiting.
        #expect(SentStatus.initial(addresses: ["+14155550188"], names: [], response: []).map(\.status) == [.waiting])
        // 202: nobody has claimed the address yet; the server holds the fax for it.
        let held = [APIClient.RecipientResult(to: "+14155550199", status: 202, error: nil)]
        #expect(SentStatus.initial(addresses: ["+14155550199"], names: [], response: held).map(\.status) == [.waiting])
    }

    @Test func parsesSendResponseRecipients() {
        let body: [String: Any] = ["recipients": [["to": "+14155550188", "status": 201], ["to": "a@b.co", "status": 404, "error": "unclaimed"]]]
        let r = APIClient.recipients(body["recipients"])
        #expect(r == [APIClient.RecipientResult(to: "+14155550188", status: 201, error: nil),
                      APIClient.RecipientResult(to: "a@b.co", status: 404, error: "unclaimed")])
    }

    @Test func aggregatesTransmissions() {
        #expect(SentStatus.aggregate([]) == nil)
        #expect(SentStatus.aggregate([("queued", nil)]) == .waiting)
        #expect(SentStatus.aggregate([("queued", nil), ("sent", nil)]) == .sending)
        #expect(SentStatus.aggregate([("done", "OK"), ("sent", nil)]) == .ok)
        #expect(SentStatus.aggregate([("done", "OK"), ("done", "OK")]) == .ok)
        #expect(SentStatus.aggregate([("done", "OK"), ("done", "FAIL")]) == .ok)
        #expect(SentStatus.aggregate([("queued", nil), ("done", "FAIL")]) == .waiting)
        #expect(SentStatus.aggregate([("done", "FAIL"), ("done", "FAIL")]) == .fail)
    }

    @Test func appliesReport() throws {
        let f = fax("r", at: Date(), recipients: [
            SentRecipient(to: "+14155550188", name: nil, status: .waiting),
            SentRecipient(to: "~7K3M9QXA2F", name: "Margot", status: .waiting),
            SentRecipient(to: "a@b.co", name: nil, status: .unclaimed),
        ])
        let report = """
        {"id":"r","ref":"FX-000001","transmissions":[
          {"id":"t1","to":"+14155550188","start":null,"duration":null,"state":"done","result":"OK","reason":null,"attempts":1},
          {"id":"t2","to":"+14155550188","start":null,"duration":null,"state":"sent","result":null,"reason":null,"attempts":1},
          {"id":"t3","to":"~7K3M9QXA2F","start":null,"duration":null,"state":"done","result":"OK","reason":null,"attempts":2}
        ]}
        """
        let next = SentStatus.applying(report: Data(report.utf8), to: f)
        #expect(next.recipients.map(\.status) == [.ok, .ok, .unclaimed])
        #expect(next.checkedAt != nil)
        // Junk leaves the statuses alone.
        #expect(SentStatus.applying(report: Data("nope".utf8), to: f).recipients == f.recipients)
    }

    @Test func goneMeansOKWithinTheHold() {
        let now = Date()
        let f = fax("g", at: now.addingTimeInterval(-3600), recipients: [
            SentRecipient(to: "+14155550188", name: nil, status: .sending),
            SentRecipient(to: "+14155550123", name: nil, status: .unclaimed),
        ])
        #expect(SentStatus.applyingGone(to: f, now: now).recipients.map(\.status) == [.ok, .unclaimed])
        let old = fax("o", at: now.addingTimeInterval(-SentStatus.hold - 10))
        #expect(SentStatus.applyingGone(to: old, now: now).recipients.map(\.status) == [.ended])
        #expect(SentStatus.worthAsking(f, now: now))
        #expect(SentStatus.expired(f, now: now) == nil)
        let older = fax("p", at: now.addingTimeInterval(-SentStatus.hold - SentStatus.slack - 1))
        #expect(!SentStatus.worthAsking(older, now: now))
        #expect(SentStatus.expired(older, now: now)?.recipients.map(\.status) == [.ended])
    }

    @Test func masksAsTheServerDoes() {
        #expect(SentStatus.mask("+15105550142") == "+151****0142")
        #expect(SentStatus.mask("+1234567") == "+1234567")
        #expect(SentStatus.mask("margot@example.com") == "m***@example.com")
        #expect(SentStatus.mask("~7K3M9QXA2F") == "~7K3M9QXA2F")
    }

    @Test func transmissionForTheRenderer() {
        let f = fax("t", at: Date(timeIntervalSince1970: 1_800_000_000), photos: 1, recipients: [
            SentRecipient(to: "+14155550188", name: "Dan", status: .ok),
        ])
        let t = SentStatus.transmission(for: f, html: "<article></article>")
        #expect(t["ref"] as? String == "FX-t")
        #expect(t["photos"] as? Int == 1)
        #expect((t["from"] as? [String: Any])?["handle"] as? String == "4M8RZT2KQB")
        #expect((t["to"] as? [String: Any])?["name"] as? String == "DAN")
        #expect((t["to"] as? [String: Any])?["number"] as? String == "+141****0188")
        #expect(t["date"] as? String == "2027-01-15T08:00:00Z")
    }

    @Test func statusLabelsAreCapsAndFinality() {
        #expect(DeliveryStatus.allCases.allSatisfy { $0.label == $0.label.uppercased() })
        #expect(DeliveryStatus.allCases.filter(\.isFinal) == [.unclaimed, .ok, .viewed, .printed, .fail, .ended])
        #expect(SentRecipient(to: "~7k3m9qxa2f", name: nil, status: .ok).display == "~7K3M9QXA2F")
        #expect(SentRecipient(to: "+14155550188", name: "Dan", status: .ok).display == "DAN +1 415 555 0188")
    }
}
