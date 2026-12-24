import XCTest

/// FAX NUMBER's NOTIFICATIONS switch: refused, it shows off and opens the
/// app's notification settings. Saves screenshots into
/// `TEST_RUNNER_FACSIMILE_NOTIFICATION_SHOTS` (a directory on the Mac). Runs
/// only with that set, on a simulator where the app is not installed yet, so
/// iOS still has its question to ask.
final class NotificationsSwitchUITests: XCTestCase {
    @MainActor
    func testRefusedThenSettings() throws {
        let dir = ProcessInfo.processInfo.environment["FACSIMILE_NOTIFICATION_SHOTS"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        try XCTSkipUnless(dir != nil, "set TEST_RUNNER_FACSIMILE_NOTIFICATION_SHOTS to a directory")
        let app = XCUIApplication(bundleIdentifier: "com.artifact.facsimile")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        app.launchEnvironment = [
            "FACSIMILE_FAKE_MACHINE": "MARGOT",
            "FACSIMILE_SHOW": "setup",
            "FACSIMILE_SETUP_SCROLL": "end",
        ]
        func shot(_ name: String) {
            sleep(1)
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir!.appendingPathComponent("ios-\(name).png"))
        }
        app.launch()

        let toggle = app.switches["setup-notifications"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 15), "no NOTIFICATIONS switch")
        let refuse = springboard.alerts.buttons.element(boundBy: 0)
        if !refuse.waitForExistence(timeout: 5) {
            toggle.switches.firstMatch.tap()
            XCTAssertTrue(refuse.waitForExistence(timeout: 5), "the switch did not ask")
        }
        shot("1-asked")
        refuse.tap()
        XCTAssertTrue(refuse.waitForNonExistence(timeout: 5))
        expectation(for: NSPredicate(format: "value == '0'"), evaluatedWith: toggle)
        waitForExpectations(timeout: 5)
        shot("2-blocked")

        toggle.switches.firstMatch.tap()
        XCTAssertTrue(settings.wait(for: .runningForeground, timeout: 10), "Settings did not open")
        let allow = settings.switches.firstMatch
        var found = allow.waitForExistence(timeout: 10)
        if !found {
            // The iOS 27.2 simulator's Settings has no Notifications page, so
            // the link stops at its first page. Go by Apps instead.
            for name in ["Apps", "Facsimile", "Notifications"] {
                let row = settings.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
                for _ in 0..<12 where !(row.exists && row.isHittable) { settings.swipeUp(velocity: .slow) }
                guard row.waitForExistence(timeout: 5) else { shot("3-settings"); XCTFail("no \(name) in Settings: \(settings.debugDescription)"); return }
                row.tap()
            }
            found = allow.waitForExistence(timeout: 10)
        }
        shot("3-settings")
        XCTAssertTrue(found, "no Allow Notifications switch")
        (allow.switches.firstMatch.exists ? allow.switches.firstMatch : allow).tap()

        app.activate()
        expectation(for: NSPredicate(format: "value == '1'"), evaluatedWith: toggle)
        waitForExpectations(timeout: 10)
        shot("4-on")

        toggle.switches.firstMatch.tap()
        expectation(for: NSPredicate(format: "value == '0'"), evaluatedWith: toggle)
        waitForExpectations(timeout: 5)
        shot("5-off")
    }
}
