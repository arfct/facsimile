import Foundation

/// The renderer package's manifest, `public/render/manifest.json`, written by
/// `server/scripts/build-forms.mjs` (server/public/render/README.md, "The
/// package"). It lists the forms the pickers offer, in order, every form the
/// package draws, and the sha256 of each file.
struct RendererManifest: Codable, Sendable, Equatable {
    struct Check: Codable, Sendable, Equatable {
        var name: String
        var label: String
    }

    struct Form: Codable, Sendable, Equatable {
        var id: String
        var label: String
        var re: Bool
        var checks: [Check]
    }

    var version: String
    var api: Int
    /// Where the `files` paths start, resolved against the manifest's URL.
    var root: String?
    var forms: [Form]
    /// Every form id the package draws, offered or not.
    var templates: [String]
    /// Path under `root` to `sha256-<hex>`.
    var files: [String: String]

    static func decode(_ data: Data) -> RendererManifest? {
        try? JSONDecoder().decode(RendererManifest.self, from: data)
    }

    /// The offered forms, in picker order.
    var faxForms: [FaxForm] {
        forms.map { FaxForm(id: $0.id, label: $0.label, checks: $0.checks.map(\.name), printsRE: $0.re) }
    }

    /// True when the package draws `form` (a `data-form` value).
    func draws(_ form: String) -> Bool {
        templates.contains(form) || forms.contains { $0.id == form }
    }
}

/// The renderer package the app draws with: the copy of `server/public` in
/// the bundle.
enum RendererPackage {
    /// The highest `api` (`window.facsimile.version`) this build supports.
    static let supportedAPI = 1

    /// The bundle's `public` folder: the renderer page, the forms and the
    /// font library. Nil in a target that does not bundle it.
    static var bundledFolder: URL? {
        Bundle.main.url(forResource: "public", withExtension: nil)
    }

    /// The folder the renderer loads from.
    static var activeFolder: URL? { bundledFolder }

    /// The manifest of a package folder, or nil when it has none or it does
    /// not parse.
    static func manifest(in folder: URL) -> RendererManifest? {
        (try? Data(contentsOf: folder.appendingPathComponent("render/manifest.json"))).flatMap(RendererManifest.decode)
    }

    nonisolated(unsafe) private static var cached: (folder: URL, manifest: RendererManifest)?
    private static let lock = NSLock()

    /// The active package's manifest, read once per folder.
    static var activeManifest: RendererManifest? {
        guard let folder = activeFolder else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if let cached, cached.folder == folder { return cached.manifest }
        guard let manifest = manifest(in: folder) else {
            Log.render.error("No renderer manifest in \(folder.path, privacy: .public)")
            return nil
        }
        cached = (folder, manifest)
        return manifest
    }
}
