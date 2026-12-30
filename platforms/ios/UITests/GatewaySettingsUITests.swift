import XCTest

final class GatewaySettingsUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    /// The app ships with a bundled AMap key, so the settings screen shows it
    /// and saving keeps navigation available without any gateway setup.
    func testAmapKeySettingsShowBundledKey() {
        let app = XCUIApplication()
        app.launchArguments = ["--moto-ui-offline"]
        app.launch()

        // 「高德 Key」整合后位于「系统服务」一级菜单内，主屏直接进分组再进具体页。
        let group = app.buttons["system-services-settings"]
        XCTAssertTrue(group.waitForExistence(timeout: 10))
        group.tap()

        let row = app.buttons["amap-key-settings-button"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()

        let field = app.textFields["amap-key-field"].exists
            ? app.textFields["amap-key-field"] : app.textViews["amap-key-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "7bc45e2ad23c0af990ae77050312a39a")
        keepScreenshot(app, "AMap key settings")

        app.buttons["amap-key-save-button"].tap()
    }

    private func keepScreenshot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
