import Foundation
import Testing
@testable import Facsimile

/// ADD BY SERVER: the claim, its answer, the records kept and the duplicate
/// rule. docs/plans/2026-12-20-epson-server-direct-print.md, decisions 1, 10, 11.
struct ServerPrinterTests {
    final class MemoryVault: ServerPrinterVault, @unchecked Sendable {
        var data: Data?
        init(_ data: Data? = nil) { self.data = data }
        func read() -> Data? { data }
        func write(_ data: Data?) { self.data = data }
    }

    let token = "fx_" + String(repeating: "A", count: 43)

    @Test func theClaimIsABridgeOnThisAddressWithTheToken() throws {
        let client = APIClient(server: URL(string: "https://facsimile.fyi/")!, token: token)
        let request = try client.serverPrinterRequest(number: "+15105550142")
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://facsimile.fyi/api/v1/machines")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(token)")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
        #expect(body["name"] as? String == "TM-M30III")
        #expect(body["number"] as? String == "+15105550142")
        #expect(body["kind"] as? String == "bridge")
        #expect(body["width"] as? Int == 576)
        #expect(body["transport"] as? String == "epson-sdp")
        #expect(body["code"] == nil)
        #expect(body.count == 5)
    }

    @Test func theAnswerGivesTheMachineAndItsEpsonID() throws {
        let json = #"{"id":"m1","token":"fx_x","number":"+15105550142","name":"TM-M30III","kind":"bridge","width":576,"handle":"4M8RZT2KQB","transport":"epson-sdp","epson_id":"ep_EXAMPLEexample0123456789a"}"#
        let p = try ServerPrinterSetup.parse(Data(json.utf8), server: "https://facsimile.fyi", now: Date(timeIntervalSince1970: 0))
        #expect(p.id == "m1")
        #expect(p.name == "TM-M30III")
        #expect(p.epsonID == "ep_EXAMPLEexample0123456789a")
        #expect(p.server == "https://facsimile.fyi")
    }

    @Test func anAnswerWithoutAnEpsonIDIsAFailure() {
        let json = #"{"id":"m1","token":"fx_x","name":"TM-M30III","kind":"bridge","width":576}"#
        #expect(throws: ServerPrinterFailure.noID) { try ServerPrinterSetup.parse(Data(json.utf8), server: "https://facsimile.fyi") }
        #expect(throws: ServerPrinterFailure.noID) { try ServerPrinterSetup.parse(Data("not json".utf8), server: "https://facsimile.fyi") }
    }

    @Test func badTransportIsNotSupportedYet() {
        let f = ServerPrinterFailure.from(APIError(status: 400, message: "bad-transport"))
        #expect(f == .notSupported)
        #expect(f.errorDescription == "THE SERVER DOES NOT SUPPORT THIS YET.")
        #expect(ServerPrinterFailure.from(APIError(status: 401, message: "verification-required")) == .unverified)
        #expect(ServerPrinterFailure.from(APIError(status: 403, message: "forbidden")) == .unverified)
        #expect(ServerPrinterFailure.from(URLError(.notConnectedToInternet)) == .offline)
    }

    @Test func thePrinterPostsToPrintFacsimileOrTheDevServer() {
        #expect(ServerPrinterSetup.url(server: "https://facsimile.fyi") == "https://print.facsimile.fyi/v1/epson")
        #expect(ServerPrinterSetup.url(server: "https://facsimile.fyi/") == "https://print.facsimile.fyi/v1/epson")
        #expect(ServerPrinterSetup.url(server: "http://127.0.0.1:8777/") == "http://127.0.0.1:8777/v1/epson")
    }

    @Test @MainActor func recordsAreKeptAndReadBack() {
        let vault = MemoryVault()
        let printers = ServerPrinters(vault: vault)
        #expect(printers.list.isEmpty)
        let p = ServerPrinter(id: "m1", name: "TM-M30III", epsonID: "ep_EXAMPLEexample0123456789",
                              server: "https://facsimile.fyi", added: Date(timeIntervalSince1970: 1_800_000_000))
        printers.add(p)
        printers.add(p)
        #expect(printers.list == [p])
        #expect(ServerPrinters(vault: vault).list == [p])
        printers.remove("m1")
        #expect(vault.data == nil)
        #expect(ServerPrinters(vault: vault).list.isEmpty)
    }

    @Test @MainActor func statusIsWaitingUntilTheServerSawIt() {
        let printers = ServerPrinters(vault: MemoryVault())
        printers.add(ServerPrinter(id: "m1", name: "TM-M30III", epsonID: "ep_x", server: "https://facsimile.fyi", added: Date()))
        #expect(printers.status("m1") == "WAITING FOR THE PRINTER")
        printers.update(from: [OwnMachine(id: "m1", name: "TM-M30III", kind: "bridge", number: "+1", seen: nil)])
        #expect(printers.status("m1") == "WAITING FOR THE PRINTER")
        printers.update(from: [OwnMachine(id: "m1", name: "TM-M30III", kind: "bridge", number: "+1", seen: "2026-12-20T12:00:00Z"),
                               OwnMachine(id: "other", name: "Kitchen", kind: "bridge", number: "+1", seen: "2026-12-20T12:00:00Z")])
        #expect(printers.status("m1") == "CONNECTED")
        #expect(printers.seen["other"] == nil)
    }

    @Test func aTMm30iiiThatPrintsFaxesIsADuplicate() {
        let on = PrinterChoice(id: UUID(), name: "TM-m30III", profile: .tmm30iii, dialect: .escpos)
        let off = PrinterChoice(id: UUID(), name: "TM-m30III", profile: .tmm30iii, dialect: .escpos, enabled: false)
        let other = PrinterChoice(id: UUID(), name: "NT-861", profile: .nt861, dialect: .escpos)
        #expect(ServerPrinterSetup.duplicates([on, off, other]) == [on])
        #expect(ServerPrinterSetup.duplicates([off], isDefault: { $0 == off.id }) == [off])
        #expect(ServerPrinterSetup.duplicates([other]).isEmpty)
    }
}
