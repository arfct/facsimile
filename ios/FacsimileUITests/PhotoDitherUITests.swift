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
        let pages = app.scrollViews.firstMatch
        for name in ["FLOYD–STEINBERG", "ATKINSON", "BAYER", "HALFTONE"] {
            pages.swipeLeft()
            XCTAssertTrue(label(name).waitForExistence(timeout: 5), "no \(name) after a swipe")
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
        let thumb = app.buttons["PHOTO 1"]
        XCTAssertTrue(thumb.waitForExistence(timeout: 5), "DONE did not return to the FAX sheet")
        XCTAssertEqual(thumb.value as? String, "HALFTONE, AUTO LEVELS, HIGH CONTRAST, STANDARD MODE")
    }
}
