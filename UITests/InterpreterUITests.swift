import XCTest

final class InterpreterUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testColdStartAndEmptyHistory() {
        let app = XCUIApplication()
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
        let app = XCUIApplication()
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
        let app = XCUIApplication()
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
    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
