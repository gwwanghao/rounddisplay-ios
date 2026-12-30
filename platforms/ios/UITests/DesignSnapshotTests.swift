import XCTest

/// Captures every primary screen in light, dark and large-text variants for
/// design review. Fully offline: it uses `--moto-ui-offline` with DEBUG-only
/// fixtures and a `.test` gateway that can never resolve.
///
/// Screenshots are attached to the result bundle; export them with
/// `xcrun xcresulttool export attachments --path <bundle> --output-path <dir>`.
final class DesignSnapshotTests: XCTestCase {
    private let gatewayArguments = ["-SquareMini.GatewayBaseURL.v1", "https://gateway.moto.test/api/"]

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testHomeLight() throws {
        let app = launch(.light, fixture: "--moto-ui-fixture")
        settle(2.5)
        snapshot(app, "01-home-light")
    }

    func testPublicHomePreview() throws {
        let app = launch(.light, fixture: nil, extra: [
            "--glimpse-public-preview", "-SquareMini.Camera.brand", "none"
        ])
        // 设置项整合后，5 行一级菜单直接摆在主屏上；运动相机页已不再从首页进入，
        // 公开预览只核对这一屏的观感。
        let square = app.buttons["square-display-settings"]
        XCTAssertTrue(square.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["navigation-settings"].exists)
        XCTAssertTrue(app.buttons["vehicle-linkage-settings"].exists)
        XCTAssertTrue(app.buttons["system-services-settings"].exists)
        XCTAssertTrue(app.buttons["demo-navigation-button"].exists)
        settle(1)
        snapshot(app, "Glimpse-Public-Home")
    }

    func testHomeDark() throws {
        let app = launch(.dark, fixture: "--moto-ui-fixture")
        settle(2.5)
        snapshot(app, "02-home-dark")
    }

    func testHomeFirstRun() throws {
        let app = launch(.light, fixture: nil, gateway: false, extra: ["--moto-reset-gateway"])
        settle(2.5)
        snapshot(app, "03-home-first-run")
    }

    func testSearch() throws {
        let app = launch(.light, fixture: "--moto-ui-fixture")
        let field = app.textFields["destination-search-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        settle(1)
        snapshot(app, "04-search-focused")
        field.typeText("奥体")
        settle(2.5)
        snapshot(app, "05-search-typed")
    }

    func testRoutePreviewLight() throws {
        let app = launch(.light, fixture: "--moto-ui-fixture-route")
        XCTAssertTrue(app.buttons["primary-navigation-action"].waitForExistence(timeout: 8))
        settle(4)
        snapshot(app, "06-route-light")
    }

    func testRoutePreviewDark() throws {
        let app = launch(.dark, fixture: "--moto-ui-fixture-route")
        XCTAssertTrue(app.buttons["primary-navigation-action"].waitForExistence(timeout: 8))
        settle(4)
        snapshot(app, "07-route-dark")
    }

    func testRideLight() throws {
        let app = launch(.light, fixture: "--moto-ui-fixture")
        let demo = app.buttons["demo-navigation-button"]
        XCTAssertTrue(demo.waitForExistence(timeout: 5))
        demo.tap()
        XCTAssertTrue(app.buttons["结束导航"].waitForExistence(timeout: 10))
        settle(6)
        snapshot(app, "08-ride-light")
    }

    func testRideDark() throws {
        let app = launch(.dark, fixture: "--moto-ui-fixture")
        let demo = app.buttons["demo-navigation-button"]
        XCTAssertTrue(demo.waitForExistence(timeout: 5))
        demo.tap()
        XCTAssertTrue(app.buttons["结束导航"].waitForExistence(timeout: 10))
        settle(9)
        snapshot(app, "09-ride-dark")
    }

    func testDeviceAndSettings() throws {
        let app = launch(.dark, fixture: "--moto-ui-fixture")
        let device = app.buttons["device-details-button"]
        XCTAssertTrue(device.waitForExistence(timeout: 5))
        device.tap()
        XCTAssertTrue(app.buttons["device-details-done"].waitForExistence(timeout: 5))
        settle(2.5)
        snapshot(app, "10-device-dark")
        app.buttons["display-page-settings"].tap()
        settle(1.2)
        snapshot(app, "11-display-pages-dark")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["device-details-done"].tap()
        settle(1)

        // 整合后主屏上那 5 行就是设置区，既没有「设置」入口也没有「完成」按钮。
        snapshot(app, "12-settings-dark")
        let services = app.buttons["system-services-settings"]
        XCTAssertTrue(services.waitForExistence(timeout: 5))
        services.tap()
        settle(1.2)
        snapshot(app, "13-gateway-dark")
    }

    func testSettingsLight() throws {
        let app = launch(.light, fixture: "--moto-ui-fixture")
        // 「地图」整合后在「导航」一级菜单里。
        let navigation = app.buttons["navigation-settings"]
        XCTAssertTrue(navigation.waitForExistence(timeout: 5))
        navigation.tap()
        settle(1.2)
        snapshot(app, "14-settings-light")
        app.buttons["map-display-settings"].tap()
        settle(1.2)
        snapshot(app, "15-maps-light")
    }

    func testHomeAccessibilityXXXL() throws {
        let app = launch(.light, fixture: "--moto-ui-fixture", extra: [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
        ])
        settle(2.5)
        snapshot(app, "16-home-axxxl")
    }

    // MARK: Helpers

    private func launch(
        _ appearance: XCUIDevice.Appearance,
        fixture: String?,
        gateway: Bool = true,
        extra: [String] = []
    ) -> XCUIApplication {
        XCUIDevice.shared.appearance = appearance
        let app = XCUIApplication()
        var arguments = ["--moto-ui-offline"]
        if let fixture { arguments.append(fixture) }
        if gateway { arguments += gatewayArguments }
        app.launchArguments = arguments + extra
        app.launch()
        XCUIDevice.shared.appearance = appearance
        return app
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func snapshot(_ app: XCUIApplication, _ name: String) {
        let screenshot = app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
