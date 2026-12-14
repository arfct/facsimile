import Testing
import UIKit
@testable import Facsimile

struct DitherTests {
    private func flat(_ grey: UInt8, width: Int, height: Int) -> [UInt8] {
        (0..<width * height).flatMap { _ in [grey, grey, grey, 255] }
    }

    @Test func whiteStaysWhiteAndBlackStaysBlack() {
        #expect(Dither.atkinson(rgba: flat(255, width: 16, height: 16), width: 16, height: 16).allSatisfy { $0 == 255 })
        #expect(Dither.atkinson(rgba: flat(0, width: 16, height: 16), width: 16, height: 16).allSatisfy { $0 == 0 })
    }

    /// Atkinson drops a quarter of the error, so mid-grey comes out near half
    /// black but not exactly; the renderer's output is the reference.
    @Test func midGreyIsAboutHalfBlack() {
        let out = Dither.atkinson(rgba: flat(128, width: 64, height: 64), width: 64, height: 64)
        #expect(out.allSatisfy { $0 == 0 || $0 == 255 })
        let black = Double(out.filter { $0 == 0 }.count) / Double(out.count)
        #expect(black > 0.3 && black < 0.7)
    }

    @Test func previewIsThePrintedWidth() throws {
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 576, height: 432)).image { ctx in
            UIColor.gray.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 576, height: 432))
        }
        let preview = try #require(Dither.atkinson(photo))
        #expect(preview.cgImage?.width == 368)
        #expect(preview.cgImage?.height == 276)
    }
}
