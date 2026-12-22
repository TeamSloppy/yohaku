import XCTest

final class HandwritingSearchUITests: XCTestCase {
    @MainActor func testPreparedNotebookOpensWithoutCloudAndFocusKeepsInkTools() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--offline-school-fixture", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Можно заниматься без сети"].waitForExistence(timeout: 20))
        let ready = XCTAttachment(screenshot: app.screenshot())
        ready.name = "School readiness"
        ready.lifetime = .keepAlways
        add(ready)
        app.buttons["today-shelf"].tap()
        let notebook = app.buttons["shelf-open-日本語/Практика.studycanvas"]
        XCTAssertTrue(notebook.waitForExistence(timeout: 8))
        notebook.tap()
        let canvas = app.scrollViews["pencil-canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 8))
        let title = app.buttons["workspace-tab-日本語/Практика.studycanvas"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(title.label == "Практика" || title.label.hasPrefix("Практика, "), title.label)
        let focus = app.buttons["notebook-focus"]
        XCTAssertTrue(focus.isHittable)
        focus.tap()
        XCTAssertFalse(app.scrollViews["notebook-page-strip"].exists)
        XCTAssertFalse(app.buttons["prepare-canvas-study"].exists)
        app.buttons["open-stroke-guide"].tap()
        let search = app.textFields["stroke-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("黒猫")
        let cat = app.buttons["stroke-symbol-猫"]
        XCTAssertTrue(cat.waitForExistence(timeout: 5))
        cat.tap()
        XCTAssertTrue(app.staticTexts["stroke-number"].label.contains("из 11"))
        app.buttons["close-stroke-guide"].tap()
        XCTAssertTrue(canvas.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["prepare-canvas-study"].exists)
        let start = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.36))
        start.press(forDuration: 0.1, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.47)))
        let writing = XCTAttachment(screenshot: app.screenshot())
        writing.name = "Writing mode"
        writing.lifetime = .keepAlways
        add(writing)
        focus.tap()
        XCTAssertTrue(app.buttons["prepare-canvas-study"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["notebook-actions"].isHittable)
    }

    @MainActor func testAuthoredNotebookTextSearchOpensExactSource() throws {
        let app = XCUIApplication(); app.launchArguments = ["--ui-testing"]; app.launchAtWorkspaceMenu()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 15)); search.tap(); search.typeText("はじめましょう")
        let result = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "knowledge-result-")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        try saveScreenshot(app, name: "knowledge-search-results")
        XCTAssertTrue(result.label.contains("日本語/Практика.studycanvas")); result.tap()
        XCTAssertTrue(app.scrollViews["pencil-canvas"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.otherElements["source-region-highlight"].waitForExistence(timeout: 8))
    }
    @MainActor func testExplicitRecognitionLanguageEmptyAndDismiss() throws {
        let app = XCUIApplication(); app.launchArguments = ["--ui-testing"]; app.launchAtWorkspaceMenu()
        let menu = app.buttons["handwriting-recognition-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 15)); menu.tap()
        app.buttons.matching(NSPredicate(format: "label IN %@", ["Распознать текущую страницу", "Recognize current page"])).firstMatch.tap()
        let run = app.buttons["handwriting-run"]
        XCTAssertTrue(run.waitForExistence(timeout: 8))
        XCTAssertFalse(app.descendants(matching: .any)["handwriting-loading"].exists)
        let language = app.buttons["handwriting-language"]
        XCTAssertTrue(language.exists); language.tap()
        app.buttons.matching(NSPredicate(format: "label IN %@", ["Английский", "English"])).firstMatch.tap()
        run.tap()
        let status = app.staticTexts["handwriting-status"]
        let empty = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label IN %@", ["Текст не найден в выбранном фрагменте.", "No text found in the selected fragment."]), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [empty], timeout: 20), .completed)
        // The fixture contains an authored text card; OCR deliberately processes only ink/images.
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "handwriting-observation-")).count, 0)
        try saveScreenshot(app, name: "handwriting-empty-result")
        app.buttons["handwriting-done"].tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        app.buttons.matching(NSPredicate(format: "label IN %@", ["Распознать текущую страницу", "Recognize current page"])).firstMatch.tap()
        XCTAssertTrue(run.waitForExistence(timeout: 5)); app.buttons["handwriting-done"].tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
    }
    @MainActor private func saveScreenshot(_ app: XCUIApplication, name: String) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString).png")
        try app.screenshot().pngRepresentation.write(to: url)
        print("UI screenshot: \(url.path)")
    }
}
