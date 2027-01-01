import Foundation
import Testing
@testable import Facsimile

/// The server's report on a sent fax may come after the fax has changed here.
@MainActor
@Suite(.serialized)
struct SentReportTests {
    private let report = #"{"transmissions":[{"to":"~7K3M9QXA2F","state":"queued"}]}"#

    private func machine(port: UInt16) throws -> (Machine, FaxStore) {
        let store = FaxStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("report-\(UUID().uuidString)", isDirectory: true))
        try store.saveConfig(MachineConfig(server: "http://127.0.0.1:\(port)", name: "Margot", number: "+15105550142",
                                           machineID: "m", token: "t", handle: "4M8RZT2KQB"))
        let fax = SentFax(id: "s1", ref: "FX-000001", sentAt: Date(), from: Party(name: "MARGOT", number: nil, handle: "4M8RZT2KQB"),
                          photos: 0, recipients: [SentRecipient(to: "~7K3M9QXA2F", name: "Dan", status: .waiting)])
        try store.saveSent(fax, html: "<article data-form=\"standard\"><p>Hello</p></article>", jpegs: [])
        let defaults = try #require(UserDefaults(suiteName: "report-\(UUID().uuidString)"))
        return (Machine(store: store, printer: PrinterService(defaults: defaults)), store)
    }

    private func wait(_ what: Comment, until done: () -> Bool) async throws {
        for _ in 0..<500 where !done() { try await Task.sleep(for: .milliseconds(20)) }
        try #require(done(), what)
    }

    /// As the roll does it: a fax just sent turns the roll to SENT, which asks
    /// for the reports while the fax is still being drawn.
    @Test func aReportAskedForBeforeTheDrawingKeepsTheDrawing() async throws {
        let server = try await FakeIpp.api(report)
        defer { server.stop() }
        server.hold()
        let (machine, store) = try machine(port: server.port)
        let shown = Task { await machine.showSent(ref: "FX-000001") }
        try await wait("arriving") { machine.arriving != nil }
        machine.refreshSent()
        await shown.value
        try await wait("the report asked for") { !server.requests.isEmpty }
        #expect(machine.sent.first?.isRendered == true)

        server.release()
        try await wait("the report applied") { machine.sent.first?.checkedAt != nil }
        let fax = try #require(machine.sent.first)
        #expect(fax.isRendered)
        #expect(machine.image(for: fax) != nil)
        #expect(store.listSent().first?.isRendered == true)
    }

    @Test func aReportOnADeletedFaxDoesNotBringItBack() async throws {
        let server = try await FakeIpp.api(report)
        defer { server.stop() }
        server.hold()
        let (machine, store) = try machine(port: server.port)
        machine.refreshSent()
        try await wait("the report asked for") { !server.requests.isEmpty }
        machine.delete(try #require(machine.sent.first))
        server.release()
        try await Task.sleep(for: .milliseconds(500))
        #expect(machine.sent.isEmpty)
        #expect(store.listSent().isEmpty)
    }
}
