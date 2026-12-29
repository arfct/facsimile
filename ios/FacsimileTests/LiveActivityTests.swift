import ActivityKit
import Foundation
import Testing
@testable import Facsimile

/// Live Activities: the states, the print job mapping, when one starts,
/// updates and ends, staleness and dismissal, and the push-to-start JSON
/// the server sends (live-activities plan).
struct LiveActivityTests {
    typealias State = FaxActivity.State

    private func job(_ state: PrintJob.State, reason: String? = nil, held: Bool = false, tries: Int = 0) -> PrintJob {
        var j = PrintJob()
        j.state = state
        j.printerName = "Kitchen"
        j.reason = reason
        j.held = held
        j.tries = tries
        j.at = Date(timeIntervalSince1970: 1_700_000_000)
        return j
    }

    @Test func printJobStates() {
        #expect(FaxActivity.state(for: job(.waiting)) == State(phase: .waiting, status: "WAITING FOR PRINTER", step: 1))
        #expect(FaxActivity.state(for: job(.waiting, reason: "NO ANSWER")).status == "NOT PRINTED: NO ANSWER. WILL RETRY")
        #expect(FaxActivity.state(for: job(.waiting, held: true)).status == "CUT SHORT ON KITCHEN. WILL RETRY")
        #expect(FaxActivity.state(for: job(.printing)) == State(phase: .printing, status: "PRINTING ON KITCHEN", step: 2))
        // No time: the activity is now.
        #expect(FaxActivity.state(for: job(.printed)) == State(phase: .printed, status: "PRINTED ON KITCHEN", step: 3))
        #expect(FaxActivity.state(for: job(.unconfirmed)).status == "SENT TO KITCHEN. NOT CONFIRMED")
        #expect(FaxActivity.state(for: job(.failed, reason: "FAX UNREADABLE")) ==
            State(phase: .failed, status: "NOT PRINTED: FAX UNREADABLE", step: 1))
        #expect(FaxActivity.state(for: job(.failed, tries: 3)) == State(phase: .failed, status: "NOT PRINTED: PRINTER ERROR", step: 2))
    }

    @Test func sendStates() {
        #expect(FaxActivity.dialing() == State(phase: .dialing, status: "TRANSMITTING", step: 1))
        #expect(FaxActivity.sent(ref: "FX-000025") == State(phase: .sent, status: "SENT. REF FX-000025", step: 2))
        #expect(FaxActivity.sent(ref: nil).status == "SENT")
        #expect(FaxActivity.sendFailed("NOT SENT. OFFLINE") == State(phase: .failed, status: "NOT SENT. OFFLINE", step: 1))
    }

    @Test func labelsAndParties() {
        #expect(FaxActivity.label(.send, .dialing) == "TRANSMITTING FAX")
        #expect(FaxActivity.label(.send, .sent) == "FAX SENT")
        #expect(FaxActivity.label(.send, .failed) == "FAX NOT SENT")
        #expect(FaxActivity.label(.print, .waiting) == "INCOMING FAX")
        #expect(FaxActivity.label(.print, .printing) == "PRINTING FAX")
        #expect(FaxActivity.label(.print, .printed) == "FAX PRINTED")
        #expect(FaxActivity.label(.print, .failed) == "FAX NOT PRINTED")
        #expect(FaxActivity.to("Margot") == "TO MARGOT")
        #expect(FaxActivity.from(name: "Margot", number: "+151****0142") == "FROM MARGOT")
        #expect(FaxActivity.from(name: " ", number: "+151****0142") == "FROM +151****0142")
        #expect(FaxActivity.from(name: "", number: nil) == "")
        #expect(FaxActivity.steps(.send) == 2)
        #expect(FaxActivity.steps(.print) == 3)
    }

    @Test func staleAndDismissal() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(FaxActivity.staleDate(.printing, now: now) == now.addingTimeInterval(600))
        #expect(FaxActivity.staleDate(.dialing, now: now) == now.addingTimeInterval(600))
        #expect(FaxActivity.staleDate(.printed, now: now) == nil)
        #expect(FaxActivity.dismissal(.printed, now: now) == now.addingTimeInterval(60))
        #expect(FaxActivity.dismissal(.sent, now: now) == now.addingTimeInterval(60))
        #expect(FaxActivity.dismissal(.failed, now: now) == now.addingTimeInterval(900))
        #expect(FaxActivity.dismissal(.unconfirmed, now: now) == now.addingTimeInterval(900))
        let printing = State(phase: .printing, status: "PRINTING ON KITCHEN", step: 2)
        #expect(FaxActivity.shownStatus(printing, stale: false) == "PRINTING ON KITCHEN")
        #expect(FaxActivity.shownStatus(printing, stale: true) == "NOT HEARD FROM. PRINTING ON KITCHEN")
        let printed = State(phase: .printed, status: "PRINTED ON KITCHEN", step: 3)
        #expect(FaxActivity.shownStatus(printed, stale: true) == "PRINTED ON KITCHEN")
    }

    @Test func changes() {
        let waiting = FaxActivity.state(for: job(.waiting))
        // A waiting job with nothing shown starts nothing; a print does.
        #expect(FaxActivity.change(job: job(.waiting), current: nil) == .none)
        #expect(FaxActivity.change(job: job(.printing), current: nil) == .start(FaxActivity.state(for: job(.printing))))
        // A pushed activity (waiting) is updated as the job moves.
        #expect(FaxActivity.change(job: job(.waiting), current: waiting) == .none)
        #expect(FaxActivity.change(job: job(.printing), current: waiting) == .update(FaxActivity.state(for: job(.printing))))
        #expect(FaxActivity.change(job: job(.printed), current: waiting) == .end(FaxActivity.state(for: job(.printed))))
        #expect(FaxActivity.change(job: job(.failed), current: waiting) == .end(FaxActivity.state(for: job(.failed))))
        // An old printed job with nothing shown is left alone.
        #expect(FaxActivity.change(job: job(.printed), current: nil) == .none)
        // On the roll with no job: nothing prints it.
        #expect(FaxActivity.change(job: nil, current: waiting) == .endNow)
        #expect(FaxActivity.change(job: nil, current: nil) == .none)
    }

    @Test func keys() {
        let fax = SavedFax(id: "f1", ref: "FX-000025", from: nil, date: nil, width: 1, height: 1, receivedAt: Date(), file: "f1.png")
        #expect(FaxActivity.key(for: fax, id: "f1") == "FX-000025")
        #expect(FaxActivity.key(for: nil, id: "f1") == "f1")
    }

    /// The server's push-to-start JSON (`liveActivityStart`) decodes as the
    /// attributes and state.
    @Test func decodesTheServersPushToStart() throws {
        let aps = """
        {"attributes": {"kind": "print", "party": "", "key": "FX-000025"},
         "content-state": {"phase": "waiting", "status": "WAITING FOR PRINTER", "step": 1}}
        """
        let json = try #require(try JSONSerialization.jsonObject(with: Data(aps.utf8)) as? [String: Any])
        let attributes = try JSONDecoder().decode(FaxActivityAttributes.self,
                                                  from: JSONSerialization.data(withJSONObject: json["attributes"] as Any))
        let state = try JSONDecoder().decode(State.self, from: JSONSerialization.data(withJSONObject: json["content-state"] as Any))
        #expect(attributes.kind == .print)
        #expect(attributes.party == "")
        #expect(attributes.key == "FX-000025")
        #expect(state == State(phase: .waiting, status: "WAITING FOR PRINTER", step: 1))
    }

    /// An activity a push started names the sender once the fax is here.
    @Test func aPushStartedActivityLearnsItsSender() {
        let pushed = State(phase: .waiting, status: "WAITING FOR PRINTER", step: 1)
        let attributes = FaxActivityAttributes(kind: .print, party: "", key: "FX-000025")
        #expect(FaxActivity.party(attributes, pushed) == "")
        let job = PrintJobs().claimOnly("f1", on: UUID(), name: "EPSON")?["f1"]
        guard case .update(let next) = FaxActivity.change(job: job, party: "FROM MARGOT", current: pushed) else {
            Issue.record("no update")
            return
        }
        #expect(FaxActivity.party(attributes, next) == "FROM MARGOT")
        #expect(FaxActivity.change(job: job, party: "FROM MARGOT", current: next) == .none)
    }

    @Test func startTokenGoesOnlyWithAPrinter() throws {
        #expect(Push.startToken("ab", printsFaxes: true, activitiesEnabled: true) == "ab")
        #expect(Push.startToken("ab", printsFaxes: false, activitiesEnabled: true) == nil)
        #expect(Push.startToken("ab", printsFaxes: true, activitiesEnabled: false) == nil)
        let sent = PushRegistration(machine: "m1", token: "ab", environment: "sandbox")
        var next = sent
        next.startToken = "cd"
        #expect(Push.needsSending(next, last: sent))
        // A registration saved before start tokens decodes with none.
        let old = Data(#"{"machine":"m1","token":"ab","environment":"sandbox"}"#.utf8)
        #expect(try JSONDecoder().decode(PushRegistration.self, from: old) == sent)
    }
}
