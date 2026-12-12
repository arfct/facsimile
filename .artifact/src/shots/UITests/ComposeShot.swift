import XCTest

/// Opens Facsimile's FAX sheet through its debug hook, fills it in and holds
/// it on screen for SHOTS_HOLD seconds while `capture.sh` takes the picture
/// with `simctl`. The recipient comes from recents.json, which capture.sh
/// writes into the app group before this runs.
final class ComposeShot: XCTestCase {
    @MainActor
    func testCompose() throws {
        let hold = ProcessInfo.processInfo.environment["SHOTS_HOLD"].flatMap(UInt32.init) ?? 8
        let app = XCUIApplication(bundleIdentifier: "com.artifact.facsimile")
        app.launchEnvironment["FACSIMILE_SHOW"] = "compose"
        app.launch()

        let re = app.textFields["RE"]
        XCTAssertTrue(re.waitForExistence(timeout: 10), "no RE field\n\(app.debugDescription)")

        // FORM is a menu picker: open it and take STAMP.
        let form = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'FORM'")).firstMatch
        if form.exists {
            form.tap()
            let stamp = app.buttons["STAMP"]
            if stamp.waitForExistence(timeout: 3) { stamp.tap() } else { print("TREE no STAMP\n\(app.debugDescription)") }
            sleep(1)
        } else {
            print("TREE no FORM\n\(app.debugDescription)")
        }

        re.tap()
        re.typeText("Noodles")
        let message = app.textFields["MESSAGE"].exists ? app.textFields["MESSAGE"] : app.textViews["MESSAGE"]
        if message.exists {
            message.tap()
            message.typeText("Thursday at 12:30? The place with the long tables.")
        } else {
            print("TREE no MESSAGE\n\(app.debugDescription)")
        }
        sleep(hold)
    }
}
