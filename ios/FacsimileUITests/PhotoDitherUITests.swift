import XCTest

/// The photo preview's method picker: it opens on DBS, swipes through the
/// methods in order, the three option switches turn on, and DONE leaves the
/// page shown and the switches as the photo's style, which the thumbnail names. Uses the debug hooks'
/// sample photo, so it needs nothing in the library.
final class PhotoDitherUITests: XCTestCase {
    @MainActor
    func testSwipeBetweenMethods() throws {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "FACSIMILE_FAKE_MACHINE": "MARGOT",
            "FACSIMILE_SKIP_SETUP": "1",
            "FACSIMILE_SHOW": "compose",
            "FACSIMILE_COMPOSE_PHOTOS": "1",
            "FACSIMILE_COMPOSE_PREVIEW": "1",
        ]
        app.launch()

        let label = { (name: String) in app.staticTexts["METHOD \(name)"] }
        XCTAssertTrue(label("DBS").waitForExistence(timeout: 10), "the preview did not open on DBS")
        // The preview's pager, not the cover pager on the sheet behind it.
        let pages = app.descendants(matching: .any)["METHODS"].firstMatch
        for name in ["FLOYD–STEINBERG", "ATKINSON", "BAYER", "HALFTONE"] {
            // A swipe that lands while the page is still dithering can be
            // dropped; the page name says whether it moved, so try again.
            for _ in 0..<3 where !label(name).waitForExistence(timeout: 3) {
                pages.swipeLeft()
            }
            XCTAssertTrue(label(name).exists, "no \(name) after a swipe")
        }
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "halftone"
        shot.lifetime = .keepAlways
        add(shot)

        for name in ["AUTO LEVELS", "HIGH CONTRAST", "STANDARD MODE"] {
            let toggle = app.switches[name]
            XCTAssertTrue(toggle.exists, "no \(name)")
            toggle.switches.firstMatch.tap()
            XCTAssertEqual(toggle.value as? String, "1", "\(name) did not turn on")
        }

        app.buttons["DONE"].tap()
        // The cover pager sits above the photos, so they are below the fold.
        // Drag from the RE row: a swipe over the pager scrolls the cover page.
        let thumb = app.buttons["PHOTO 1"]
        let window = app.windows.firstMatch
        for _ in 0..<8 where !(thumb.waitForExistence(timeout: 1) && thumb.isHittable) {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)))
        }
        XCTAssertTrue(thumb.exists, "DONE did not return to the FAX sheet")
        XCTAssertEqual(thumb.value as? String, "HALFTONE, AUTO LEVELS, HIGH CONTRAST, STANDARD MODE")
    }
}
