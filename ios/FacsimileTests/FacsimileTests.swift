import Foundation
import Testing
@testable import Facsimile

struct PayloadTests {
    @Test func escapesText() {
        let html = Payload.html(form: .form("stamp"), re: "Fish & <chips>", message: "\"Hi\" it's\n<b>me</b>", photoCount: 0)
        #expect(html.contains("<article data-form=\"stamp\">"))
        #expect(html.contains("<h1>Fish &amp; &lt;chips&gt;</h1>"))
        #expect(html.contains("<p>&quot;Hi&quot; it&#39;s<br>&lt;b&gt;me&lt;/b&gt;</p>"))
        #expect(!html.contains("<b>"))
    }

    @Test func noFormNoREAndPhotos() {
        let html = Payload.html(form: .none, re: "  ", message: "one\n\n\ntwo", photoCount: 2)
        #expect(html.hasPrefix("<article>\n"))
        #expect(!html.contains("<h1>"))
        #expect(html.contains("<p>one</p>\n<p>two</p>"))
        #expect(html.contains("<img src=\"photo:0\" data-dither=\"von-b\">\n<img src=\"photo:1\" data-dither=\"von-b\">"))
        #expect(html.hasSuffix("</article>"))
    }

    /// Each photo names its method, then data-levels and data-contrast, in
    /// that order, for each option on.
    @Test func photosCarryTheirDithering() {
        let html = Payload.html(form: .none, re: nil, message: nil, photos: [
            PhotoStyle(method: .halftone, levels: true),
            PhotoStyle(),
            PhotoStyle(method: .floydSteinberg, levels: false),
            PhotoStyle(method: .dbs, levels: true, contrast: true),
            PhotoStyle(method: .bayer),
            PhotoStyle(method: .atkinson, contrast: true),
        ])
        let images = """
            <img src="photo:0" data-dither="halftone" data-levels>
            <img src="photo:1" data-dither="von-b">
            <img src="photo:2" data-dither="floyd-steinberg">
            <img src="photo:3" data-dither="dbs" data-levels data-contrast>
            <img src="photo:4" data-dither="bayer">
            <img src="photo:5" data-dither="atkinson" data-contrast>
            """
        #expect(html.contains(images))
    }

    /// The pickers offer no form, then the bundled manifest's forms in its
    /// order (forms.json's), with its labels.
    @Test func formsInManifestOrder() throws {
        let folder = try #require(RendererPackage.bundledFolder)
        let manifest = try #require(RendererPackage.manifest(in: folder))
        #expect(manifest.api == RendererPackage.supportedAPI)
        #expect(FaxForm.all.map(\.id) == ["none"] + manifest.forms.map(\.id))
        #expect(FaxForm.all.map(\.label) == ["NONE"] + manifest.forms.map(\.label))
        #expect(FaxForm.none.dataForm == nil)
        // Each offered form has a template in the package.
        for form in manifest.forms { #expect(manifest.templates.contains(form.id)) }
    }

    @Test func formsAreTheirIds() {
        #expect(FaxForm(id: "gift", label: "GIFT TAG") == FaxForm(id: "gift", label: "GIFT"))
        #expect(FaxForm.form("gift").label == "GIFT TAG")
        #expect(FaxForm.form("none") == .none)
        #expect(FaxForm.named("telegram") == nil)
    }

    @Test(arguments: FaxForm.all.filter { $0 != .none })
    func everyFormNamesItsSheet(form: FaxForm) {
        let html = Payload.html(form: form, re: "Re", message: "Hi", photoCount: 0)
        #expect(html.hasPrefix("<article data-form=\"\(form.id)\">"))
    }

    @Test func urlGoesInAsText() {
        let message = Payload.message(text: "Look", url: URL(string: "https://example.com/?a=1&b=2"))
        let html = Payload.html(form: .form("standard"), re: nil, message: message, photoCount: 0)
        #expect(html.contains("<p>https://example.com/?a=1&amp;b=2</p>"))
        #expect(!html.contains("href"))
    }
}

struct PhoneNumberTests {
    @Test(arguments: [
        ("(510) 555-0142", "+15105550142"),
        ("510-555-0142", "+15105550142"),
        ("1 510 555 0142", "+15105550142"),
        ("+1 510 555 0142", "+15105550142"),
        ("+44 20 7946 0958", "+442079460958"),
        ("0044 20 7946 0958", "+442079460958"),
    ])
    func converts(raw: String, expected: String) {
        #expect(PhoneNumber.e164(raw, region: "1") == expected)
    }

    @Test(arguments: ["", "hello", "555-0142", "12345", "+0 123 456 789", "510-555-014a", "+1234567890123456", "(010) 555-0142"])
    func rejectsJunk(raw: String) {
        #expect(PhoneNumber.e164(raw, region: "1") == nil)
    }

    @Test func nationalNumberNeedsARegion() {
        #expect(PhoneNumber.e164("(510) 555-0142", region: nil) == nil)
        #expect(PhoneNumber.e164("+44 20 7946 0958", region: nil) == "+442079460958")
    }

    @Test func addressTakesNumbersAndEmail() {
        #expect(PhoneNumber.address("(510) 555-0142", region: "1") == PhoneNumber.e164("(510) 555-0142", region: "1"))
        #expect(PhoneNumber.address(" Margot@Example.COM ", region: "1") == "margot@example.com")
        #expect(PhoneNumber.address("m.o+fax@mail.example.co.uk", region: nil) == "m.o+fax@mail.example.co.uk")
        for bad in ["@example.com", "margot@", "margot@example", "a b@example.com", "a@b@example.com", "m@-x.com"] {
            #expect(PhoneNumber.address(bad, region: "1") == nil)
        }
        #expect(PhoneNumber.e164("margot@example.com", region: "1") == nil)
        #expect(PhoneNumber.isEmail("margot@example.com"))
        #expect(PhoneNumber.display("m***@example.com") == "m***@example.com")
    }

    @Test func regionAndDisplay() {
        #expect(PhoneNumber.region(ofE164: "+15105550142") == "1")
        #expect(PhoneNumber.region(ofE164: "+442079460958") == nil)
        #expect(PhoneNumber.display("+15105550142") == "+1 510 555 0142")
    }
}

struct ThresholdTests {
    @Test func cutsAtMidGrey() {
        var pixels: [UInt8] = [0, 1, 127, 128, 200, 255]
        Threshold.apply(&pixels)
        #expect(pixels == [0, 0, 0, 255, 255, 255])
    }

    @Test func bitmapIsOnlyBlackAndWhiteAndRightSize() throws {
        // A 2x capture of a 4-dot-wide sheet: grey ramp, top row dark.
        let w = 8, h = 6
        var grey = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w { grey[y * w + x] = y < 2 ? 20 : UInt8(x * 32) } }
        let image = try #require(Threshold.cgImage(.init(width: w, height: h, pixels: grey)))
        let bitmap = try #require(Threshold.bitmap(from: image, width: 4, height: 3))
        #expect(bitmap.width == 4 && bitmap.height == 3)
        #expect(Set(bitmap.pixels).isSubset(of: [0, 255]))
        #expect(bitmap.pixels[0..<4].allSatisfy { $0 == 0 })   // top row stays black
        let png = try #require(Threshold.png(bitmap))
        #expect(png.starts(with: [0x89, 0x50, 0x4E, 0x47]))
    }

    @Test func dotIsBlackWhenInkCoversHalfItsBlock() throws {
        // A 3x capture of a 4x1 sheet. Dot 0: a stroke one capture pixel wide
        // (a third of the dot): white. Dot 1: two of three columns: black.
        // Dot 2: solid: black. Dot 3: blank: white.
        let w = 12, h = 3
        var grey = [UInt8](repeating: 255, count: w * h)
        for y in 0..<h {
            grey[y * w + 1] = 0
            grey[y * w + 3] = 0; grey[y * w + 4] = 0
            for x in 6..<9 { grey[y * w + x] = 0 }
        }
        let image = try #require(Threshold.cgImage(.init(width: w, height: h, pixels: grey)))
        let bitmap = try #require(Threshold.bitmap(from: image, width: 4, height: 1))
        #expect(bitmap.pixels == [255, 0, 0, 255])
    }
}

struct StoreTests {
    func tempStore() -> FaxStore {
        FaxStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }

    @Test func savesAndListsOldestFirst() throws {
        let store = tempStore()
        let t = Date(timeIntervalSince1970: 1_000_000)
        try store.saveFax(id: "b/../2", png: Data([1]), width: 384, height: 10, ref: "FX-2", from: nil, date: nil, receivedAt: t.addingTimeInterval(5))
        try store.saveFax(id: "a1", png: Data([1]), width: 384, height: 20, ref: "FX-1", from: Party(name: "M", number: nil), date: nil, receivedAt: t)
        let list = store.listFaxes()
        #expect(list.map(\.ref) == ["FX-1", "FX-2"])
        #expect(list[1].file == "b____2.png")
        #expect(store.latest()?.ref == "FX-2")
        #expect(store.contains(id: "a1"))
        #expect(FileManager.default.fileExists(atPath: store.imageURL(for: list[1]).path))
        try store.removeAllFaxes()
        #expect(store.listFaxes().isEmpty)
    }

    @Test func configRoundTrip() throws {
        let store = tempStore()
        #expect(store.loadConfig() == nil)
        let c = MachineConfig(server: "http://localhost:8791", name: "N", number: "+15105550142", machineID: "s", token: "t")
        try store.saveConfig(c)
        #expect(store.loadConfig() == c)
    }


    @Test func recentsNewestFirstNoDuplicates() {
        let store = tempStore()
        store.rememberRecipient(Recipient(name: "A", number: "+15105550001"))
        store.rememberRecipient(Recipient(name: "B", number: "+15105550002"))
        store.rememberRecipient(Recipient(name: "A", number: "+15105550001"))
        #expect(store.recentRecipients().map(\.number) == ["+15105550001", "+15105550002"])
    }
}

struct ClaimTests {
    @Test func sentNoteNamesTextOnlyForNumbers() {
        #expect(CodeEntry.sentNote(to: "+15105550142") == "SIX DIGITS, SENT BY TEXT MESSAGE TO +1 510 555 0142.")
        #expect(CodeEntry.sentNote(to: "margot@example.com") == "SIX DIGITS, SENT TO MARGOT@EXAMPLE.COM.")
        #expect(!CodeEntry.sentNote(to: "margot@example.com").localizedCaseInsensitiveContains("mail"))
    }

    @Test func codeFieldKeepsSixDigits() {
        #expect(CodeEntry.clean("123 456") == "123456")
        #expect(CodeEntry.clean("12-34-56-78") == "123456")
        #expect(CodeEntry.clean("Your code is 482913") == "482913")
        #expect(CodeEntry.clean("abc") == "")
        #expect(CodeEntry.clean("١٢٣") == "")
        #expect(CodeEntry.isComplete("000000"))
        #expect(!CodeEntry.isComplete("00000"))
        #expect(!CodeEntry.isComplete("00000a"))
    }

    @Test func sendAgainWaitsThirtySeconds() {
        let sent = Date(timeIntervalSince1970: 1_000)
        let clock = ResendClock(sentAt: sent)
        #expect(!clock.canResend(now: sent))
        #expect(clock.label(now: sent) == "SEND AGAIN IN 30")
        #expect(clock.label(now: sent.addingTimeInterval(2.5)) == "SEND AGAIN IN 28")
        #expect(!clock.canResend(now: sent.addingTimeInterval(29.9)))
        #expect(clock.canResend(now: sent.addingTimeInterval(30)))
        #expect(clock.label(now: sent.addingTimeInterval(31)) == "SEND AGAIN")
        #expect(ResendClock().canResend())
    }

    @Test func serverAnswersBecomePlainMessages() {
        #expect(ClaimFailure.from(APIError(status: 403, message: "code-rejected")) == .codeRejected)
        #expect(ClaimFailure.from(APIError(status: 400, message: "bad-code")) == .codeRejected)
        #expect(ClaimFailure.from(APIError(status: 400, message: "bad-number")) == .badNumber)
        #expect(ClaimFailure.from(APIError(status: 403, message: "phone-disabled")) == .phoneDisabled)
        #expect(ClaimFailure.from(APIError(status: 400, message: "unsupported-destination")) == .unsupportedDestination)
        #expect(ClaimFailure.from(APIError(status: 429, message: "too-many-requests")) == .tooManyTries)
        #expect(ClaimFailure.from(APIError(status: 503, message: "verification-unavailable")) == .unavailable)
        #expect(ClaimFailure.from(URLError(.notConnectedToInternet)) == .offline)
        #expect(ClaimFailure.from(URLError(.cannotConnectToHost)) == .offline)
        #expect(ClaimFailure.from(URLError(.timedOut)) == .offline)
        if case .other = ClaimFailure.from(APIError(status: 500, message: "internal")) {} else {
            Issue.record("500 should be .other")
        }
        #expect(ClaimFailure.codeRejected.errorDescription == "WRONG OR EXPIRED CODE. CHECK THE TEXT, OR SEND AGAIN.")
        #expect(ClaimFailure.tooManyTries.errorDescription == "TOO MANY CODES ASKED FOR THIS FAX NO. TRY AGAIN IN AN HOUR.")
        #expect(ClaimFailure.unavailable.errorDescription == "CODES CANNOT BE SENT NOW. TRY AGAIN LATER.")
        #expect(ClaimFailure.unsupportedDestination.errorDescription == "CODES CANNOT BE TEXTED TO THAT FAX NO. WRITE AN EMAIL ADDRESS.")
        #expect(ClaimFailure.offline.errorDescription == "NO CONNECTION. TRY AGAIN WHEN THERE IS ONE.")
    }

    @Test func messagesNameNoAppPhoneScreenOrLink() {
        let all: [ClaimFailure] = [.badNumber, .phoneDisabled, .unsupportedDestination, .badServer, .codeRejected, .tooManyTries, .unavailable, .offline]
        let texts = all.compactMap(\.errorDescription) + [Sender.unverifiedText]
        for text in texts {
            for word in ["APP", "PHONE", "SCREEN", "LINK", "TAP"] {
                #expect(!text.split(whereSeparator: { !$0.isLetter }).contains { $0 == word }, "\(text) says \(word)")
            }
            #expect(text == text.uppercased())
        }
    }

    @Test func unverifiedSendIsRecognised() {
        #expect(Sender.isUnverified(APIError(status: 403, message: "unverified")))
        #expect(!Sender.isUnverified(APIError(status: 403, message: "forbidden")))
        #expect(!Sender.isUnverified(APIError(status: 404, message: "unverified")))
        #expect(!Sender.isUnverified(URLError(.timedOut)))
    }
}

struct RenameTests {
    @Test func requestIsPatchToMachinesMeWithTokenAndName() throws {
        let client = APIClient(server: URL(string: "https://facsimile.test/")!, token: "fx_abc")
        let request = try client.renameRequest(name: "MARGOT'S DEN")
        #expect(request.httpMethod == "PATCH")
        #expect(request.url?.absoluteString == "https://facsimile.test/api/v1/machines/me")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fx_abc")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try JSONSerialization.jsonObject(with: try #require(request.httpBody)) as? [String: String]
        #expect(body == ["name": "MARGOT'S DEN"])
    }

    @Test func namesAreCheckedAsTheServerDoes() throws {
        #expect(try RenameFailure.check("  Den\u{7} ") == "Den")
        #expect(try RenameFailure.check(String(repeating: "X", count: 32)).count == 32)
        for bad in ["", "   ", "\u{1}", String(repeating: "X", count: 33)] {
            #expect(throws: RenameFailure.badName) { try RenameFailure.check(bad) }
        }
    }

    @Test func serverAnswersBecomePlainMessages() {
        #expect(RenameFailure.from(APIError(status: 400, message: "bad-name")) == .badName)
        #expect(RenameFailure.from(APIError(status: 401, message: "unauthorized")) == .unknownMachine)
        #expect(RenameFailure.from(APIError(status: 404, message: "not-found")) == .notYet)
        #expect(RenameFailure.from(URLError(.notConnectedToInternet)) == .offline)
        #expect(RenameFailure.from(APIError(status: 500, message: "internal")) == .other("500 internal"))
        let all: [RenameFailure] = [.badName, .unknownMachine, .notYet, .offline, .other("500 internal")]
        for text in all.compactMap(\.errorDescription) {
            #expect(text == text.uppercased())
        }
    }
}

/// docs/fixtures/deep-links.json, which the Android tests read as well.
struct DeepLinkTests {
    struct Fixture: Decodable, Sendable, CustomTestStringConvertible {
        var url: String
        var handle: String?
        var name: String?
        var testDescription: String { url }
    }

    static let fixtures: [Fixture] = {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/fixtures/deep-links.json")
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Fixture].self, from: data)) ?? []
    }()

    @Test func fixturesAreThere() {
        #expect(Self.fixtures.count >= 20)
    }

    @Test(arguments: fixtures)
    func parses(fixture: Fixture) {
        let link = DeepLink.parse(fixture.url)
        #expect(link?.handle == fixture.handle)
        #expect(link?.name == fixture.name)
    }

    @Test func printedFormRoundTrips() {
        let link = DeepLink(handle: "7K3M9QXA2F", name: "Renée Löw")
        #expect(link.url.absoluteString == "https://facsimile.fyi/to/7K3M9QXA2F/REN%C3%89E%20L%C3%96W")
        #expect(DeepLink.parse(link.url)?.name == "RENÉE LÖW")
    }
}

struct PeopleTests {
    @Test func savesRenamesAndSendsToHandle() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("people-\(UUID().uuidString)")
        let store = FaxStore(root: dir)
        #expect(store.people().isEmpty)
        store.savePerson(handle: "7K3M9QXA2F", name: "MARGOT")
        store.savePerson(handle: "4M8RZT2KQB", name: "JO")
        store.savePerson(handle: "7K3M9QXA2F", name: " MARGOT B ")
        let people = store.people()
        #expect(people.map(\.name) == ["JO", "MARGOT B"])
        let r = try #require(people.last).recipient
        #expect(r.address == "~7K3M9QXA2F")
        #expect(r.displayAddress == "~7K3M9QXA2F")
        store.rememberRecipient(r)
        #expect(store.recentRecipients().first?.handle == "7K3M9QXA2F")
        #expect(Recipient(name: nil, number: "+15105550142", label: nil).address == "+15105550142")
    }

    @Test func oldRecentsStillDecode() throws {
        let json = #"[{"name":"MARGOT","number":"+15105550188"}]"#
        let list = try JSONDecoder().decode([Recipient].self, from: Data(json.utf8))
        #expect(list.first?.handle == nil)
        #expect(list.first?.address == "+15105550188")
    }
}

@MainActor
struct HandleHeaderTests {
    @Test func headerIsReadInCanonicalForm() {
        #expect(APIClient.handle(fromHeader: "7K3M9QXA2F") == "7K3M9QXA2F")
        #expect(APIClient.handle(fromHeader: " 7k3m9qxa2f ") == "7K3M9QXA2F")
        #expect(APIClient.handle(fromHeader: nil) == nil)
        #expect(APIClient.handle(fromHeader: "") == nil)
        #expect(APIClient.handle(fromHeader: "TOO-SHORT") == nil)
    }

    @Test func machineClaimedBeforeHandlesLearnsItsHandle() throws {
        let store = FaxStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        try store.saveConfig(MachineConfig(server: "http://localhost:8791", name: "N", number: "+151****0142", machineID: "s", token: "t"))
        let defaults = try #require(UserDefaults(suiteName: "handle-\(UUID().uuidString)"))
        let machine = Machine(store: store, printer: PrinterService(defaults: defaults))
        #expect(machine.config?.handle == nil)
        machine.learn(handle: nil)
        #expect(machine.config?.handle == nil)
        machine.learn(handle: "7K3M9QXA2F")
        #expect(machine.config?.handle == "7K3M9QXA2F")
        #expect(store.loadConfig()?.handle == "7K3M9QXA2F")
    }
}

struct BuildInfoTests {
    @Test func versionBuildAndCommit() {
        let info: [String: Any] = ["CFBundleShortVersionString": "0.1", "CFBundleVersion": "22.3", "FacsimileCommit": "0aefdfc1234"]
        #expect(BuildInfo.line(info) == "0.1 (22.3) · 0AEFDFC")
        #expect(BuildInfo.line(["CFBundleShortVersionString": "0.1", "CFBundleVersion": "0", "FacsimileCommit": ""]) == "0.1 (0)")
    }
}

/// FaxDial against dialTones in tools/fax-line/fax.js: the values
/// tools/fax-line/bake.mjs prints.
struct FaxDialTests {
    @Test func matchesTheSynth() {
        let cases: [(String, Int, Double, [Float])] = [
            ("+1 415 555 0100", 36000, 433.3119, [-0.005029, -0.118777, 0.187847]),
            ("(415) 555-0100", 31680, 394.1415, [0.000797, -0.000030, -0.222954]),
        ]
        for (number, count, sum, at) in cases {
            let d = FaxDial.tones(number)
            #expect(d.count == count)
            #expect(abs(d.reduce(0.0) { $0 + Double($1) * Double($1) } - sum) < 0.001)
            for (i, v) in zip([2400, 9000, 21000], at) {
                #expect(abs(d[i] - v) < 0.00001)
            }
        }
    }

    @Test func noDigitsNoTones() {
        #expect(FaxDial.tones("").isEmpty)
        #expect(FaxDial.tones("+ -").isEmpty)
    }

    @Test func bakedSoundsAreStereo48k() throws {
        // fax_notify is the APNs `sound`: it must sit at the top of the app bundle.
        for name in ["fax-send", "fax-receive", "fax_notify"] {
            let url = try #require(Bundle.main.url(forResource: name, withExtension: "wav"))
            let pcm = try #require(FaxLineSound.pcm(try Data(contentsOf: url)))
            #expect(pcm.count == 132_960 * 4)
        }
    }
}
