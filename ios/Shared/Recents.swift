import Foundation

/// A recipient faxed before, kept in the app group so the share extension can
/// offer it first. Only the name shown and the E.164 number are kept.
struct Recipient: Codable, Sendable, Hashable, Identifiable {
    var name: String?
    var number: String
    var label: String?

    var id: String { number + "|" + (name ?? "") + "|" + (label ?? "") }

    /// The name of the picker's first row, this station's own number.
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
        var list = recentRecipients().filter { $0.number != recipient.number }
        list.insert(Recipient(name: recipient.name, number: recipient.number, label: nil), at: 0)
        list = Array(list.prefix(Self.recentLimit))
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? JSONEncoder().encode(list).write(to: recentsURL, options: .atomic)
    }
}
