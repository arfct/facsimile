import Foundation
import Testing
@testable import Facsimile

/// docs/plans/2026-12-19-print-once-nearest.md.
struct PrintOnceTests {
    let a = UUID(uuidString: "6F1D0C2A-0000-4000-8000-00000000000A")!
    let b = UUID(uuidString: "6F1D0C2A-0000-4000-8000-00000000000B")!
    let c = UUID(uuidString: "6F1D0C2A-0000-4000-8000-00000000000C")!

    // MARK: Once

    @Test func aFaxIsQueuedOnceHoweverOftenItIsReceived() {
        let once = PrintJobs().received("f1")
        #expect(once["f1"] == PrintJob())
        #expect(once.received("f1") == once)
        // Printed already: a second delivery does not queue it again.
        let printed = once.claim("f1", on: a, name: "A")!.settle("f1", sent: .all, error: nil)
        #expect(printed.received("f1") == printed)
        #expect(printed.open.isEmpty)
    }

    @Test func onlyOnePrinterCanClaimAFax() throws {
        let jobs = PrintJobs().received("f1")
        let claimed = try #require(jobs.claim("f1", on: a, name: "A"))
        #expect(claimed["f1"]?.state == .printing)
        #expect(claimed["f1"]?.printer == a)
        // A push, a poll or another printer looking meanwhile gets nothing.
        #expect(claimed.claim("f1", on: b, name: "B") == nil)
        #expect(claimed.claim("f1", on: a, name: "A") == nil)
        #expect(jobs.claim("f2", on: a, name: "A") == nil)
        // Nor once it has printed.
        let done = claimed.settle("f1", sent: .all, error: nil)
        #expect(done.claim("f1", on: b, name: "B") == nil)
    }

    @Test func printedIsMarkedOnlyWhenTheJobWasSent() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let claimed = PrintJobs().received("f1").claim("f1", on: a, name: "A")!
        let done = claimed.settle("f1", sent: .all, error: nil, now: now)
        #expect(done["f1"] == PrintJob(state: .printed, printer: a, printerName: "A", at: now, tries: 1))
        // Settling twice, or a fax that was never claimed, changes nothing.
        #expect(done.settle("f1", sent: .nothing, error: "X") == done)
        let waiting = PrintJobs().received("f1")
        #expect(waiting.settle("f1", sent: .all, error: nil) == waiting)
    }

    @Test func whatAFailureDoesDependsOnHowMuchWasSent() {
        #expect(PrintOnce.outcome(sent: .all, failed: false, permanent: false) == .printed)
        #expect(PrintOnce.outcome(sent: .nothing, failed: true, permanent: false) == .retryAnywhere)
        #expect(PrintOnce.outcome(sent: .part, failed: true, permanent: false) == .retryHere)
        #expect(PrintOnce.outcome(sent: .all, failed: true, permanent: false) == .unconfirmed)
        #expect(PrintOnce.outcome(sent: .nothing, failed: true, permanent: true) == .gaveUp)
        // Part of an unreadable fax cannot have been sent, but if it was the paper has it.
        #expect(PrintOnce.outcome(sent: .part, failed: true, permanent: true) == .retryHere)
    }

    @Test func nothingSentGoesToAnotherPrinterAndPartSentStaysWithItsOwn() throws {
        let claimed = PrintJobs().received("f1").claim("f1", on: a, name: "A")!
        // Nothing reached A: B may take it.
        let free = claimed.settle("f1", sent: .nothing, error: "NOT CONNECTED")
        #expect(free["f1"]?.state == .waiting)
        #expect(free["f1"]?.held == false)
        #expect(free.claim("f1", on: b, name: "B")?["f1"]?.printer == b)
        // Part of it is on A's paper: only A may finish it.
        let held = claimed.settle("f1", sent: .part, error: "DISCONNECTED")
        #expect(held["f1"]?.held == true)
        #expect(held.claim("f1", on: b, name: "B") == nil)
        #expect(held.claim("f1", on: a, name: "A")?["f1"]?.state == .printing)
        // All of it went and the printer did not confirm: not sent again.
        let sent = claimed.settle("f1", sent: .all, error: "NO ANSWER")
        #expect(sent["f1"]?.state == .unconfirmed)
        #expect(sent.claim("f1", on: a, name: "A") == nil)
        #expect(sent.open.isEmpty)
        // An unreadable fax is given up on.
        let bad = claimed.settle("f1", sent: .nothing, error: "FAX UNREADABLE", permanent: true)
        #expect(bad["f1"]?.state == .failed)
        #expect(bad.claim("f1", on: a, name: "A") == nil)
    }

    @Test func aJobCutOffByTheAppClosingWaitsForItsPrinter() {
        let claimed = PrintJobs().received("f1").received("f2").claim("f1", on: a, name: "A")!
        let back = claimed.recovered()
        #expect(back["f1"]?.state == .waiting)
        #expect(back["f1"]?.held == true)
        #expect(back["f1"]?.printer == a)
        #expect(back["f2"] == PrintJob())
        #expect(back.claim("f1", on: b, name: "B") == nil)
    }

    @Test func printFromTheMenuStartsAgainButNotWhilePrinting() {
        let claimed = PrintJobs().received("f1").claim("f1", on: a, name: "A")!
        #expect(claimed.again("f1") == claimed)
        let done = claimed.settle("f1", sent: .all, error: nil)
        #expect(done.again("f1")["f1"] == PrintJob())
        #expect(PrintJobs().again("f9")["f9"] == PrintJob())
    }

    @Test func turningAPrinterOffFreesWhatItHeldAndTheLastOneDropsWhatWaits() {
        let held = PrintJobs().received("f1").received("f2").claim("f1", on: a, name: "A")!
            .settle("f1", sent: .part, error: "DISCONNECTED")
        let freed = held.released(keeping: [b])
        #expect(freed["f1"]?.held == false)
        #expect(freed.claim("f1", on: b, name: "B") != nil)
        // A is still there: nothing changes.
        #expect(held.released(keeping: [a, b]) == held)
        // No printer left: nothing waits; what printed keeps its record.
        let printed = held.claim("f2", on: b, name: "B")!.settle("f2", sent: .all, error: nil)
        let none = printed.released(keeping: [])
        #expect(none["f1"] == nil)
        #expect(none["f2"]?.state == .printed)
    }

    @Test func theOldQueuesBecomeOneJobAFax() {
        var off = PrinterChoice(id: c, name: "C")
        off.enabled = false
        let printers = [PrinterChoice(id: a, name: "A"), PrinterChoice(id: b, name: "B"), off]
        let queues = PrintQueues().add("f1", to: a).add("f1", to: b).add("f2", to: b).add("f3", to: c)
        let jobs = PrintJobs.migrate(queues, printers: printers)
        #expect(jobs.jobs == ["f1": PrintJob(), "f2": PrintJob()])
        #expect(jobs.kept(["f2"]).jobs == ["f2": PrintJob()])
    }

    @Test func jobsRoundTrip() throws {
        let jobs = PrintJobs().received("f1").received("f2").claim("f1", on: a, name: "A")!
            .settle("f1", sent: .part, error: "DISCONNECTED")
        #expect(try JSONDecoder().decode(PrintJobs.self, from: JSONEncoder().encode(jobs)) == jobs)
        #expect(jobs.waitingCount == 2)
        #expect(jobs.count(on: a) == 2)
        #expect(jobs.count(on: b) == 1)
    }

    // MARK: MYSELF

    @Test func aMyselfPrintClaimsItsOnePrinterDirectly() throws {
        // A fax with no job, one waiting for the nearest, or one printed: claimed for A, held.
        let mine = PrintJob(state: .printing, printer: a, printerName: "A", held: true, chosen: true)
        #expect(PrintJobs().claimOnly("f1", on: a, name: "A")?["f1"] == mine)
        #expect(PrintJobs().received("f1").claimOnly("f1", on: a, name: "A")?["f1"] == mine)
        let printed = PrintJobs().received("f1").claim("f1", on: b, name: "B")!.settle("f1", sent: .all, error: nil)
        #expect(printed.claimOnly("f1", on: a, name: "A")?["f1"] == mine)
        // Printing now, here or anywhere: not claimed again.
        let claimed = try #require(PrintJobs().claimOnly("f1", on: a, name: "A"))
        #expect(claimed.claimOnly("f1", on: a, name: "A") == nil)
        #expect(claimed.claim("f1", on: b, name: "B") == nil)
        #expect(claimed.settleOnly("f1", sent: .all, error: nil, keep: true)["f1"]?.state == .printed)
    }

    @Test func aMyselfPrintThatFailsWaitsForItsPrinterOnlyWhileThatPrinterIsOn() {
        let claimed = PrintJobs().claimOnly("f1", on: a, name: "A")!
        // On: nothing sent still waits for A alone, never the nearest.
        let kept = claimed.settleOnly("f1", sent: .nothing, error: "NOT CONNECTED", keep: true)
        #expect(kept["f1"]?.state == .waiting)
        #expect(kept["f1"]?.held == true)
        #expect(kept.claim("f1", on: b, name: "B") == nil)
        #expect(PrintOnce.printer(for: kept["f1"]!, available: [b, a]) == a)
        #expect(PrintOnce.printer(for: kept["f1"]!, available: [b]) == nil)
        #expect(kept.claim("f1", on: a, name: "A")?["f1"]?.state == .printing)
        // Off: nothing waits, whatever was sent.
        for sent in [PrintSent.nothing, .part] {
            let off = claimed.settleOnly("f1", sent: sent, error: "NOT CONNECTED", keep: false)
            #expect(off["f1"]?.state == .failed)
            #expect(off.open.isEmpty)
        }
        // Sent whole: not sent again, on or off.
        #expect(claimed.settleOnly("f1", sent: .all, error: "NO ANSWER", keep: false)["f1"]?.state == .unconfirmed)
    }

    // MARK: PRINT TO (docs/plans/2026-12-29-print-to-menu.md)

    @Test func aChosenPrinterKeepsTheFaxThroughEveryFailure() {
        var jobs = PrintJobs().claimOnly("f1", on: a, name: "A")!.settleOnly("f1", sent: .nothing, error: "NOT CONNECTED", keep: true)
        // Claimed again by the queue, and failed again with nothing sent: still A's.
        for _ in 0..<3 {
            jobs = jobs.claim("f1", on: a, name: "A")!.settle("f1", sent: .nothing, error: "NO PAPER OR LID OPEN")
            #expect(jobs["f1"]?.held == true)
            #expect(jobs.holds(a))
            #expect(jobs.claim("f1", on: b, name: "B") == nil)
        }
        #expect(PrintOnce.line(jobs["f1"]) == "NOT PRINTED ON A: NO PAPER OR LID OPEN. WILL RETRY")
        // One no person chose is still freed for the nearest.
        let free = PrintJobs().received("f2").claim("f2", on: a, name: "A")!.settle("f2", sent: .nothing, error: "NOT CONNECTED")
        #expect(free["f2"]?.held == false)
        // PRINT after it: any printer.
        #expect(jobs.again("f1")["f1"] == PrintJob())
    }

    @Test func aChosenPrinterTurnedOffFailsTheFaxAndNoOtherTakesIt() {
        let kept = PrintJobs().claimOnly("f1", on: a, name: "A")!.settleOnly("f1", sent: .nothing, error: "NOT CONNECTED", keep: true)
        #expect(kept.released(keeping: [a, b]) == kept)
        for left in [Set([b]), []] {
            let off = kept.released(keeping: left)
            #expect(off["f1"]?.state == .failed)
            #expect(off.claim("f1", on: b, name: "B") == nil)
        }
    }

    @Test func aJobSavedBeforePrintToStillDecodes() throws {
        let old = Data(#"{"jobs":{"f1":{"state":"waiting","held":false,"tries":1}}}"#.utf8)
        #expect(try JSONDecoder().decode(PrintJobs.self, from: old)["f1"] == PrintJob(tries: 1))
    }

    @Test func printNamesTheNearestAvailableOrTheOnlyPrinter() {
        #expect(PrintOnce.target(available: [b, a], receivers: [a, b]) == b)
        #expect(PrintOnce.target(available: [], receivers: [a]) == a)
        #expect(PrintOnce.target(available: [], receivers: [a, b]) == nil)
    }

    @Test func printToIsOfferedWhenThereIsAChoice() {
        #expect(!PrintOnce.offersChoice(printers: 0, receivers: 0))
        #expect(!PrintOnce.offersChoice(printers: 1, receivers: 1))
        #expect(PrintOnce.offersChoice(printers: 1, receivers: 0))
        #expect(PrintOnce.offersChoice(printers: 2, receivers: 1))
    }

    // MARK: Nearest

    private func bt(_ id: UUID, _ rssi: Int?, connected: Bool = true, isDefault: Bool = false, last: Date? = nil) -> PrintOnce.Candidate {
        PrintOnce.Candidate(id: id, link: .bluetooth, connected: connected, rssi: rssi, isDefault: isDefault, lastPrinted: last)
    }

    @Test func theStrongestSignalIsNearest() {
        #expect(PrintOnce.nearest([bt(a, -80), bt(b, -50), bt(c, -65)]) == [b, c, a])
        #expect(PrintOnce.nearest([]) == [])
    }

    @Test func within10dBTheDefaultThenTheLastToPrintThenTheFirstAdded() {
        // B is 6 dB stronger than the default A: as near, so the default has it.
        #expect(PrintOnce.nearest([bt(b, -50), bt(a, -56, isDefault: true)]) == [a, b])
        // 11 dB apart is nearer, default or not.
        #expect(PrintOnce.nearest([bt(a, -61, isDefault: true), bt(b, -50)]) == [b, a])
        let early = Date(timeIntervalSince1970: 100), late = Date(timeIntervalSince1970: 200)
        #expect(PrintOnce.nearest([bt(a, -50, last: early), bt(b, -52, last: late)]) == [b, a])
        #expect(PrintOnce.nearest([bt(a, -50), bt(b, -50)]) == [a, b])
    }

    @Test func bluetoothInRangeComesBeforeTheNetworkAndBothBeforeOneNotConnected() {
        let net = PrintOnce.Candidate(id: c, link: .network, connected: true, isDefault: true)
        #expect(PrintOnce.nearest([net, bt(a, nil), bt(b, -90)]) == [b, a, c])
        #expect(PrintOnce.nearest([bt(a, -40, connected: false), net, bt(b, -90)]) == [b, c, a])
    }

    @Test func aFreeFaxGoesToTheNearestAndAHeldOneOnlyToItsOwn() {
        let free = PrintJob()
        #expect(PrintOnce.printer(for: free, available: [b, a]) == b)
        #expect(PrintOnce.printer(for: free, available: []) == nil)
        let held = PrintJob(state: .waiting, printer: a, printerName: "A", held: true)
        #expect(PrintOnce.printer(for: held, available: [b, a]) == a)
        #expect(PrintOnce.printer(for: held, available: [b]) == nil)
        #expect(PrintOnce.printer(for: PrintJob(state: .printing, printer: a), available: [a]) == nil)
        #expect(PrintOnce.printer(for: PrintJob(state: .printed, printer: a), available: [a]) == nil)
    }

    @Test func eachPrinterTakesTheOldestFaxThatGoesToIt() {
        var jobs = PrintJobs().received("f1").received("f2").received("f3")
        jobs = jobs.claim("f1", on: a, name: "A")!.settle("f1", sent: .part, error: "DISCONNECTED")
        let roll = ["f0", "f1", "f2", "f3"]
        // B is nearest: it takes the free ones, oldest first; A only its own.
        #expect(PrintOnce.next(for: b, faxes: roll, jobs: jobs, available: [b, a]) == "f2")
        #expect(PrintOnce.next(for: a, faxes: roll, jobs: jobs, available: [b, a]) == "f1")
        // A alone takes them all, oldest first.
        #expect(PrintOnce.next(for: a, faxes: roll, jobs: jobs, available: [a]) == "f1")
        // B gone: f1 waits for A; the free ones go to nobody.
        #expect(PrintOnce.next(for: b, faxes: roll, jobs: jobs, available: []) == nil)
        // One fax, two printers looking: only the nearest gets it.
        let one = PrintJobs().received("f1")
        #expect(PrintOnce.next(for: a, faxes: ["f1"], jobs: one, available: [b, a]) == nil)
        #expect(PrintOnce.next(for: b, faxes: ["f1"], jobs: one, available: [b, a]) == "f1")
    }

    // MARK: The status line

    @Test func theStatusLineSaysWhereTheFaxStands() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let locale = Locale(identifier: "en_US")
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 16, minute: 0))!
        let at = calendar.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 15, minute: 42))!
        let before = calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 9, minute: 5))!
        func line(_ job: PrintJob?) -> String? { PrintOnce.line(job, now: now, calendar: calendar, locale: locale) }
        #expect(line(nil) == nil)
        #expect(line(PrintJob()) == "WAITING FOR PRINTER")
        #expect(line(PrintJob(state: .printing, printer: a, printerName: "M02 Pro")) == "PRINTING ON M02 PRO")
        #expect(line(PrintJob(state: .printed, printer: a, printerName: "M02 Pro", at: at)) == "PRINTED ON M02 PRO 3:42 PM")
        #expect(line(PrintJob(state: .printed, printer: a, printerName: "M02 Pro", at: before)) == "PRINTED ON M02 PRO DEC 18 9:05 AM")
        #expect(line(PrintJob(state: .waiting, printer: a, printerName: "M02 Pro", reason: "NO PAPER OR LID OPEN")) == "NOT PRINTED: NO PAPER OR LID OPEN. WILL RETRY")
        #expect(line(PrintJob(state: .waiting, printer: a, printerName: "M02 Pro", held: true, reason: "DISCONNECTED")) == "CUT SHORT ON M02 PRO. WILL RETRY")
        #expect(line(PrintJob(state: .unconfirmed, printer: a, printerName: "Stone", at: at)) == "SENT TO STONE 3:42 PM. NOT CONFIRMED")
        #expect(line(PrintJob(state: .failed, reason: "FAX UNREADABLE")) == "NOT PRINTED: FAX UNREADABLE")
    }

    @Test func reasonsAreShort() {
        #expect(PrintOnce.reason(PrinterError.notReady) == "NO PAPER OR LID OPEN")
        #expect(PrintOnce.reason(PrinterError.noBluetooth) == "BLUETOOTH OFF")
        #expect(PrintOnce.reason(PrinterError.notConnected) == "NOT CONNECTED")
        #expect(PrintOnce.reason(PrinterError.disconnected) == "DISCONNECTED")
        #expect(PrintOnce.reason(PrinterError.badImage) == "FAX UNREADABLE")
        #expect(PrintOnce.reason(CancellationError()) == "PRINTER ERROR")
    }

    // MARK: The machine

    @Test @MainActor func aMachineStartsWithTheJobsItSavedAndFinishesOneCutOff() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = FaxStore(root: root)
        let defaults = try #require(UserDefaults(suiteName: "once-\(UUID().uuidString)"))
        defaults.set(PrinterBook.encode([PrinterChoice(id: a, name: "A")]), forKey: PrinterBook.key)
        let saved = try store.saveFax(id: "f1", png: Data([1]), width: 384, height: 10, ref: nil, from: nil, date: nil)
        store.saveJobs(PrintJobs().received(saved.id).received("gone").claim(saved.id, on: a, name: "A")!)
        let machine = Machine(store: store, printer: PrinterService(defaults: defaults))
        // The job the app was closed in the middle of waits for A; the fax no longer on the roll has none.
        #expect(machine.jobs.jobs == ["f1": PrintJob(state: .waiting, printer: a, printerName: "A", held: true, reason: "CUT SHORT")])
        #expect(machine.printStatus(saved) == "CUT SHORT ON A. WILL RETRY")
        #expect(store.loadJobs() == machine.jobs)
    }
}
