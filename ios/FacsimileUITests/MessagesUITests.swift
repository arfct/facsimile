import XCTest

/// Writes a fax in the Simulator's Messages, sends it and saves screenshots.
/// Facsimile has to be set up first, on a server the simulator reaches. The
/// fax is `FACSIMILE_MESSAGES_TEXT`:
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
        let cell = messages.cells.matching(NSPredicate(format: "identifier CONTAINS 'com.artifact.facsimile.imessage'")).firstMatch
        for _ in 0..<6 where !(cell.exists && cell.isHittable) {
            messages.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.75))
                .press(forDuration: 0.05, thenDragTo: messages.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.45)))
            sleep(1)
        }
        if !cell.exists { shoot("no-app") }
        XCTAssertTrue(cell.exists, "Facsimile is not in the app list")
        sleep(2)
        shoot("apps")
        cell.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(messages.buttons["SEND A FAX"].waitForExistence(timeout: 15))
        sleep(1)
    }

    @MainActor
    private func openThread() {
        messages.terminate()
        messages.launch()
        sleep(2)
        messages.cells.firstMatch.tap()
        sleep(2)
    }

    /// SEND A FAX, typed on and added: its bubble is in the message field.
    @MainActor
    private func stage() {
        openTray()
        shoot("tray")
        messages.buttons["SEND A FAX"].tap()
        let add = messages.buttons["ADD"]
        XCTAssertTrue(add.waitForExistence(timeout: 15))
        sleep(3)
        let message = messages.textFields["MESSAGE"].firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 10))
        message.tap()
        message.typeText(ProcessInfo.processInfo.environment["FACSIMILE_MESSAGES_TEXT"] ?? "Saturday, 7pm. Bring the good olive oil and nothing else.")
        shoot("written")
        add.tap()
        let send = messages.buttons["sendButton"].firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 30))
        sleep(3)
        shoot("staged")
    }

    @MainActor
    func testSending() throws {
        openThread()
        stage()
        messages.buttons["sendButton"].firstMatch.tap()
        sleep(8)
        shoot("sent")
        // Opened again, each bubble made anew. The simulator's threads do not
        // outlive the app, so it is not relaunched.
        messages.buttons["BackButton"].firstMatch.tap()
        sleep(2)
        messages.cells.firstMatch.tap()
        sleep(8)
        shoot("reopened")
        let print = messages.buttons["PRINT"].firstMatch
        if print.exists {
            print.tap()
            XCTAssertTrue(messages.staticTexts["SENT TO YOUR MACHINE"].firstMatch.waitForExistence(timeout: 10))
            shoot("printed")
        }
        messages.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.45)).tap()
        sleep(4)
        shoot("opened")
    }

    /// Taken out of the message field, the fax goes from the server too.
    @MainActor
    func testTakingBack() throws {
        openThread()
        stage()
        let remove = messages.buttons["Remove app from message"].firstMatch
        XCTAssertTrue(remove.exists)
        remove.tap()
        XCTAssertTrue(messages.buttons["SEND A FAX"].waitForExistence(timeout: 10))
        shoot("taken-back")
    }
}
