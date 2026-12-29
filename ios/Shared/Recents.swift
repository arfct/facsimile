import Foundation

/// A recipient faxed before, kept in the app group so the share extension can
/// offer it first. Only the name shown and the E.164 number are kept, or, for
/// a person added from a link, the name and the handle.
struct Recipient: Codable, Sendable, Hashable, Identifiable {
    var name: String?
    /// E.164 number or email address. Empty for a person known only by handle.
    var number: String
    var label: String?
    /// A person's handle (deep-links plan). Sent as `~HANDLE` in `to`.
    var handle: String?

    init(name: String?, number: String, label: String? = nil, handle: String? = nil) {
        self.name = name
        self.number = number
        self.label = label
        self.handle = handle
    }

    /// A person from a link or a fax: a handle and a name, no number.
    init(person handle: String, name: String?) {
        self.init(name: name, number: "", label: nil, handle: handle)
    }

    var id: String { address + "|" + (name ?? "") + "|" + (label ?? "") }

    /// What goes in `to` of `POST /faxes`: `~HANDLE` for a person, else the number.
    var address: String { handle.map { "~" + $0 } ?? number }

    /// The address as a row shows it.
    var displayAddress: String { handle.map { "~" + $0 } ?? PhoneNumber.display(number) }

    /// The name, if any, then the address: `DAN +1 415 555 0188`.
    var display: String { Self.display(name: name, address: displayAddress) }

    static func display(name: String?, address: String) -> String {
        let name = (name ?? "").trimmingCharacters(in: .whitespaces).uppercased()
        let address = address.uppercased()
        return [name, address].filter { !$0.isEmpty }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            .joined(separator: " ")
    }

    /// The name of the picker's first row, this machine's own number.
    static let myselfName = "Myself"
}

/// The last recipients faxed, newest first, in `recents.json` in the container.
extension FaxStore {
    static let recentLimit = 8

    var recentsURL: URL { root.appendingPathComponent("recents.json") }

    func recentRecipients() -> [Recipient] {
        guard let data = try? Data(contentsOf: recentsURL) else { return [] }
        return (try? JSONDecoder().decode([Recipient].self, from: data)) ?? []
    }

    func rememberRecipient(_ recipient: Recipient) {
        var list = recentRecipients().filter { $0.address != recipient.address }
        list.insert(Recipient(name: recipient.name, number: recipient.number, label: nil, handle: recipient.handle), at: 0)
        list = Array(list.prefix(Self.recentLimit))
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? JSONEncoder().encode(list).write(to: recentsURL, options: .atomic)
    }
}
