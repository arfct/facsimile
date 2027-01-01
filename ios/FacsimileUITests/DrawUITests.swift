import XCTest

/// Draws on a fax with a finger, puts a sticker on it and moves it, and closes
/// the view without sending. With `TEST_RUNNER_FACSIMILE_DRAW_SHOTS=/dir` the
/// screenshots are written there too, their names after
/// `TEST_RUNNER_FACSIMILE_DRAW_SHOT_PREFIX`. The Simulator has no Apple Pencil.
final class DrawUITests: XCTestCase {
    @MainActor
    private func shoot(_ name: String) {
        let env = ProcessInfo.processInfo.environment
        let screenshot = XCUIScreen.main.screenshot()
        let shot = XCTAttachment(screenshot: screenshot)
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
        if let dir = env["FACSIMILE_DRAW_SHOTS"] {
            let file = "\(env["FACSIMILE_DRAW_SHOT_PREFIX"] ?? "")\(name).png"
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(file))
        }
    }

    @MainActor
    private func open(_ more: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "FACSIMILE_FAKE_MACHINE": "MARGOT",
            "FACSIMILE_SHOW": "compose",
            "FACSIMILE_FORM": "standard",
            "FACSIMILE_TO": "+14155550188",
            "FACSIMILE_TO_NAME": "June",
            "FACSIMILE_MESSAGE": "See you at noon.",
        ].merging(more) { $1 }
        app.launch()
        XCTAssertTrue(app.textFields["MESSAGE"].firstMatch.waitForExistence(timeout: 20), "the form was not drawn")
        return app
    }

    @MainActor
    func testDrawingWithAFinger() throws {
        let app = open()
        let drawing = app.descendants(matching: .any)["DRAWING"].firstMatch
        let message = app.textFields["MESSAGE"].firstMatch
        let urgent = app.buttons["URGENT"].firstMatch
        XCTAssertTrue(urgent.waitForExistence(timeout: 5))
        shoot("full-screen")

        // A finger scrolls and swipes until DRAW is on.
        let pages = app.descendants(matching: .any)["FORMS"].firstMatch
        pages.swipeLeft()
        XCTAssertTrue(app.staticTexts["FORM BANNER"].waitForExistence(timeout: 5), "a swipe did not change the form")
        pages.swipeRight()
        XCTAssertTrue(app.staticTexts["FORM STANDARD"].waitForExistence(timeout: 5))
        XCTAssertFalse(drawing.exists, "a finger drew with DRAW off")

        app.buttons["DRAW"].tap()
        XCTAssertTrue(app.buttons["PEN 1"].isSelected)
        XCTAssertFalse(app.buttons["UNDO"].isEnabled)
        // Across a field, sideways and down: no keyboard, no swipe, no scroll.
        let before = message.frame
        let from = message.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
        from.press(forDuration: 0, thenDragTo: message.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).withOffset(CGVector(dx: 0, dy: 40)))
        XCTAssertTrue(drawing.waitForExistence(timeout: 3), "nothing was drawn")
        XCTAssertEqual(drawing.value as? String, "1 STROKE")
        from.withOffset(CGVector(dx: 20, dy: -60)).press(forDuration: 0, thenDragTo: from.withOffset(CGVector(dx: 60, dy: 90)))
        // A tap on a field and on a box is a dot.
        from.tap()
        urgent.tap()
        XCTAssertEqual(drawing.value as? String, "4 STROKES")
        XCTAssertEqual(message.frame, before, "drawing scrolled the sheet")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "drawing opened the keyboard")
        XCTAssertEqual(urgent.value as? String, "NOT TICKED")
        shoot("draw-bar")

        XCTAssertFalse(app.buttons["ERASER"].exists)
        XCTAssertGreaterThan(app.buttons["DONE"].frame.maxX, app.frame.maxX - 24, "DONE is not at the right")
        app.buttons["UNDO"].tap()
        XCTAssertEqual(drawing.value as? String, "3 STROKES")
        urgent.tap()
        XCTAssertEqual(drawing.value as? String, "4 STROKES")

        // Whiteout over the end of the first line, then the thick pen on it.
        app.buttons["WHITEOUT"].tap()
        XCTAssertTrue(app.buttons["WHITEOUT"].isSelected)
        for dy in stride(from: -4.0, through: 12, by: 4) {
            from.withOffset(CGVector(dx: 0, dy: dy)).press(forDuration: 0, thenDragTo: from.withOffset(CGVector(dx: 110, dy: dy)))
        }
        shoot("whiteout")
        app.buttons["PEN 2"].tap()
        from.withOffset(CGVector(dx: 5, dy: 8)).press(forDuration: 0, thenDragTo: from.withOffset(CGVector(dx: 100, dy: 2)))
        XCTAssertEqual(drawing.value as? String, "10 STROKES")
        shoot("thick-pen")
        for _ in 0..<6 { app.buttons["UNDO"].tap() }
        XCTAssertEqual(drawing.value as? String, "4 STROKES")
        app.buttons["DONE"].tap()

        // As before: a box ticks and the pages swipe, the drawing on each.
        XCTAssertTrue(app.buttons["DRAW"].waitForExistence(timeout: 3))
        urgent.tap()
        XCTAssertEqual(urgent.value as? String, "TICKED")
        pages.swipeLeft()
        XCTAssertTrue(app.staticTexts["FORM BANNER"].waitForExistence(timeout: 5))
        XCTAssertEqual(drawing.value as? String, "4 STROKES")
        shoot("drawing-on-banner")

        app.navigationBars.buttons["CANCEL"].tap()
        let compose = app.buttons["SEND A FAX"]
        XCTAssertTrue(compose.waitForExistence(timeout: 5) && compose.isHittable, "CANCEL did not close the view")
    }

    /// Opens STICKERS and scrolls the drawer to one: those not near yet do not exist.
    @MainActor
    private func find(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons["STICKERS"].tap()
        let drawer = app.descendants(matching: .any)["STICKER DRAWER"].firstMatch
        XCTAssertTrue(drawer.waitForExistence(timeout: 5), "the drawer did not open")
        sleep(1)
        shoot("sticker-drawer")
        let choice = app.buttons[name]
        for _ in 0..<40 where !(choice.exists && drawer.frame.insetBy(dx: 0, dy: 8).contains(choice.frame)) {
            drawer.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(choice.exists, "no \(name) in the drawer")
        return choice
    }

    @MainActor
    func testMovingASticker() throws {
        let app = open()
        let choice = find("SMILE", in: app)
        choice.tap()
        XCTAssertTrue(choice.waitForNonExistence(timeout: 5), "the drawer stayed open")
        let sticker = app.descendants(matching: .any)["STICKER SMILE"].firstMatch
        let remove = app.buttons["REMOVE"]
        XCTAssertTrue(sticker.waitForExistence(timeout: 5) && remove.waitForExistence(timeout: 5))

        // One finger moves it, and the sheet stays.
        let message = app.textFields["MESSAGE"].firstMatch
        let put = sticker.frame, field = message.frame
        let middle = sticker.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.press(forDuration: 0, thenDragTo: middle.withOffset(CGVector(dx: 70, dy: -90)))
        XCTAssertEqual(sticker.frame.midX - put.midX, 70, accuracy: 4)
        XCTAssertEqual(sticker.frame.midY - put.midY, -90, accuracy: 4)
        XCTAssertEqual(message.frame, field, "moving a sticker scrolled the sheet")
        XCTAssertTrue(app.staticTexts["FORM STANDARD"].exists)
        shoot("sticker-selected")

        // Two scale and turn it.
        let moved = sticker.frame
        sticker.pinch(withScale: 1.3, velocity: 1)
        XCTAssertGreaterThan(sticker.frame.width, moved.width * 1.1, "a pinch did not scale it")
        sticker.rotate(0.5, withVelocity: 1)
        shoot("sticker-turned")

        // A tap elsewhere lets it go; a tap on it selects it.
        app.descendants(matching: .any)["FORMS"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.008, dy: 0.6)).tap()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 3))
        if app.buttons["HIDE KEYBOARD"].exists { app.buttons["HIDE KEYBOARD"].tap() }
        sticker.tap()
        XCTAssertTrue(remove.waitForExistence(timeout: 3), "a tap did not select it")
        remove.tap()
        XCTAssertTrue(sticker.waitForNonExistence(timeout: 3), "REMOVE did not remove it")

        app.buttons["DRAW"].tap()
        app.buttons["UNDO"].tap()
        XCTAssertTrue(sticker.waitForExistence(timeout: 3), "UNDO did not bring it back")
    }

    @MainActor
    func testDraggingAStickerFromTheDrawer() throws {
        let app = open()
        let message = app.textFields["MESSAGE"].firstMatch
        let field = message.frame
        let choice = find("STAR", in: app)
        let sticker = app.descendants(matching: .any)["STICKER STAR"].firstMatch
        let middle = choice.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let corner = app.coordinate(withNormalizedOffset: .zero)

        // Scrolling up took the drawer to full height.
        let drawer = app.descendants(matching: .any)["STICKER DRAWER"].firstMatch
        XCTAssertLessThan(drawer.frame.minY, app.frame.height * 0.2, "the drawer is not at full height")

        // Let go off the page, over the title, it goes back.
        middle.press(forDuration: 0.6, thenDragTo: corner.withOffset(CGVector(dx: app.frame.width / 2, dy: 70)))
        sleep(1)
        XCTAssertTrue(choice.isHittable, "the drawer did not come back")
        XCTAssertFalse(sticker.exists, "one let go off the page went on it")

        let to = corner.withOffset(CGVector(dx: app.frame.width * 0.3, dy: app.frame.height * 0.5))
        middle.press(forDuration: 0.6, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.5)
        XCTAssertTrue(sticker.waitForExistence(timeout: 5), "the drag put nothing on")
        XCTAssertTrue(choice.waitForNonExistence(timeout: 5), "the drawer stayed open")
        XCTAssertEqual(sticker.frame.midX, app.frame.width * 0.3, accuracy: 6)
        // It is carried over the finger.
        XCTAssertEqual(sticker.frame.midY, app.frame.height * 0.5 - 36, accuracy: 6)
        XCTAssertEqual(message.frame, field, "the drag scrolled the sheet")
        shoot("sticker-dragged")
    }

    @MainActor
    private func mark(_ app: XCUIApplication) {
        app.buttons["DRAW"].tap()
        let message = app.textFields["MESSAGE"].firstMatch
        let from = message.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
        from.press(forDuration: 0, thenDragTo: from.withOffset(CGVector(dx: 180, dy: 50)))
        app.buttons["DONE"].tap()
        find("STAR", in: app).tap()
        XCTAssertTrue(app.buttons["REMOVE"].waitForExistence(timeout: 5))
    }

    /// Nothing listens on the port: the fax opens again with its marks.
    @MainActor
    func testAFailedSendOpensAgain() throws {
        let app = open(["FACSIMILE_SERVER": "http://127.0.0.1:1"])
        mark(app)
        app.navigationBars.buttons["SEND"].tap()
        let status = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'NOT SENT.'")).firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 30), "it did not open again")
        XCTAssertEqual(app.descendants(matching: .any)["DRAWING"].firstMatch.value as? String, "1 STROKE")
        XCTAssertTrue(app.descendants(matching: .any)["STICKER STAR"].firstMatch.exists)
        XCTAssertEqual(app.textFields["MESSAGE"].firstMatch.value as? String, "See you at noon.")
        XCTAssertTrue(app.navigationBars.buttons["SEND"].isEnabled)
        XCTAssertTrue(app.buttons["URGENT"].firstMatch.isHittable, "it opened on another form")
        sleep(1)
        shoot("failed-reopened")
        app.navigationBars.buttons["CANCEL"].tap()
        XCTAssertTrue(status.waitForNonExistence(timeout: 5))
    }

    /// Sends through a local server: `TEST_RUNNER_FACSIMILE_SEND_SERVER=http://localhost:8791`
    /// with `npm run dev` in `server/`. It forgets the simulator's machine.
    @MainActor
    func testSendingFeedsIntoSent() throws {
        guard let server = ProcessInfo.processInfo.environment["FACSIMILE_SEND_SERVER"] else {
            throw XCTSkip("needs a local server")
        }
        let app = XCUIApplication()
        app.launchEnvironment = [
            "FACSIMILE_RESET": "1", "FACSIMILE_SERVER": server, "FACSIMILE_SKIP_SETUP": "1",
            "FACSIMILE_MACHINE_NAME": "Margot", // The server gives a number few codes an hour.
            "FACSIMILE_MACHINE_NUMBER": "+1\(Int.random(in: 201...989))5550142",
            "FACSIMILE_SHOW": "compose", "FACSIMILE_FORM": "standard", "FACSIMILE_TO": "+14155550199",
            "FACSIMILE_TO_NAME": "June", "FACSIMILE_MESSAGE": "See you at noon.",
        ]
        app.launch()
        XCTAssertTrue(app.textFields["MESSAGE"].firstMatch.waitForExistence(timeout: 30))
        mark(app)
        XCTAssertTrue(app.navigationBars.buttons["SEND"].isEnabled, "the machine was not claimed")
        app.navigationBars.buttons["SEND"].tap()
        // Drawn first, which takes some seconds here, then fed for about
        // three: a frame is kept each time the paper has moved.
        var last = Data(), moved = 0
        let end = Date().addingTimeInterval(25)
        while Date() < end {
            let paper = XCUIScreen.main.screenshot().pngRepresentation
            if paper != last {
                last = paper
                moved += 1
                shoot(String(format: "sent-feed-%02d", moved))
            }
            // Its TO line is under it once it is out.
            if moved > 3, app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'TO JUNE' OR label BEGINSWITH 'TO +1 415'")).firstMatch.exists { break }
            usleep(100_000)
        }
        XCTAssertGreaterThan(moved, 5, "the paper did not move")
        XCTAssertFalse(app.navigationBars.buttons["CANCEL"].exists, "SEND did not close the view")
        XCTAssertTrue(app.buttons["SENT"].isSelected, "the roll is not on SENT")
        sleep(2)
        shoot("sent-done")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'June'")).firstMatch.exists)
        XCTAssertTrue(app.buttons["SEND A FAX"].isHittable)
    }
}
