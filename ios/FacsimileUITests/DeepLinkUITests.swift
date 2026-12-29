import XCTest

/// Opens a link as the system would and answers SpringBoard's "Open in
/// Facsimile?" prompt, which `xcrun simctl openurl` raises and a headless
/// simulator cannot tap. Runs only with `TEST_RUNNER_FACSIMILE_OPEN_LINK=url`;
/// with `TEST_RUNNER_FACSIMILE_LINK_TAP=ADD|FAX` it then presses that button,
/// and it stays `TEST_RUNNER_FACSIMILE_LINK_HOLD` seconds (default 5) on the
/// result, for `xcrun simctl io <udid> screenshot`. Install and launch the app
/// first (see ios/README.md).
final class DeepLinkUITests: XCTestCase {
    @MainActor
    func testOpenLink() throws {
        let env = ProcessInfo.processInfo.environment
        let link = env["FACSIMILE_OPEN_LINK"].flatMap(URL.init(string:))
        try XCTSkipUnless(link != nil, "set TEST_RUNNER_FACSIMILE_OPEN_LINK to a link")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let app = XCUIApplication(bundleIdentifier: "com.artifact.facsimile")
        // A prompt left over from an earlier `simctl openurl`.
        answerPrompt(springboard)
        XCUIDevice.shared.system.open(link!)
        answerPrompt(springboard)
        XCTAssertTrue(app.navigationBars["PERSON"].waitForExistence(timeout: 10), "the add sheet did not open")
        if let tap = env["FACSIMILE_LINK_TAP"], !tap.isEmpty {
            app.buttons[tap].tap()
        }
        sleep(env["FACSIMILE_LINK_HOLD"].flatMap(UInt32.init) ?? 5)
    }

    /// Long-presses the last fax on the roll and presses
    /// `TEST_RUNNER_FACSIMILE_LONG_PRESS` (REPLY, ADD SENDER, FORWARD, SEND AGAIN, PRINT, PRINT TO… or DELETE)
    /// in its menu. Launch the app with `FACSIMILE_FIXTURES=1` first: the
    /// fixtures' sender has a handle; on SENT (`FACSIMILE_SENT_FIXTURES=1
    /// FACSIMILE_ROLL=sent`) set `TEST_RUNNER_FACSIMILE_ROLL=sent`.
    /// `TEST_RUNNER_FACSIMILE_MENU_SHOT=/path.png` saves the open menu,
    /// `TEST_RUNNER_FACSIMILE_AFTER_SHOT=/path.png` the screen after the press.
    /// With PRINT TO…, `TEST_RUNNER_FACSIMILE_PRINT_TO=NAME` then picks that
    /// printer and `TEST_RUNNER_FACSIMILE_PRINT_TO_SHOT=/path.png` saves what follows.
    @MainActor
    func testLongPressFax() throws {
        let env = ProcessInfo.processInfo.environment
        let action = env["FACSIMILE_LONG_PRESS"]
        try XCTSkipUnless(action != nil, "set TEST_RUNNER_FACSIMILE_LONG_PRESS to REPLY, ADD SENDER, SEND AGAIN, PRINT or DELETE")
        let app = XCUIApplication(bundleIdentifier: "com.artifact.facsimile")
        app.activate()
        let prefix = env["FACSIMILE_ROLL"] == "sent" ? "FAX SENT" : "FAX FROM"
        let faxes = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", prefix))
        XCTAssertTrue(faxes.firstMatch.waitForExistence(timeout: 10), "no fax on the roll")
        sleep(1)
        // A fax whose middle is on screen above the slot, not the gap between two.
        let screen = app.frame
        let fax = faxes.allElementsBoundByIndex.first { $0.frame.midY > screen.height * 0.15 && $0.frame.midY < screen.height * 0.8 }
        let y = (fax?.frame.midY ?? screen.height * 0.45) / screen.height
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y)).press(forDuration: 1.5)
        // PRINT's label carries its subtitle, the printer: "PRINT, M02 PRO".
        func item(_ label: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", label, label + ", ")).firstMatch
        }
        let button = item(action!)
        XCTAssertTrue(button.waitForExistence(timeout: 5), "no \(action!) in the menu")
        sleep(1)
        save(env["FACSIMILE_MENU_SHOT"])
        // Time to screenshot the open menu.
        sleep(env["FACSIMILE_MENU_HOLD"].flatMap(UInt32.init) ?? 0)
        button.tap()
        sleep(2)
        save(env["FACSIMILE_AFTER_SHOT"])
        if let name = env["FACSIMILE_PRINT_TO"] {
            XCTAssertTrue(item(name).waitForExistence(timeout: 5), "no \(name) in PRINT TO")
            item(name).tap()
            sleep(3)
            save(env["FACSIMILE_PRINT_TO_SHOT"])
        }
        sleep(env["FACSIMILE_LINK_HOLD"].flatMap(UInt32.init) ?? 5)
    }

    /// The screen as a PNG at `path`, when set.
    @MainActor
    private func save(_ path: String?) {
        guard let path, !path.isEmpty else { return }
        let shot = XCUIScreen.main.screenshot()
        XCTAssertNoThrow(try shot.pngRepresentation.write(to: URL(fileURLWithPath: path)))
        let keep = XCTAttachment(screenshot: shot)
        keep.lifetime = .keepAlways
        add(keep)
    }

    @MainActor
    private func answerPrompt(_ springboard: XCUIApplication) {
        let open = springboard.buttons["Open"]
        if open.waitForExistence(timeout: 3) { open.tap() }
    }
}
