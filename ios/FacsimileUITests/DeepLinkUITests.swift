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
    /// `TEST_RUNNER_FACSIMILE_LONG_PRESS` (REPLY or ADD SENDER) in its menu.
    /// Launch the app with `FACSIMILE_FIXTURES=1` first: the fixtures' sender
    /// has a handle.
    @MainActor
    func testLongPressFax() throws {
        let env = ProcessInfo.processInfo.environment
        let action = env["FACSIMILE_LONG_PRESS"]
        try XCTSkipUnless(action != nil, "set TEST_RUNNER_FACSIMILE_LONG_PRESS to REPLY or ADD SENDER")
        let app = XCUIApplication(bundleIdentifier: "com.artifact.facsimile")
        app.activate()
        let faxes = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'FAX FROM'"))
        XCTAssertTrue(faxes.firstMatch.waitForExistence(timeout: 10), "no fax on the roll")
        // The middle of the screen is on the roll's paper.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).press(forDuration: 1.5)
        let button = app.buttons[action!]
        XCTAssertTrue(button.waitForExistence(timeout: 5), "no \(action!) in the menu")
        // Time to screenshot the open menu.
        sleep(env["FACSIMILE_MENU_HOLD"].flatMap(UInt32.init) ?? 0)
        button.tap()
        sleep(env["FACSIMILE_LINK_HOLD"].flatMap(UInt32.init) ?? 5)
    }

    @MainActor
    private func answerPrompt(_ springboard: XCUIApplication) {
        let open = springboard.buttons["Open"]
        if open.waitForExistence(timeout: 3) { open.tap() }
    }
}
