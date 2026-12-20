import Foundation
import Testing
import UIKit
@testable import Facsimile

/// The port of `dither.js` against its fixtures, and the image entry point.
struct DitherTests {
    private final class Token {}

    struct Fixture: Decodable {
        struct Result: Decodable {
            let method: String
            let levels: Bool
            let contrast: Bool
            let dots: String
        }
        let name: String
        let width: Int
        let height: Int
        let lum: [Double]
        let results: [Result]
    }

    /// tools/dither-fixtures/dither.json, written by
    /// server/scripts/dither-fixtures.mjs from the renderer's dither.js.
    static func fixtures() throws -> [Fixture] {
        guard let dir = Bundle(for: Token.self).url(forResource: "dither-fixtures", withExtension: nil) else {
            Issue.record("dither-fixtures is not in the test bundle")
            return []
        }
        struct File: Decodable { let cases: [Fixture] }
        let data = try Data(contentsOf: dir.appendingPathComponent("dither.json"))
        return try JSONDecoder().decode(File.self, from: data).cases
    }

    /// dither-fixtures.mjs's `pack`: eight dots a byte, the first in the high
    /// bit, rows padded to whole bytes, as hex.
    static func pack(_ dots: [UInt8], width w: Int, height h: Int) -> String {
        let row = (w + 7) / 8
        var bytes = [UInt8](repeating: 0, count: row * h)
        for y in 0..<h {
            for x in 0..<w where dots[y * w + x] != 0 { bytes[y * row + (x >> 3)] |= UInt8(0x80 >> (x & 7)) }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    @Test func methodsAreTheRenderers() {
        #expect(Dither.Method.allCases.map(\.rawValue) == ["atkinson", "dbs", "floyd-steinberg", "bayer", "halftone", "threshold", "von-b"])
        #expect(Dither.Method.allCases.map(\.displayName) == ["ATKINSON", "DBS", "FLOYD–STEINBERG", "BAYER", "HALFTONE", "THRESHOLD", "VON B"])
    }

    /// Every case of the fixtures, dot for dot: the guarantee that the
    /// preview shows what the renderer prints, given the same luminance.
    @Test func matchesTheFixtures() throws {
        let fixtures = try Self.fixtures()
        var cases = 0
        for fixture in fixtures {
            #expect(fixture.lum.count == fixture.width * fixture.height)
            for result in fixture.results {
                let method = try #require(Dither.Method(rawValue: result.method), "unknown method \(result.method)")
                let dots = Dither.dither(fixture.lum, width: fixture.width, height: fixture.height,
                                         method: method, levels: result.levels,
                                         contrast: result.contrast)
                let packed = Self.pack(dots, width: fixture.width, height: fixture.height)
                #expect(packed == result.dots, """
                    \(fixture.name): \(result.method) levels \(result.levels) \
                    contrast \(result.contrast)
                    """)
                cases += 1
            }
        }
        #expect(cases == 84)
    }

    /// High contrast: black below 64, white above 192, smoothstep between.
    @Test func contrastCrushesTheEnds() {
        var lum: [Double] = [0, 63, 64, 128, 192, 193, 255]
        Dither.crush(&lum)
        #expect(lum == [0, 0, 0, 127.5, 255, 255, 255])
    }

    @Test func whiteStaysWhiteAndBlackStaysBlack() {
        for method in Dither.Method.allCases {
            #expect(Dither.dither([Double](repeating: 255, count: 256), width: 16, height: 16, method: method, levels: false).allSatisfy { $0 == 0 })
            #expect(Dither.dither([Double](repeating: 0, count: 256), width: 16, height: 16, method: method, levels: false).allSatisfy { $0 == 1 })
        }
    }

    /// Mid-grey comes out near half black by every method that dithers.
    @Test(arguments: Dither.Method.allCases.filter { $0 != .threshold })
    func midGreyIsAboutHalfBlack(method: Dither.Method) {
        let out = Dither.dither([Double](repeating: 128, count: 64 * 64), width: 64, height: 64, method: method, levels: false)
        let black = Double(out.filter { $0 == 1 }.count) / Double(out.count)
        #expect(black > 0.3 && black < 0.7)
    }

    /// Threshold cuts at mid-grey with no dithering: 127 is black, 128 white.
    @Test func thresholdCutsAtMidGrey() {
        let out = Dither.dither([0, 127, 128, 255], width: 4, height: 1, method: .threshold, levels: false)
        #expect(out == [1, 1, 0, 0])
    }

    @Test func levelsStretchToBlackAndWhite() {
        // 100...149 evenly: the darkest 1% is 100 and the lightest ends at
        // 150, so 100 goes to black and 149 to 49 × 255 / 50.
        var lum = (0..<1000).map { 100 + Double($0 % 50) }
        #expect(Dither.levels(&lum))
        #expect(lum.min() == 0)
        #expect(lum.max() == 49 * (255.0 / 50))
        var flat = [Double](repeating: 90, count: 100)
        #expect(!Dither.levels(&flat))
    }

    @Test func previewIsThePrintedWidth() throws {
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 576, height: 432)).image { ctx in
            UIColor.gray.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 576, height: 432))
        }
        // ON SCREEN or a 384-dot printer, and a 576-dot printer.
        let preview = try #require(Dither.image(photo, style: PhotoStyle(), width: 384))
        #expect(preview.cgImage?.width == 384)
        #expect(preview.cgImage?.height == 288)
        let wide = try #require(Dither.image(photo, style: PhotoStyle(), width: 576))
        #expect(wide.cgImage?.width == 576)
        #expect(wide.cgImage?.height == 432)
    }

    /// DBS on a photo at the preview's size is quick enough to swipe to.
    @Test func dbsAtPreviewSizeIsQuick() {
        let w = 384, h = 490
        let lum = (0..<w * h).map { i in Double((i % w + i / w) % 256) }
        let clock = ContinuousClock()
        let took = clock.measure { _ = Dither.dither(lum, width: w, height: h, method: .dbs, levels: true) }
        print("DBS \(w)x\(h): \(took)")
        #expect(took < .seconds(2))
    }

    /// Von B at the preview's size and at 576 dots, timed; it is far slower
    /// than DBS, so the bound only catches a runaway.
    @Test func vonBTiming() {
        for (w, h) in [(384, 533), (576, 800)] {
            let lum = (0..<w * h).map { i in Double((i % w + i / w) % 256) }
            let clock = ContinuousClock()
            let took = clock.measure { _ = Dither.dither(lum, width: w, height: h, method: .vonB) }
            print("Von B \(w)x\(h): \(took)")
            #expect(took < .seconds(60))
        }
    }
}
