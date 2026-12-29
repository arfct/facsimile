import ActivityKit
import Foundation
import UIKit

/// The print activity's state for a fax's print job (live-activities plan,
/// decision 1): the roll's print line, without the time.
extension FaxActivity {
    static func state(for job: PrintJob) -> State {
        let name = (job.printerName ?? "PRINTER").uppercased()
        switch job.state {
        case .waiting:
            return State(phase: .waiting, status: PrintOnce.line(job) ?? "WAITING FOR PRINTER", step: 1)
        case .printing:
            return State(phase: .printing, status: "PRINTING ON \(name)", step: 2)
        case .printed:
            return State(phase: .printed, status: "PRINTED ON \(name)", step: 3)
        case .unconfirmed:
            return State(phase: .unconfirmed, status: "SENT TO \(name). NOT CONFIRMED", step: 3)
        case .failed:
            return State(phase: .failed, status: "NOT PRINTED: \(job.reason ?? "PRINTER ERROR")", step: job.tries > 0 ? 2 : 1)
        }
    }

    /// The key of a fax's activity: its ref, as the server's push-to-start
    /// has it, or its ID.
    static func key(for fax: SavedFax?, id: String) -> String { fax?.ref ?? id }

    /// What to do with a fax's print activity, given its job (decision 2).
    enum Change: Equatable {
        case none
        case start(State)
        case update(State)
        case end(State)
        /// On the roll with no job: nothing prints it.
        case endNow
    }

    /// `current` is the shown activity's state, nil when there is none (or
    /// it ended). `party` is who the fax is from, nil or empty when not known.
    static func change(job: PrintJob?, party: String? = nil, current: State?) -> Change {
        guard let job else { return current == nil ? .none : .endNow }
        var next = state(for: job)
        if let party, !party.isEmpty { next.party = party }
        if job.isOpen {
            if let current { return current == next ? .none : .update(next) }
            // Only a print under way starts one; a fax that waits for a
            // printer that is not there shows on the roll.
            return job.state == .printing ? .start(next) : .none
        }
        return current == nil ? .none : .end(next)
    }
}

/// Starts, updates and ends the app's Live Activities. Only the app does:
/// `Activity.request` is not available to the share extension (decision 3).
@MainActor
final class LiveActivities {
    static let shared = LiveActivities()

    typealias FaxLiveActivity = Activity<FaxActivityAttributes>

    var enabled: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    nonisolated private static func find(_ id: String) -> FaxLiveActivity? {
        FaxLiveActivity.activities.first { $0.id == id }
    }

    /// The shown (active or stale) activity with `key`.
    func activity(_ key: String) -> FaxLiveActivity? {
        FaxLiveActivity.activities.first {
            $0.attributes.key == key && ($0.activityState == .active || $0.activityState == .stale)
        }
    }

    /// Starts an activity; iOS allows it only while the app is in front.
    @discardableResult
    func start(_ kind: FaxActivity.Kind, party: String, key: String, state: FaxActivity.State, now: Date = Date()) -> Bool {
        guard enabled else { return false }
        if let shown = activity(key) {
            update(shown, state, now: now)
            return true
        }
        do {
            let attributes = FaxActivityAttributes(kind: kind, party: party, key: key)
            _ = try FaxLiveActivity.request(
                attributes: attributes,
                content: ActivityContent(state: state, staleDate: FaxActivity.staleDate(state.phase, now: now)),
                pushType: nil)
            Log.machine.info("Started the \(kind.rawValue, privacy: .public) activity of \(key, privacy: .public)")
            return true
        } catch {
            Log.machine.error("No \(kind.rawValue, privacy: .public) activity: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    func update(_ key: String, _ state: FaxActivity.State, now: Date = Date()) {
        guard let shown = activity(key) else { return }
        update(shown, state, now: now)
    }

    private func update(_ activity: FaxLiveActivity, _ state: FaxActivity.State, now: Date) {
        // Activity is not Sendable: a task off the main actor finds it again
        // by its ID.
        let id = activity.id
        let content = ActivityContent(state: state, staleDate: FaxActivity.staleDate(state.phase, now: now))
        Task.detached { await Self.find(id)?.update(content) }
    }

    /// Ends an activity with its last state: gone at once when `now`, else
    /// after the time decision 5 gives its phase.
    func end(_ key: String, _ state: FaxActivity.State?, immediately: Bool = false, now: Date = Date()) {
        guard let shown = activity(key) else { return }
        let content = state.map { ActivityContent(state: $0, staleDate: nil) }
        let policy: ActivityUIDismissalPolicy = immediately
            ? .immediate : .after(FaxActivity.dismissal(state?.phase ?? .failed, now: now))
        let id = shown.id
        Task.detached { await Self.find(id)?.end(content, dismissalPolicy: policy) }
        Log.machine.info("Ended the activity of \(key, privacy: .public) \(state?.phase.rawValue ?? "now", privacy: .public)")
    }

    /// Brings the print activities in line with the jobs (decision 2).
    func syncPrints(jobs: PrintJobs, faxes: [SavedFax], party: (SavedFax?) -> String) {
        guard enabled else { return }
        let byID = Dictionary(faxes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var ids = Set(jobs.jobs.keys)
        // A fax on the roll with no job, whose activity a push started.
        for fax in faxes where jobs[fax.id] == nil && activity(FaxActivity.key(for: fax, id: fax.id)) != nil {
            ids.insert(fax.id)
        }
        let openPrints = jobs.open.count
        for id in ids {
            let fax = byID[id]
            let key = FaxActivity.key(for: fax, id: id)
            let shown = activity(key)
            switch FaxActivity.change(job: jobs[id], party: party(fax), current: shown?.content.state) {
            case .none: break
            case .start(let s): start(.print, party: party(fax), key: key, state: s)
            case .update(let s): update(key, s)
            case .end(let s):
                // Only the newest stays when another print is still open.
                end(key, s, immediately: s.phase == .printed && openPrints > 0)
            case .endNow: end(key, nil, immediately: true)
            }
        }
    }

    /// When the app comes to the front: a stale activity with no open job
    /// behind it ends (decision 5).
    func endStale(jobs: PrintJobs, faxes: [SavedFax]) {
        let open = Set(jobs.open.map { id in FaxActivity.key(for: faxes.first { $0.id == id }, id: id) })
        for a in FaxLiveActivity.activities where a.activityState == .stale && a.attributes.kind == .print
            && !open.contains(a.attributes.key) {
            let id = a.id
            Task.detached { await Self.find(id)?.end(nil, dismissalPolicy: .immediate) }
            Log.machine.info("Ended the stale activity of \(a.attributes.key, privacy: .public)")
        }
    }

    /// The install's push-to-start token, hex, as it comes and changes
    /// (decision 4).
    func watchStartTokens(_ arrived: @escaping @MainActor (String) -> Void) {
        Task {
            for await data in FaxLiveActivity.pushToStartTokenUpdates {
                arrived(Push.hex(data))
            }
        }
    }
}

extension LiveActivities: FaxActivityStarter {
    func started(_ kind: FaxActivity.Kind, party: String, key: String, state: FaxActivity.State) {
        start(kind, party: party, key: key, state: state)
    }

    func ended(key: String, state: FaxActivity.State?) {
        end(key, state, immediately: state == nil)
    }
}
