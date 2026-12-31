import XCTest

/// Screenshots for the website and the App Store, from the demo Mac (never real sites). Run with
/// `TEST_RUNNER_PATCHY_REMOTE_SCREENSHOTS=1`, after `xcrun simctl ui <udid> appearance dark` for the
/// dark set; each shot is an attachment named after the screen.
final class ScreenshotTests: XCTestCase {
    private let timeout: TimeInterval = 20

    override func setUpWithError() throws {
        continueAfterFailure = false
        guard ProcessInfo.processInfo.environment["PATCHY_REMOTE_SCREENSHOTS"] == "1" else {
            throw XCTSkip("Set PATCHY_REMOTE_SCREENSHOTS=1 to take screenshots.")
        }
    }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-PatchyRemoteDemo", "YES", "-PatchyRemoteDemoMacs", "1",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + extra
        app.launch()
        return app
    }

    private func shot(_ app: XCUIApplication, _ name: String, screen: Bool = false) {
        sleep(1)
        // An app screenshot taken in landscape comes out garbled; the screen's is right.
        let attachment = XCTAttachment(screenshot: screen ? XCUIScreen.main.screenshot() : app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func test1MacScreen() {
        let app = launch()
        // iPad mini in portrait starts with the sidebar hidden.
        let showSidebar = app.buttons["Show Sidebar"]
        if showSidebar.waitForExistence(timeout: 5) { showSidebar.tap() }
        XCTAssertTrue(app.staticTexts["northwind.test"].firstMatch.waitForExistence(timeout: timeout))
        shot(app, "1-mac")
    }

    /// iPad only: landscape, with the sidebar and a site side by side.
    func test1bMacLandscape() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad only.") }
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = launch(["-PatchyRemoteDemoSite", "northwind.test"])
        XCTAssertTrue(app.buttons["Preview"].waitForExistence(timeout: timeout))
        shot(app, "1b-mac-landscape", screen: true)
    }

    func test2SharedSite() {
        let app = launch(["-PatchyRemoteDemoSite", "northwind.test"])
        XCTAssertTrue(app.buttons["Preview"].waitForExistence(timeout: timeout))
        shot(app, "2-site")
    }

    func test3FolderBrowser() {
        let app = launch(["-PatchyRemoteDemoScreen", "folder"])
        XCTAssertTrue(app.buttons["Use This Folder"].waitForExistence(timeout: timeout))
        shot(app, "3-folder")
    }

    func test4Preview() {
        let app = launch(["-PatchyRemoteDemoSite", "northwind.test"])
        let preview = app.buttons["Preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: timeout))
        preview.tap()
        XCTAssertTrue(app.webViews.staticTexts.containing(NSPredicate(format: "label CONTAINS 'made-up page'")).firstMatch
            .waitForExistence(timeout: timeout))
        shot(app, "4-preview")
    }

    func test5Visits() {
        let app = launch(["-PatchyRemoteDemoSite", "northwind.test"])
        let visits = app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Visits'")).firstMatch
        XCTAssertTrue(visits.waitForExistence(timeout: timeout))
        visits.tap()
        sleep(1)
        shot(app, "5-visits")
    }

    /// The purchase screen as a new user sees it, for the in-app purchase's App Review screenshot.
    func test6Unlock() {
        let app = XCUIApplication()
        app.launchArguments = ["-PatchyRemoteShowUnlock", "YES", "-PatchyRemoteIgnorePaired", "YES",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(app.buttons["Start 7-Day Free Trial"].waitForExistence(timeout: timeout))
        shot(app, "6-unlock")
    }
}
