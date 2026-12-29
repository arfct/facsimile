import Foundation
import Testing
@testable import Facsimile

/// docs/plans/2026-12-20-viewed-printed.md: the sender's DELIVERED, VIEWED
/// and PRINTED, and what a recipient's phone reports.
struct ReceiptsTests {
    private func fax(_ recipients: [SentRecipient], at: Date = Date()) -> SentFax {
        SentFax(id: "f", ref: "FX-000001", sentAt: at, from: Party(name: "MARGOT", number: "+151****0142", handle: nil),
                photos: 0, recipients: recipients)
    }

    private func body(_ receipts: [[String: Any?]]) -> Data {
        let list = receipts.map { r in r.mapValues { $0 ?? NSNull() } }
        return try! JSONSerialization.data(withJSONObject: ["id": "f", "receipts": list])
    }

    @Test func labelsTheSteps() {
        #expect(DeliveryStatus.ok.label == "DELIVERED")
        #expect(DeliveryStatus.viewed.label == "SEEN")
        #expect(DeliveryStatus.printed.label == "PRINTED")
        #expect(DeliveryStatus.ok.isFinal && DeliveryStatus.viewed.isFinal && DeliveryStatus.printed.isFinal)
        #expect(DeliveryStatus.ok.awaitsReceipt && DeliveryStatus.printed.awaitsReceipt && !DeliveryStatus.viewed.awaitsReceipt)
        // A record saved before keeps decoding: OK's raw value is unchanged.
        let old = Data(#"{"to":"+141****0188","status":"ok"}"#.utf8)
        let r = try? JSONDecoder().decode(SentRecipient.self, from: old)
        #expect(r?.status == .ok && r?.viewedAt == nil)
    }

    @Test func takesTheFurthestStepOfAnyMachine() {
        let f = fax([
            SentRecipient(to: "+141****0188", name: "Dan", status: .ok),
            SentRecipient(to: "~7K3M9QXA2F", name: "Margot", status: .ok),
            SentRecipient(to: "+141****0123", name: nil, status: .ok),
            SentRecipient(to: "a@b.co", name: nil, status: .unclaimed),
        ])
        let data = body([
            ["to": "+141****0188", "delivered": "2026-12-20T10:00:00.000Z", "viewed": nil, "printed": nil],
            ["to": "+141****0188", "delivered": "2026-12-20T10:00:01.000Z", "viewed": nil, "printed": "2026-12-20T10:01:00.000Z"],
            ["to": "~7k3m9qxa2f", "delivered": "2026-12-20T10:00:00.000Z", "viewed": "2026-12-20T10:02:00Z", "printed": nil],
            ["to": "+141****0123", "delivered": "2026-12-20T10:00:00.000Z", "viewed": nil, "printed": nil],
        ])
        let next = SentStatus.applying(receipts: data, to: f)
        #expect(next.recipients.map(\.status) == [.printed, .viewed, .ok, .unclaimed])
        #expect(next.recipients[0].printedAt == ISO8601DateFormatter().date(from: "2026-12-20T10:01:00Z"))
        #expect(next.recipients[0].statusTime == next.recipients[0].printedAt)
        #expect(next.recipients[1].statusTime == ISO8601DateFormatter().date(from: "2026-12-20T10:02:00Z"))
        #expect(next.recipients[2].statusTime == nil)
        #expect(!next.isSettled)
        // Junk leaves them alone.
        #expect(SentStatus.applying(receipts: Data("nope".utf8), to: f).recipients == f.recipients)
    }

    @Test func seenComesAfterPrinted() {
        let f = fax([SentRecipient(to: "+141****0188", name: "Dan", status: .printed)])
        let data = body([["to": "+141****0188", "delivered": "2026-12-20T10:00:00.000Z", "viewed": "2026-12-20T10:05:00.000Z", "printed": "2026-12-20T10:01:00.000Z"]])
        let next = SentStatus.applying(receipts: data, to: f)
        #expect(next.recipients[0].status == .viewed && next.isSettled)
        #expect(next.recipients[0].statusTime == ISO8601DateFormatter().date(from: "2026-12-20T10:05:00Z"))
    }

    @Test func namesTheAddress() {
        let number = PhoneNumber.display("+14155550188")
        #expect(SentRecipient(to: "+14155550188", name: "Dan", status: .ok).display == "DAN \(number)")
        #expect(SentRecipient(to: "+14155550188", name: " ", status: .ok).display == number)
        #expect(SentRecipient(to: "~7k3m9qxa2f", name: "Margot", status: .ok).display == "MARGOT ~7K3M9QXA2F")
        #expect(SentRecipient(to: "a@b.co", name: "a@b.co", status: .ok).display == "A@B.CO")
        #expect(Recipient(person: "7K3M9QXA2F", name: "Margot").display == "MARGOT ~7K3M9QXA2F")
    }

    @Test func neverMovesBack() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let f = fax([SentRecipient(to: "+141****0188", name: nil, status: .printed, printedAt: t),
                     SentRecipient(to: "+141****0199", name: nil, status: .fail)])
        let data = body([["to": "+141****0188", "delivered": "2026-12-20T10:00:00.000Z", "viewed": nil, "printed": nil],
                         ["to": "+141****0199", "delivered": "2026-12-20T10:00:00.000Z", "viewed": nil, "printed": "2026-12-20T10:00:00.000Z"]])
        let next = SentStatus.applying(receipts: data, to: f)
        #expect(next.recipients.map(\.status) == [.printed, .fail])
        #expect(next.recipients[0].printedAt == t)
        // The report's OK does not undo VIEWED either.
        let viewed = fax([SentRecipient(to: "+141****0188", name: nil, status: .viewed, viewedAt: t)])
        let report = #"{"id":"f","transmissions":[{"id":"t","to":"+141****0188","state":"done","result":"OK"}]}"#
        #expect(SentStatus.applying(report: Data(report.utf8), to: viewed).recipients[0].status == .viewed)
    }

    @Test func deliveredWaitsForEveryMachineButViewedDoesNot() {
        let f = fax([SentRecipient(to: "+141****0188", name: nil, status: .sending)])
        let delivered = body([["to": "+141****0188", "delivered": "2026-12-20T10:00:00.000Z", "viewed": nil, "printed": nil]])
        #expect(SentStatus.applying(receipts: delivered, to: f).recipients[0].status == .sending)
        let viewed = body([["to": "+141****0188", "delivered": "2026-12-20T10:00:00.000Z", "viewed": "2026-12-20T10:00:09.000Z", "printed": nil]])
        #expect(SentStatus.applying(receipts: viewed, to: f).recipients[0].status == .viewed)
    }

    @Test func asksUntilPrintedOrPastTheHold() {
        let now = Date()
        let delivered = fax([SentRecipient(to: "+141****0188", name: nil, status: .ok)], at: now.addingTimeInterval(-3600))
        #expect(!delivered.isSettled && delivered.isDelivered)
        #expect(SentStatus.worthAsking(delivered, now: now))
        #expect(SentStatus.wantsReceipts(delivered, reportGone: false))
        #expect(SentStatus.expired(delivered, now: now) == nil)
        let printed = fax([SentRecipient(to: "+141****0188", name: nil, status: .viewed)], at: now.addingTimeInterval(-3600))
        #expect(printed.isSettled && !SentStatus.worthAsking(printed, now: now))
        let sending = fax([SentRecipient(to: "+141****0188", name: nil, status: .sending)])
        #expect(!SentStatus.wantsReceipts(sending, reportGone: false))
        #expect(SentStatus.wantsReceipts(sending, reportGone: true))
        // Past the hold: DELIVERED stays, not ENDED, and nothing is asked.
        let old = fax([SentRecipient(to: "+141****0188", name: nil, status: .ok),
                       SentRecipient(to: "+141****0199", name: nil, status: .sending)],
                      at: now.addingTimeInterval(-SentStatus.hold - SentStatus.slack - 1))
        #expect(!SentStatus.worthAsking(old, now: now))
        #expect(SentStatus.expired(old, now: now)?.recipients.map(\.status) == [.ok, .ended])
        let oldDelivered = fax([SentRecipient(to: "+141****0188", name: nil, status: .viewed)],
                               at: now.addingTimeInterval(-SentStatus.hold - SentStatus.slack - 1))
        #expect(SentStatus.expired(oldDelivered, now: now) == nil)
    }

    @Test func linesGiveTheTime() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let locale = Locale(identifier: "en_US")
        let at = ISO8601DateFormatter().date(from: "2026-12-20T18:05:00Z")!
        let now = at.addingTimeInterval(600)
        func line(_ r: SentRecipient) -> String { RollView.status(of: r, now: now, calendar: cal, locale: locale) }
        #expect(line(SentRecipient(to: "x", name: nil, status: .ok)) == "DELIVERED")
        #expect(line(SentRecipient(to: "x", name: nil, status: .viewed, viewedAt: at)) == "SEEN 10:05 AM")
        #expect(line(SentRecipient(to: "x", name: nil, status: .printed, viewedAt: at, printedAt: at)) == "PRINTED 10:05 AM")
        #expect(line(SentRecipient(to: "x", name: nil, status: .waiting)) == "WAITING FOR RECEIVER")
        #expect(line(SentRecipient(to: "x", name: nil, status: .printed, printedAt: at)) == "PRINTED " + PrintOnce.time(at, now: now, calendar: cal, locale: locale))
    }

    // MARK: The recipient's side

    @Test func reportsEachEventOnceAfterTheConfirmation() {
        var o = ReceiptOutbox().receivedFax("t1")
        o = o.record("t1", .viewed, enabled: true)
        #expect(o.pending == [.init(transmission: "t1", event: .viewed)])
        // Not confirmed yet: the server has no receipt to add to.
        #expect(o.sendable.isEmpty)
        o = o.confirmed("t1")
        #expect(o.sendable.count == 1)
        // Twice is once.
        #expect(o.record("t1", .viewed, enabled: true) == o)
        o = o.answered(.init(transmission: "t1", event: .viewed))
        #expect(o.pending.isEmpty)
        #expect(o.record("t1", .viewed, enabled: true) == o)
        o = o.record("t1", .printed, enabled: true)
        #expect(o.sendable == [.init(transmission: "t1", event: .printed)])
    }

    @Test func reportsNothingOffOrForAFaxNotReceived() {
        let o = ReceiptOutbox().receivedFax("t1").confirmed("t1")
        #expect(o.record("t1", .viewed, enabled: false) == o)
        // MYSELF, or anything the poll did not bring.
        #expect(o.record("myself-1", .printed, enabled: true) == o)
        let waiting = o.record("t1", .printed, enabled: true)
        #expect(waiting.cleared().pending.isEmpty)
    }

    @Test func forgetsAfterTheHold() {
        let then = Date(timeIntervalSince1970: 1_800_000_000)
        var o = ReceiptOutbox().receivedFax("old", now: then).receivedFax("new", now: then.addingTimeInterval(3600))
        o = o.record("old", .viewed, enabled: true).record("new", .viewed, enabled: true)
        let p = o.pruned(now: then.addingTimeInterval(ReceiptOutbox.hold + 1))
        #expect(p.received.keys.sorted() == ["new"])
        #expect(p.pending.map(\.transmission) == ["new"])
    }

    @Test func unconfirmedIsNotReportedPrinted() {
        let printer = UUID()
        var before = PrintJobs().received("a").received("b").received("c")
        before = before.claim("a", on: printer, name: "P1")!.claim("b", on: printer, name: "P1")!.claim("c", on: printer, name: "P1")!
        let after = before
            .settle("a", sent: .all, error: nil)
            .settle("b", sent: .all, error: "NO ANSWER")
            .settle("c", sent: .nothing, error: "OFF", permanent: true)
        #expect(after["a"]?.state == .printed)
        #expect(after["b"]?.state == .unconfirmed)
        #expect(after["c"]?.state == .failed)
        #expect(ReceiptOutbox.newlyPrinted(from: before, to: after) == ["a"])
        #expect(ReceiptOutbox.newlyPrinted(from: after, to: after).isEmpty)
    }

    @Test func keepsTheOutboxBesideTheRoll() {
        let store = FaxStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("receipts-\(UUID().uuidString)"))
        #expect(store.loadReceipts() == ReceiptOutbox())
        let o = ReceiptOutbox().receivedFax("t1", now: Date(timeIntervalSince1970: 1_800_000_000)).confirmed("t1")
            .record("t1", .printed, enabled: true)
        store.saveReceipts(o)
        #expect(store.loadReceipts() == o)
        #expect(store.receiptsURL.lastPathComponent == "receipts.json")
    }

    @Test func settingIsOnByDefault() {
        let d = UserDefaults(suiteName: "receipts-\(UUID().uuidString)")!
        #expect(ReceiptsSetting.isOn(d))
        d.set(false, forKey: ReceiptsSetting.key)
        #expect(!ReceiptsSetting.isOn(d))
    }
}
