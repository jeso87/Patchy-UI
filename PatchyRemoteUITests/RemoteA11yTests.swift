import XCTest

final class RemoteA11yTests: XCTestCase {
    private func launch(_ args: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-PatchyRemoteDemo", "YES", "-PatchyRemoteDemoMacs", "1"] + args
        app.launch()
        return app
    }

    private func dump(_ app: XCUIApplication, _ name: String) {
        let text = app.debugDescription
        try? text.write(toFile: NSTemporaryDirectory() + "patchy-remote-a11y-\(name).txt", atomically: true, encoding: .utf8)
    }

    private func assertClean(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let selected = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Selected'"))
        XCTAssertEqual(selected.count, 0, "an element reads 'Selected'", file: file, line: line)
        let marks = app.images.matching(NSPredicate(format: "identifier IN {'checkmark','xmark','exclamationmark','minus'} OR label IN {'checkmark','xmark','exclamationmark','minus'}"))
        XCTAssertEqual(marks.count, 0, "a health mark symbol is exposed", file: file, line: line)
    }

    func testMacScreen() {
        let app = launch([])
        // A button on iPhone (it pushes the site), a selectable cell in the iPad sidebar.
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'northwind.test, Secure'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        XCTAssertEqual(row.label, "northwind.test, Secure · 233 days left, Shared")
        XCTAssertTrue(app.staticTexts["Running · PHP 8.4, 12 sites"].exists || app.otherElements["Running · PHP 8.4, 12 sites"].exists
                      || app.descendants(matching: .any)["Running · PHP 8.4, 12 sites"].exists, "server line label")
        dump(app, "mac")
        assertClean(app)
    }

    func testSiteScreen() {
        let app = launch(["-PatchyRemoteDemoSite", "recipes.test"])
        XCTAssertTrue(app.staticTexts["Certificate ends in 12 days"].waitForExistence(timeout: 10))
        dump(app, "site")
        assertClean(app)
    }
}
