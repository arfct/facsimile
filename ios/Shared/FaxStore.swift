import Foundation

/// Files in the app group container:
///
///     machine.json           the MachineConfig, token included
///     faxes/<id>.png         a rendered fax, 1-bit, `width` pixels wide
///     faxes/<id>.json        its SavedFax record
///     faxes/source/<id>/     what it was drawn from, to draw it again at a
///                            printer's width (`FaxSource`), and those
///                            drawings (`print-<dots>.rows`)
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
    var configURL: URL { root.appendingPathComponent("machine.json") }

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

    /// `source`, when given, is kept with it, so it prints from a drawing at
    /// each printer's own width (`PrintWidth`).
    @discardableResult
    func saveFax(id: String, png: Data, width: Int, height: Int, ref: String?, from: Party?, date: String?, receivedAt: Date = Date(),
                 source: FaxSource? = nil) throws -> SavedFax {
        try FileManager.default.createDirectory(at: faxesDirectory, withIntermediateDirectories: true)
        let safe = Self.fileSafe(id)
        let record = SavedFax(id: id, ref: ref, from: from, date: date, width: width, height: height, receivedAt: receivedAt, file: "\(safe).png")
        if let source {
            // Kept before the record, so a fax listed always has its source.
            do {
                try saveSource(source, id: id)
            } catch {
                Log.store.error("Source of \(id, privacy: .public) not kept: \(error.localizedDescription, privacy: .public)")
                removeSource(id: id)
            }
        }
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

    // MARK: Sources

    var sourcesDirectory: URL { faxesDirectory.appendingPathComponent("source", isDirectory: true) }

    func sourceFolder(id: String) -> URL {
        sourcesDirectory.appendingPathComponent(Self.fileSafe(id), isDirectory: true)
    }

    private func sourceURL(id: String) -> URL { sourceFolder(id: id).appendingPathComponent("source.json") }

    private func photoURL(id: String, index: Int) -> URL { sourceFolder(id: id).appendingPathComponent("photo-\(index)") }

    /// The fax's rows drawn `dots` wide, once drawn (`PrintWidth`).
    func printRowsURL(id: String, dots: Int) -> URL { sourceFolder(id: id).appendingPathComponent("print-\(dots).rows") }

    func saveSource(_ source: FaxSource, id: String) throws {
        let folder = sourceFolder(id: id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (n, photo) in source.photos.enumerated() {
            try photo.data.write(to: photoURL(id: id, index: n), options: .atomic)
        }
        let record: [String: Any] = ["transmission": source.transmission, "photoTypes": source.photos.map(\.type)]
        let json = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
        try json.write(to: sourceURL(id: id), options: .atomic)
    }

    func hasSource(id: String) -> Bool {
        FileManager.default.fileExists(atPath: sourceURL(id: id).path)
    }

    /// What the fax was drawn from, if it was kept: faxes saved before
    /// sources were kept have none.
    func source(id: String) -> FaxSource? {
        guard let data = try? Data(contentsOf: sourceURL(id: id)),
              let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let transmission = record["transmission"] as? [String: Any]
        else { return nil }
        let types = record["photoTypes"] as? [String] ?? []
        var photos: [FaxSource.Photo] = []
        for (n, type) in types.enumerated() {
            guard let bytes = try? Data(contentsOf: photoURL(id: id, index: n)) else { return nil }
            photos.append(FaxSource.Photo(data: bytes, type: type))
        }
        return FaxSource(transmission: transmission, photos: photos)
    }

    func removeSource(id: String) {
        try? FileManager.default.removeItem(at: sourceFolder(id: id))
    }

    /// Takes a fax off the roll: its picture, record, source and drawings.
    func removeFax(id: String) {
        let safe = Self.fileSafe(id)
        try? FileManager.default.removeItem(at: faxesDirectory.appendingPathComponent("\(safe).json"))
        try? FileManager.default.removeItem(at: faxesDirectory.appendingPathComponent("\(safe).png"))
        removeSource(id: id)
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

/// What a fax was drawn from: the transmission as the renderer takes it and
/// its photos as they came. Kept with a received fax so it can be drawn
/// again at a printer's own width.
struct FaxSource: @unchecked Sendable {
    struct Photo: Sendable, Equatable {
        var data: Data
        /// Its MIME type, `image/jpeg` when the server gave none.
        var type: String
    }

    /// JSON values only (`JSONSerialization`).
    var transmission: [String: Any]
    var photos: [Photo]

    /// The photos as the renderer takes them.
    var dataURLs: [String] {
        photos.map { "data:\($0.type);base64,\($0.data.base64EncodedString())" }
    }
}
