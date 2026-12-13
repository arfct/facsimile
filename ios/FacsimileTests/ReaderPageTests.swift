import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Facsimile

/// The CrossPoint reader's sleep page (docs/plans/2026-12-13-crosspoint.md).
struct ReaderPageTests {
    static func bitmap(width: Int, height: Int, black: (Int, Int) -> Bool) -> Threshold.Bitmap {
        var pixels = [UInt8](repeating: 255, count: width * height)
        for y in 0..<height {
            for x in 0..<width where black(x, y) { pixels[y * width + x] = 0 }
        }
        return Threshold.Bitmap(width: width, height: height, pixels: pixels)
    }

    static func u32(_ d: Data, _ at: Int) -> Int {
        Int(d[at]) | Int(d[at + 1]) << 8 | Int(d[at + 2]) << 16 | Int(d[at + 3]) << 24
    }

    @Test func headerIsA480By800OneBitBMP() {
        let page = ReaderPage.compose(Self.bitmap(width: 480, height: 10) { _, _ in false })
        let bmp = ReaderPage.bmp(page)
        #expect(bmp.count == 48_062)
        #expect(bmp[0] == 0x42 && bmp[1] == 0x4d)
        #expect(Self.u32(bmp, 2) == 48_062)
        #expect(Self.u32(bmp, 10) == 62)
        #expect(Self.u32(bmp, 18) == 480)
        #expect(Self.u32(bmp, 22) == 800)
        #expect(bmp[28] == 1)
        #expect(Self.u32(bmp, 30) == 0)
    }

    @Test func imageIOReadsThePixelsBack() throws {
        // A black square at the top left and a black pixel at (479, 799).
        let fax = Self.bitmap(width: 480, height: 800) { x, y in (x < 10 && y < 10) || (x == 479 && y == 799) }
        let bmp = ReaderPage.bmp(ReaderPage.compose(fax))
        let source = try #require(CGImageSourceCreateWithData(bmp as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 480 && image.height == 800)
        let back = try #require(Threshold.bitmap(from: image, width: 480, height: 800))
        #expect(back.pixels[0] == 0)
        #expect(back.pixels[9 * 480 + 9] == 0)
        #expect(back.pixels[10] == 255)
        #expect(back.pixels[799 * 480 + 479] == 0)
        #expect(back.pixels[799 * 480 + 478] == 255)
        #expect(back.pixels.filter { $0 == 0 }.count == 101)
    }

    @Test func aLongFaxIsCroppedToItsTop() {
        let fax = Self.bitmap(width: 480, height: 2000) { _, y in y >= 800 }
        let page = ReaderPage.compose(fax)
        #expect(page.height == 800)
        #expect(page.pixels.allSatisfy { $0 == 255 })
    }

    @Test func aShortFaxSitsAtTheTopOnWhite() {
        let fax = Self.bitmap(width: 480, height: 100) { _, _ in true }
        let page = ReaderPage.compose(fax)
        #expect(page.pixels[99 * 480] == 0)
        #expect(page.pixels[100 * 480] == 255)
    }

    @Test func aPrintWidthFaxIsScaledTo480() {
        // A 384-dot print, black on its left half, scales to 480 wide.
        let fax = Self.bitmap(width: 384, height: 384) { x, _ in x < 192 }
        let page = ReaderPage.compose(fax)
        #expect(page.pixels[0] == 0)
        #expect(page.pixels[230] == 0)
        #expect(page.pixels[250] == 255)
        #expect(page.pixels[479 * 480] == 0)
        #expect(page.pixels[481 * 480] == 255)
    }

    @Test func configHoldsTheServerAndToken() throws {
        let data = try ReaderInstaller.config(server: "https://facsimile.fyi", token: "rd_x")
        #expect(String(decoding: data, as: UTF8.self) == #"{"server":"https://facsimile.fyi","token":"rd_x"}"#)
    }

    @Test func pluginFilesAreBundled() throws {
        let files = try ReaderInstaller.bundledFiles()
        #expect(files.map(\.0) == ["device.json", "README.md"])
        let manifest = try JSONSerialization.jsonObject(with: files[0].1) as? [String: Any]
        let events = manifest?["events"] as? [String: Any]
        #expect(events?["sleep.enter"] != nil)
    }
}
