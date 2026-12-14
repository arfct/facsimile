import XCTest

/// The roll's detents (`RollView.detent`): a drag let go with a fax's top a
/// little below the top of the roll settles with that top half a gap below
/// it, and one let go with the top far down the screen stays where it was.
/// Launches the app on the fixture faxes with a made-up machine; no server.
/// `TEST_RUNNER_FACSIMILE_DETENT_HOLD=s` holds the settled roll for a
/// screenshot (`xcrun simctl io <udid> screenshot`).
final class RollDetentUITests: XCTestCase {
    /// The roll's top is under the status bar, so the test does not know the
    /// safe area: it lets go of the same fax at two heights near the top and
    /// checks both settle at one place, inside the top of the screen.
    @MainActor
    func testSettlesOnFaxTop() throws {
        var rests: [CGFloat] = []
        for offset: CGFloat in [70, 120] {
            let app = launch()
            let roll = app.scrollViews.firstMatch
            XCTAssertTrue(roll.waitForExistence(timeout: 10), "no roll")
            let top = roll.frame.minY
            let fax = try XCTUnwrap(faxes(app).last { $0.frame.minY < top - 10 }, "no fax above the roll's top")
            drag(app, by: top + offset - fax.frame.minY)
            sleep(1)
            rests.append(fax.frame.minY - top)
        }
        XCTAssertEqual(rests[0], rests[1], accuracy: 1.5, "the two drags did not settle on one detent: \(rests)")
        XCTAssertLessThan(rests[0], 100, "the detent is not near the top: \(rests)")
        sleep(UInt32(ProcessInfo.processInfo.environment["FACSIMILE_DETENT_HOLD"] ?? "0") ?? 0)
    }

    @MainActor
    func testRestsAwayFromDetents() throws {
        let app = launch()
        let roll = app.scrollViews.firstMatch
        XCTAssertTrue(roll.waitForExistence(timeout: 10), "no roll")
        let top = roll.frame.minY
        let height = roll.frame.height
        // Bring a fax's top to the middle of the roll, well past a quarter of it from the top.
        let fax = try XCTUnwrap(faxes(app).last { $0.frame.minY < top - 10 }, "no fax above the roll's top")
        drag(app, by: top + height / 2 - fax.frame.minY)
        sleep(1)
        let rest = fax.frame.minY
        // Whatever detent is nearest, it is more than the capture distance away unless the roll ends there.
        XCTAssertGreaterThan(rest, top + height / 4, "the fax's top was pulled to the top")
    }

    @MainActor
    private func launch() -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: "com.artifact.facsimile")
        app.launchEnvironment["FACSIMILE_RESET"] = "1"
        app.launchEnvironment["FACSIMILE_FAKE_MACHINE"] = "TEST"
        app.launchEnvironment["FACSIMILE_FIXTURES"] = "1"
        app.launch()
        return app
    }

    @MainActor
    private func faxes(_ app: XCUIApplication) -> [XCUIElement] {
        let query = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'FAX'"))
        _ = query.firstMatch.waitForExistence(timeout: 10)
        return query.allElementsBoundByIndex.sorted { $0.frame.minY < $1.frame.minY }
    }

    /// A slow drag down the roll by `distance` points, held still before release so it does not fling.
    @MainActor
    private func drag(_ app: XCUIApplication, by distance: CGFloat) {
        let window = app.windows.firstMatch.frame
        let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.midX, dy: window.minY + 150))
        let end = start.withOffset(CGVector(dx: 0, dy: distance))
        start.press(forDuration: 0.2, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.5)
    }
}
