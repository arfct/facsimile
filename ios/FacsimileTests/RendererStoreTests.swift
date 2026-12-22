import Foundation
import Testing
@testable import Facsimile

/// `RendererStore` against a stub server that serves the bundled package
/// with one extra test form (plan, phase 2).
@Suite struct RendererStoreTests {
    /// A stub server: path to body, and a count of the requests.
    final class Stub: @unchecked Sendable {
        var bodies: [String: Data] = [:]
        var requests: [String] = []
        var offline = false
        let lock = NSLock()

        func respond(_ url: URL) throws -> Data {
            lock.lock()
            defer { lock.unlock() }
            requests.append(url.path)
            if offline { throw URLError(.notConnectedToInternet) }
            guard let body = bodies[url.path] else { throw URLError(.fileDoesNotExist) }
            return body
        }

        var fetch: RendererStore.Fetch {
            { url in try self.respond(url) }
        }
    }

    static let manifestURL = URL(string: "https://stub.test/render/api/1/manifest.json")!
    let bundled: URL
    let root: URL
    let store: RendererStore
    let base: RendererManifest

    init() throws {
        bundled = try #require(RendererPackage.bundledFolder)
        base = try #require(RendererPackage.manifest(in: bundled))
        root = FileManager.default.temporaryDirectory.appendingPathComponent("renderer-\(UUID().uuidString)")
        let defaults = try #require(UserDefaults(suiteName: "renderer-\(UUID().uuidString)"))
        store = RendererStore(root: root, bundled: bundled, defaults: defaults)
    }

    /// The bundled manifest with a test form `test-<tag>` and its stylesheet
    /// added, served by `stub`.
    func serve(_ stub: Stub, tag: String, api: Int = 1, css: String? = nil, servedCSS: String? = nil) throws -> RendererManifest {
        var m = base
        let id = "test-\(tag)"
        let body = Data((css ?? "/* \(id) */").utf8)
        m.version = "test\(tag)"
        m.api = api
        m.forms.append(.init(id: id, label: "TEST \(tag.uppercased())", re: true, checks: []))
        m.templates.append(id)
        m.files["forms/\(id).css"] = RendererStore.hash(body)
        stub.bodies[Self.manifestURL.path] = try JSONEncoder().encode(m)
        stub.bodies["/forms/\(id).css"] = servedCSS.map { Data($0.utf8) } ?? body
        return m
    }

    @Test func newPackageBecomesActive() async throws {
        let stub = Stub()
        let m = try serve(stub, tag: "a")
        #expect(store.activeFolder == bundled)
        let outcome = await store.update(manifestURL: Self.manifestURL, fetch: stub.fetch)
        #expect(outcome == .activated(m.version))
        #expect(store.activeVersion == m.version)
        let folder = store.activeFolder
        #expect(folder.lastPathComponent == m.version)
        // Only the manifest and the new file were fetched: the rest were in
        // the bundle with the same hash.
        #expect(stub.requests == [Self.manifestURL.path, "/forms/test-a.css"])
        // Every file is there and matches, the fonts came from the bundle,
        // and the new form is in the list.
        for (path, hash) in m.files {
            #expect(RendererStore.hash(of: folder.appendingPathComponent(path)) == hash, "\(path)")
        }
        let fonts = try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("fonts").path)
        #expect(fonts.contains("RobotoFlex.woff2"))
        let active = try #require(RendererPackage.manifest(in: folder))
        #expect(active.faxForms.map(\.id).last == "test-a")
        #expect(active.draws("test-a"))

        // The same version again is current and fetches only the manifest.
        stub.requests = []
        #expect(await store.update(manifestURL: Self.manifestURL, fetch: stub.fetch) == .current)
        #expect(stub.requests == [Self.manifestURL.path])
    }

    @Test func wrongHashKeepsThePreviousPackage() async throws {
        let stub = Stub()
        let first = try serve(stub, tag: "a")
        #expect(await store.update(manifestURL: Self.manifestURL, fetch: stub.fetch) == .activated(first.version))
        _ = try serve(stub, tag: "b", servedCSS: "/* changed by a deploy mid-fetch */")
        let outcome = await store.update(manifestURL: Self.manifestURL, fetch: stub.fetch)
        #expect(outcome == .hashMismatch("forms/test-b.css"))
        #expect(store.activeVersion == first.version)
        // The discarded folder is gone; only the active package is on disk.
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [first.version])
    }

    @Test func unsupportedAPIIsIgnored() async throws {
        let stub = Stub()
        _ = try serve(stub, tag: "a", api: RendererPackage.supportedAPI + 1)
        let outcome = await store.update(manifestURL: Self.manifestURL, fetch: stub.fetch)
        #expect(outcome == .unsupportedAPI(RendererPackage.supportedAPI + 1))
        #expect(stub.requests == [Self.manifestURL.path])
        #expect(store.activeVersion == nil)
        #expect(store.activeFolder == bundled)
    }

    @Test func offlineUsesTheBundle() async throws {
        let stub = Stub()
        stub.offline = true
        if case .failed = await store.update(manifestURL: Self.manifestURL, fetch: stub.fetch) {} else {
            Issue.record("offline update did not fail")
        }
        #expect(store.activeFolder == bundled)
    }

    @Test func keepsThePreviousAndPrunesOlder() async throws {
        let stub = Stub()
        var versions: [String] = []
        for tag in ["a", "b", "c"] {
            let m = try serve(stub, tag: tag)
            #expect(await store.update(manifestURL: Self.manifestURL, fetch: stub.fetch) == .activated(m.version))
            versions.append(m.version)
        }
        let left = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        #expect(left == [versions[1], versions[2]])
        #expect(store.activeVersion == versions[2])
    }

    @Test func pathsStayInThePackage() {
        #expect(RendererStore.safe("render/index.html"))
        #expect(!RendererStore.safe("../secrets"))
        #expect(!RendererStore.safe("/etc/passwd"))
        #expect(!RendererStore.safe("render/../../x"))
        #expect(!RendererStore.safe("render/.hidden"))
    }

    @Test func asksForTheHighestSupportedAPI() {
        let url = RendererPackage.manifestURL(server: "https://facsimile.fyi/")
        if ProcessInfo.processInfo.environment["FACSIMILE_RENDER_MANIFEST"] == nil {
            #expect(url?.absoluteString == "https://facsimile.fyi/render/api/\(RendererPackage.supportedAPI)/manifest.json")
        }
    }
}
