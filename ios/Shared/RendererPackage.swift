import CryptoKit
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

/// The renderer package the app draws with: the active downloaded package in
/// the app group container, or the copy of `server/public` in the bundle.
/// The app downloads packages (`RendererStore.update`); the share extension
/// only reads the active one.
enum RendererPackage {
    /// The highest `api` (`window.facsimile.version`) this build supports.
    static let supportedAPI = 1

    /// The bundle's `public` folder: the renderer page, the forms and the
    /// font library. Nil in a target that does not bundle it.
    static var bundledFolder: URL? {
        Bundle.main.url(forResource: "public", withExtension: nil)
    }

    /// The store in the app group container, or nil where the group is not
    /// available (an unsigned build on a device).
    static let store: RendererStore? = {
        guard let bundled = bundledFolder,
              let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.id),
              let defaults = UserDefaults(suiteName: AppGroup.id)
        else { return nil }
        return RendererStore(root: group.appendingPathComponent("renderer", isDirectory: true),
                             bundled: bundled, defaults: defaults)
    }()

    /// The folder the renderer loads from: the active package's, or the
    /// bundle's.
    static var activeFolder: URL? { store?.activeFolder ?? bundledFolder }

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

    /// The manifest the app asks for: the one for the highest `api` it
    /// supports, on its server. `FACSIMILE_RENDER_MANIFEST` overrides it in
    /// debug builds.
    static func manifestURL(server: String?) -> URL? {
        #if DEBUG
        if let url = ProcessInfo.processInfo.environment["FACSIMILE_RENDER_MANIFEST"] { return URL(string: url) }
        #endif
        let base = (server ?? MachineConfig.defaultServer).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return URL(string: "\(base)/render/api/\(supportedAPI)/manifest.json")
    }

    /// The `data-form` of a transmission's HTML, or nil for none.
    static func form(ofHTML html: String?) -> String? {
        guard let html, let match = html.firstMatch(of: /data-form="([a-z0-9-]+)"/) else { return nil }
        return String(match.1)
    }
}

/// Downloads, checks, keeps and activates renderer packages (plan, "The apps
/// download and keep packages"). Packages live in `root/<version>/`; the
/// active version is in `defaults`. The previous package is kept until the
/// next one is active; older ones are deleted.
final class RendererStore: @unchecked Sendable {
    typealias Fetch = @Sendable (URL) async throws -> Data

    enum Outcome: Equatable, Sendable {
        case activated(String)
        case current
        case unsupportedAPI(Int)
        case hashMismatch(String)
        case failed(String)
    }

    static let activeKey = "renderer.active"

    let root: URL
    let bundled: URL
    private let defaults: UserDefaults
    private let lock = NSLock()
    private let gate = Gate()

    /// One update at a time.
    private actor Gate {
        private var busy = false
        func enter() async {
            while busy { try? await Task.sleep(for: .milliseconds(50)) }
            busy = true
        }
        func leave() { busy = false }
    }

    init(root: URL, bundled: URL, defaults: UserDefaults) {
        self.root = root
        self.bundled = bundled
        self.defaults = defaults
    }

    /// The active version, when its folder is complete.
    var activeVersion: String? {
        guard let version = defaults.string(forKey: Self.activeKey) else { return nil }
        let manifest = root.appendingPathComponent(version).appendingPathComponent("render/manifest.json")
        return FileManager.default.fileExists(atPath: manifest.path) ? version : nil
    }

    /// The active package's folder, or the bundle's.
    var activeFolder: URL {
        activeVersion.map { root.appendingPathComponent($0, isDirectory: true) } ?? bundled
    }

    /// Fetches the manifest at `url` and, when it is a new version with a
    /// supported `api`, builds and activates its package. Files the bundle or
    /// the active package already hold with the same hash are copied; the
    /// rest are fetched. One wrong hash discards the new folder and keeps the
    /// active package.
    func update(manifestURL url: URL, fetch: Fetch) async -> Outcome {
        let data: Data
        do {
            data = try await fetch(url)
        } catch {
            return .failed("manifest: \(error.localizedDescription)")
        }
        guard let manifest = RendererManifest.decode(data) else { return .failed("manifest does not parse") }
        guard manifest.api == RendererPackage.supportedAPI else { return .unsupportedAPI(manifest.api) }
        let current = activeVersion ?? RendererPackage.manifest(in: bundled)?.version
        if manifest.version == current { return .current }
        guard Self.safe(manifest.version) else { return .failed("bad version \(manifest.version)") }
        let base = URL(string: manifest.root ?? "/", relativeTo: url)?.absoluteURL ?? url

        let fm = FileManager.default
        let staging = root.appendingPathComponent(".staging-\(manifest.version)-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            let sources = [activeFolder, bundled]
            for (path, hash) in manifest.files.sorted(by: { $0.key < $1.key }) {
                guard Self.safe(path) else { return .failed("bad path \(path)") }
                let target = staging.appendingPathComponent(path)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let local = sources.lazy.map({ $0.appendingPathComponent(path) })
                    .first(where: { Self.hash(of: $0) == hash }) {
                    try fm.copyItem(at: local, to: target)
                    continue
                }
                guard let remote = URL(string: path, relativeTo: base)?.absoluteURL else { return .failed("bad path \(path)") }
                let body = try await fetch(remote)
                guard Self.hash(body) == hash else { return .hashMismatch(path) }
                try body.write(to: target)
            }
            // The package carries no fonts: the bundle's library goes beside
            // the page, where its relative font URLs look.
            let fonts = bundled.appendingPathComponent("fonts")
            if fm.fileExists(atPath: fonts.path) {
                try fm.copyItem(at: fonts, to: staging.appendingPathComponent("fonts"))
            }
            let manifestFile = staging.appendingPathComponent("render/manifest.json")
            try fm.createDirectory(at: manifestFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: manifestFile)
        } catch {
            return .failed(error.localizedDescription)
        }
        return activate(staging, version: manifest.version)
    }

    private func activate(_ staging: URL, version: String) -> Outcome {
        let fm = FileManager.default
        lock.lock()
        defer { lock.unlock() }
        let previous = activeVersion
        let folder = root.appendingPathComponent(version, isDirectory: true)
        do {
            if fm.fileExists(atPath: folder.path) { try fm.removeItem(at: folder) }
            try fm.moveItem(at: staging, to: folder)
        } catch {
            return .failed("activate: \(error.localizedDescription)")
        }
        defaults.set(version, forKey: Self.activeKey)
        prune(keeping: [version, previous].compactMap { $0 })
        return .activated(version)
    }

    /// Deletes every package but `keep`, and any staging left by a crash.
    private func prune(keeping keep: [String]) {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] where !keep.contains(name) {
            try? fm.removeItem(at: root.appendingPathComponent(name))
        }
    }

    /// One update at a time: a second caller waits for the first and then
    /// checks again, which costs one manifest fetch and finds it current.
    func updateSerially(manifestURL url: URL, fetch: Fetch) async -> Outcome {
        await gate.enter()
        let outcome = await update(manifestURL: url, fetch: fetch)
        await gate.leave()
        return outcome
    }

    static func hash(_ data: Data) -> String {
        "sha256-" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func hash(of file: URL) -> String? {
        (try? Data(contentsOf: file)).map(hash)
    }

    /// A relative path with no `..`, no leading `/` and no hidden parts.
    static func safe(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.contains("\\")
            && path.split(separator: "/").allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") }
    }
}

/// When the app checks for a new package: at launch, on foreground and in
/// background refresh, and once for a received form the active package
/// lacks (plan 5).
enum RendererUpdates {
    /// The share extension never downloads; only the app sets this.
    nonisolated(unsafe) static var enabled = false

    static let fetch: RendererStore.Fetch = { url in
        var request = URLRequest(url: url, cachePolicy: .reloadRevalidatingCacheData, timeoutInterval: 30)
        request.setValue("application/json, */*", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode) for \(url.absoluteString)"])
        }
        return data
    }

    /// Checks the server for a new package and logs the outcome.
    @discardableResult
    static func check(server: String?, reason: String) async -> RendererStore.Outcome? {
        guard enabled, let store = RendererPackage.store, let url = RendererPackage.manifestURL(server: server) else { return nil }
        let outcome = await store.updateSerially(manifestURL: url, fetch: fetch)
        Log.render.info("Renderer check (\(reason, privacy: .public)): \(String(describing: outcome), privacy: .public), active \(store.activeVersion ?? "bundled", privacy: .public)")
        return outcome
    }

    /// Resumes a continuation once, for whichever finishes first.
    private final class First: @unchecked Sendable {
        private let lock = NSLock()
        private var done: CheckedContinuation<Void, Never>?
        init(_ done: CheckedContinuation<Void, Never>) { self.done = done }
        func resume() {
            lock.lock()
            let next = done
            done = nil
            lock.unlock()
            next?.resume()
        }
    }

    /// Before a received fax is drawn: when its form is one the active
    /// package does not draw, checks the server once, for at most `budget`
    /// of the render's time, so a new package that arrives in time draws it.
    /// The check itself goes on past the budget.
    /// Logs the form id and both versions either way. Returns true when it
    /// checked.
    @discardableResult
    static func prepare(forHTML html: String?, budget: Duration = .seconds(8),
                        check: @escaping @Sendable () async -> Void) async -> Bool {
        guard let form = RendererPackage.form(ofHTML: html),
              let manifest = RendererPackage.activeManifest, !manifest.draws(form)
        else { return false }
        let before = manifest.version
        // The check runs on past the budget, so a package that arrives late
        // is there for the next fax.
        let checking = Task { await check() }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let first = First(done)
            Task { await checking.value; first.resume() }
            Task { try? await Task.sleep(for: budget); first.resume() }
        }
        let after = RendererPackage.activeManifest
        let drawn = after?.draws(form) == true
        Log.render.info("Unknown form \(form, privacy: .public) on receipt: package \(before, privacy: .public) -> \(after?.version ?? "none", privacy: .public), \(drawn ? "drawn with its form" : "drawn plain", privacy: .public)")
        return true
    }
}
