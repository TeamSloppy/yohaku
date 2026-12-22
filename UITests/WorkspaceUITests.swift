import XCTest

@MainActor final class WorkspaceUITests: XCTestCase {
    func testCloudSyncStatusesAndManualDownload() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--cloud-sync-fixture", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launchEnvironment["YOHHAKU_TEST_VAULT"] = UUID().uuidString
        app.launchAtWorkspaceMenu()
        let status = app.descendants(matching: .any)["file-sync-status-日本語/Начало.md"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        XCTAssertTrue(status.label.contains("Выгружен"), app.debugDescription)
        XCTAssertFalse(app.buttons["sync-icloud"].exists)
        app.buttons["vault-status"].tap()
        let sync = app.buttons["sync-icloud"]
        XCTAssertTrue(sync.waitForExistence(timeout: 5)); XCTAssertTrue(sync.isHittable)
        sync.tap()
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "Синхронизирован"), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
        XCTAssertTrue(app.staticTexts["icloud-offline-count"].label.contains("2 из 2"))
        XCTAssertFalse(app.staticTexts["icloud-sync-error"].exists)
        app.buttons["close-vault-status"].tap()
        app.buttons["choose-vault-menu"].tap()
        app.buttons["cloud-download-help"].tap()
        XCTAssertTrue(app.alerts["Доступ к файлам без интернета"].waitForExistence(timeout: 5))
        app.alerts.buttons["Понятно"].tap()
    }
    func testDownloadCloudVaultDespiteDisabledAutomaticDownload() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--cloud-sync-fixture", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launchAtWorkspaceMenu()
        let item = app.descendants(matching: .any)["file-sync-status-日本語/Начало.md"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        XCTAssertTrue(item.label.contains("Выгружен"))
        app.buttons["choose-vault-menu"].tap()
        app.buttons["download-icloud-vault"].tap()
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "Синхронизирован"), object: item)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 12), .completed)
        app.buttons["vault-status"].tap()
        XCTAssertTrue(app.staticTexts["icloud-offline-count"].label.contains("2 из 2"))
        XCTAssertFalse(app.staticTexts["icloud-sync-error"].exists)
    }

    private func captureToday(_ app: XCUIApplication, name: String) throws {
        let url = URL.temporaryDirectory.appendingPathComponent("today-design-\(name)-\(UUID().uuidString).png")
        try app.screenshot().pngRepresentation.write(to: url)
        print("Today design screenshot: \(url.path)")
    }

    func testTodayDarkAndLargeTypeLayout() throws {
        let original = XCUIDevice.shared.appearance
        defer { XCUIDevice.shared.appearance = original }
        for large in [false, true] {
            XCUIDevice.shared.appearance = large ? .light : .dark
            let app = XCUIApplication(); app.launchArguments = ["--ui-testing", "-AppleInterfaceStyle", large ? "Light" : "Dark"]
            if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
            else { app.launchArguments.append("--ui-testing-dark") }
            app.launchAtWorkspaceMenu(); openToday(app)
            XCTAssertTrue(app.staticTexts["today-empty"].waitForExistence(timeout: 8))
            XCTAssertFalse(app.buttons["today-start"].exists)
            try captureToday(app, name: large ? "large-text" : "dark")
            app.buttons["today-library"].tap()
            XCTAssertTrue(app.buttons["add-flashcard"].waitForExistence(timeout: 8))
            app.buttons["BackButton"].tap()
            let choose = app.buttons["today-source"]
            let scroll = app.scrollViews["today-scroll"]
            for _ in 0..<8 {
                if choose.exists && choose.isHittable { break }
                scroll.swipeUp()
            }
            XCTAssertTrue(choose.exists && choose.isHittable, app.debugDescription)
            choose.tap()
            try captureToday(app, name: large ? "large-text-return" : "dark-return")
            XCTAssertTrue(app.staticTexts["today-empty"].waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 8)); app.terminate()
        }
    }

    private func openToday(_ app: XCUIApplication) {
        XCTAssertTrue(app.buttons["open-today"].waitForExistence(timeout: 15)); app.buttons["open-today"].tap()
    }
    private func gradeLesson(_ app: XCUIApplication, rating: String = "Помню", verifyOrigin: Bool = false) {
        let reveal = app.buttons["reveal-flashcard"]
        XCTAssertTrue(reveal.waitForExistence(timeout: 8)); reveal.tap()
        if verifyOrigin { XCTAssertTrue(app.staticTexts["Подтверждённая расшифровка"].exists) }
        let button = app.buttons["rate-flashcard-\(rating)"]
        XCTAssertTrue(button.waitForExistence(timeout: 8)); button.tap()
    }
    private func startedShortLesson(_ app: XCUIApplication) async {
        app.launchEnvironment["YOHHAKU_TEST_VAULT"] = UUID().uuidString
        app.launchArguments = ["--ui-testing", "--today-study-fixture"]; app.launchAtWorkspaceMenu(); openToday(app)
        let duration = app.segmentedControls["today-duration"]
        XCTAssertTrue(duration.waitForExistence(timeout: 8)); duration.buttons.element(boundBy: 0).tap()
        app.buttons["today-start"].tap()
        let prompt = app.descendants(matching: .any)["study-prompt"].firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 8)); XCTAssertEqual(prompt.label, "優先")
        gradeLesson(app, verifyOrigin: true)
        let progress = app.staticTexts["daily-lesson-progress"]
        let next = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "2 из 3"), object: progress)
        let result = await XCTWaiter.fulfillment(of: [next], timeout: 8)
        XCTAssertEqual(result, .completed)
    }
    func testAutomaticPhraseQuizResumesAndGradesOnNext() async throws {
        let app = XCUIApplication()
        app.launchEnvironment["YOHHAKU_TEST_VAULT"] = UUID().uuidString
        app.launchArguments = ["--ui-testing", "--phrase-practice-fixture"]; app.launchAtWorkspaceMenu(); openToday(app)
        let start = app.buttons["today-start"]
        XCTAssertTrue(start.waitForExistence(timeout: 12))
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: start)
        let readyResult = await XCTWaiter.fulfillment(of: [ready], timeout: 12)
        XCTAssertEqual(readyResult, .completed)
        start.tap()
        let prompt = app.descendants(matching: .any)["study-prompt"].firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 8)); XCTAssertEqual(prompt.label, "大きい家")
        let choices = (0..<4).map { app.buttons["phrase-choice-\($0)"] }
        XCTAssertTrue(choices.allSatisfy(\.exists))
        let labels = choices.map(\.label)
        try captureToday(app, name: "phrase-question")
        let correct = choices.first { $0.label.contains("Большой дом") }!
        correct.tap(); XCTAssertTrue(app.descendants(matching: .any)["phrase-feedback"].waitForExistence(timeout: 5))
        app.terminate(); app.launchAtWorkspaceMenu(); openToday(app)
        let resume = app.buttons["today-continue"]; XCTAssertTrue(resume.waitForExistence(timeout: 8)); resume.tap()
        XCTAssertTrue(prompt.waitForExistence(timeout: 8)); XCTAssertEqual(choices.map(\.label), labels)
        XCTAssertFalse(app.buttons["phrase-next"].exists)
        choices.first { !$0.label.contains("Большой дом") }!.tap()
        XCTAssertTrue(app.descendants(matching: .any)["phrase-feedback"].waitForExistence(timeout: 5))
        try captureToday(app, name: "phrase-feedback")
        app.buttons["phrase-next"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["study-complete"].waitForExistence(timeout: 8))
        app.buttons.matching(NSPredicate(format: "label IN %@", ["Закрыть", "Close"])).firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["today-complete"].waitForExistence(timeout: 8))
        app.terminate(); app.launchAtWorkspaceMenu(); openToday(app)
        XCTAssertTrue(app.descendants(matching: .any)["today-complete"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["today-start"].exists)
    }

    func testTodayLessonResumesExactPositionAndCompletesOnce() async throws {
        let app = XCUIApplication(); await startedShortLesson(app); app.terminate(); app.launchAtWorkspaceMenu(); openToday(app)
        let resume = app.buttons["today-continue"]
        XCTAssertTrue(resume.waitForExistence(timeout: 8)); XCTAssertEqual(app.staticTexts["today-progress"].label, "Пройдено: 1 из 3")
        try captureToday(app, name: "resume")
        resume.tap()
        let prompt = app.descendants(matching: .any)["study-prompt"].firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 8)); XCTAssertEqual(prompt.label, "語1")
        gradeLesson(app)
        let next = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "語2"), object: prompt)
        let result = await XCTWaiter.fulfillment(of: [next], timeout: 8)
        XCTAssertEqual(result, .completed)
        gradeLesson(app, rating: "Не помню")
        XCTAssertTrue(app.descendants(matching: .any)["study-complete"].waitForExistence(timeout: 8))
        try captureToday(app, name: "lesson-celebration")
        app.buttons.matching(NSPredicate(format: "label IN %@", ["Закрыть", "Close"])).firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["today-complete"].waitForExistence(timeout: 8)); XCTAssertFalse(app.buttons["today-start"].exists)
        try captureToday(app, name: "complete")
        app.terminate(); app.launchAtWorkspaceMenu(); openToday(app)
        XCTAssertTrue(app.descendants(matching: .any)["today-complete"].waitForExistence(timeout: 8)); XCTAssertFalse(app.buttons["today-continue"].exists)
    }
    func testTodayLessonDeletedEditedAndUnconfirmedRecovery() async throws {
        for outcome in ["deleted", "edited", "unconfirmed"] {
            let app = XCUIApplication(); await startedShortLesson(app); app.terminate()
            app.launchArguments.append("--lesson-\(outcome)-fixture"); app.launchAtWorkspaceMenu(); openToday(app)
            if outcome == "unconfirmed" {
                let skip = app.buttons["lesson-skip-unconfirmed"]
                XCTAssertTrue(skip.waitForExistence(timeout: 8)); skip.tap()
                let progress = app.staticTexts["today-progress"]
                let advanced = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Пройдено: 2 из 3"), object: progress)
                let skipped = await XCTWaiter.fulfillment(of: [advanced], timeout: 8)
                guard skipped == .completed else { XCTFail("Explicit skip did not advance: \(app.debugDescription)"); return }
            }
            let resume = app.buttons["today-continue"]
            XCTAssertTrue(resume.waitForExistence(timeout: 8)); resume.tap()
            let prompt = app.descendants(matching: .any)["study-prompt"].firstMatch
            XCTAssertTrue(prompt.waitForExistence(timeout: 8))
            if outcome != "unconfirmed" {
                XCTAssertEqual(prompt.label, "語1"); gradeLesson(app)
                let next = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "語2"), object: prompt)
                let result = await XCTWaiter.fulfillment(of: [next], timeout: 8)
                XCTAssertEqual(result, .completed)
                XCTAssertTrue(app.staticTexts["daily-lesson-skipped"].exists)
            } else { XCTAssertEqual(prompt.label, "語2") }
            gradeLesson(app)
            XCTAssertTrue(app.descendants(matching: .any)["study-complete"].waitForExistence(timeout: 8)); app.terminate()
        }
    }

    func testTodayHandwrittenResponseRemainsVisibleForSelfRating() throws {
        let app = XCUIApplication(); app.launchArguments = ["--ui-testing", "--lesson-ink-fixture"]; app.launchAtWorkspaceMenu(); openToday(app)
        let start = app.buttons["today-start"]; XCTAssertTrue(start.waitForExistence(timeout: 8)); start.tap()
        let prompt = app.descendants(matching: .any)["study-prompt"].firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 8)); XCTAssertEqual(prompt.label, "кошка")
        drawStroke(in: app, field: "study-ink-response")
        XCTAssertTrue(app.buttons["study-ink-response-clear"].isEnabled)
        let reveal = app.buttons["reveal-flashcard"]
        if !reveal.isHittable { app.swipeUp() }; reveal.tap()
        let ownInk = app.descendants(matching: .any)["daily-lesson-own-ink"].firstMatch
        XCTAssertTrue(ownInk.waitForExistence(timeout: 8)); XCTAssertTrue(app.staticTexts["Ваш ответ"].exists)
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "Today - compare own ink with frozen answer"
        attachment.lifetime = .keepAlways; add(attachment)
        let rating = app.buttons["rate-flashcard-Помню"]
        if !rating.isHittable { app.swipeUp() }; rating.tap()
        XCTAssertTrue(app.descendants(matching: .any)["study-complete"].waitForExistence(timeout: 8))
    }

    func testTodayExactSelectionAndDuration() throws {
        let app = XCUIApplication(); app.launchArguments = ["--ui-testing", "--today-study-fixture", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]; app.launchAtWorkspaceMenu()
        XCTAssertTrue(app.buttons["open-today"].waitForExistence(timeout: 15)); app.buttons["open-today"].tap()
        let duration = app.segmentedControls["today-duration"]
        XCTAssertTrue(duration.waitForExistence(timeout: 8))
        XCTAssertTrue(duration.buttons.element(boundBy: 1).isSelected)
        XCTAssertEqual(app.staticTexts["today-count"].label, "Выбрано: 5")
        try captureToday(app, name: "ready")
        XCTAssertTrue(app.staticTexts["Ошибка в прошлый раз"].exists)
        duration.buttons.element(boundBy: 0).tap()
        XCTAssertEqual(app.staticTexts["today-count"].label, "Выбрано: 3")
        duration.buttons.element(boundBy: 2).tap()
        XCTAssertEqual(app.staticTexts["today-count"].label, "Выбрано: 6")
        app.buttons["today-start"].tap()
        let prompt = app.descendants(matching: .any)["study-prompt"].firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 8)); XCTAssertEqual(prompt.label, "優先")
        XCTAssertTrue(app.staticTexts["1 из 6"].exists)
        app.buttons.matching(NSPredicate(format: "label IN %@", ["Закрыть", "Close"])).firstMatch.tap()
    }

    func testTodayEmptyLibraryAndSourceNavigation() throws {
        let app = XCUIApplication(); app.launchArguments = ["--ui-testing"]; app.launchAtWorkspaceMenu()
        XCTAssertTrue(app.buttons["open-today"].waitForExistence(timeout: 15)); app.buttons["open-today"].tap()
        XCTAssertTrue(app.staticTexts["today-empty"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["today-start"].exists)
        try captureToday(app, name: "empty")
        app.buttons["today-library"].tap()
        XCTAssertTrue(app.buttons["add-flashcard"].waitForExistence(timeout: 8))
        app.buttons["study-reminder-settings"].tap()
        XCTAssertTrue(app.switches["study-reminder-enabled"].waitForExistence(timeout: 8))
        app.buttons.matching(NSPredicate(format: "label IN %@", ["Готово", "Done", "Закрыть", "Close"])).firstMatch.tap()
        app.buttons["BackButton"].tap()
        app.buttons["today-source"].tap()
        XCTAssertTrue(app.buttons["open-flashcards"].waitForExistence(timeout: 8))
    }

    func testTodayRecoveryActionReloadsCards() throws {
        let app = XCUIApplication(); app.launchArguments = ["--ui-testing", "--today-recovery-fixture"]; app.launchAtWorkspaceMenu()
        XCTAssertTrue(app.buttons["open-today"].waitForExistence(timeout: 15)); app.buttons["open-today"].tap()
        let recover = app.buttons["today-recover"]
        XCTAssertTrue(recover.waitForExistence(timeout: 8)); recover.tap()
        XCTAssertTrue(app.staticTexts["today-count"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["today-count"].label, "Выбрано: 1")
        XCTAssertTrue(app.buttons["today-start"].isEnabled)
    }

    func testTodayClockAndForegroundRefresh() async throws {
        for background in [false, true] {
            let app = XCUIApplication(); app.launchArguments = ["--ui-testing", "--today-clock-fixture"]; app.launchAtWorkspaceMenu()
            XCTAssertTrue(app.buttons["open-today"].waitForExistence(timeout: 15)); app.buttons["open-today"].tap()
            let count = app.staticTexts["today-count"]
            XCTAssertTrue(app.staticTexts["today-empty"].waitForExistence(timeout: 8)); XCTAssertFalse(count.exists)
            if background { XCUIDevice.shared.press(.home); try await Task.sleep(for: .seconds(22)); app.activate() }
            let due = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in count.exists && count.label == "Выбрано: 1" }, object: app)
            let result = await XCTWaiter.fulfillment(of: [due], timeout: 40)
            XCTAssertEqual(result, .completed)
            XCTAssertTrue(app.buttons["today-start"].isEnabled)
            app.terminate()
        }
    }

    private func openTestNotebook(_ app: XCUIApplication) throws {
        if app.scrollViews["pencil-canvas"].waitForExistence(timeout: 2) { return }
        let notebook = app.buttons.matching(identifier: "Практика").firstMatch
        if !notebook.exists {
            let folder = app.buttons["日本語"].firstMatch
            XCTAssertTrue(folder.waitForExistence(timeout: 10))
            folder.tap()
        }
        XCTAssertTrue(notebook.waitForExistence(timeout: 8))
        notebook.tap()
        XCTAssertTrue(app.scrollViews["pencil-canvas"].waitForExistence(timeout: 8))
    }
    func testMarkdownSourceConfirmationPreviewAndAcceptance() throws {
        let app = XCUIApplication(); app.launchArguments = ["--ui-testing", "--markdown-study-fixture"]; app.launchAtWorkspaceMenu()
        let source = app.buttons["Источник"].firstMatch
        if !source.waitForExistence(timeout: 3) { app.buttons["日本語"].firstMatch.tap() }
        XCTAssertTrue(source.waitForExistence(timeout: 8)); source.tap()
        app.buttons["prepare-markdown-study"].tap()
        let excerpt = app.staticTexts["markdown-study-excerpt"]
        XCTAssertTrue(excerpt.waitForExistence(timeout: 8)); XCTAssertEqual(excerpt.label, "猫はかわいい。")
        XCTAssertTrue(app.staticTexts["markdown-study-provider"].exists)
        XCTAssertFalse(app.buttons["save-generated-flashcards"].exists)
        app.buttons["request-source-flashcards"].tap()
        guard app.staticTexts["source-quote-0"].waitForExistence(timeout: 8) else {
            let text = app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | ")
            let buttons = app.buttons.allElementsBoundByIndex.map { $0.identifier + ":" + $0.label }.joined(separator: " | ")
            XCTFail("Source preview absent. Text: \(text). Buttons: \(buttons)"); return
        }
        XCTAssertTrue(app.staticTexts["Придуманный пример"].exists)
        app.buttons["save-generated-flashcards"].tap()
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.buttons["save-generated-flashcards"])
        guard XCTWaiter.wait(for: [closed], timeout: 8) == .completed else { XCTFail("Preview did not close after acceptance"); return }
        if !app.buttons["open-flashcards"].exists { app.buttons["BackButton"].tap() }
        try openStudyLibrary(app)
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "flashcard-row-", "猫")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8)); row.tap()
        app.swipeUp()
        XCTAssertTrue(app.staticTexts["猫はかわいい。"].waitForExistence(timeout: 8))
    }

    func testSavedMaterialRestartAcceptRejectAndStale() throws {
        for outcome in ["accept", "reject", "stale", "recovery"] {
            let app = XCUIApplication()
            app.launchEnvironment["YOHHAKU_TEST_VAULT"] = UUID().uuidString
            app.launchArguments = ["--ui-testing", "--markdown-study-fixture"]; app.launchAtWorkspaceMenu()
            let source = app.buttons["Источник"].firstMatch
            if !source.waitForExistence(timeout: 3) { app.buttons["日本語"].firstMatch.tap() }
            XCTAssertTrue(source.waitForExistence(timeout: 8)); source.tap()
            app.buttons["prepare-markdown-study"].tap(); app.buttons["request-source-flashcards"].tap()
            XCTAssertTrue(app.staticTexts["source-quote-0"].waitForExistence(timeout: 8))
            app.buttons.matching(NSPredicate(format: "label IN %@", ["Закрыть", "Close"])).firstMatch.tap()
            app.terminate()
            if outcome == "stale" { app.launchArguments.append("--study-material-stale-fixture") }
            if outcome == "recovery" { app.launchArguments.append("--study-material-recovery-fixture") }
            app.launchAtWorkspaceMenu()
            if !app.buttons["open-flashcards"].waitForExistence(timeout: 3) { app.buttons["BackButton"].tap() }
            try openStudyLibrary(app)
            app.buttons["open-study-materials"].tap()
            if outcome == "recovery" {
                let cancel = app.buttons["cancel-study-acceptance"]
                XCTAssertTrue(cancel.waitForExistence(timeout: 8)); cancel.tap()
                let cleared = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: cancel)
                XCTAssertEqual(XCTWaiter.wait(for: [cleared], timeout: 8), .completed)
            }
            let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "study-material-")).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 8)); row.tap()
            let accept = app.buttons["accept-study-material"]
            XCTAssertTrue(accept.waitForExistence(timeout: 8))
            if outcome == "stale" {
                XCTAssertFalse(accept.isEnabled)
                XCTAssertTrue(app.staticTexts["study-material-status"].label.contains("Источник изменился"))
            } else {
                if outcome == "reject" { app.swipeUp() }
                let action = app.buttons[outcome == "reject" ? "reject-study-material" : "accept-study-material"]
                XCTAssertTrue(action.waitForExistence(timeout: 8)); action.tap()
                XCTAssertTrue(row.waitForExistence(timeout: 8))
                XCTAssertTrue(row.label.contains(outcome == "reject" ? "Отклонено" : "Добавлено"))
            }
            app.terminate()
        }
    }

    private func correctCanvasTranscription(_ app: XCUIApplication, text: XCUIElement) {
        text.tap()
        let keyboardContinue = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Continue")).firstMatch
        if keyboardContinue.waitForExistence(timeout: 1) { keyboardContinue.tap(); text.tap() }
        text.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: text.frame.width - 18, dy: 18)).tap()
        text.typeText("かわいい。")
        XCTAssertEqual(text.value as? String, "猫はかわいい。")
    }
    func testCanvasPageRecognitionCorrectionAndAcceptance() throws {
        let app = XCUIApplication(); app.launchArguments = ["--ui-testing", "--canvas-study-fixture"]; app.launchAtWorkspaceMenu()
        try openTestNotebook(app)
        app.buttons["prepare-canvas-study"].tap(); app.buttons["prepare-canvas-page"].tap()
        XCTAssertTrue(app.buttons["inspect-canvas-image"].waitForExistence(timeout: 8))
        app.buttons["inspect-canvas-image"].tap()
        XCTAssertTrue(app.images["canvas-study-full-image"].waitForExistence(timeout: 8))
        app.buttons["close-source-image"].tap()
        let form = app.collectionViews.firstMatch
        XCTAssertTrue(form.waitForExistence(timeout: 5))
        func show(_ element: XCUIElement, below: Bool = true) {
            let activeForm = app.collectionViews.element(boundBy: app.collectionViews.count - 1)
            for _ in 0..<8 {
                if element.exists && element.isHittable { return }
                if below { activeForm.swipeUp() } else { activeForm.swipeDown() }
            }
            XCTAssertTrue(element.exists && element.isHittable, app.debugDescription)
        }
        let generate = app.buttons["request-source-flashcards"]
        show(generate); XCTAssertFalse(generate.isEnabled)
        let recognize = app.buttons["recognize-canvas-study"]
        show(recognize, below: false); recognize.tap()
        let text = app.textViews["canvas-study-transcription"]
        show(text)
        let recognized = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "猫は"), object: text)
        XCTAssertEqual(XCTWaiter.wait(for: [recognized], timeout: 8), .completed)
        show(generate); XCTAssertFalse(generate.isEnabled)
        show(text, below: false); correctCanvasTranscription(app, text: text)
        let confirm = app.buttons["confirm-canvas-transcription"]
        show(confirm); confirm.tap(); show(generate); generate.tap()
        let quote = app.staticTexts["source-quote-0"]
        show(quote)
        XCTAssertTrue(quote.waitForExistence(timeout: 8))
        XCTAssertTrue(quote.label.contains("Подтверждённая расшифровка"))
        show(text, below: false); text.tap(); text.typeText(" ")
        XCTAssertFalse(app.buttons["save-generated-flashcards"].exists)
        show(confirm); confirm.tap(); show(generate); generate.tap()
        show(quote); XCTAssertTrue(quote.waitForExistence(timeout: 8))
        app.buttons["save-generated-flashcards"].tap()
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.buttons["save-generated-flashcards"])
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 8), .completed)
        if !app.buttons["open-flashcards"].exists { app.buttons["BackButton"].tap() }
        try openStudyLibrary(app)
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "flashcard-row-", "猫")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8)); row.tap()
        let origin = app.staticTexts["Подтверждённая расшифровка"]
        show(origin); XCTAssertTrue(origin.waitForExistence(timeout: 8))
    }
    func testCanvasSelectedRegionRequiresConfirmationAndPreservesAsk() throws {
        let app = XCUIApplication(); app.launchArguments = ["--ui-testing", "--canvas-study-fixture"]; app.launchAtWorkspaceMenu()
        try openTestNotebook(app)
        app.buttons["prepare-canvas-study"].tap(); app.buttons["prepare-canvas-region"].tap()
        let canvas = app.scrollViews["pencil-canvas"]
        let start = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.25))
        let end = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.50))
        start.press(forDuration: 0.1, thenDragTo: end)
        XCTAssertTrue(app.buttons["inspect-canvas-image"].waitForExistence(timeout: 8))
        app.swipeUp(); XCTAssertFalse(app.buttons["request-source-flashcards"].isEnabled); app.swipeDown()
        app.buttons["recognize-canvas-study"].tap()
        app.swipeUp()
        let text = app.textViews["canvas-study-transcription"]
        let recognized = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "猫は"), object: text)
        XCTAssertEqual(XCTWaiter.wait(for: [recognized], timeout: 8), .completed)
        correctCanvasTranscription(app, text: text)
        app.buttons["confirm-canvas-transcription"].tap(); app.buttons["request-source-flashcards"].tap()
        XCTAssertTrue(app.staticTexts["source-quote-0"].waitForExistence(timeout: 8))
        app.buttons.matching(NSPredicate(format: "label IN %@", ["Закрыть", "Close"])).firstMatch.tap()
        app.buttons["select-region"].tap()
        start.press(forDuration: 0.1, thenDragTo: end)
        XCTAssertTrue(app.buttons["close-agent"].waitForExistence(timeout: 8))
    }

    func testAgentPromptKeepsKeyboardAboveCanvasAndCanSubmit() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchAtWorkspaceMenu()
        try openTestNotebook(app)
        app.buttons["open-agent"].tap()
        let prompt = app.descendants(matching: .any)["agent-prompt"].firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 8))
        prompt.tap()
        prompt.typeText("Explain ")
        prompt.typeText("this note")
        XCTAssertEqual(prompt.value as? String, "Explain this note")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        let send = app.buttons.matching(NSPredicate(format: "label IN %@", ["Отправить", "Send"])).firstMatch
        XCTAssertTrue(send.isEnabled)
        send.tap()
        XCTAssertTrue(app.staticTexts["Explain this note"].waitForExistence(timeout: 8))
        app.buttons["close-agent"].tap()
        XCTAssertTrue(app.scrollViews["pencil-canvas"].isHittable)
        app.buttons["open-agent"].tap()
        XCTAssertTrue(prompt.waitForExistence(timeout: 8))
        prompt.tap()
        prompt.typeText("Second question")
        XCTAssertEqual(prompt.value as? String, "Second question")
    }
    func testCanvasSizeAnalysisPreparesCopiesBeforeExplicitCompaction() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--canvas-maintenance-fixture"]
        app.launchAtWorkspaceMenu()
        let note = app.buttons["Практика"].firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 10)); note.press(forDuration: 1)
        let analysis = app.buttons["analyze-canvas-日本語/Практика.studycanvas"]
        XCTAssertTrue(analysis.waitForExistence(timeout: 5)); analysis.tap()
        let prepare = app.buttons["prepare-canvas-copies"]
        XCTAssertTrue(prepare.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["apply-canvas-compaction"].exists)
        prepare.tap()
        let apply = app.buttons["apply-canvas-compaction"]
        XCTAssertTrue(apply.waitForExistence(timeout: 15))
        let preview = XCTAttachment(screenshot: app.screenshot()); preview.name = "Canvas compaction prepared copies"; preview.lifetime = .keepAlways; add(preview)
        apply.tap()
        XCTAssertTrue(app.descendants(matching: .any)["canvas-compaction-complete"].waitForExistence(timeout: 15))
    }
    func testShareCardPreviewAndSystemSheetFromEditorAndPractice() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchAtWorkspaceMenu()
        try openStudyLibrary(app)
        try addTextCard(app, word: "猫", translation: "кошка")
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "flashcard-row-")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8)); row.tap()
        app.buttons["share-flashcard"].tap()
        XCTAssertTrue(app.images["flashcard-share-preview"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["share-flashcard-text"].exists)
        let preview = XCTAttachment(screenshot: app.screenshot())
        preview.name = "Word card share preview"; preview.lifetime = .keepAlways; add(preview)
        try app.screenshot().pngRepresentation.write(to: URL.temporaryDirectory.appendingPathComponent("yohaku-share-preview.png"))
        app.buttons["share-flashcard-image"].tap()
        let systemShare = app.otherElements["ActivityListView"].firstMatch
        XCTAssertTrue(systemShare.waitForExistence(timeout: 8))
        let systemSheet = XCTAttachment(screenshot: app.screenshot())
        systemSheet.name = "Word card system share sheet"; systemSheet.lifetime = .keepAlways; add(systemSheet)
        try app.screenshot().pngRepresentation.write(to: URL.temporaryDirectory.appendingPathComponent("yohaku-share-system.png"))
        dismissSystemShare(app, sheet: systemShare)
        app.buttons["close-flashcard-share"].tap()
        app.buttons["cancel-flashcard-editor"].tap()
        app.buttons["study-flashcards"].tap()
        startSelectedPractice(app)
        XCTAssertTrue(app.buttons["reveal-flashcard"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["share-study-flashcard"].exists)
        app.buttons["reveal-flashcard"].tap()
        app.buttons["share-study-flashcard"].tap()
        XCTAssertTrue(app.images["flashcard-share-preview"].waitForExistence(timeout: 8))
        app.buttons["share-flashcard-text"].tap()
        XCTAssertTrue(systemShare.waitForExistence(timeout: 8))
        dismissSystemShare(app, sheet: systemShare)
        app.buttons["close-flashcard-share"].tap()
        XCTAssertTrue(app.buttons["rate-flashcard-Помню"].exists)
        app.buttons["rate-flashcard-Помню"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["study-complete"].waitForExistence(timeout: 8))
    }

    private func dismissSystemShare(_ app: XCUIApplication, sheet: XCUIElement) {
        // iOS 26 presents the activity menu as a popover, without its own Close button.
        app.otherElements["PopoverDismissRegion"].firstMatch
            .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: sheet)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 8), .completed)
    }

    func testSwipeRatingsAndSecondRoundOfMistakes() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchAtWorkspaceMenu()
        try openStudyLibrary(app)
        try addTextCard(app, word: "猫", translation: "кошка")
        try addTextCard(app, word: "犬", translation: "собака")
        try addTextCard(app, word: "鳥", translation: "птица")
        app.buttons["study-flashcards"].tap()
        startSelectedPractice(app)
        let prompt = app.descendants(matching: .any).matching(identifier: "study-prompt").firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 8))
        let mistakenWord = prompt.label
        // Swiping a hidden answer must not submit a rating.
        swipeStudyCard(app, dx: -0.38, dy: 0)
        XCTAssertTrue(app.buttons["reveal-flashcard"].exists)
        app.buttons["reveal-flashcard"].tap()
        swipeStudyCard(app, dx: -0.38, dy: 0)
        XCTAssertTrue(app.buttons["reveal-flashcard"].waitForExistence(timeout: 8))
        app.buttons["reveal-flashcard"].tap()
        swipeStudyCard(app, dx: 0, dy: -0.22)
        XCTAssertTrue(app.buttons["reveal-flashcard"].waitForExistence(timeout: 8))
        app.buttons["reveal-flashcard"].tap()
        swipeStudyCard(app, dx: 0.38, dy: 0)
        XCTAssertTrue(app.buttons["reveal-flashcard"].waitForExistence(timeout: 8))
        XCTAssertEqual(prompt.label, mistakenWord)
        XCTAssertTrue(app.staticTexts["study-round"].label.contains("круг 2"))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Swipe cards - second round"; screenshot.lifetime = .keepAlways; add(screenshot)
        app.buttons["reveal-flashcard"].tap()
        swipeStudyCard(app, dx: -0.38, dy: 0)
        let repeatMistakes = app.buttons["study-repeat-mistakes"]
        XCTAssertTrue(repeatMistakes.waitForExistence(timeout: 8))
        repeatMistakes.tap()
        XCTAssertTrue(app.buttons["reveal-flashcard"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["study-round"].label.contains("круг 3"))
        app.buttons["reveal-flashcard"].tap()
        swipeStudyCard(app, dx: 0.38, dy: 0)
        XCTAssertTrue(app.descendants(matching: .any)["study-complete"].waitForExistence(timeout: 8))
        XCTAssertFalse(repeatMistakes.exists)
    }

    func testLongRevealedFlashcardScrollsWithoutSubmittingAnAnswer() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchAtWorkspaceMenu()
        try openStudyLibrary(app)
        let translation = String(repeating: "A long translation with additional context. ", count: 13) + "End of translation."
        try addTextCard(app, word: "猫", translation: translation)
        app.buttons["study-flashcards"].tap()
        startSelectedPractice(app)
        app.buttons["reveal-flashcard"].tap()

        let rate = app.buttons["rate-flashcard-Помню"]
        XCTAssertTrue(rate.waitForExistence(timeout: 8))
        let details = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Пример, заметки")).firstMatch
        let scroll = app.scrollViews["study-card-scroll"]
        let top = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        let bottom = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        if !details.isHittable { top.press(forDuration: 0.05, thenDragTo: bottom) }
        if !details.isHittable { top.press(forDuration: 0.05, thenDragTo: bottom) }
        XCTAssertTrue(details.isHittable)
        XCTAssertTrue(rate.isHittable)
        XCTAssertTrue(app.staticTexts["study-session-counts"].label.hasSuffix(": 0"))
        rate.tap()
        XCTAssertTrue(app.descendants(matching: .any)["study-complete"].waitForExistence(timeout: 8))
    }

    func testKanaTableAndListShareTheSameWords() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--kana-table-fixture", "--learning-fixture", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU", "-study-show-reading", "YES"]
        app.launch()
        let library = app.buttons["today-library"]
        XCTAssertTrue(library.waitForExistence(timeout: 20))
        try captureToday(app, name: "today-home")
        library.tap()
        let toggle = app.buttons["toggle-kana-table"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 8))
        try captureToday(app, name: "vocabulary")
        toggle.tap()
        let jump = app.buttons["kana-index-う"]
        XCTAssertTrue(jump.waitForExistence(timeout: 8))
        jump.tap()
        let sea = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "table-word-", "海")).firstMatch
        XCTAssertTrue(sea.waitForExistence(timeout: 5))
        XCTAssertTrue(sea.wait(for: \.isHittable, toEqual: true, timeout: 3))
        try captureToday(app, name: "kana-table")
        let table = app.scrollViews["kana-table-horizontal"]
        let before = sea.frame.minX
        table.swipeLeft()
        XCTAssertLessThan(sea.frame.minX, before)
        table.swipeRight()
        sea.tap()
        let cancel = app.buttons["cancel-flashcard-editor"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.tap()
        toggle.tap()
        XCTAssertTrue(app.collectionViews["study-library-scroll"].waitForExistence(timeout: 5))
    }

    func testPhotoEntryAndPracticeWordPicker() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--learning-fixture", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launch()
        let library = app.buttons["today-library"]
        XCTAssertTrue(library.waitForExistence(timeout: 15))
        library.tap()
        let photo = app.buttons["import-photo"]
        XCTAssertTrue(photo.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["study-mode-cards"].exists)
        photo.tap()
        XCTAssertTrue(app.descendants(matching: .any)["photo-library"].firstMatch.waitForExistence(timeout: 8))
        app.buttons["Закрыть"].firstMatch.tap()
        app.buttons["study-flashcards"].tap()
        for mode in ["cards", "quiz", "kana", "guided"] {
            XCTAssertTrue(app.buttons["study-mode-\(mode)"].waitForExistence(timeout: 5))
        }
        app.buttons["study-choose-words"].tap()
        app.buttons["study-word-0"].tap()
        app.buttons["study-apply-words"].tap()
        XCTAssertTrue(app.staticTexts["study-selected-count"].label.hasSuffix(": 1"))
        app.buttons["study-start-selection"].tap()
        XCTAssertTrue(app.staticTexts["study-browse-progress"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["study-browse-next"].isEnabled)
    }

    func testQuizIncorrectChoiceReturnsInSecondRound() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchAtWorkspaceMenu()
        try openStudyLibrary(app)
        let translations = ["猫": "кошка", "犬": "собака", "鳥": "птица"]
        for word in translations.keys.sorted() { try addTextCard(app, word: word, translation: translations[word]!) }
        app.buttons["study-flashcards"].tap()
        let mode = app.buttons["study-mode-quiz"]
        XCTAssertTrue(mode.waitForExistence(timeout: 8))
        mode.tap()
        XCTAssertTrue(mode.wait(for: \.isSelected, toEqual: true, timeout: 4))
        startSelectedPractice(app)
        let prompt = app.descendants(matching: .any).matching(identifier: "study-prompt").firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 8))
        let mistakenWord = prompt.label
        let correct = try XCTUnwrap(translations[mistakenWord])
        let choices = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "quiz-choice-"))
        XCTAssertEqual(choices.count, 3)
        let wrong = try XCTUnwrap(choices.allElementsBoundByIndex.first { $0.label != correct })
        wrong.tap()
        XCTAssertTrue(app.descendants(matching: .any)["study-answer-incorrect"].waitForExistence(timeout: 5))
        XCTAssertFalse(wrong.isEnabled)
        XCTAssertGreaterThan(app.buttons["quiz-next"].frame.width, app.frame.width * 0.8)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Quiz - incorrect choice"; attachment.lifetime = .keepAlways; add(attachment)
        app.buttons["quiz-next"].tap()
        for _ in 0..<2 {
            waitForQuizChoices(choices)
            XCTAssertTrue(prompt.waitForExistence(timeout: 8))
            let answer = try XCTUnwrap(translations[prompt.label])
            let button = try XCTUnwrap(choices.allElementsBoundByIndex.first { $0.label == answer })
            button.tap()
            app.buttons["quiz-next"].tap()
        }
        waitForQuizChoices(choices)
        XCTAssertEqual(prompt.label, mistakenWord)
        XCTAssertTrue(app.staticTexts["study-round"].label.contains("круг 2"))
        let answer = try XCTUnwrap(translations[prompt.label])
        try XCTUnwrap(choices.allElementsBoundByIndex.first { $0.label == answer }).tap()
        app.buttons["quiz-next"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["study-complete"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["study-repeat-mistakes"].exists)
        try captureToday(app, name: "quiz-celebration")
    }

    func testKanaPracticeRequiresKanaAndAutomaticallyChecksTheAnswer() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchAtWorkspaceMenu()
        try openStudyLibrary(app)
        try addTextCard(app, word: "ねこ", translation: "кошка")
        try addTextCard(app, word: "犬", translation: "собака")
        app.buttons["study-flashcards"].tap()
        let mode = app.buttons["study-mode-kana"]
        XCTAssertTrue(mode.waitForExistence(timeout: 8))
        mode.tap()
        XCTAssertTrue(mode.wait(for: \.isSelected, toEqual: true, timeout: 4))
        XCTAssertTrue(app.staticTexts["study-selected-count"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["study-selected-count"].label.hasSuffix(": 1"))
        startSelectedPractice(app)

        let prompt = app.descendants(matching: .any)["study-prompt"].firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 8))
        XCTAssertEqual(prompt.label, "кошка")
        let input = app.textFields["study-kana-response"]
        let check = app.buttons["study-check-answer"]
        XCTAssertTrue(input.isHittable)
        XCTAssertFalse(check.isEnabled)
        input.tap()
        input.typeText("a")
        XCTAssertFalse(check.isEnabled)
        input.typeText(XCUIKeyboardKey.delete.rawValue + "ネコ")
        XCTAssertTrue(check.isEnabled)
        check.tap()
        XCTAssertEqual(app.staticTexts["study-kana-answer"].label, "ねこ")
        XCTAssertFalse(app.descendants(matching: .any)["study-answer-incorrect"].exists)
        app.buttons["quiz-next"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["study-complete"].waitForExistence(timeout: 8))
    }

    func testGuidedPracticeCombinesTranslationKanaTilesAndTyping() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchAtWorkspaceMenu()
        try openStudyLibrary(app)
        let translations = ["ねこ": "кошка", "いぬ": "собака", "とり": "птица"]
        for (word, translation) in translations { try addTextCard(app, word: word, translation: translation) }
        app.buttons["study-flashcards"].tap()
        let mode = app.buttons["study-mode-guided"]
        XCTAssertTrue(mode.waitForExistence(timeout: 8))
        mode.tap()
        XCTAssertTrue(mode.wait(for: \.isSelected, toEqual: true, timeout: 4))
        startSelectedPractice(app)

        let prompt = app.descendants(matching: .any)["study-prompt"].firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 8))
        let translation = try XCTUnwrap(translations[prompt.label])
        let choices = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "quiz-choice-"))
        let check = app.buttons["study-check-answer"]
        let next = app.buttons["quiz-next"]
        try XCTUnwrap(choices.allElementsBoundByIndex.first { $0.label == translation }).tap()
        XCTAssertFalse(next.exists)
        check.tap()
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        next.tap()

        let tiles = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "study-kana-tile-"))
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 8))
        let word = try XCTUnwrap(translations.first { $0.value == prompt.label }?.key)
        XCTAssertFalse(check.isEnabled)
        for letter in word {
            try XCTUnwrap(tiles.allElementsBoundByIndex.first { $0.label == String(letter) && $0.isEnabled }).tap()
        }
        XCTAssertTrue(check.isEnabled)
        check.tap()
        XCTAssertFalse(app.descendants(matching: .any)["study-answer-incorrect"].exists)
        XCTAssertEqual(app.staticTexts["study-kana-answer"].label, word)
        next.tap()

        let input = app.textFields["study-kana-response"]
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        let lastWord = try XCTUnwrap(translations.first { $0.value == prompt.label }?.key)
        app.buttons["study-skip-answer"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["study-answer-incorrect"].exists)
        next.tap()
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["study-round"].label.contains("2"))
        input.tap()
        input.typeText(lastWord)
        check.tap()
        XCTAssertFalse(app.descendants(matching: .any)["study-answer-incorrect"].exists)
        next.tap()
        XCTAssertTrue(app.descendants(matching: .any)["study-complete"].waitForExistence(timeout: 8))
    }

    func testWordSearchFiltersCardsAndClearsResults() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchAtWorkspaceMenu()
        try openStudyLibrary(app)
        try addTextCard(app, word: "猫", translation: "кошка")
        try addTextCard(app, word: "犬", translation: "собака")
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "flashcard-row-"))
        search.tap()
        search.typeText("КОШКА")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(rows.firstMatch.label.contains("猫"))
        search.buttons.firstMatch.tap()
        search.tap()
        search.typeText("犬")
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(rows.firstMatch.label.contains("собака"))
        search.buttons.firstMatch.tap()
        search.tap()
        search.typeText("неттакогослова")
        XCTAssertTrue(app.descendants(matching: .any)["flashcards-search-empty"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(rows.count, 0)
        search.buttons.firstMatch.tap()
        XCTAssertEqual(rows.count, 2)
    }

    func testExtraPracticeKeepsResponseAboveKeyboard() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-testing-dark"]
        app.launchAtWorkspaceMenu()
        try openStudyLibrary(app)
        try addTextCard(app, word: "猫", translation: "кошка")
        app.buttons["study-flashcards"].tap()
        startSelectedPractice(app)
        app.buttons["reveal-flashcard"].tap()
        app.buttons["rate-flashcard-Помню"].tap()
        let more = app.buttons["study-continue"]
        XCTAssertTrue(more.waitForExistence(timeout: 8))
        more.tap()
        let response = app.textFields["study-response"].exists
            ? app.textFields["study-response"] : app.textViews["study-response"]
        XCTAssertTrue(response.waitForExistence(timeout: 8))
        app.buttons["answer-by-hand"].tap()
        XCTAssertFalse(app.buttons["answer-stroke-guide"].exists)
        drawStroke(in: app, field: "study-ink-response")
        let clear = app.buttons["study-ink-response-clear"]
        XCTAssertTrue(clear.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        app.buttons["answer-keyboard"].tap()
        app.buttons["answer-by-hand"].tap()
        XCTAssertTrue(clear.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        app.buttons["answer-keyboard"].tap()
        response.tap()
        response.typeText("猫")
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        let check = app.buttons["reveal-flashcard"]
        let visible = NSPredicate { _, _ in
            response.isHittable && check.isHittable && response.frame.height > 0 &&
                response.frame.maxY <= check.frame.minY && check.frame.maxY <= keyboard.frame.minY + 1
        }
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: visible, evaluatedWith: app)], timeout: 5), .completed)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Extra practice keyboard on compact iPhone"; screenshot.lifetime = .keepAlways; add(screenshot)
        check.tap()
        XCTAssertTrue(app.buttons["answer-stroke-guide"].waitForExistence(timeout: 5))
        app.buttons["rate-flashcard-Помню"].tap()
        XCTAssertTrue(more.waitForExistence(timeout: 8))
        more.tap()
        XCTAssertTrue(app.buttons["reveal-flashcard"].waitForExistence(timeout: 8))
        app.buttons["close-study"].tap()
        let start = app.buttons["study-flashcards"]
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        XCTAssertTrue(start.isEnabled)
        start.tap()
        startSelectedPractice(app)
        XCTAssertTrue(app.buttons["reveal-flashcard"].waitForExistence(timeout: 8))
    }

    func testSelectedRangeBrowsesBothWaysThenChecksKanaWithoutHints() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchEnvironment["YOHHAKU_TEST_VAULT"] = UUID().uuidString
        app.launchAtWorkspaceMenu()
        try openStudyLibrary(app)
        for (word, translation) in [("ねこ", "кошка"), ("いぬ", "собака"), ("とり", "птица")] {
            try addTextCard(app, word: word, translation: translation)
        }
        app.buttons["study-flashcards"].tap()
        XCTAssertTrue(app.buttons["study-start-selection"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["study-selected-count"].label.hasSuffix(": 3"))
        app.buttons["study-choose-words"].tap()
        let entire = app.switches["study-range"]
        entire.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        let first = app.textFields["study-range-first"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        first.tap()
        first.press(forDuration: 1.2)
        let selectAll = app.menuItems.matching(NSPredicate(format: "label IN %@", ["Select All", "Выбрать всё"])).firstMatch
        if selectAll.waitForExistence(timeout: 2) { selectAll.tap() }
        first.typeText("2")
        XCTAssertEqual(first.value as? String, "2")
        app.buttons["study-apply-words"].tap()
        XCTAssertTrue(app.staticTexts["study-selected-count"].label.hasSuffix(": 2"))
        app.buttons["study-start-selection"].tap()
        let progress = app.staticTexts["study-browse-progress"]
        XCTAssertTrue(progress.waitForExistence(timeout: 8))
        XCTAssertTrue(["Карточка 1 из 2", "Card 1 of 2"].contains(progress.label))
        let word = app.descendants(matching: .any)["study-browse-word"].firstMatch
        XCTAssertEqual(word.label, "いぬ")
        XCTAssertFalse(app.buttons["study-browse-back"].isEnabled)
        app.buttons["study-browse-next"].tap()
        XCTAssertEqual(word.label, "とり")
        XCTAssertFalse(app.buttons["study-browse-next"].isEnabled)
        app.buttons["study-browse-back"].tap()
        XCTAssertEqual(word.label, "いぬ")
        let browsing = XCTAttachment(screenshot: app.screenshot())
        browsing.name = "Selected words - browsing"; browsing.lifetime = .keepAlways; add(browsing)
        app.buttons["study-browse-practice"].tap()
        let prompt = app.descendants(matching: .any)["study-prompt"].firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 8))
        var checkedWords: [String] = []
        for _ in 0..<2 {
            XCTAssertTrue(app.buttons["reveal-flashcard"].waitForExistence(timeout: 8))
            checkedWords.append(prompt.label)
            // The library stays mounted behind the full-screen cover; its text must not be visible.
            XCTAssertFalse(app.staticTexts["собака"].firstMatch.isHittable)
            XCTAssertFalse(app.staticTexts["птица"].firstMatch.isHittable)
            app.buttons["reveal-flashcard"].tap()
            app.buttons["rate-flashcard-Помню"].tap()
        }
        XCTAssertEqual(Set(checkedWords), ["いぬ", "とり"])
        XCTAssertTrue(app.descendants(matching: .any)["study-complete"].waitForExistence(timeout: 8))
        app.buttons["study-continue"].tap()
        XCTAssertTrue(prompt.waitForExistence(timeout: 8))
        XCTAssertEqual(prompt.label, checkedWords.last) // The same two words are checked in a different order.
        app.buttons["close-study"].tap()
        app.buttons["study-flashcards"].tap()
        XCTAssertTrue(app.staticTexts["study-selected-count"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["study-selected-count"].label.hasSuffix(": 1"))
    }

    private func startSelectedPractice(_ app: XCUIApplication) {
        let start = app.buttons["study-start-selection"]
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        if app.buttons["study-mode-cards"].isSelected {
            app.buttons["study-options"].tap()
            app.buttons["study-workflow"].tap()
            app.buttons.matching(NSPredicate(format: "label IN %@", ["Сразу проверка", "Test Immediately"])).firstMatch.tap()
            app.buttons["study-prompt-style"].tap()
            app.buttons.matching(NSPredicate(format: "label IN %@", ["Разные задания", "Mixed Exercises"])).firstMatch.tap()
        }
        start.tap()
    }

    private func openStudyLibrary(_ app: XCUIApplication) throws {
        let library = app.buttons["open-flashcards"]
        XCTAssertTrue(library.waitForExistence(timeout: 15)); library.tap()
        XCTAssertTrue(app.buttons["add-flashcard"].waitForExistence(timeout: 8))
    }

    private func waitForQuizChoices(_ choices: XCUIElementQuery) {
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: choices.firstMatch)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 8), .completed)
    }

    private func addTextCard(_ app: XCUIApplication, word: String, translation: String) throws {
        app.buttons["add-flashcard"].tap()
        let inputMode = app.segmentedControls["flashcard-input-mode"]
        XCTAssertTrue(inputMode.waitForExistence(timeout: 8))
        inputMode.buttons.element(boundBy: 1).tap()
        let japanese = app.textFields["flashcard-japanese"]
        XCTAssertTrue(japanese.waitForExistence(timeout: 8)); japanese.tap(); japanese.typeText(word)
        let meaning = app.textFields["flashcard-translation"]
        XCTAssertTrue(meaning.waitForExistence(timeout: 8)); meaning.tap(); meaning.typeText(translation)
        app.buttons["save-flashcard"].tap()
        XCTAssertTrue(app.buttons["add-flashcard"].waitForExistence(timeout: 8))
    }

    private func swipeStudyCard(_ app: XCUIApplication, dx: CGFloat, dy: CGFloat) {
        let face = app.descendants(matching: .any).matching(identifier: "study-prompt").firstMatch
        XCTAssertTrue(face.waitForExistence(timeout: 8))
        let start = face.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(
            dx: (face.frame.midX / app.frame.width) + dx,
            dy: face.frame.midY / app.frame.height + dy))
        start.press(forDuration: 0.05, thenDragTo: end)
    }

    func testStrokeGuideAndFreePracticeFromDictionary() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--learning-fixture", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launch()
        XCTAssertTrue(app.buttons["today-library"].waitForExistence(timeout: 20))
        app.buttons["today-library"].tap()
        let open = app.buttons.matching(identifier: "open-stroke-guide").firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        try captureToday(app, name: "stroke-list")
        open.tap()
        let counter = app.staticTexts["stroke-number"]
        XCTAssertTrue(counter.waitForExistence(timeout: 6))
        let next = app.buttons["stroke-next"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        next.tap()
        XCTAssertTrue(app.buttons["stroke-previous"].isEnabled)
        try captureToday(app, name: "stroke-watch")
        let current = try XCTUnwrap(Int(counter.label.split(separator: " ")[1]))
        app.buttons["stroke-previous"].tap()
        XCTAssertTrue(counter.label.contains("Штрих \(current - 1) из"))
        app.buttons["stroke-speed"].tap()
        app.buttons["stroke-replay"].tap()
        let modes = app.segmentedControls["stroke-mode"]
        modes.buttons.element(boundBy: 1).tap()
        let board = app.descendants(matching: .any)["kana-tracing-board"].firstMatch
        XCTAssertTrue(board.waitForExistence(timeout: 5))
        XCTAssertEqual(board.frame.width, board.frame.height, accuracy: 2)
        try captureToday(app, name: "stroke-trace")
        modes.buttons.element(boundBy: 2).tap()
        XCTAssertTrue(board.label.contains("Напишите"))
        app.buttons["close-stroke-guide"].tap()
        XCTAssertTrue(open.waitForExistence(timeout: 5))
    }

    func testInkZoomUndoRedoAndClear() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launchAtWorkspaceMenu()
        XCTAssertTrue(app.buttons["open-flashcards"].waitForExistence(timeout: 15))
        app.buttons["open-flashcards"].tap()
        XCTAssertTrue(app.buttons["add-flashcard"].waitForExistence(timeout: 8))
        app.buttons["add-flashcard"].tap()
        let field = "flashcard-ink-japanese"
        let undo = app.buttons[field + "-undo"]
        let clear = app.buttons[field + "-clear"]
        XCTAssertTrue(undo.waitForExistence(timeout: 6))
        XCTAssertFalse(undo.isEnabled)
        drawStroke(in: app, field: field)
        XCTAssertTrue(undo.wait(for: \.isEnabled, toEqual: true, timeout: 4))
        undo.tap()
        XCTAssertFalse(clear.isEnabled)
        app.buttons[field + "-redo"].tap()
        XCTAssertTrue(clear.isEnabled)
        clear.tap()
        XCTAssertFalse(clear.isEnabled)
        undo.tap()
        XCTAssertTrue(clear.isEnabled)
        XCTAssertFalse(app.buttons["flashcard-ink-reading-undo"].isEnabled)
        let canvas = app.descendants(matching: .any)[field].firstMatch
        let height = canvas.frame.height
        app.buttons[field + "-zoom"].tap()
        XCTAssertGreaterThan(canvas.frame.height, 1.9 * height)
        try captureToday(app, name: "ink-zoom")
    }

    func testHandwrittenVocabularyCardCanBeEditedAndStudied() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchAtWorkspaceMenu()
        let library = app.buttons["open-flashcards"]
        XCTAssertTrue(library.waitForExistence(timeout: 15)); library.tap()
        let addCard = app.buttons["add-flashcard"]
        XCTAssertTrue(addCard.waitForExistence(timeout: 8)); addCard.tap()
        let save = app.buttons["save-flashcard"]
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        XCTAssertFalse(save.isEnabled)

        drawStroke(in: app, field: "flashcard-ink-japanese")
        XCTAssertFalse(save.isEnabled)
        drawStroke(in: app, field: "flashcard-ink-reading")
        drawStroke(in: app, field: "flashcard-ink-translation")
        XCTAssertTrue(save.isEnabled)
        let creation = XCTAttachment(screenshot: app.screenshot())
        creation.name = "Handwritten vocabulary card"; creation.lifetime = .keepAlways; self.add(creation)
        save.tap()

        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "flashcard-row-")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8)); row.tap()
        let clearWord = app.buttons["flashcard-ink-japanese-clear"]
        XCTAssertTrue(clearWord.waitForExistence(timeout: 8))
        XCTAssertTrue(clearWord.isEnabled)
        clearWord.tap()
        XCTAssertFalse(save.isEnabled)
        drawStroke(in: app, field: "flashcard-ink-japanese")
        XCTAssertTrue(save.isEnabled)
        save.tap()

        let study = app.buttons["study-flashcards"]
        XCTAssertTrue(study.waitForExistence(timeout: 8)); study.tap()
        startSelectedPractice(app)
        XCTAssertTrue(app.descendants(matching: .any)["study-prompt"].waitForExistence(timeout: 8))
        let reveal = app.buttons["reveal-flashcard"]
        XCTAssertTrue(reveal.waitForExistence(timeout: 8)); reveal.tap()
        let remember = app.buttons["rate-flashcard-Помню"]
        XCTAssertTrue(remember.waitForExistence(timeout: 8))
        let practice = XCTAttachment(screenshot: app.screenshot())
        practice.name = "Handwritten card in practice"; practice.lifetime = .keepAlways; self.add(practice)
        remember.tap()
        XCTAssertFalse(reveal.exists)
    }

    func testNativePencilPaletteFollowsFieldsAndHidesForKeyboard() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchAtWorkspaceMenu()
        let library = app.buttons["open-flashcards"]
        XCTAssertTrue(library.waitForExistence(timeout: 15)); library.tap()
        let add = app.buttons["add-flashcard"]
        XCTAssertTrue(add.waitForExistence(timeout: 8)); add.tap()
        XCTAssertTrue(app.descendants(matching: .any)["flashcard-paper-pattern"].waitForExistence(timeout: 8))
        let wordTools = app.buttons["flashcard-ink-japanese-tools"]
        XCTAssertTrue(wordTools.waitForExistence(timeout: 8)); wordTools.tap()
        let pencil = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "Pencil")).firstMatch
        XCTAssertTrue(pencil.waitForExistence(timeout: 8), app.debugDescription)
        pencil.tap()
        // Tapping an already selected native tool opens its settings popover.
        // Dismiss that popover outside the drawing fields before drawing.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.32)).tap()
        drawStroke(in: app, field: "flashcard-ink-japanese")
        XCTAssertTrue(app.buttons["flashcard-ink-japanese-clear"].isEnabled)

        let readingTools = app.buttons["flashcard-ink-reading-tools"]
        XCTAssertTrue(readingTools.exists); readingTools.tap()
        XCTAssertTrue(pencil.waitForExistence(timeout: 5))
        drawStroke(in: app, field: "flashcard-ink-reading")
        XCTAssertTrue(app.buttons["flashcard-ink-reading-clear"].isEnabled)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Native PencilKit palette and Japanese grid"
        attachment.lifetime = .keepAlways
        self.add(attachment)

        app.buttons["flashcard-ink-reading-tools"].tap()
        XCTAssertFalse(pencil.waitForExistence(timeout: 2))
        // Return to the first field after scrolling the second above the palette.
        let mode = app.segmentedControls["flashcard-input-mode"]
        if !mode.isHittable {
            let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.27))
            edge.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.86)))
        }
        // Open again, then change input mode: the native palette must disappear.
        app.buttons["flashcard-ink-japanese-tools"].tap()
        XCTAssertTrue(pencil.waitForExistence(timeout: 5))
        mode.buttons.element(boundBy: 1).tap()
        XCTAssertTrue(app.textFields["flashcard-japanese"].waitForExistence(timeout: 5))
        XCTAssertFalse(pencil.exists)
    }

    private func drawStroke(in app: XCUIApplication, field identifier: String) {
        let field = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        // A partially visible canvas can still be hittable while the stroke ends
        // outside the form. Scroll at the margin, away from ink and the palette.
        let paletteVisible = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "Pencil")).firstMatch.exists
        let visibleBottom = app.frame.maxY - (paletteVisible ? 160 : 60)
        for _ in 0..<4 {
            if field.frame.minY >= app.frame.minY + 160 && field.frame.maxY <= visibleBottom { break }
            let scrollUp = field.frame.maxY > visibleBottom
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: scrollUp ? 0.78 : 0.4))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: scrollUp ? 0.4 : 0.78))
            start.press(forDuration: 0.1, thenDragTo: end)
        }
        let start = field.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3))
        let end = field.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.7))
        start.press(forDuration: 0.1, thenDragTo: end)
    }

    func testHuggingFaceCatalogAndDeviceProfileControls() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launchAtWorkspaceMenu()
        app.buttons["choose-vault-menu"].tap()
        let settings = app.buttons["open-model-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15)); settings.tap()
        let hub = app.buttons["open-huggingface-catalog"]
        if !hub.exists {
            let picker = app.buttons["model-provider-picker"]
            XCTAssertTrue(picker.waitForExistence(timeout: 5)); picker.tap()
            let mlx = app.buttons["На устройстве · MLX"]
            XCTAssertTrue(mlx.waitForExistence(timeout: 5)); mlx.tap()
        }
        XCTAssertTrue(hub.waitForExistence(timeout: 8))
        if !hub.isHittable { app.swipeUp() }
        hub.tap()
        let all = app.buttons["model-browser-mode-all"]
        XCTAssertTrue(all.waitForExistence(timeout: 8)); all.tap()
        XCTAssertTrue(app.switches["model-browser-mlx-only"].waitForExistence(timeout: 5))
        let access = app.buttons["open-huggingface-access"]
        XCTAssertTrue(access.exists); access.tap()
        XCTAssertTrue(app.secureTextFields["huggingface-token"].waitForExistence(timeout: 5))
        app.buttons["cancel-huggingface-access"].tap()
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Hugging Face catalog"; screenshot.lifetime = .keepAlways; add(screenshot)
    }
    func testSelectionToAgentAndMarkdownModes() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchAtWorkspaceMenu()
        try openTestNotebook(app)
        let selection = app.buttons["select-region"]
        XCTAssertTrue(selection.waitForExistence(timeout: 15))
        selection.tap()
        let canvas = app.scrollViews["pencil-canvas"]
        XCTAssertTrue(canvas.exists)
        let start = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.05))
        let end = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.25))
        start.press(forDuration: 0.15, thenDragTo: end)
        XCTAssertTrue(app.staticTexts["agent-source-context"].waitForExistence(timeout: 8))
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "Selection to agent"; attachment.lifetime = .keepAlways; add(attachment)
        app.buttons["close-agent"].tap()
        app.buttons.matching(identifier: "Начало").firstMatch.tap()
        let editor = app.textViews["markdown-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        let original = editor.value as? String
        XCTAssertTrue(original?.contains("少しずつ") == true)
        app.buttons["toggle-markdown-source-mode"].tap()
        XCTAssertEqual(editor.value as? String, original)
        app.buttons["toggle-markdown-source-mode"].tap()
        XCTAssertEqual(editor.value as? String, original)
        let markdown = XCTAttachment(screenshot: app.screenshot()); markdown.name = "Markdown live preview"; markdown.lifetime = .keepAlways; add(markdown)
    }
    func testMarkdownLinkCompletionFiltersAndInsertsLink() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchAtWorkspaceMenu()
        let note = app.buttons.matching(identifier: "Начало").firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 15)); note.tap()
        let editor = app.textViews["markdown-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8)); editor.tap()
        editor.typeText("[[прак")
        XCTAssertTrue((editor.value as? String)?.contains("[[прак]]") == true, "Editor value after paired input: \(String(describing: editor.value))")
        let suggestion = app.buttons["markdown-link-completion-日本語/Практика.studycanvas"]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5), app.debugDescription); suggestion.tap()
        let value = editor.value as? String
        XCTAssertTrue(value?.contains("[Практика](%D0%9F%D1%80%D0%B0%D0%BA%D1%82%D0%B8%D0%BA%D0%B0.studycanvas)") == true)
    }
    func testMarkdownEditSurvivesLeavingAndReturningToPage() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchAtWorkspaceMenu()
        let note = app.buttons.matching(identifier: "Начало").firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 15)); note.tap()
        var editor = app.textViews["markdown-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        let initial = try XCTUnwrap(editor.value as? String)
        XCTAssertTrue(initial.contains("[Открыть тетрадь](Практика.studycanvas)"))

        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).tap()
        editor.typeText(" сохранено-после-возврата")
        XCTAssertTrue((editor.value as? String)?.contains("сохранено-после-возврата") == true)
        app.buttons.matching(identifier: "Практика").firstMatch.tap()
        XCTAssertTrue(app.scrollViews["pencil-canvas"].waitForExistence(timeout: 8))
        note.tap()

        editor = app.textViews["markdown-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        let restored = try XCTUnwrap(editor.value as? String)
        XCTAssertTrue(restored.contains("сохранено-после-возврата"))
        XCTAssertTrue(restored.contains("[Открыть тетрадь](Практика.studycanvas)"))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Markdown after returning to page"; screenshot.lifetime = .keepAlways; add(screenshot)
    }
    func testMarkdownSlashCommandPopupInsertsCheckbox() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchAtWorkspaceMenu()
        let note = app.buttons.matching(identifier: "Начало").firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 15)); note.tap()
        let editor = app.textViews["markdown-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).tap()
        editor.typeText("\n/")

        let checkbox = app.buttons["markdown-slash-command-checkbox"]
        XCTAssertTrue(checkbox.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["markdown-slash-command-link"].exists)
        XCTAssertTrue(app.buttons["markdown-slash-command-table"].exists)
        checkbox.tap()
        XCTAssertTrue((editor.value as? String)?.contains("- [ ] ") == true)
    }
}
