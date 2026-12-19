import XCTest

/// Walks MYSELF's device list with made-up printers and machines and saves a
/// screenshot of each step into `TEST_RUNNER_FACSIMILE_MYSELF_SHOTS` (a
/// directory on the Mac; the Simulator writes there). Answers the contacts
/// prompt, which a headless simulator cannot tap. Runs only with that set.
final class MyselfUITests: XCTestCase {
    @MainActor
    func testMyselfDevices() throws {
        let env = ProcessInfo.processInfo.environment
        let dir = env["FACSIMILE_MYSELF_SHOTS"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        try XCTSkipUnless(dir != nil, "set TEST_RUNNER_FACSIMILE_MYSELF_SHOTS to a directory")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let app = XCUIApplication(bundleIdentifier: "com.artifact.facsimile")
        app.launchEnvironment = [
            "FACSIMILE_FAKE_MACHINE": "MARGOT",
            "FACSIMILE_FAKE_PRINTERS": "1",
            "FACSIMILE_SHOW": "myself",
            "FACSIMILE_MYSELF_MACHINES": "1",
            "FACSIMILE_MYSELF_NEARBY": "+P1-85F9,AirPods;192.168.1.41:9100",
            "FACSIMILE_RE": "LIST",
            "FACSIMILE_MESSAGE": "BUY MILK. CALL DAN. WATER THE FERN.",
        ]
        app.launch()
        answerContacts(springboard)

        func shot(_ name: String) {
            let url = dir!.appendingPathComponent("fx-ios-\(name).png")
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: url)
        }
        func button(_ prefix: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
        }

        XCTAssertTrue(app.staticTexts["NEARBY"].waitForExistence(timeout: 10), "the device list did not open")
        sleep(1)
        shot("myself-list")

        // A tap during the list's opening push can be lost: tap again.
        let label = app.staticTexts["MYSELF: PHOMEMO M02 PRO"]
        for _ in 0..<3 where !label.exists {
            button("PHOMEMO M02 PRO").tap()
            _ = label.waitForExistence(timeout: 3)
        }
        XCTAssertTrue(label.exists, "TO does not read MYSELF")
        XCTAssertFalse(app.staticTexts["FORM"].exists, "FORM shows for a self send")
        sleep(1)
        shot("myself-compose")

        // The Simulator has no Bluetooth: the printer's error shows.
        app.buttons["PRINT"].tap()
        let failed = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'NOT PRINTED'")).firstMatch
        XCTAssertTrue(failed.waitForExistence(timeout: 30), "no printer error")
        shot("myself-printer-error")

        // ON SCREEN: drawn here, kept on the roll.
        app.staticTexts["MYSELF: PHOMEMO M02 PRO"].tap()
        button("MYSELF").tap()
        button("ON SCREEN").tap()
        XCTAssertTrue(app.staticTexts["MYSELF: ON SCREEN"].waitForExistence(timeout: 5))
        app.buttons["PRINT"].tap()
        XCTAssertTrue(app.staticTexts["PRINTED"].waitForExistence(timeout: 30), "ON SCREEN did not print")
        shot("myself-printed")
        app.buttons["DONE"].tap()
        sleep(8)
        shot("myself-roll")
    }

    /// iOS asks for contacts when TO opens: Continue, then full access or
    /// all contacts when it asks which.
    @MainActor
    private func answerContacts(_ springboard: XCUIApplication) {
        let alerts = [springboard, XCUIApplication(bundleIdentifier: "com.apple.ContactsUI.LimitedAccessPromptView")]
        // Prompts left over from earlier launches stack up: each is answered.
        for _ in 0..<6 {
            var answered = false
            for name in ["Continue", "Allow Full Access", "Share All", "Allow", "OK"] {
                let match = NSPredicate(format: "label BEGINSWITH %@", name)
                for a in alerts where a.buttons.matching(match).firstMatch.waitForExistence(timeout: 1) {
                    a.buttons.matching(match).firstMatch.tap()
                    answered = true
                }
            }
            if !answered { return }
        }
    }
}
