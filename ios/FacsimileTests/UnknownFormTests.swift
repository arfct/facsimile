import Foundation
import Testing
@testable import Facsimile

/// A received form the active package does not draw triggers one manifest
/// check, inside a budget (plan 5, phase 3).
@Suite struct UnknownFormTests {
    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func add() { lock.lock(); n += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return n }
    }

    func html(_ form: String) -> String { "<div data-form=\"\(form)\"><p>Hi</p></div>" }

    @Test func unknownFormChecksOnce() async {
        let checks = Counter()
        let checked = await RendererUpdates.prepare(forHTML: html("test-unknown-form")) { checks.add() }
        #expect(checked)
        #expect(checks.count == 1)
    }

    @Test func knownFormDoesNotCheck() async throws {
        let manifest = try #require(RendererPackage.activeManifest)
        let checks = Counter()
        for id in manifest.templates + [""] {
            let source = id.isEmpty ? "<p>No form</p>" : html(id)
            #expect(await RendererUpdates.prepare(forHTML: source) { checks.add() } == false)
        }
        #expect(await RendererUpdates.prepare(forHTML: nil) { checks.add() } == false)
        #expect(checks.count == 0)
    }

    @Test func aSlowCheckEndsAtTheBudget() async {
        let start = ContinuousClock.now
        let checked = await RendererUpdates.prepare(forHTML: html("test-unknown-form"), budget: .milliseconds(200)) {
            try? await Task.sleep(for: .seconds(5))
        }
        #expect(checked)
        #expect(ContinuousClock.now - start < .seconds(2))
    }
}
