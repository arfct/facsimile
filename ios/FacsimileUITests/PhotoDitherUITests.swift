import XCTest

/// The photo preview's method picker: it opens on DBS, swipes through the
/// methods in order, AUTO LEVELS turns on, and DONE leaves the page shown as
/// the photo's method, which the thumbnail then names. Uses the debug hooks'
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

        let levels = app.switches["AUTO LEVELS"]
        XCTAssertTrue(levels.exists, "no AUTO LEVELS")
        levels.switches.firstMatch.tap()
        XCTAssertEqual(levels.value as? String, "1", "AUTO LEVELS did not turn on")

        app.buttons["DONE"].tap()
        let thumb = app.buttons["PHOTO 1"]
        XCTAssertTrue(thumb.waitForExistence(timeout: 5), "DONE did not return to the FAX sheet")
        XCTAssertEqual(thumb.value as? String, "HALFTONE, AUTO LEVELS")
    }
}
