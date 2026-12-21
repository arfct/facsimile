import Foundation
import Testing
@testable import Facsimile

/// docs/plans/2026-12-21-print-and-delete.md: PRINT on a sent fax, DELETE
/// on either roll, and the server deletes a sent fax waits for.
@MainActor
@Suite(.serialized)
struct PrintAndDeleteTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func fax(_ statuses: [DeliveryStatus], hoursAgo: Double = 1, photos: Int = 0) -> SentFax {
        SentFax(id: "s1", ref: "FX-000001", sentAt: now.addingTimeInterval(-hoursAgo * 3600),
                from: Party(name: "MARGOT", number: "+151****0142", handle: nil), photos: photos,
                recipients: statuses.enumerated().map { SentRecipient(to: "+141****01\($0.offset)", name: nil, status: $0.element) })
    }

    private func tempStore() -> FaxStore {
        FaxStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("print-delete-\(UUID().uuidString)", isDirectory: true))
    }

    // MARK: Decision 5: which deletes ask the server

    @Test func asksTheServerWhileARecipientIsOpen() {
        #expect(SentDeletes.asksServer(fax([.waiting]), now: now))
        #expect(SentDeletes.asksServer(fax([.ok, .sending]), now: now))
        // Past the hold and the expiry's slack, the server has expired it.
        #expect(SentDeletes.asksServer(fax([.waiting], hoursAgo: 99.5), now: now))
        #expect(!SentDeletes.asksServer(fax([.waiting], hoursAgo: 100), now: now))
    }

    @Test func asksTheServerForReceiptsWithinTheHold() {
        let final: [DeliveryStatus] = [.ok, .viewed, .printed, .fail, .unclaimed, .ended]
        #expect(SentDeletes.asksServer(fax(final), now: now))
        #expect(SentDeletes.asksServer(fax(final, hoursAgo: 98.9), now: now))
        #expect(!SentDeletes.asksServer(fax(final, hoursAgo: 99), now: now))
        #expect(!SentDeletes.asksServer(fax([.unclaimed], hoursAgo: 120), now: now))
    }

    // MARK: Decision 7: kept until 200 or 404, or the hold

    @Test func keepsADeleteUntilAnsweredOrPastTheHold() {
        var d = SentDeletes().deleting(fax([.waiting]), now: now)
        #expect(d.pending.map(\.id) == ["s1"])
        // Once.
        #expect(d.deleting(fax([.waiting]), now: now) == d)
        // A fax past the hold is not kept.
        #expect(SentDeletes().deleting(fax([.ok], hoursAgo: 120), now: now).pending.isEmpty)
        #expect(d.pruned(now: now) == d)
        #expect(d.pruned(now: now.addingTimeInterval(100 * 3600)).pending.isEmpty)
        d = d.answered("s1")
        #expect(d.pending.isEmpty)
    }

    @Test func savesTheDeletes() {
        let store = tempStore()
        #expect(store.loadSentDeletes() == SentDeletes())
        let d = SentDeletes().deleting(fax([.waiting]), now: now)
        store.saveSentDeletes(d)
        #expect(store.loadSentDeletes() == d)
    }

    // MARK: Decisions 3 and 4

    @Test func dropsAWaitingJobButNotOnePrinting() {
        let printer = UUID()
        let jobs = PrintJobs().received("a").again("s1")
        #expect(jobs.deleted("s1")["s1"] == nil)
        #expect(jobs.deleted("s1")["a"] != nil)
        let printing = try! #require(jobs.claim("s1", on: printer, name: "M02"))
        #expect(printing.deleted("s1") == printing)
        #expect(PrintJobs().deleted("x") == PrintJobs())
    }

    @Test func dropsAReceiptWaitingForADeletedFax() {
        let o = ReceiptOutbox().receivedFax("t1", now: now).confirmed("t1")
            .record("t1", .viewed, enabled: true).record("t1", .printed, enabled: true)
            .receivedFax("t2", now: now).record("t2", .viewed, enabled: true)
        #expect(o.pending.count == 3)
        let after = o.deleted("t1")
        #expect(after.pending == [ReceiptOutbox.Report(transmission: "t2", event: .viewed)])
        #expect(after.deleted("t1") == after)
    }

    // MARK: Decision 1: a sent fax prints from what drew it

    @Test func aSentFaxPrintsFromItsHTMLAndPhotos() async throws {
        let store = tempStore()
        var f = fax([.ok], photos: 1)
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])
        try store.saveSent(f, html: "<article>hi</article>", jpegs: [jpeg])
        let source = try #require(store.sentSource(f))
        #expect(source.transmission["html"] as? String == "<article>hi</article>")
        #expect(source.transmission["id"] as? String == "s1")
        #expect(source.photos == [FaxSource.Photo(data: jpeg, type: "image/jpeg")])
        // Not drawn yet: nothing to print.
        #expect(await PrintWidth.rows(for: f, dots: 576, store: store) == nil)
        // Drawn: at 576 dots from the source, kept beside it.
        f.width = 384
        f.height = 10
        var calls = 0
        let rows = await PrintWidth.rows(for: f, dots: 576, store: store) { t, photos, dots in
            calls += 1
            #expect(t["html"] as? String == "<article>hi</article>")
            #expect(photos.count == 1)
            return Threshold.Bitmap(width: dots, height: 4, pixels: [UInt8](repeating: 0, count: dots * 4))
        }
        #expect(rows?.width == 576 && rows?.height == 4 && calls == 1)
        let kept = store.sentPrintRowsURL(f, dots: 576)
        #expect(FileManager.default.fileExists(atPath: kept.path))
        // Removing the fax removes the kept drawing too.
        store.removeSent(f)
        #expect(!FileManager.default.fileExists(atPath: kept.path))
        #expect(store.listSent().isEmpty)
        #expect(store.sentSource(f) == nil)
    }
}
