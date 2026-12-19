import Foundation
import Testing
@testable import Facsimile

/// MYSELF as a list of devices (docs/plans/2026-12-19-print-to-myself.md).
struct MyselfTests {
    private func config() -> MachineConfig {
        MachineConfig(server: "http://localhost:8791", name: "N", number: "+15105550142", machineID: "m", token: "t",
                      handle: "4M8RZT2KQB",
                      account: Account(sendFrom: "+15105550142", numbers: [
                          LinkedNumber(number: "+15105550142", handle: "4M8RZT2KQB", isDefault: true),
                          LinkedNumber(number: "margot@example.com", handle: "7K3M9QXA2F", isDefault: false),
                      ]))
    }

    @Test func ownAddresses() {
        let c = config()
        #expect(c.isOwn("+15105550142"))
        #expect(c.isOwn(" +15105550142 "))
        #expect(c.isOwn("MARGOT@EXAMPLE.COM"))
        #expect(c.isOwn("~4m8rztzkqb") == false)
        #expect(c.isOwn("~4m8rzt2kqb"))
        #expect(c.isOwn("~7K3M9QXA2F"))
        #expect(!c.isOwn("+14155550188"))
        #expect(!c.isOwn(""))
        #expect(!c.isOwn("~"))
    }

    @Test func ownWithoutAccountIsTheClaimedNumber() {
        let c = MachineConfig(server: "http://localhost:8791", name: "N", number: "+15105550142", machineID: "m", token: "t")
        #expect(c.isOwn("+15105550142"))
        #expect(!c.isOwn("margot@example.com"))
    }

    @Test func groupsInOrderAndNearbyLeavesOutSaved() {
        let bt = UUID()
        let saved = [
            LocalPrinter(id: bt, name: "CTP500", enabled: true, address: nil),
            LocalPrinter(id: UUID(), name: "TM-M30III", enabled: false, address: "192.168.1.40:9100"),
        ]
        let machines = [OwnMachine(id: "k", name: "Kitchen", kind: "bridge", number: "+15105550142", seen: nil)]
        let fresh = UUID()
        let nearby = [
            NearbyPrinter(source: .bluetooth(bt), name: "CTP500", detail: nil),
            NearbyPrinter(source: .network("192.168.1.40:9100"), name: "TM-M30III", detail: nil),
            NearbyPrinter(source: .bluetooth(fresh), name: "P1", detail: nil),
            NearbyPrinter(source: .network("192.168.1.41:9100"), name: "NT-861", detail: nil),
        ]
        let g = Myself.groups(printers: saved, machines: machines, nearby: nearby)
        #expect(g.phone.map(\.name) == ["ON SCREEN", "CTP500", "TM-M30III"])
        #expect(g.machines.map(\.name) == ["KITCHEN"])
        #expect(g.nearby.map(\.name) == ["P1", "NT-861"])
        #expect(g.phone.first == .onScreen)
    }

    @Test func emptyStillHasOnScreen() {
        let g = Myself.groups(printers: [], machines: [], nearby: [])
        #expect(g.phone == [.onScreen])
        #expect(g.machines.isEmpty)
        #expect(g.nearby.isEmpty)
    }

    @Test func devicesLabelAndPlace() {
        let m = MyselfDevice.machine(OwnMachine(id: "k", name: "Kitchen", kind: "bridge", number: "+1", seen: nil))
        #expect(m.toLabel == "MYSELF: KITCHEN")
        #expect(!m.isLocal)
        #expect(MyselfDevice.onScreen.toLabel == "MYSELF: ON SCREEN")
        #expect(MyselfDevice.onScreen.isLocal)
        let p = MyselfDevice.printer(LocalPrinter(id: UUID(), name: "Ctp500", enabled: false, address: nil))
        #expect(p.toLabel == "MYSELF: CTP500")
        #expect(p.isLocal)
        #expect(MyselfDevice.nearby(NearbyPrinter(source: .network("10.0.0.2:9100"), name: "nt-861", detail: nil)).isLocal)
    }

    @Test func machinesDecodeFromTheServer() throws {
        let json = #"{"machines":[{"id":"a","name":"Kitchen","kind":"bridge","number":"+15105550142","seen":"2026-12-19T09:00:00Z"},{"id":"b","name":"iPad","kind":"phone","number":"+15105550142"}]}"#
        struct List: Decodable { var machines: [OwnMachine] }
        let list = try JSONDecoder().decode(List.self, from: Data(json.utf8)).machines
        #expect(list.map(\.id) == ["a", "b"])
        #expect(list[0].kindLabel == "BRIDGE")
        #expect(list[1].kindLabel == "PHONE")
        #expect(list[1].seen == nil)
    }

    @Test func localTransmissionIsASelfSend() throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let t = Myself.transmission(id: "f1", html: "<article><p>hi</p></article>",
                                    from: Party(name: "MARGOT", number: "+151****0142", handle: "4M8RZT2KQB"), date: date, photos: 2)
        #expect(t["self"] as? Bool == true)
        #expect(t["id"] as? String == "f1")
        #expect(t["photos"] as? Int == 2)
        #expect(t["ref"] == nil)
        #expect((t["from"] as? [String: Any])?["handle"] as? String == "4M8RZT2KQB")
        #expect(t["date"] as? String == ISO8601DateFormatter().string(from: date))
        #expect(JSONSerialization.isValidJSONObject(t))
    }

    @Test func sentSelfRoundTripsAndDrawsBare() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("myself-\(UUID().uuidString)", isDirectory: true)
        let store = FaxStore(root: url)
        let f = SentFax(id: "s1", ref: "FX-1", sentAt: Date(timeIntervalSince1970: 1_800_000_000),
                        from: Party(name: "MARGOT", number: "+151****0142", handle: nil), photos: 0,
                        recipients: [SentRecipient(to: "+151****0142", name: "MYSELF", status: .waiting)], isSelf: true)
        try store.saveSent(f, html: "<article></article>", jpegs: [])
        let back = try #require(store.listSent().first)
        #expect(back.isSelf == true)
        #expect(SentStatus.transmission(for: back, html: "<article></article>")["self"] as? Bool == true)

        var other = f
        other.id = "s2"
        other.isSelf = nil
        #expect(SentStatus.transmission(for: other, html: "")["self"] == nil)
        // A record kept before self sends has no key and decodes as nil.
        let old = try JSONEncoder().encode(other)
        #expect(String(decoding: old, as: UTF8.self).contains("isSelf") == false)
        #expect(try JSONDecoder().decode(SentFax.self, from: old).isSelf == nil)
    }

    @Test func pendingPrintsAreTakenOnce() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pending-\(UUID().uuidString)", isDirectory: true)
        let store = FaxStore(root: url)
        let id = UUID()
        try store.addPendingPrint(PendingPrint(fax: "a", printer: id))
        try store.addPendingPrint(PendingPrint(fax: "b", printer: id))
        #expect(store.takePendingPrints().map(\.fax) == ["a", "b"])
        #expect(store.takePendingPrints().isEmpty)
    }

    @Test func localPrintersRoundTrip() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("printers-\(UUID().uuidString)", isDirectory: true)
        let store = FaxStore(root: url)
        #expect(store.loadLocalPrinters().isEmpty)
        let net = PrinterChoice(id: UUID(), name: "TM-M30III", enabled: false, transport: .network, address: "10.0.0.2:9100")
        let ble = PrinterChoice(id: UUID(), name: "CTP500")
        store.saveLocalPrinters([net.local, ble.local])
        let back = store.loadLocalPrinters()
        #expect(back.map(\.id) == [net.id, ble.id])
        #expect(back[0].address == "10.0.0.2:9100")
        #expect(back[0].enabled == false)
        #expect(back[1].address == nil)
    }

    @Test func clearlyPrinters() {
        #expect(PrinterService.isClearlyPrinter(PrinterService.Found(id: UUID(), name: "CTP500", match: PrinterMatch(name: "CTP500", advertisesService: false))))
        #expect(PrinterService.isClearlyPrinter(PrinterService.Found(id: UUID(), name: "X", match: PrinterMatch(name: "X", advertisesService: true))))
        #expect(!PrinterService.isClearlyPrinter(PrinterService.Found(id: UUID(), name: "Headphones", match: .other)))
        #expect(PrinterService.isClearlyPrinter(NetPrinter.Probe(host: "10.0.0.2", port: 9100, status: .online)))
        #expect(!PrinterService.isClearlyPrinter(NetPrinter.Probe(host: "10.0.0.3", port: 9100, status: .none)))
    }
}
