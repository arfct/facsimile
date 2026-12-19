import XCTest

/// Drives the FAX sheet as a person does: swipes between forms, types in the
/// drawn form's fields with the keyboard up, and ticks a box. Saves a
/// screenshot of each step into `TEST_RUNNER_FACSIMILE_COMPOSE_SHOTS` (a
/// directory on the Mac; the Simulator writes there). Runs only with that set.
final class ComposeSheetUITests: XCTestCase {
    @MainActor
    func testTypingOnTheForm() throws {
        let env = ProcessInfo.processInfo.environment
        let dir = env["FACSIMILE_COMPOSE_SHOTS"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        try XCTSkipUnless(dir != nil, "set TEST_RUNNER_FACSIMILE_COMPOSE_SHOTS to a directory")
        let app = XCUIApplication(bundleIdentifier: "com.artifact.facsimile")
        app.launchEnvironment = [
            "FACSIMILE_FAKE_MACHINE": "MARGOT",
            "FACSIMILE_SHOW": "compose",
            "FACSIMILE_FORM": "standard",
            "FACSIMILE_TO": "+15155550188",
            "FACSIMILE_TO_NAME": "Bartholomew",
        ]
        app.launch()

        func shot(_ name: String) {
            let url = dir!.appendingPathComponent("fx-ios-sendview-\(name).png")
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: url)
        }
        func keyboardTop() -> CGFloat { app.keyboards.firstMatch.frame.minY }

        XCTAssertTrue(app.staticTexts["FORM STANDARD"].waitForExistence(timeout: 10), "the sheet did not open on STANDARD")
        let message = app.textFields["MESSAGE"].firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 15), "no MESSAGE field on the drawn form")

        // RE, typed on the form's own RE line, in capitals.
        let re = app.textFields["RE"].firstMatch
        XCTAssertTrue(re.exists, "no RE field on the form")
        re.tap()
        re.typeText("lunch")

        // The message: the field stays above the keyboard as it grows, and SEND stays reachable.
        message.tap()
        message.typeText("See you at noon.\nBring the ledger.\n\nThe third page is the one to sign.\nKeep the rest.\nCall when it prints.")
        // The RE line is in capitals once typing moves on.
        XCTAssertEqual(re.value as? String, "LUNCH")
        XCTAssertTrue(app.keyboards.firstMatch.exists, "no keyboard")
        XCTAssertLessThanOrEqual(message.frame.maxY, keyboardTop() + 1, "the keyboard covers the message")
        XCTAssertTrue(app.buttons["SEND"].isHittable, "SEND is not reachable with the keyboard up")
        XCTAssertTrue(app.buttons["HIDE KEYBOARD"].isHittable, "no HIDE KEYBOARD above the keyboard")
        shot("typing")

        app.buttons["HIDE KEYBOARD"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "the keyboard stayed")

        // A check box on the form.
        let urgent = app.buttons["URGENT"].firstMatch
        XCTAssertTrue(urgent.exists, "no URGENT box")
        XCTAssertEqual(urgent.value as? String, "NOT TICKED")
        urgent.tap()
        XCTAssertEqual(urgent.value as? String, "TICKED")
        sleep(2)
        shot("ticked")

        // A swipe goes to the next form; what was typed is on it.
        let pages = app.descendants(matching: .any)["FORMS"].firstMatch
        pages.swipeLeft()
        XCTAssertTrue(app.staticTexts["FORM BANNER"].waitForExistence(timeout: 5), "a swipe did not go to BANNER")
        let carried = app.textFields["MESSAGE"].firstMatch
        XCTAssertTrue(carried.waitForExistence(timeout: 15), "BANNER was not drawn")
        XCTAssertTrue((carried.value as? String ?? "").hasPrefix("See you at noon."), "the message did not carry across")
        XCTAssertEqual(app.textFields["RE"].firstMatch.value as? String, "LUNCH")
        XCTAssertEqual(app.buttons["URGENT"].firstMatch.value as? String, "TICKED")
        sleep(1)
        shot("swiped")
    }
}
