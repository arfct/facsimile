import Foundation

/// Files in the app group container:
///
///     station.json           the MachineConfig, token included (the old name, kept)
///     faxes/<id>.png         a rendered fax, 1-bit, `width` pixels wide
///     faxes/<id>.json        its SavedFax record
///
/// The token is in a plain file in the container, not the keychain. That is
/// enough for a `wrangler dev` build and is listed as not done in ios/README.md.
struct FaxStore: Sendable {
    let root: URL

    init(root: URL) {
        self.root = root
    }

    /// The app group container, or Application Support when the group is not
    /// available (an unsigned build on a device). The fallback is not shared
    /// with the extensions, so it is logged.
    static let shared: FaxStore = {
        if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.id) {
            return FaxStore(root: url)
        }
        Log.store.error("App group \(AppGroup.id, privacy: .public) unavailable; using Application Support")
        let fallback = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return FaxStore(root: fallback)
    }()

    var faxesDirectory: URL { root.appendingPathComponent("faxes", isDirectory: true) }
    var configURL: URL { root.appendingPathComponent("station.json") }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    // MARK: Machine

    func loadConfig() -> MachineConfig? {
        guard let data = try? Data(contentsOf: configURL) else { return nil }
        return try? Self.decoder.decode(MachineConfig.self, from: data)
    }

    func saveConfig(_ config: MachineConfig) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Self.encoder.encode(config).write(to: configURL, options: .atomic)
    }

    // MARK: Faxes

    func imageURL(for fax: SavedFax) -> URL {
        faxesDirectory.appendingPathComponent(fax.file)
    }

    @discardableResult
    func saveFax(id: String, png: Data, width: Int, height: Int, ref: String?, from: Party?, date: String?, receivedAt: Date = Date()) throws -> SavedFax {
        try FileManager.default.createDirectory(at: faxesDirectory, withIntermediateDirectories: true)
        let safe = Self.fileSafe(id)
        let record = SavedFax(id: id, ref: ref, from: from, date: date, width: width, height: height, receivedAt: receivedAt, file: "\(safe).png")
        try png.write(to: faxesDirectory.appendingPathComponent(record.file), options: .atomic)
        try Self.encoder.encode(record).write(to: faxesDirectory.appendingPathComponent("\(safe).json"), options: .atomic)
        return record
    }

    /// Every saved fax, oldest first.
    func listFaxes() -> [SavedFax] {
        let files = (try? FileManager.default.contentsOfDirectory(at: faxesDirectory, includingPropertiesForKeys: nil)) ?? []
        let records = files
            .filter { $0.pathExtension == "json" }
            .compactMap { url -> SavedFax? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? Self.decoder.decode(SavedFax.self, from: data)
            }
        return records.sorted { ($0.receivedAt, $0.id) < ($1.receivedAt, $1.id) }
    }

    func latest() -> SavedFax? {
        listFaxes().last
    }

    func contains(id: String) -> Bool {
        FileManager.default.fileExists(atPath: faxesDirectory.appendingPathComponent("\(Self.fileSafe(id)).json").path)
    }

    func removeAllFaxes() throws {
        if FileManager.default.fileExists(atPath: faxesDirectory.path) {
            try FileManager.default.removeItem(at: faxesDirectory)
        }
    }

    /// IDs come from the server; keep them to characters safe in a file name.
    static func fileSafe(_ id: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let mapped = id.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let s = String(mapped)
        return s.isEmpty ? "fax" : s
    }
}
