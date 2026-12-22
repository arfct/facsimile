import Foundation
import OSLog

/// The app group the app, the widget and the share extension share.
enum AppGroup {
    static let id = "group.com.artifact.facsimile"
}

/// Loggers for the three targets. Read them with
/// `xcrun simctl spawn <udid> log show --predicate 'subsystem == "com.artifact.facsimile"'`.
enum Log {
    static let subsystem = "com.artifact.facsimile"
    static let machine = Logger(subsystem: subsystem, category: "machine")
    static let render = Logger(subsystem: subsystem, category: "render")
    static let api = Logger(subsystem: subsystem, category: "api")
    static let store = Logger(subsystem: subsystem, category: "store")
    static let share = Logger(subsystem: subsystem, category: "share")
    static let widget = Logger(subsystem: subsystem, category: "widget")
    static let debug = Logger(subsystem: subsystem, category: "debug")
}

/// A name and a number, as the server puts them in a transmission.
struct Party: Codable, Sendable, Hashable {
    var name: String?
    var number: String?
    /// The sender's handle, for replying (deep-links plan). Absent from
    /// transmissions sent before handles existed.
    var handle: String?
}

/// A transmission as `GET /v1/machines/{id}/poll` returns it. Only the fields
/// the app reads are decoded; the renderer gets the raw JSON object.
struct Transmission: Codable, Sendable {
    var id: String
    var ref: String?
    var from: Party?
    var to: Party?
    var date: String?
    var html: String
    var photos: Int?
}

/// This phone's machine, saved in the app group so the share extension can
/// send with the same token.
struct MachineConfig: Codable, Sendable, Equatable {
    var server: String
    var name: String
    var number: String
    var machineID: String?
    var token: String?
    var width: Int = 384
    /// This address's handle, from the claim. Nil for a machine claimed
    /// before handles existed.
    var handle: String?
    /// True while a CrossPoint e-reader is set up for this machine
    /// (docs/plans/2026-12-13-crosspoint.md). Nil on machines saved before.
    var reader: Bool?
    /// The person's addresses as the server last answered them
    /// (docs/plans/2026-12-14-linked-numbers.md). Nil on machines saved
    /// before, until the server is asked.
    var account: Account? = nil

    var isRegistered: Bool { machineID != nil && token != nil }

    /// The address faxes go out from: the account's default, or the claimed
    /// number while the account is not known.
    var fromNumber: String { account?.sendFrom ?? number }

    /// The handle faxes go out with: the default address's, or this
    /// machine's while the account is not known.
    var fromHandle: String? {
        guard let account else { return handle }
        let entry = account.numbers.first { $0.number == account.sendFrom }
        return entry?.handle ?? (account.sendFrom == number ? handle : nil)
    }

    /// The account's addresses in order, or the claimed number alone.
    var numbers: [LinkedNumber] {
        account?.numbers ?? [LinkedNumber(number: number, handle: handle, isDefault: true)]
    }

    /// True when `address` (a number, an email address or `~HANDLE`) is one
    /// of this account's own: a fax to it is a self send, which prints the
    /// content alone (server/public/render/README.md, "Self sends").
    func isOwn(_ address: String) -> Bool {
        let a = address.trimmingCharacters(in: .whitespaces)
        guard !a.isEmpty else { return false }
        if a.hasPrefix("~") {
            let h = a.dropFirst().uppercased()
            return numbers.contains { $0.handle?.uppercased() == h }
        }
        return numbers.contains { $0.number.caseInsensitiveCompare(a) == .orderedSame }
    }

    /// The simulator talks to `npm run dev` on the Mac; a phone talks to
    /// the deployed Worker.
    #if targetEnvironment(simulator)
    static let defaultServer = "http://localhost:8791"
    #else
    static let defaultServer = "https://facsimile.fyi"
    #endif
}

/// A person's addresses, linked: the server's answer to `GET /api/v1/account`
/// and each change, and part of a claim's.
struct Account: Codable, Sendable, Equatable {
    /// The default: faxes go out from it.
    var sendFrom: String
    /// In the order the addresses joined.
    var numbers: [LinkedNumber]

    func entry(_ number: String) -> LinkedNumber? { numbers.first { $0.number == number } }
}

/// One address of an account.
struct LinkedNumber: Codable, Sendable, Equatable, Hashable, Identifiable {
    var number: String
    var handle: String?
    var isDefault: Bool

    var id: String { number }

    enum CodingKeys: String, CodingKey {
        case number, handle
        case isDefault = "default"
    }

    init(number: String, handle: String?, isDefault: Bool) {
        self.number = number
        self.handle = handle
        self.isDefault = isDefault
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        number = try c.decode(String.self, forKey: .number)
        handle = try c.decodeIfPresent(String.self, forKey: .handle)
        isDefault = try c.decodeIfPresent(Bool.self, forKey: .isDefault) ?? false
    }
}

/// A fax this phone received and rendered. The PNG lies beside this record.
struct SavedFax: Codable, Sendable, Identifiable, Equatable {
    var id: String
    var ref: String?
    var from: Party?
    var date: String?
    var width: Int
    var height: Int
    var receivedAt: Date
    var file: String
}

/// A cover sheet the compose sheet offers, named by its id, the payload's
/// `data-form` (`standard`, `banner`, `gift`). The list and its order come
/// from the renderer package's manifest (`RendererManifest`), never from the
/// board's numbers; code names a form by id, never by position. A form the
/// receiver's renderer does not know draws as the plain sheet.
struct FaxForm: Sendable, Identifiable, Hashable {
    /// The `data-form` value; "none" for the sheet with no form.
    var id: String
    /// The picker's name for the form, from `forms.json`.
    var label: String
    /// The form's check boxes, in the order its template prints them. They go
    /// in the payload's `data-checks`.
    var checks: [String] = []
    /// False for a form whose template has no RE line: an RE is not printed.
    var printsRE: Bool = true

    /// The payload with no `data-form`, drawn on the plain sheet. Always first
    /// in the pickers, and in no manifest.
    static let none = FaxForm(id: "none", label: "NONE")

    /// The value for `data-form`, or nil for a sheet with no form.
    var dataForm: String? { id == Self.none.id ? nil : id }

    /// The same form whatever its label: a form is its id.
    static func == (a: FaxForm, b: FaxForm) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// The forms the pickers offer: `none`, then the active package's forms in
    /// its manifest's order.
    static var all: [FaxForm] { [.none] + (RendererPackage.activeManifest?.faxForms ?? []) }

    /// The offered form with this id, or nil.
    static func named(_ id: String?, in forms: [FaxForm] = all) -> FaxForm? {
        forms.first { $0.id == id }
    }

    /// The form with this id: the offered one, or one with no checks for an
    /// id the active manifest does not offer.
    static func form(_ id: String) -> FaxForm {
        id == none.id ? .none : named(id) ?? FaxForm(id: id, label: id.uppercased())
    }
}
