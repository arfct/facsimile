import XCTest

/// A machine's DEFAULT switch: on for one machine at a time. Saves screenshots
/// into `TEST_RUNNER_FACSIMILE_DEFAULT_SHOTS` (a directory on the Mac) when set.
final class DefaultSwitchUITests: XCTestCase {
    @MainActor
    func testOnForOneMachine() throws {
        let dir = ProcessInfo.processInfo.environment["FACSIMILE_DEFAULT_SHOTS"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let app = XCUIApplication()
        app.launchEnvironment = [
            "FACSIMILE_FAKE_MACHINE": "MARGOT",
            "FACSIMILE_FAKE_PRINTERS": "1",
            "FACSIMILE_SHOW": "setup",
        ]
        app.launch()

        let toggle = app.switches["machine-default"].firstMatch
        let prints = app.switches["machine-on"].firstMatch
        func shot(_ name: String) {
            guard let dir else { return }
            sleep(1)
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appendingPathComponent("ios-\(name).png"))
        }
        func open(_ id: String) {
            let row = app.buttons[id].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 15), "no \(id)")
            row.tap()
            XCTAssertTrue(toggle.waitForExistence(timeout: 5), "no DEFAULT switch on \(id)")
        }
        func back() {
            app.navigationBars.buttons.element(boundBy: 0).tap()
            XCTAssertTrue(toggle.waitForNonExistence(timeout: 5))
        }
        func flip(to value: String) {
            toggle.switches.firstMatch.tap()
            expectation(for: NSPredicate(format: "value == %@", value), evaluatedWith: toggle)
            waitForExpectations(timeout: 5)
        }

        // The Stone Printer, off, takes the default from the M02 Pro and turns on.
        open("machine-2")
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertEqual(prints.value as? String, "0")
        shot("1-off")
        flip(to: "1")
        XCTAssertEqual(prints.value as? String, "1")
        XCTAssertFalse(prints.isEnabled)
        shot("2-on")
        back()
        shot("3-list")
        open("machine-0")
        XCTAssertEqual(toggle.value as? String, "0", "two machines are the default")
        back()

        // Off, the default goes to this device; the printer still prints.
        open("machine-2")
        flip(to: "0")
        XCTAssertEqual(prints.value as? String, "1")
        XCTAssertTrue(prints.isEnabled)
        back()
        open("machine-onscreen")
        XCTAssertEqual(toggle.value as? String, "1")
        XCTAssertFalse(toggle.isEnabled)
        shot("4-this-device")
    }
}
