import XCTest

final class InterpreterUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testColdStartAndEmptyHistory() {
        let app = application(in: "zh-Hans")
        app.launch()

        XCTAssertTrue(app.staticTexts["phone-title"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.buttons["history"].isHittable)
        XCTAssertTrue(app.buttons["settings"].isHittable)
        XCTAssertTrue(app.buttons["watch-playback"].isHittable)
        screenshot("iphone-standby")

        app.buttons["history"].tap()
        XCTAssertTrue(app.navigationBars["历史记录"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["还没有同传记录"].waitForExistence(timeout: 6))
        screenshot("iphone-empty-history")
    }

    @MainActor
    func testPlaybackPreferenceAndAdvancedSettings() {
        let app = application(in: "zh-Hans")
        app.launch()

        let headerPlayback = app.buttons["watch-playback"]
        XCTAssertTrue(headerPlayback.waitForExistence(timeout: 10))
        let originalValue = headerPlayback.value as? String
        XCTAssertNotNil(originalValue)
        headerPlayback.tap()
        let changedValue = headerPlayback.value as? String
        XCTAssertNotEqual(changedValue, originalValue)

        app.buttons["settings"].tap()
        let switchRow = app.switches["settings-playback"]
        XCTAssertTrue(switchRow.waitForExistence(timeout: 6))
        XCTAssertEqual(switchRow.value as? String, changedValue == "已开启" ? "1" : "0")
        screenshot("iphone-settings")
        switchRow.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(switchRow.value as? String, originalValue == "已开启" ? "1" : "0")

        let advanced = app.buttons["advanced-settings"]
        if !advanced.isHittable { app.swipeUp() }
        XCTAssertTrue(advanced.waitForExistence(timeout: 6), "The advanced settings row is reachable")
        advanced.tap()
        XCTAssertTrue(app.navigationBars["高级设置"].waitForExistence(timeout: 6), "The advanced settings page opens")
        screenshot("iphone-advanced-settings")
        XCTAssertTrue(app.buttons["speech-option-whisper"].isHittable, "WhisperKit is a selectable speech option")
        XCTAssertTrue(app.buttons["translation-option-google"].isHittable, "Google is a selectable translation option")
    }

    @MainActor
    func testPrimaryActionsAtLargeTextSize() {
        let app = application(in: "zh-Hans")
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()

        XCTAssertTrue(app.staticTexts["phone-title"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["watch-playback"].isHittable)
        XCTAssertTrue(app.buttons["history"].isHittable)
        XCTAssertTrue(app.buttons["settings"].isHittable)
        screenshot("iphone-accessibility-text")
        app.buttons["settings"].tap()
        XCTAssertTrue(app.switches["settings-playback"].waitForExistence(timeout: 6))
    }

    @MainActor
    func testInterfaceUsesPreferredLanguage() {
        let locales = [
            (language: "en", title: "Interpreter", settings: "Settings", history: "History", playback: "Watch playback"),
            (language: "vi", title: "Phiên dịch", settings: "Cài đặt", history: "Lịch sử", playback: "Đọc bản dịch trên đồng hồ"),
            (language: "ko", title: "통역", settings: "설정", history: "기록", playback: "Apple Watch 음성 재생"),
            (language: "ru", title: "Переводчик", settings: "Настройки", history: "История", playback: "Озвучивание на часах"),
        ]

        for locale in locales {
            let app = application(in: locale.language)
            app.launch()
            let heading = app.staticTexts["phone-title"]
            XCTAssertTrue(heading.waitForExistence(timeout: 12), locale.language)
            XCTAssertEqual(heading.label, locale.title)
            XCTAssertEqual(app.buttons["history"].label, locale.history)
            XCTAssertEqual(app.buttons["watch-playback"].label, locale.playback)
            app.buttons["settings"].tap()
            XCTAssertTrue(app.navigationBars[locale.settings].waitForExistence(timeout: 6), locale.language)
            screenshot("iphone-language-\(locale.language)")
            app.terminate()
        }
    }

    @MainActor
    func testConversationLanguageSelection() {
        let app = application(in: "zh-Hans")
        app.launch()
        let menu = app.buttons["conversation-language"]
        XCTAssertTrue(menu.waitForExistence(timeout: 12))
        for (code, pair) in [("en", "英语 ↔ 越南语"), ("ko", "韩语 ↔ 越南语"),
                             ("ru", "俄语 ↔ 越南语"), ("zh", "中文 ↔ 越南语")] {
            expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: menu)
            waitForExpectations(timeout: 12)
            menu.tap()
            let option = app.buttons["conversation-language-\(code)"]
            XCTAssertTrue(option.waitForExistence(timeout: 5))
            option.tap()
            XCTAssertEqual(menu.value as? String, pair)
        }
    }

    @MainActor
    func testInterfaceLanguageOverrideAndSystemDefault() {
        let app = application(in: "zh-Hans")
        app.launch()
        app.buttons["settings"].tap()
        let picker = app.buttons["interface-language"]
        XCTAssertTrue(picker.waitForExistence(timeout: 6))
        picker.tap()
        XCTAssertTrue(app.staticTexts["English"].waitForExistence(timeout: 6))
        app.staticTexts["English"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 6))
        picker.tap()
        XCTAssertTrue(app.staticTexts["System Default"].waitForExistence(timeout: 6))
        app.staticTexts["System Default"].tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 6))
    }

    @MainActor
    private func application(in language: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(\(language))"]
        return app
    }

    @MainActor
    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
