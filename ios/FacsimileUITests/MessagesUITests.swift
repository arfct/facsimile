import XCTest

/// Sends the prototype's bubbles in the Simulator's Messages and saves
/// screenshots. `FACSIMILE_MESSAGES_FAX` picks which (SHORT,PHOTO,LONG), and
/// `FACSIMILE_MESSAGES_STILL=1` sends the picture seen without the app:
///
///     TEST_RUNNER_FACSIMILE_MESSAGES_SHOTS=/dir xcodebuild … \
///       test-without-building -only-testing:FacsimileUITests/MessagesUITests
final class MessagesUITests: XCTestCase {
    @MainActor private var messages: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.MobileSMS") }
    private var dir = ""

    override func setUpWithError() throws {
        guard let dir = ProcessInfo.processInfo.environment["FACSIMILE_MESSAGES_SHOTS"] else { throw XCTSkip("no FACSIMILE_MESSAGES_SHOTS") }
        self.dir = dir
        continueAfterFailure = true
    }

    @MainActor
    private func shoot(_ name: String) {
        let folder = URL(fileURLWithPath: dir)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: folder.appendingPathComponent("\(name).png"))
        try? messages.debugDescription.write(to: folder.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
    }

    @MainActor
    private func openTray() {
        let apps = messages.cells.matching(NSPredicate(format: "identifier CONTAINS 'MSMessageExtension'"))
        for _ in 0..<3 where !apps.firstMatch.exists {
            messages.buttons["add"].firstMatch.tap()
            _ = apps.firstMatch.waitForExistence(timeout: 4)
        }
        let cell = messages.cells.matching(NSPredicate(format: "identifier CONTAINS 'com.artifact.facsimile.messages'")).firstMatch
        for _ in 0..<6 where !(cell.exists && cell.isHittable) {
            messages.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.85))
                .press(forDuration: 0.05, thenDragTo: messages.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)))
            sleep(1)
        }
        if !cell.exists { shoot("no-app") }
        XCTAssertTrue(cell.exists, "Facsimile is not in the app list")
        sleep(2)
        cell.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(messages.buttons["SEND LONG"].waitForExistence(timeout: 15))
        sleep(4)
    }

    @MainActor
    func testBubbles() throws {
        messages.terminate()
        messages.launch()
        sleep(2)
        messages.cells.firstMatch.tap()
        sleep(2)
        let still = ProcessInfo.processInfo.environment["FACSIMILE_MESSAGES_STILL"] == "1"
        let prefix = still ? "still" : "live"
        for name in (ProcessInfo.processInfo.environment["FACSIMILE_MESSAGES_FAX"] ?? "SHORT,PHOTO,LONG").components(separatedBy: ",") {
            openTray()
            if still { messages.switches.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap() }
            if name == "SHORT" { shoot("\(prefix)-tray") }
            messages.buttons["SEND \(name)"].tap()
            sleep(5)
            shoot("\(prefix)-staged-\(name)")
            messages.buttons["sendButton"].firstMatch.tap()
            sleep(6)
            // Pulls the keyboard down, so the whole bubble shows.
            messages.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.3))
                .press(forDuration: 0.05, thenDragTo: messages.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.95)))
            sleep(3)
            shoot("\(prefix)-sent-\(name)")
        }
        // Opened again, with no keyboard and each bubble made anew. The
        // simulator's threads do not outlive the app, so it is not relaunched.
        messages.buttons["BackButton"].firstMatch.tap()
        sleep(3)
        shoot("\(prefix)-list")
        messages.cells.firstMatch.tap()
        sleep(12)
        shoot("\(prefix)-reopened")
        let print = messages.buttons["PRINT"].firstMatch
        if print.exists {
            print.tap()
            sleep(2)
            shoot("\(prefix)-printed")
            XCTAssertTrue(messages.staticTexts["ON THE ROLL"].firstMatch.exists)
        }
        messages.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.45)).tap()
        sleep(5)
        shoot("\(prefix)-opened")
    }
}
