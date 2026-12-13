import XCTest

/// Fills in step 1 of the setup sheet (name and phone number, the screen where
/// a person asks for the text) and holds it for SHOTS_HOLD seconds, for the
/// opt-in picture Twilio's toll-free verification asks for. Works on a Release
/// build, which has no debug hooks and no SERVER field: install it with no
/// machine so setup opens by itself.
final class SetupShot: XCTestCase {
    @MainActor
    func testSetup() throws {
        let hold = ProcessInfo.processInfo.environment["SHOTS_HOLD"].flatMap(UInt32.init) ?? 8
        let app = XCUIApplication(bundleIdentifier: "com.artifact.facsimile")
        app.launch()

        let name = app.textFields["setup-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10), "no name field\n\(app.debugDescription)")
        name.tap()
        name.typeText("NICHOLAS")
        let number = app.textFields["setup-number"]
        number.tap()
        number.typeText("+1 415 555 0142")
        sleep(hold)
    }
}
