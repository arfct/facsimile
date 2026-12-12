import XCTest

/// Puts the Facsimile widget on the simulator's Home Screen through
/// SpringBoard, so the glass tile can be seen: only the Home Screen draws it.
/// From arfct/alchemy's test of the same name. Runs only with
/// `TEST_RUNNER_FACSIMILE_PLACE_WIDGET=small|medium|large`. SpringBoard's
/// labels are the system's and change between iOS releases, so a step prints
/// the tree when it cannot find what it looks for.
final class WidgetPlacementUITests: XCTestCase {
    @MainActor var springboard: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.springboard") }

    /// Shows the Home Screen's first page and stays there for
    /// `FACSIMILE_SHOW_HOME` seconds, for screenshots.
    @MainActor
    func testShowFirstHomePage() throws {
        let seconds = ProcessInfo.processInfo.environment["FACSIMILE_SHOW_HOME"].flatMap(UInt32.init)
        try XCTSkipUnless(seconds != nil, "set TEST_RUNNER_FACSIMILE_SHOW_HOME to a number of seconds")
        XCUIDevice.shared.press(.home)
        sleep(1)
        springboard.swipeRight()
        sleep(seconds ?? 0)
    }

    @MainActor
    func testPlaceWidget() throws {
        let size = ProcessInfo.processInfo.environment["FACSIMILE_PLACE_WIDGET"]
        try XCTSkipUnless(size != nil, "set TEST_RUNNER_FACSIMILE_PLACE_WIDGET to place a widget")
        XCUIDevice.shared.press(.home)
        sleep(1)
        // Jiggle mode, then the Home Screen's Edit menu.
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62)).press(forDuration: 2)
        sleep(1)
        try tap(["Edit"], "Edit")
        sleep(2)
        try tap(["Add Widget", "Add Widgets"], "Add Widget in the menu")
        sleep(3)
        let search = springboard.searchFields.firstMatch
        if search.waitForExistence(timeout: 5) {
            search.tap()
            search.typeText("Facsimile")
            sleep(2)
        } else {
            print("TREE no search field\n\(springboard.debugDescription)")
        }
        try tap(["Facsimile"], "Facsimile in the gallery")
        sleep(2)
        // The sizes are pages; the page control under the preview steps
        // through them when its right end is tapped.
        let steps = ["small": 0, "medium": 1, "large": 2][size ?? ""] ?? 0
        for _ in 0..<steps {
            let control = springboard.pageIndicators.allElementsBoundByIndex.last { $0.frame.minY > 500 }
            print("PAGE control \(String(describing: control?.value)) \(String(describing: control?.frame))")
            control?.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            sleep(2)
        }
        // The button's label starts with a symbol: " Add Widget".
        let add = springboard.buttons.matching(NSPredicate(format: "label ENDSWITH 'Add Widget'")).firstMatch
        if !add.waitForExistence(timeout: 5) { print("TREE no Add Widget button\n\(springboard.debugDescription)") }
        XCTAssertTrue(add.exists, "no Add Widget button")
        add.tap()
        sleep(2)
        XCUIDevice.shared.press(.home)
        sleep(2)
    }

    @MainActor
    private func tap(_ labels: [String], _ what: String) throws {
        for label in labels {
            let candidates = [springboard.buttons[label], springboard.staticTexts[label], springboard.cells[label],
                              springboard.otherElements[label]]
            for element in candidates where element.waitForExistence(timeout: 2) && element.isHittable {
                element.tap()
                return
            }
        }
        print("TREE could not find \(what)\n\(springboard.debugDescription)")
        XCTFail("could not find \(what)")
    }
}
