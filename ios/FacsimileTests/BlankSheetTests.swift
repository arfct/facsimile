import Foundation
import Testing
import UIKit
@testable import Facsimile

/// A capture that failed must not be saved as a fax: iOS ending the web
/// content process in the background gave an all-white sheet with no error.
@MainActor
@Suite(.serialized)
struct BlankSheetTests {
    private func transmission(html: String) -> [String: Any] {
        ["id": "blank", "ref": "FX-000001", "html": html, "pages": 1, "page": 1, "date": "2026-12-25T12:47:03Z",
         "from": ["name": "Margot"], "to": ["name": "Nicholas"]]
    }

    @Test func inkIsAnyBlackDot() {
        #expect(!Threshold.Bitmap(width: 2, height: 2, pixels: [255, 255, 255, 255]).hasInk)
        #expect(Threshold.Bitmap(width: 2, height: 2, pixels: [255, 255, 0, 255]).hasInk)
    }

    /// A fax with an empty message still has its header, so the check for ink
    /// never refuses a real one.
    @Test(arguments: ["", "<article></article>", "<article data-form=\"standard\"></article>", "<article data-form=\"plain\"></article>"])
    func emptyMessageHasInk(html: String) async throws {
        let r = try await FaxRenderer.shared.render(transmission: transmission(html: html), photos: [])
        #expect(r.bitmap.hasInk)
    }

    /// A long sheet is captured in bands: every one has its lines, with no gap
    /// where two meet. Captured whole, this one came out all white.
    @Test(arguments: [384, 576]) func longSheetIsWhole(dots: Int) async throws {
        let lines = (1...400).map { "<p>Line \($0) of a long fax</p>" }.joined()
        let r = try await FaxRenderer.shared.render(
            transmission: transmission(html: "<article data-form=\"standard\">\(lines)</article>"), photos: [], dots: dots)
        let b = r.bitmap
        #expect(b.height > 14_400)
        var blank = 0, longest = 0
        for y in 0..<b.height {
            blank = b.pixels[(y * b.width)..<((y + 1) * b.width)].contains(0) ? 0 : blank + 1
            longest = max(longest, blank)
        }
        #expect(longest < 150)
    }
}
