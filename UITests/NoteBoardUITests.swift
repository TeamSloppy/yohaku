import XCTest

@MainActor final class NoteBoardUITests: XCTestCase {
    private func launch(vault: UUID) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["YOHHAKU_TEST_VAULT"] = vault.uuidString
        app.launchArguments = ["--ui-testing", "--note-board-fixture", "-AppleLanguages", "(ru)",
                               "-AppleLocale", "ru_RU", "-notebook-finger-input", "YES"]
        app.launchAtWorkspaceMenu()
        tap(app.buttons["open-note-board"])
        return app
    }

    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 25), "\(element)")
        element.tap()
    }

    private func capture(_ name: String, _ app: XCUIApplication) {
        let photo = XCTAttachment(screenshot: app.screenshot())
        photo.name = name
        photo.lifetime = .keepAlways
        add(photo)
    }

    func testChapterInkMarkdownAndReopen() {
        let vault = UUID()
        let app = launch(vault: vault)
        XCTAssertTrue(app.buttons["board-open-Поездка в Киото.md"].waitForExistence(timeout: 25))
        XCTAssertTrue(app.buttons["board-open-В чайной.md"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["board-open-Как найти путь.md"].exists)
        capture("Note map", app)
        tap(app.buttons["board-create"])
        tap(app.segmentedControls["board-new-kind"].buttons.element(boundBy: 1))
        let title = app.textFields["board-new-title"]
        tap(title)
        title.typeText("Trip")
        tap(app.segmentedControls["board-new-input"].buttons.element(boundBy: 1))
        tap(app.buttons["board-new-save"])
        let canvas = app.scrollViews["note-ink-canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 12))
        let start = canvas.coordinate(withNormalizedOffset: .init(dx: 0.25, dy: 0.22))
        start.press(forDuration: 0.12, thenDragTo: canvas.coordinate(withNormalizedOffset: .init(dx: 0.65, dy: 0.35)))
        capture("Handwriting", app)
        tap(app.segmentedControls["note-input"].buttons.element(boundBy: 0))
        let text = app.textViews["markdown-editor"]
        tap(text)
        text.typeText("Kyoto")
        tap(app.navigationBars.buttons["BackButton"])
        let card = app.buttons["board-open-Trip.md"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        tap(app.segmentedControls["board-modes"].buttons.element(boundBy: 1))
        XCTAssertTrue(app.scrollViews["board-notebook"].waitForExistence(timeout: 6))
        capture("Continuous notebook", app)
        app.terminate()
        let reopened = launch(vault: vault)
        tap(reopened.buttons["board-open-Trip.md"])
        XCTAssertTrue(reopened.scrollViews["note-ink-canvas"].waitForExistence(timeout: 10))
        tap(reopened.segmentedControls["note-input"].buttons.element(boundBy: 0))
        XCTAssertTrue(text.waitForExistence(timeout: 4))
        XCTAssertEqual(text.value as? String, "Kyoto")
    }

    func testGroupColorAndReturnToMap() {
        let app = launch(vault: UUID())
        let station = app.buttons["board-open-На вокзале.md"]
        let tea = app.buttons["board-open-В чайной.md"]
        XCTAssertTrue(station.waitForExistence(timeout: 25))
        tap(app.buttons["board-select"])
        tap(station)
        tap(tea)
        tap(app.buttons["board-batch-options"])
        let group = app.textFields["board-group-name"]
        tap(group)
        group.typeText("Travel")
        tap(app.buttons["board-group-save"])
        let changed = NSPredicate(format: "label CONTAINS %@", "Travel")
        XCTAssertTrue(app.buttons.matching(changed).firstMatch.waitForExistence(timeout: 6))
        XCTAssertTrue(tea.label.contains("Travel"))
        tap(app.buttons["board-actions-В чайной.md"])
        tap(app.buttons["board-color-sakura"])
        tap(app.buttons["board-actions-На вокзале.md"])
        tap(app.buttons["board-switch-note"])
        XCTAssertTrue(app.scrollViews["board-notebook"].waitForExistence(timeout: 8))
        tap(app.segmentedControls["board-modes"].buttons.element(boundBy: 0))
        XCTAssertTrue(station.waitForExistence(timeout: 8))
        XCTAssertTrue(station.label.contains("Travel"))
    }

    func testRepositionNoteAndChangeModes() {
        let app = launch(vault: UUID())
        let card = app.buttons["board-open-На вокзале.md"]
        XCTAssertTrue(card.waitForExistence(timeout: 25))
        let original = card.frame.midY
        let point = card.coordinate(withNormalizedOffset: .init(dx: 0.4, dy: 0.5))
        point.press(forDuration: 0.2, thenDragTo: point.withOffset(.init(dx: 0, dy: 19)))
        XCTAssertTrue(app.segmentedControls["board-modes"].waitForExistence(timeout: 5))
        XCTAssertGreaterThan(card.frame.midY - original, 8)
        tap(app.segmentedControls["board-modes"].buttons.element(boundBy: 1))
        XCTAssertTrue(app.scrollViews["board-notebook"].waitForExistence(timeout: 8))
        capture("Notebook with Kyoto notes", app)
        tap(app.segmentedControls["board-modes"].buttons.element(boundBy: 0))
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        XCTAssertGreaterThan(card.frame.midY - original, 8)
    }
}
