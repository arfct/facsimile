import Foundation

/// The faxes that did not reach the paper while a printer was set up, kept
/// in the app group container as `unprinted.json`, a list of fax IDs.
extension FaxStore {
    var unprintedURL: URL { root.appendingPathComponent("unprinted.json") }

    func loadUnprinted() -> Set<String> {
        guard let data = try? Data(contentsOf: unprintedURL),
              let ids = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(ids)
    }

    func saveUnprinted(_ ids: Set<String>) {
        if ids.isEmpty {
            try? FileManager.default.removeItem(at: unprintedURL)
            return
        }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? JSONEncoder().encode(ids.sorted()).write(to: unprintedURL, options: .atomic)
    }
}
