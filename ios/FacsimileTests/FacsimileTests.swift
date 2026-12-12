import Foundation
import Testing
@testable import Facsimile

struct PayloadTests {
    @Test func escapesText() {
        let html = Payload.html(form: .stamp, re: "Fish & <chips>", message: "\"Hi\" it's\n<b>me</b>", photoCount: 0)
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
        #expect(html.contains("<img src=\"photo:0\">\n<img src=\"photo:1\">"))
        #expect(html.hasSuffix("</article>"))
    }

    @Test func urlGoesInAsText() {
        let message = Payload.message(text: "Look", url: URL(string: "https://example.com/?a=1&b=2"))
        let html = Payload.html(form: .standard, re: nil, message: message, photoCount: 0)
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
        let c = StationConfig(server: "http://localhost:8791", name: "N", number: "+15105550142", stationID: "s", token: "t")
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

struct DotScaleTests {
    @Test func wholePixelsPerDot() {
        // A 3x medium widget about 338 pt wide: 2 px a dot, 256 pt.
        let pt = DotScale.pointsPerDot(width: 338, dots: 384, displayScale: 3)
        #expect(pt.map { $0 * 384 } == 256)
        #expect(DotScale.pointsPerDot(width: 100, dots: 384, displayScale: 3) == nil)
    }
}
