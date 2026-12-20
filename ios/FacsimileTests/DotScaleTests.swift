import CoreGraphics
import Testing
@testable import Facsimile

/// Whole device pixels per dot (`DotScale`), and the FAX sheet's paper.
@MainActor
struct DotScaleTests {
    @Test func wholePixelsPerDot() {
        // A 3x medium widget about 338 pt wide: 2 px a dot, 256 pt.
        let pt = DotScale.pointsPerDot(width: 338, dots: 384, displayScale: 3)
        #expect(pt.map { $0 * 384 } == 256)
        #expect(DotScale.pointsPerDot(width: 100, dots: 384, displayScale: 3) == nil)
    }

    @Test func kIsThePixelsOverTheDotsRoundedDown() {
        // 1146 px for 576 dots: 1.99, so one pixel a dot, 576 px.
        let a = DotScale.fit(dots: 576, width: 382, displayScale: 3)
        #expect(a.pixels == 1)
        #expect(abs(a.points * 576 * 3 - 576) < 1e-9)
        // 384 dots at 3x in 370 pt (1110 px): 2.89, so 2; 256 pt.
        let b = DotScale.fit(dots: 384, width: 370, displayScale: 3)
        #expect(b.pixels == 2)
        #expect(abs(b.points * 384 - 256) < 1e-9)
        // 576 at 3x in 386 pt (1158 px): 2.01, so 2; 384 pt.
        #expect(DotScale.fit(dots: 576, width: 386, displayScale: 3).pixels == 2)
        // 384 in the same room: 3.02, so 3; 384 pt.
        #expect(DotScale.fit(dots: 384, width: 386, displayScale: 3).pixels == 3)
        // 512: 2.26, so 2; 1024 px.
        #expect(DotScale.fit(dots: 512, width: 386, displayScale: 3).pixels == 2)
        // Exactly one pixel a dot at 2x.
        #expect(DotScale.fit(dots: 576, width: 288, displayScale: 2).pixels == 1)
        #expect(DotScale.fit(dots: 576, width: 287.5, displayScale: 2).pixels == 0)
    }

    @Test func aRoundingErrorShortOfAPixelCountsAsThePixel() {
        #expect(DotScale.pixels(in: 1110.0 / 3.0, displayScale: 3) == 1110)
        #expect(DotScale.pixels(in: 0.1 * 3, displayScale: 10) == 3)
        #expect(DotScale.pixels(in: 0, displayScale: 3) == 0)
        #expect(DotScale.pixels(in: .infinity, displayScale: 3) == 0)
    }

    @Test func rowsLimitKWhenAHeightIsGiven() {
        // A 576 by 768 photo at 3x in 386 by 500 pt: 2 across, 1 down.
        let tall = DotScale.fit(dots: 576, rows: 768, width: 386, height: 500, displayScale: 3)
        #expect(tall.pixels == 1)
        // A 576 by 432 photo in the same room: 2 both ways.
        #expect(DotScale.fit(dots: 576, rows: 432, width: 386, height: 500, displayScale: 3).pixels == 2)
    }

    @Test func tooFewPixelsFitsInstead() {
        let fit = DotScale.fit(dots: 576, width: 150, displayScale: 3)
        #expect(fit.pixels == 0 && !fit.isWhole)
        #expect(abs(fit.points * 576 - 150) < 1e-9)
        let both = DotScale.fit(dots: 576, rows: 2000, width: 150, height: 100, displayScale: 3)
        #expect(abs(both.points * 2000 - 100) < 1e-9)
        #expect(DotScale.fit(dots: 0, width: 100, displayScale: 3) == DotScale.Fit(pixels: 0, points: 0))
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

    @Test func sheetPaperIsWholePixelsADot() {
        // A 402 pt page at 3x: 386 pt inside the margins, 1158 px.
        #expect(abs(SheetPage.paperWidth(in: 402, dots: 576, displayScale: 3) - 384) < 1e-9)
        #expect(abs(SheetPage.paperWidth(in: 402, dots: 384, displayScale: 3) - 384) < 1e-9)
        #expect(abs(SheetPage.paperWidth(in: 402, dots: 512, displayScale: 3) - 1024.0 / 3) < 1e-9)
        // A 390 pt page at 3x: 1122 px, so 576 dots get one pixel each.
        #expect(abs(SheetPage.paperWidth(in: 390, dots: 576, displayScale: 3) - 192) < 1e-9)
        #expect(abs(SheetPage.paperWidth(in: 390, dots: 384, displayScale: 3) - 256) < 1e-9)
        // No wider than 768 pt.
        #expect(abs(SheetPage.paperWidth(in: 2000, dots: 384, displayScale: 2) - 768) < 1e-9)
        // Too narrow for one pixel a dot: fitted, at least 160 pt.
        #expect(abs(SheetPage.paperWidth(in: 200, dots: 576, displayScale: 3) - 184) < 1e-9)
        #expect(abs(SheetPage.paperWidth(in: 100, dots: 576, displayScale: 3) - 160) < 1e-9)
    }
}
