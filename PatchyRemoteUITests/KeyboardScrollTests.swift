import XCTest

/// New Site with the keyboard up: the form must scroll far enough to read its last footer.
final class KeyboardScrollTests: XCTestCase {
    func testAddSiteScrollsAboveTheKeyboard() {
        let app = XCUIApplication()
        app.launchArguments += ["-PatchyRemoteDemo", "YES", "-PatchyRemoteDemoScreen", "add"]
        app.launch()
        let name = app.textFields["mysite"]
        XCTAssertTrue(name.waitForExistence(timeout: 20))
        name.tap()
        name.typeText("test")
        let cms = app.switches["Install Total CMS 3"]
        if cms.exists, (cms.value as? String) == "0" { cms.switches.firstMatch.tap() }
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        let footer = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Your Mac installs Total CMS 3'")).firstMatch
        XCTAssertTrue(footer.waitForExistence(timeout: 5))
        let shot = { (n: String) in
            let a = XCTAttachment(screenshot: app.screenshot()); a.name = n; a.lifetime = .keepAlways; self.add(a)
        }
        shot("before")
        app.collectionViews.firstMatch.swipeUp()
        sleep(2)
        shot("after")
        let kb = app.keyboards.firstMatch
        print("KBTEST keyboard:", kb.exists ? kb.frame : .zero, "footer:", footer.frame)
        XCTAssertTrue(!kb.exists || footer.frame.maxY <= kb.frame.minY + 1, "footer stays under the keyboard")
    }
}
