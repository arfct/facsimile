import XCTest

/// Attaches a photo from the library on the FAX sheet: ADD PHOTOS, the first
/// photo in the system picker, Add, the thumbnail is on the sheet, and a tap
/// on it opens the black and white preview. Runs
/// only with `TEST_RUNNER_FACSIMILE_PICK_PHOTO=1`, because it needs a photo in
/// the simulator's library (a new simulator has the system's samples). The
/// picker's labels are the system's and change between iOS releases, so a
/// step prints the tree when it cannot find what it looks for.
final class PhotoPickerUITests: XCTestCase {
    @MainActor
    func testAttachFromLibrary() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["FACSIMILE_PICK_PHOTO"] == "1",
                          "set TEST_RUNNER_FACSIMILE_PICK_PHOTO=1 to pick from the library")
        let app = XCUIApplication()
        app.launchEnvironment = [
            "FACSIMILE_FAKE_MACHINE": "MARGOT",
            "FACSIMILE_SKIP_SETUP": "1",
            "FACSIMILE_SHOW": "compose",
        ]
        app.launch()

        let addPhotos = app.buttons["ADD PHOTOS"]
        XCTAssertTrue(addPhotos.waitForExistence(timeout: 10), "no ADD PHOTOS on the FAX sheet")
        addPhotos.tap()

        // The picker's grid: photos are images whose label starts "Photo".
        let photo = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo'")).firstMatch
        if !photo.waitForExistence(timeout: 10) { print("TREE no photo in the picker\n\(app.debugDescription)") }
        XCTAssertTrue(photo.exists, "no photo in the picker")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "picker"
        shot.lifetime = .keepAlways
        add(shot)
        photo.tap()

        let done = app.buttons.matching(NSPredicate(format: "label IN {'Add', 'Done'}")).firstMatch
        if !done.waitForExistence(timeout: 5) { print("TREE no Add button\n\(app.debugDescription)") }
        XCTAssertTrue(done.exists, "no Add button in the picker")
        done.tap()

        XCTAssertTrue(app.buttons["PHOTO 1"].waitForExistence(timeout: 10), "the picked photo is not on the sheet")
        XCTAssertTrue(app.buttons["ADD MORE PHOTOS"].exists, "ADD PHOTOS did not become ADD MORE PHOTOS")
        let after = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        after.name = "attached"
        after.lifetime = .keepAlways
        add(after)

        // A tap opens the photo in black and white, as it prints.
        app.buttons["PHOTO 1"].tap()
        XCTAssertTrue(app.images["PHOTO 1 IN BLACK AND WHITE"].waitForExistence(timeout: 10), "no black and white preview")
        let preview = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        preview.name = "preview"
        preview.lifetime = .keepAlways
        add(preview)
        app.buttons["DONE"].tap()
        XCTAssertTrue(app.buttons["ADD MORE PHOTOS"].waitForExistence(timeout: 5), "DONE did not return to the FAX sheet")
    }
}
