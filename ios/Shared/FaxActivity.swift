import ActivityKit
import Foundation

/// A Live Activity while a fax sends or prints
/// (docs/plans/2026-12-20-live-activities.md). Compiled into the app, which
/// starts, updates and ends it, and the widget, which draws it. The server's
/// push-to-start builds the same JSON (`liveActivityStart` in
/// server/src/push.ts): change one, change both.
struct FaxActivityAttributes: ActivityAttributes {
    enum Kind: String, Codable, Hashable, Sendable {
        case send, print
    }

    enum Phase: String, Codable, Hashable, Sendable {
        /// A send that is dialing and uploading.
        case dialing
        /// A print waiting for a printer, or for a retry.
        case waiting
        case printing
        case sent
        case printed
        /// All of it went to the printer, which did not say it printed.
        case unconfirmed
        case failed
    }

    struct ContentState: Codable, Hashable, Sendable {
        var phase: Phase
        /// The line under the label: the roll's print line, or the compose
        /// sheet's status, in its words.
        var status: String
        /// How far it got, 1 to `FaxActivity.steps(kind)`.
        var step: Int
        /// The other party, once the app knows it. An activity a push started
        /// has none in its attributes, which can't change after the start.
        var party: String?
    }

    var kind: Kind
    /// `TO <NAME>` or `FROM <NAME>`; empty when there is no one to name yet.
    /// Read it through `FaxActivity.party`.
    var party: String
    /// The fax's ref, or its ID when it has none. One activity per key.
    var key: String
}

/// The pure parts of a fax's Live Activity, the same on Android
/// (`FaxProgress.kt`).
enum FaxActivity {
    typealias State = FaxActivityAttributes.ContentState
    typealias Phase = FaxActivityAttributes.Phase
    typealias Kind = FaxActivityAttributes.Kind

    /// An open activity reads as stale this long after its last update
    /// (decision 5). Each update moves it.
    static let staleAfter: TimeInterval = 10 * 60
    /// A sent or printed activity stays this long on the Lock Screen.
    static let successShown: TimeInterval = 60
    /// A failed or unconfirmed one stays this long with its failure.
    static let failureShown: TimeInterval = 15 * 60

    static func steps(_ kind: Kind) -> Int { kind == .send ? 2 : 3 }

    static func isOpen(_ phase: Phase) -> Bool {
        phase == .dialing || phase == .waiting || phase == .printing
    }

    static func isFailure(_ phase: Phase) -> Bool {
        phase == .failed || phase == .unconfirmed
    }

    /// The label in caps, above the status.
    static func label(_ kind: Kind, _ phase: Phase) -> String {
        switch (kind, phase) {
        case (.send, .sent): "FAX SENT"
        case (.send, .failed): "FAX NOT SENT"
        case (.send, _): "TRANSMITTING FAX"
        case (.print, .waiting), (.print, .dialing): "INCOMING FAX"
        case (.print, .printing): "PRINTING FAX"
        case (.print, .printed), (.print, .sent): "FAX PRINTED"
        case (.print, .unconfirmed): "FAX SENT TO PRINTER"
        case (.print, .failed): "FAX NOT PRINTED"
        }
    }

    /// The short word for the compact Dynamic Island and Android's chip, where
    /// TRANSMITTING does not fit.
    static func short(_ phase: Phase) -> String {
        switch phase {
        case .dialing: "SENDING"
        case .waiting: "WAITING"
        case .printing: "PRINTING"
        case .sent: "SENT"
        case .printed: "PRINTED"
        case .unconfirmed: "SENT"
        case .failed: "FAILED"
        }
    }

    /// When an activity in `phase` reads as stale; nil when it is over.
    static func staleDate(_ phase: Phase, now: Date) -> Date? {
        isOpen(phase) ? now.addingTimeInterval(staleAfter) : nil
    }

    /// When an ended activity leaves the Lock Screen.
    static func dismissal(_ phase: Phase, now: Date) -> Date {
        now.addingTimeInterval(isFailure(phase) ? failureShown : successShown)
    }

    /// The status as shown: an open activity gone stale says so first
    /// (decision 5).
    static func shownStatus(_ state: State, stale: Bool) -> String {
        guard stale, isOpen(state.phase) else { return state.status }
        return "NOT HEARD FROM. \(state.status)"
    }

    // MARK: Sending

    static func dialing() -> State { State(phase: .dialing, status: "TRANSMITTING", step: 1) }

    static func sent(ref: String?) -> State {
        State(phase: .sent, status: ref.map { "SENT. REF \($0)" } ?? "SENT", step: 2)
    }

    static func sendFailed(_ message: String) -> State { State(phase: .failed, status: message, step: 1) }

    /// `TO <NAME>` for a send.
    static func to(_ name: String) -> String { "TO \(name.uppercased())" }

    /// `FROM` the sender's name, else their number, else nothing, for a
    /// print. Never the handle, which names no one to a reader.
    static func from(name: String?, number: String?) -> String {
        for who in [name, number] {
            if let who = who?.trimmingCharacters(in: .whitespaces), !who.isEmpty { return "FROM \(who.uppercased())" }
        }
        return ""
    }

    /// The party line as shown: the state's, else the one it started with.
    static func party(_ attributes: FaxActivityAttributes, _ state: State) -> String {
        state.party ?? attributes.party
    }
}
