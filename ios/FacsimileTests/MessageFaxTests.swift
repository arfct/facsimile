import Foundation
import Testing
@testable import Facsimile

/// Faxes in iMessages (docs/plans/2027-01-01-messages-faxes.md).
struct MessageFaxTests {
    private let secret = String(repeating: "aZ0-_", count: 9).prefix(43).description

    private func fax(from: String = "MARGOT", rows: Int = 691) -> FaxMessage {
        FaxMessage(id: "386dbabb-062d-49c6-a674-a5cbaf7c30c2", secret: secret, from: from, ref: "FX-000001",
                   date: Date(timeIntervalSince1970: 1_798_800_000), rows: rows)
    }

    @Test(arguments: ["MARGOT", "A & B = C + D", "ZOË #1", "", "100% 電話"])
    func comesBackFromItsURL(name: String) throws {
        let url = try #require(fax(from: name).url)
        #expect(FaxMessage(url: url) == fax(from: name))
        #expect(url.absoluteString.count < 5000)
    }

    /// What a browser sends is the URL up to its #.
    @Test func keepsTheSecretAndNameOutOfWhatABrowserSends() throws {
        let sent = try #require(fax().url?.absoluteString.components(separatedBy: "#").first)
        #expect(sent == "https://facsimile.fyi/f/386dbabb-062d-49c6-a674-a5cbaf7c30c2")
    }

    @Test func isNotReadFromAnotherURL() throws {
        let good = try #require(fax().url?.absoluteString)
        #expect(FaxMessage(url: nil) == nil)
        for (a, b) in [("facsimile.fyi", "example.com"), ("/f/", "/to/"), ("386dbabb", "../../.."), (secret, "short"), ("h=691", "h=0"),
                       ("h=691", "h=20001"), ("d=1798800000", "d=-1"), ("h=691", "")] {
            #expect(FaxMessage(url: URL(string: good.replacingOccurrences(of: a, with: b))) == nil, "\(b)")
        }
    }

    @Test func makesSecretsTheServerTakes() {
        let made = (0..<20).map { _ in FaxMessage.newSecret() }
        #expect(Set(made).count == 20)
        for s in made { #expect(s.wholeMatch(of: /[A-Za-z0-9_-]{43}/) != nil) }
    }

    @Test func aMessageWithAnotherFaxsIDDoesNotNameItsDrawing() {
        var other = fax()
        other.secret = String(repeating: "x", count: 43)
        #expect(other.key != fax().key)
    }

    @Test func saysHowFarASentFaxGot() {
        func label(_ receipt: FaxMessageStatus.Step?, gone: Bool? = nil, expired: Bool = false) -> String? {
            FaxMessageStatus(receipt: receipt, isGone: gone).sentLabel(isExpired: expired)
        }
        #expect(label(nil) == nil)
        #expect(label(.waiting) == "WAITING FOR RECEIVER")
        #expect(label(.delivered) == "DELIVERED")
        #expect(label(.printed) == "PRINTED")
        #expect(label(.viewed) == "SEEN")
        #expect(label(.waiting, gone: true) == "TAKEN BACK")
        #expect(label(.waiting, gone: true, expired: true) == "EXPIRED")
        #expect(label(.viewed, gone: true, expired: true) == "SEEN")
    }

    @Test func offersPrintUntilItCannotBe() {
        func label(_ claim: FaxMessageStatus.Step?, left: Int = 1, gone: Bool? = nil, expired: Bool = false) -> String? {
            FaxMessageStatus(claim: claim, left: left, isGone: gone).receivedLabel(isExpired: expired)
        }
        #expect(label(nil) == nil)
        #expect(label(nil, left: 0) == "ALL PRINTED")
        #expect(label(.waiting, left: 0) == "SENT TO YOUR MACHINE")
        #expect(label(.delivered, left: 0, gone: true, expired: true) == "ON THE ROLL")
        #expect(label(nil, gone: true) == "TAKEN BACK")
        #expect(label(nil, expired: true) == "EXPIRED")
    }

    @Test func readsTheServersAnswer() throws {
        let body = #"{"id":"x","claim":null,"receipt":"viewed","left":0,"fax":null}"#
        #expect(try JSONDecoder().decode(FaxMessageStatus.self, from: Data(body.utf8)) == FaxMessageStatus(receipt: .viewed))
    }

    @Test func hasNoOneToSendAgainTo() {
        #expect(SentRecipient(to: FaxMessage.recipient, status: .waiting).recipient == nil)
        #expect(SentRecipient(to: FaxMessage.recipient, status: .waiting).display == "MESSAGES")
    }

    @MainActor
    @Test func isPostedWithASecretAndNoAddress() async throws {
        let server = try await FakeIpp.api(#"{"ref":"FX-000002","transmissions":[],"recipients":[{"to":"MESSAGES","status":202}]}"#)
        defer { server.stop() }
        let store = FaxStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("message-\(UUID().uuidString)", isDirectory: true))
        let config = MachineConfig(server: "http://127.0.0.1:\(server.port)", name: "Margot", number: "+15105550142", machineID: "m", token: "t")
        try store.saveConfig(config)
        store.rememberRecipient(Recipient(name: "June", number: "+14155550199"))
        let composer = Composer(content: SharedContent(text: "Dinner"), store: store, isMessage: true)
        #expect(composer.recipient == nil)
        #expect(composer.canSend)
        let content = try composer.outgoing()
        let fax = try await Sender(config: config, store: store).post(prints: 3, html: content.html, photos: content.photos)
        #expect(fax.from == "MARGOT")
        #expect(fax.ref == "FX-000002")
        let post = try #require(server.calls.last)
        let body = try #require(try JSONSerialization.jsonObject(with: post.body) as? [String: Any])
        #expect(body["to"] == nil)
        #expect(body["link"] as? NSDictionary == ["secret": fax.secret, "prints": 3])
        let copy = try #require(store.listSent().first)
        #expect(copy.id == fax.id)
        #expect(copy.recipients == [SentRecipient(to: "MESSAGES", status: .waiting)])
    }
}
