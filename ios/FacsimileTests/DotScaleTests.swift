import CoreGraphics
import Testing
@testable import Facsimile

/// The size a sheet is drawn at (`DotScale`), and the FAX sheet's paper.
@MainActor
struct DotScaleTests {
    @Test func dotsFillTheWidth() {
        // 370 pt at 3x is 1110 px: 2.89 px for each of 384 dots, 1.93 for 576.
        #expect(abs(DotScale.points(dots: 384, width: 370, displayScale: 3) * 384 - 370) < 1e-9)
        #expect(abs(DotScale.points(dots: 576, width: 370, displayScale: 3) * 576 - 370) < 1e-9)
        // Narrower than the dots, too.
        #expect(abs(DotScale.points(dots: 576, width: 150, displayScale: 3) * 576 - 150) < 1e-9)
        // The width is whole device pixels: 100.5 pt at 3x is 301 px.
        #expect(abs(DotScale.points(dots: 384, width: 100.5, displayScale: 3) * 384 - 301.0 / 3) < 1e-9)
        #expect(DotScale.points(dots: 0, width: 100, displayScale: 3) == 0)
        #expect(DotScale.points(dots: 384, width: -4, displayScale: 3) == 0)
    }

    @Test func aHeightLimitsATallPhoto() {
        // 384 by 768 in 386 by 500 pt: the height decides.
        #expect(abs(DotScale.points(dots: 384, rows: 768, width: 386, height: 500, displayScale: 3) * 768 - 500) < 1e-9)
        // 384 by 288 in the same room: the width does.
        #expect(abs(DotScale.points(dots: 384, rows: 288, width: 386, height: 500, displayScale: 3) * 384 - 386) < 1e-9)
    }

    @Test func aRoundingErrorShortOfAPixelCountsAsThePixel() {
        #expect(DotScale.pixels(in: 1110.0 / 3.0, displayScale: 3) == 1110)
        #expect(DotScale.pixels(in: 0.1 * 3, displayScale: 10) == 3)
        #expect(DotScale.pixels(in: 0, displayScale: 3) == 0)
        #expect(DotScale.pixels(in: .infinity, displayScale: 3) == 0)
    }

    @Test func insetCentresOnAWholePixel() {
        #expect(DotScale.inset(centring: 256, in: 402, displayScale: 3) == 73)
        // (402 - 341.33) / 2 = 30.33 pt, 91 px: kept.
        let i = DotScale.inset(centring: 1024.0 / 3, in: 402, displayScale: 3)
        #expect(abs(i * 3 - 91) < 1e-9)
        // Half a point at 3x is 1.5 px: down to 1 px.
        #expect(abs(DotScale.inset(centring: 100, in: 101, displayScale: 3) * 3 - 1) < 1e-9)
        // Half a point at 2x is a whole pixel.
        #expect(DotScale.inset(centring: 383, in: 402, displayScale: 2) == 9.5)
        #expect(DotScale.inset(centring: 500, in: 402, displayScale: 3) == 0)
    }

    /// The paper is as wide in HD as in SD: its dots do not size it.
    @Test func sheetPaperFillsThePage() {
        #expect(abs(SheetPage.paperWidth(in: 402, displayScale: 3) - 386) < 1e-9)
        #expect(abs(SheetPage.paperWidth(in: 390, displayScale: 3) - 374) < 1e-9)
        // From 160 to 768 pt.
        #expect(abs(SheetPage.paperWidth(in: 2000, displayScale: 2) - 768) < 1e-9)
        #expect(abs(SheetPage.paperWidth(in: 100, displayScale: 3) - 160) < 1e-9)
    }
}
