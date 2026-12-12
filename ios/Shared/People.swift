import Foundation

/// A person added from a link or from a fax's sender: a handle and the name
/// the user gave them. No number; nothing goes into the phone's contacts.
struct Person: Codable, Sendable, Hashable, Identifiable {
    var handle: String
    var name: String

    var id: String { handle }

    var recipient: Recipient { Recipient(person: handle, name: name.isEmpty ? nil : name) }
}

/// Saved people, sorted by name, in `people.json` beside `recents.json`.
extension FaxStore {
    var peopleURL: URL { root.appendingPathComponent("people.json") }

    func people() -> [Person] {
        guard let data = try? Data(contentsOf: peopleURL) else { return [] }
        return (try? JSONDecoder().decode([Person].self, from: data)) ?? []
    }

    /// Adds a person, or renames the one with the same handle.
    @discardableResult
    func savePerson(handle: String, name: String) -> Person {
        let person = Person(handle: handle, name: name.trimmingCharacters(in: .whitespacesAndNewlines))
        var list = people().filter { $0.handle != handle }
        list.append(person)
        list.sort { ($0.name.isEmpty ? $0.handle : $0.name).localizedCaseInsensitiveCompare($1.name.isEmpty ? $1.handle : $1.name) == .orderedAscending }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try JSONEncoder().encode(list).write(to: peopleURL, options: .atomic)
            Log.store.info("Saved person \(handle, privacy: .public); \(list.count) people")
        } catch {
            Log.store.error("Could not save people: \(error.localizedDescription, privacy: .public)")
        }
        return person
    }
}
