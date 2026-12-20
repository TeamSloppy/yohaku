import XCTest

@MainActor final class StudyReminderUITests: XCTestCase {
    func testHiddenReadingIsRevealedOnlyForCurrentCard() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--learning-fixture", "-study-show-reading", "NO"]
        app.launch()
        let library = app.buttons["today-library"]
        XCTAssertTrue(library.waitForExistence(timeout: 15))
        library.tap()
        let start = app.buttons["study-flashcards"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        start.tap()
        app.buttons["study-start-selection"].tap()
        let hint = app.buttons["study-reveal-reading"]
        XCTAssertTrue(hint.waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["おおきい"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Japanese without reading"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        hint.tap()
        XCTAssertTrue(app.descendants(matching: .any)["study-reading"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["study-browse-next"].tap()
        XCTAssertTrue(hint.waitForExistence(timeout: 5))
        app.buttons["study-browse-practice"].tap()
        let prompt = app.descendants(matching: .any)["study-prompt"].firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 8))
        XCTAssertTrue(["家", "大きい"].contains(prompt.label))
        XCTAssertFalse(hint.exists)
        app.buttons["reveal-flashcard"].tap()
        XCTAssertTrue(hint.waitForExistence(timeout: 5))
    }

    func testCreateWorkbookFromDictionary() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--learning-fixture", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launch()
        let shelf = app.buttons["today-shelf"]
        XCTAssertTrue(shelf.waitForExistence(timeout: 15))
        shelf.tap()
        let action = app.buttons["shelf-workbook"]
        XCTAssertTrue(action.waitForExistence(timeout: 10))
        action.tap()
        let name = app.textFields["workbook-title"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.tap()
        name.typeText("Practice")
        app.buttons["workbook-create"].tap()
        XCTAssertTrue(app.scrollViews["pencil-canvas"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.buttons["workspace-tab-Прописи/Practice.studycanvas"].exists)
    }

    func testShelfOpensNotebookAndCreatesWordWithSource() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        let shelf = app.buttons["today-shelf"]
        XCTAssertTrue(shelf.waitForExistence(timeout: 15))
        shelf.tap()
        let book = app.buttons["shelf-open-日本語/Практика.studycanvas"]
        XCTAssertTrue(book.waitForExistence(timeout: 10))
        book.tap()
        let menu = app.buttons["prepare-canvas-study"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.tap()
        app.buttons["add-page-word"].tap()
        XCTAssertTrue(app.segmentedControls["flashcard-input-mode"].waitForExistence(timeout: 8))
    }

    func testReminderSettingsOpenFromEmptyLibrary() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchAtWorkspaceMenu()
        let library = app.buttons["open-flashcards"]
        XCTAssertTrue(library.waitForExistence(timeout: 15))
        library.tap()
        let reminders = app.buttons["study-reminder-settings"]
        XCTAssertTrue(reminders.waitForExistence(timeout: 8))
        reminders.tap()
        XCTAssertTrue(app.switches["study-reminder-enabled"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.switches["study-show-reading"].exists)
        XCTAssertTrue(app.datePickers["study-reminder-time"].exists)
        XCTAssertTrue(app.staticTexts["Новое слово каждый час"].exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Reminder settings and hourly widget"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
