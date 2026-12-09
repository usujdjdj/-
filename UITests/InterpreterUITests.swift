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
            (language: "en", title: "Interpreter", settings: "Settings", history: "History", playback: "Watch playback", layout: "Caption layout", preview: "Live preview"),
            (language: "vi", title: "Phiên dịch", settings: "Cài đặt", history: "Lịch sử", playback: "Đọc bản dịch trên đồng hồ", layout: "Bố cục phụ đề", preview: "Xem trước trực tiếp"),
            (language: "ko", title: "Interpreter", settings: "Settings", history: "History", playback: "Watch playback", layout: "Caption layout", preview: "Live preview"),
            (language: "ru", title: "Interpreter", settings: "Settings", history: "History", playback: "Watch playback", layout: "Caption layout", preview: "Live preview"),
        ]

        for locale in locales {
            let app = application(in: locale.language)
            app.launch()
            let heading = app.staticTexts["phone-title"]
            XCTAssertTrue(heading.waitForExistence(timeout: 12), locale.language)
            XCTAssertEqual(heading.label, locale.title)
            let languageScope = locale.language == "vi" ? "Hiện chỉ hỗ trợ tiếng Trung ↔ tiếng Việt" : "Supports Chinese ↔ Vietnamese only"
            XCTAssertTrue(app.staticTexts[languageScope].exists)
            XCTAssertEqual(app.buttons["history"].label, locale.history)
            XCTAssertEqual(app.buttons["watch-playback"].label, locale.playback)
            app.buttons["history"].tap()
            XCTAssertTrue(app.navigationBars[locale.history].waitForExistence(timeout: 6), locale.language)
            app.navigationBars[locale.history].buttons.firstMatch.tap()
            app.buttons["settings"].tap()
            XCTAssertTrue(app.navigationBars[locale.settings].waitForExistence(timeout: 6), locale.language)
            app.buttons["typography-settings"].tap()
            XCTAssertTrue(app.navigationBars[locale.layout].waitForExistence(timeout: 6), locale.language)
            XCTAssertTrue(app.staticTexts[locale.preview].waitForExistence(timeout: 6), locale.language)
            screenshot("iphone-language-\(locale.language)")
            app.terminate()
        }
    }

    @MainActor
    func testTypographyPresetsAndSavedTemplate() {
        let app = application(in: "zh-Hans")
        app.launch()
        openTypography(in: app)
        XCTAssertTrue(app.staticTexts["实时预览"].waitForExistence(timeout: 6))
        XCTAssertEqual(app.sliders.count, 0)
        let commute = app.buttons["typography-preset-commute"]
        let night = app.buttons["typography-preset-night"]
        XCTAssertTrue(commute.waitForExistence(timeout: 6))
        commute.tap()
        XCTAssertTrue(commute.isSelected)
        screenshot("iphone-aqua-commute-preview")
        night.tap()
        XCTAssertTrue(night.isSelected)
        screenshot("iphone-aqua-night-preview")

        let name = "Layout " + String(UUID().uuidString.prefix(6))
        let save = app.buttons["typography-save"]
        if !save.isHittable { app.swipeUp() }
        XCTAssertTrue(save.isHittable)
        save.tap()
        let field = app.textFields["typography-template-name"]
        if !field.isHittable { app.swipeUp() }
        XCTAssertTrue(field.isHittable)
        field.tap()
        field.typeText(name + "\n")
        XCTAssertTrue(app.staticTexts["模板已保存"].waitForExistence(timeout: 6))
        app.terminate()
        app.launch()
        openTypography(in: app)
        let saved = app.buttons["typography-saved-\(name)"]
        XCTAssertTrue(saved.waitForExistence(timeout: 6))
        XCTAssertTrue(saved.isSelected)
        screenshot("iphone-aqua-saved-template")
    }

    @MainActor
    private func openTypography(in app: XCUIApplication) {
        XCTAssertTrue(app.buttons["settings"].waitForExistence(timeout: 10))
        app.buttons["settings"].tap()
        let entry = app.buttons["typography-settings"]
        XCTAssertTrue(entry.waitForExistence(timeout: 6))
        entry.tap()
        XCTAssertTrue(app.navigationBars["字幕排版"].waitForExistence(timeout: 6))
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
