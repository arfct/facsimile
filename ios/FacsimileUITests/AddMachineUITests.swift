import XCTest

/// ADD MACHINE's ADD BY SERVER and ADD CROSSPOINT E-READER: cancelled, each
/// goes back to ADD MACHINE; connected, back to the list with its row. Needs a
/// local server and a code from its `POST /v1/reader/pair`, so it runs only with
/// `TEST_RUNNER_FACSIMILE_MACHINE_SHOTS` (a directory on the Mac),
/// `TEST_RUNNER_FACSIMILE_TEST_SERVER` and `TEST_RUNNER_FACSIMILE_READER_CODE`.
final class AddMachineUITests: XCTestCase {
    @MainActor
    func testAddedMachinesAreListed() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["FACSIMILE_MACHINE_SHOTS"].map({ URL(fileURLWithPath: $0, isDirectory: true) }),
              let server = env["FACSIMILE_TEST_SERVER"], let code = env["FACSIMILE_READER_CODE"] else {
            throw XCTSkip("set TEST_RUNNER_FACSIMILE_MACHINE_SHOTS, _TEST_SERVER and _READER_CODE")
        }
        let app = XCUIApplication(bundleIdentifier: "com.artifact.facsimile")
        app.launchEnvironment = [
            "FACSIMILE_RESET": "1",
            "FACSIMILE_SERVER": server,
            "FACSIMILE_MACHINE_NAME": "MARGOT",
            "FACSIMILE_MACHINE_NUMBER": "margot+\(code.lowercased())@example.com",
            "FACSIMILE_SHOW": "setup",
        ]
        func shot(_ name: String) {
            sleep(1)
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appendingPathComponent("ios-\(name).png"))
        }
        func open(_ id: String) {
            let row = app.buttons[id].firstMatch
            // Rows below the fold are not in the tree.
            if !row.waitForExistence(timeout: 5) { app.swipeUp(velocity: .slow) }
            XCTAssertTrue(row.waitForExistence(timeout: 15), "no \(id)")
            row.tap()
        }
        func back() { app.navigationBars.buttons.element(boundBy: 0).tap() }
        app.launch()
        let refuse = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons.element(boundBy: 0)
        if refuse.waitForExistence(timeout: 5) { refuse.tap() }

        XCTAssertTrue(app.navigationBars["FAX NUMBER"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["machine-add-by-server"].exists)
        shot("1-list")
        open("machine-add")
        XCTAssertTrue(app.buttons["machine-add-by-server"].waitForExistence(timeout: 5))
        shot("2-add-machine")

        // Cancelled: back to ADD MACHINE.
        open("machine-add-reader")
        XCTAssertTrue(app.textFields["reader-code"].waitForExistence(timeout: 5) || app.navigationBars["E-READER"].exists)
        back()
        XCTAssertTrue(app.navigationBars["ADD MACHINE"].waitForExistence(timeout: 5))

        open("machine-add-by-server")
        open("server-printer-confirm")
        XCTAssertTrue(app.staticTexts["server-printer-status"].waitForExistence(timeout: 15)
            || app.descendants(matching: .any)["server-printer-status"].exists)
        back()
        XCTAssertTrue(app.navigationBars["FAX NUMBER"].waitForExistence(timeout: 5), "not back at the list")
        XCTAssertTrue(app.buttons["server-printer-0"].waitForExistence(timeout: 5))

        open("machine-add")
        open("machine-add-reader")
        let field = app.textFields["reader-code"]
        for _ in 0..<5 where !(field.exists && field.isHittable) { app.swipeUp(velocity: .slow) }
        field.tap()
        field.typeText(code + "\n")
        for _ in 0..<5 where !app.staticTexts["reader-message"].exists { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(app.staticTexts["reader-message"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["reader-message"].label.hasPrefix("PAIRED"), app.staticTexts["reader-message"].label)
        back()
        XCTAssertTrue(app.navigationBars["FAX NUMBER"].waitForExistence(timeout: 5), "not back at the list")
        XCTAssertTrue(app.buttons["machine-reader"].waitForExistence(timeout: 5))
        shot("3-listed")
        open("machine-add")
        XCTAssertTrue(app.buttons["machine-add-by-server"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["machine-add-reader"].exists)
        back()
        app.swipeUp()
        shot("4-end")
    }

    /// GET A PRINTER opens the printers page over ADD MACHINE, and closing it
    /// comes back. The page itself needs `npm run dev`; the view does not.
    @MainActor
    func testGetAPrinterOpensOverAddMachine() throws {
        let app = XCUIApplication(bundleIdentifier: "com.artifact.facsimile")
        app.launchEnvironment = ["FACSIMILE_RESET": "1", "FACSIMILE_FAKE_MACHINE": "MARGOT", "FACSIMILE_SHOW": "add-machine", "FACSIMILE_FOUND": "P1-85F9"]
        func shot(_ name: String) {
            guard let dir = ProcessInfo.processInfo.environment["FACSIMILE_MACHINE_SHOTS"] else { return }
            sleep(2)
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("ios-\(name).png"))
        }
        app.launch()
        let refuse = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons.element(boundBy: 0)
        if refuse.waitForExistence(timeout: 5) { refuse.tap() }
        let row = app.buttons["printer-get"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        shot("get-1-row")
        row.tap()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 15), "no page")
        shot("get-2-page")
        let done = app.buttons.matching(NSPredicate(format: "label IN {'Done', 'Close'}")).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5), app.debugDescription)
        done.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.isHittable, "not back at ADD MACHINE")
    }
}
