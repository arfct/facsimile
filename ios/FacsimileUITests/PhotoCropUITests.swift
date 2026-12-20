import XCTest

/// CROP from the photo preview: 1:1, a pinch zooms in, a drag moves the
/// photo, DONE keeps it, and the sheet's photo prints square. Uses the debug
/// hooks' sample photo (3:2), so it needs nothing in the library. With
/// `TEST_RUNNER_FACSIMILE_CROP_SHOTS=/dir` the screenshots are written there too.
final class PhotoCropUITests: XCTestCase {
    @MainActor
    private func shoot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let shot = XCTAttachment(screenshot: screenshot)
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
        if let dir = ProcessInfo.processInfo.environment["FACSIMILE_CROP_SHOTS"] {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    @MainActor
    func testCropFromThePreview() throws {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "FACSIMILE_FAKE_MACHINE": "MARGOT",
            "FACSIMILE_SKIP_SETUP": "1",
            "FACSIMILE_SHOW": "compose",
            "FACSIMILE_COMPOSE_PHOTOS": "1",
            "FACSIMILE_COMPOSE_PREVIEW": "1",
        ]
        app.launch()

        let crop = app.buttons["CROP"]
        XCTAssertTrue(crop.waitForExistence(timeout: 10), "the preview has no CROP")
        crop.tap()

        let original = app.descendants(matching: .any)["PHOTO ORIGINAL"]
        XCTAssertTrue(original.waitForExistence(timeout: 5), "the crop screen did not open on ORIGINAL")
        XCTAssertEqual(original.value as? String, "ZOOM 1.0")

        app.buttons["1:1"].tap()
        let square = app.descendants(matching: .any)["PHOTO 1:1"]
        XCTAssertTrue(square.waitForExistence(timeout: 3), "1:1 was not chosen")
        XCTAssertEqual(square.value as? String, "ZOOM 1.0")

        square.pinch(withScale: 2, velocity: 1)
        let zoomed = square.value as? String ?? ""
        XCTAssertNotEqual(zoomed, "ZOOM 1.0", "a pinch did not zoom in")

        // A drag moves the photo under the frame and keeps the zoom.
        let mid = square.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        mid.press(forDuration: 0.1, thenDragTo: square.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        XCTAssertEqual(square.value as? String, zoomed, "the drag changed the zoom")
        shoot("crop-1x1-zoomed")

        app.buttons["DONE"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["PHOTO 1"].waitForExistence(timeout: 5) || app.navigationBars["PHOTO 1"].exists,
                      "DONE did not return to the preview")
        shoot("preview-after-crop")
        app.buttons["DONE"].firstMatch.tap()

        let thumb = app.buttons["PHOTO 1"]
        let window = app.windows.firstMatch
        for _ in 0..<8 where !(thumb.waitForExistence(timeout: 1) && thumb.isHittable) {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)))
        }
        XCTAssertTrue(thumb.exists, "DONE did not return to the FAX sheet")
        // Square once dithered from the crop (the sample photo is 3:2).
        let deadline = Date().addingTimeInterval(10)
        while abs(thumb.frame.width - thumb.frame.height) > 2, Date() < deadline { usleep(200_000) }
        XCTAssertEqual(thumb.frame.width, thumb.frame.height, accuracy: 2, "the sheet's photo is not square")
        shoot("sheet-after-crop")
    }
}
