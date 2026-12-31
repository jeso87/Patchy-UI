import XCTest

/// Drives the real Patchy Remote app in the Simulator.
///
/// `testDemo…` run against the app's made-up Mac (`-PatchyRemoteDemo YES`) and need nothing else.
///
/// `testLive…` talk to a Debug Patchy UI running on this Mac and skip unless told how to reach it.
/// Start the Mac side first, with Remote on, an invite written to a file and pairing approved by itself:
///
///     "build/Build/Products/Debug/Patchy UI.app/Contents/MacOS/Patchy UI" -ApplePersistenceIgnoreState YES \
///         -DebugRemoteEnabled YES -PatchyDebugRemoteInviteFile /tmp/patchy-remote-invite.txt \
///         -PatchyDebugRemoteAutoApprove YES
///
/// then run the tests with the file (or the code itself) in the runner's environment. xcodebuild hands
/// `TEST_RUNNER_<NAME>` to the runner as `<NAME>`:
///
///     TEST_RUNNER_PATCHY_REMOTE_INVITE_FILE=/tmp/patchy-remote-invite.txt \
///     xcodebuild test -project "Patchy UI.xcodeproj" -scheme "Patchy Remote" \
///         -destination 'platform=iOS Simulator,id=<udid>' -derivedDataPath build-uitest
///
/// An invite pairs once. When the app in the Simulator is already paired with the Mac, set
/// `PATCHY_REMOTE_USE_PAIRED=1` instead and the tests use that pairing.
///
/// The live tests only read, unless `PATCHY_REMOTE_LIVE_CHANGES=1` is also set: then
/// `testLiveThrowawaySite` adds `patchyui-test.test` on the real Mac in a new empty folder
/// `~/patchyui-test-<time>` made through the phone's folder browser, shares it with a trycloudflare
/// link, stops sharing, opens its Errors and Visits, restarts the server once (every site on the Mac
/// restarts) and removes the site. tearDown removes the site if a step failed before that. The empty
/// folder stays on the Mac; delete it afterwards. Each step prints a `STEP` line.
final class LiveRemoteUITests: XCTestCase {
    private let timeout: TimeInterval = 20
    private let liveTimeout: TimeInterval = 60
    private let testName = "patchyui-test"
    private var testAddress: String { testName + ".test" }

    /// Set once the live test has added its site, until it's removed; tearDown removes it otherwise.
    private var liveApp: XCUIApplication?
    private var liveSiteAdded = false

    override func setUp() {
        continueAfterFailure = false
    }

    override func tearDown() {
        if let app = liveApp, liveSiteAdded {
            print("STEP cleanup: removing \(testAddress) after a failed step")
            cleanUp(app)
        }
        liveApp = nil
        liveSiteAdded = false
        super.tearDown()
    }

    // MARK: Demo (no Mac needed)

    func testDemoMacScreenListsSitesAndOpensOne() {
        let app = launchDemo()

        XCTAssertTrue(app.buttons["Add Site"].waitForExistence(timeout: timeout), "The Mac screen has Add Site")
        XCTAssertTrue(serverText(in: app).exists, "The server card says how the server is")

        let site = app.staticTexts["northwind.test"].firstMatch
        XCTAssertTrue(site.waitForExistence(timeout: timeout))
        site.tap()

        XCTAssertTrue(app.navigationBars["northwind.test"].waitForExistence(timeout: timeout), "The site screen opens")
        XCTAssertTrue(app.buttons["Copy Address"].exists)
        XCTAssertTrue(scrollTo(app.buttons["Change Folder…"], in: app), "The site screen has Change Folder…")
        XCTAssertTrue(scrollTo(app.buttons["Remove Site…"], in: app), "The site screen has Remove Site…")
    }

    func testDemoSearchFiltersSites() {
        let app = launchDemo()
        XCTAssertTrue(app.staticTexts["northwind.test"].firstMatch.waitForExistence(timeout: timeout))
        search(app, for: "harbor")
        XCTAssertTrue(app.staticTexts["harbor-yoga.test"].firstMatch.waitForExistence(timeout: timeout))
        XCTAssertTrue(wait(forGone: app.staticTexts["northwind.test"].firstMatch), "Sites that don't match are hidden")
        clearSearch(app)
        XCTAssertTrue(app.buttons["Add Site"].exists, "Closing the search brings back Add Site")
        XCTAssertTrue(app.staticTexts["northwind.test"].firstMatch.waitForExistence(timeout: timeout), "Every site shows again")
    }

    func testDemoAddAndRemoveSite() {
        let app = launchDemo()
        XCTAssertTrue(app.buttons["Add Site"].waitForExistence(timeout: timeout))
        addSite(in: app, folder: "\(testName)-\(stamp())", timeout: timeout)
        openSite(in: app, timeout: timeout)
        removeSite(in: app, timeout: timeout)
    }

    /// What App Review sees first: the welcome screen, with a sample Mac to try everything on.
    func testSampleMacFromTheWelcomeScreen() {
        let app = XCUIApplication()
        app.launchArguments = ["-PatchyRemoteIgnorePaired", "YES", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let explore = app.buttons["Explore with a Sample Mac"]
        XCTAssertTrue(explore.waitForExistence(timeout: timeout), "The welcome screen offers the sample Mac")
        XCTAssertTrue(app.buttons["Pair with Patchy UI"].exists)
        explore.tap()
        XCTAssertTrue(app.staticTexts["Sample Mac"].waitForExistence(timeout: timeout), "The sample Mac says what it is")
        let site = app.staticTexts["northwind.test"].firstMatch
        XCTAssertTrue(site.waitForExistence(timeout: timeout), "The sample Mac lists its sites")
        XCTAssertTrue(waitForEnabled(app.buttons["Add Site"], timeout: timeout), "The sample Mac is connected")
        app.buttons["Leave Sample Mac"].tap()
        XCTAssertTrue(explore.waitForExistence(timeout: timeout), "Leaving goes back to the welcome screen")
    }

    /// Without the trial or the unlock, pairing brings up the unlock sheet, and the sample Mac stays free.
    func testPairingNeedsTheTrialOrTheUnlock() {
        let app = XCUIApplication()
        app.launchArguments = ["-PatchyRemoteIgnorePaired", "YES", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let pair = app.buttons["Pair with Patchy UI"]
        XCTAssertTrue(pair.waitForExistence(timeout: timeout))
        pair.tap()
        XCTAssertTrue(app.buttons["Restore Purchases"].waitForExistence(timeout: timeout), "Pairing asks for the trial or the unlock first")
        XCTAssertTrue(app.staticTexts["Try everything free for 7 days"].exists)
        app.buttons["Not Now"].tap()
        let explore = app.buttons["Explore with a Sample Mac"]
        XCTAssertTrue(explore.waitForExistence(timeout: timeout))
        explore.tap()
        XCTAssertTrue(app.staticTexts["Sample Mac"].waitForExistence(timeout: timeout), "The sample Mac needs no purchase")
    }

    /// During the trial the Mac screen says how long is left and offers the unlock; after it, that it ended.
    func testTrialBannerOffersTheUnlock() {
        for (days, title) in [("5", "Free trial · 5 days left"), ("0", "Your free trial has ended")] {
            let app = XCUIApplication()
            app.launchArguments = ["-PatchyRemoteDemo", "YES", "-PatchyRemoteDemoMacs", "1", "-PatchyRemoteTrialDays", days,
                                   "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
            app.launch()
            XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: timeout), "The Mac screen shows \(title)")
            if days == "5" {
                let shot = XCTAttachment(screenshot: app.screenshot())
                shot.name = "trial-banner"
                shot.lifetime = .keepAlways
                add(shot)
            }
            app.buttons["Unlock Patchy Remote"].tap()
            XCTAssertTrue(app.buttons["Restore Purchases"].waitForExistence(timeout: timeout), "Unlock opens the unlock sheet")
            app.terminate()
        }
    }

    /// The PHP menu lists only versions; Refresh Certificates is in the ⋯ menu (in the PHP menu its name
    /// wrapped mid-word at the default text size).
    func testRefreshCertificatesIsInTheMoreMenu() {
        let app = XCUIApplication()
        app.launchArguments = ["-PatchyRemoteDemo", "YES", "-PatchyRemoteDemoMacs", "1",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let php = app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'PHP'")).firstMatch
        XCTAssertTrue(php.waitForExistence(timeout: timeout))
        php.tap()
        XCTAssertTrue(app.buttons["PHP 8.3"].waitForExistence(timeout: timeout), "The PHP menu lists the versions")
        XCTAssertFalse(app.buttons["Refresh Certificates…"].exists, "Refresh Certificates isn't in the PHP menu")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.92)).tap()
        app.buttons["More"].firstMatch.tap()
        let refresh = app.buttons["Refresh Certificates…"]
        XCTAssertTrue(refresh.waitForExistence(timeout: timeout), "It's in the ⋯ menu")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "more-menu"
        shot.lifetime = .keepAlways
        add(shot)
        refresh.tap()
        XCTAssertTrue(app.buttons["Refresh Certificates"].waitForExistence(timeout: timeout), "It asks first")
    }

    func testDemoPreviewOpensTheBrowser() {
        let app = launchDemo()
        let site = app.staticTexts["northwind.test"].firstMatch
        XCTAssertTrue(site.waitForExistence(timeout: timeout))
        site.tap()
        let preview = app.buttons["Preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: timeout), "The site screen has Preview")
        preview.tap()
        let page = app.webViews.staticTexts.containing(NSPredicate(format: "label CONTAINS 'made-up page'")).firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: timeout), "The browser shows the demo page")
        XCTAssertTrue(app.buttons["Reload"].exists)

        // The address bar opens a page typed into it.
        let bar = app.textFields["Address"]
        XCTAssertTrue(bar.exists, "The browser has an address bar")
        XCTAssertEqual(bar.value as? String, "northwind.test")
        bar.tap()
        bar.clearAndType("/contact\n")
        let contact = app.webViews.staticTexts["Page /contact"]
        XCTAssertTrue(contact.waitForExistence(timeout: timeout), "Typing a path opens that page")
        XCTAssertEqual(bar.value as? String, "northwind.test/contact")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "preview-address-bar"
        shot.lifetime = .keepAlways
        add(shot)
        // Not an address: the bar keeps the text and nothing loads.
        bar.tap()
        bar.clearAndType("two words\n")
        XCTAssertTrue(contact.exists, "The page stays when the address can't be opened")
        app.buttons["Done"].tap()
        XCTAssertTrue(preview.waitForExistence(timeout: timeout), "Done goes back to the site")
    }

    // MARK: Live (a Debug Patchy UI on this Mac)

    func testLivePairsAndShowsTheMac() throws {
        let app = try launchLive()
        let address = try XCTUnwrap(firstSiteAddress(in: app), "The Mac's sites show on the phone")
        app.staticTexts[address].firstMatch.tap()
        XCTAssertTrue(app.navigationBars[address].waitForExistence(timeout: liveTimeout), "The site screen opens")
        XCTAssertTrue(app.buttons["Copy Address"].waitForExistence(timeout: liveTimeout))
        print("STEP read-only: opened \(address)")
    }

    /// Read-only: opens a site's home page in the in-app browser, through the Mac's preview proxy.
    /// `PATCHY_REMOTE_PREVIEW_SITE` picks the site (default: the first one listed).
    func testLivePreviewOpensASite() throws {
        let app = try launchLive()
        let wanted = ProcessInfo.processInfo.environment["PATCHY_REMOTE_PREVIEW_SITE"]
        let address = try XCTUnwrap(wanted ?? firstSiteAddress(in: app))
        search(app, for: address)
        let row = app.staticTexts[address].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: liveTimeout), "\(address) is on the Mac")
        row.tap()
        let preview = app.buttons["Preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: liveTimeout), "The Mac offers Preview")
        XCTAssertTrue(waitForEnabled(preview, timeout: liveTimeout))
        preview.tap()
        let problem = app.staticTexts["Can’t open this site"]
        let deadline = Date().addingTimeInterval(liveTimeout)
        var loaded = false
        while Date() < deadline {
            if problem.exists {
                let text = app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | ")
                XCTFail("Preview failed: \(text)")
                break
            }
            if app.webViews.firstMatch.exists, app.webViews.firstMatch.staticTexts.count > 0 { loaded = true; break }
            Thread.sleep(forTimeInterval: 0.5)
        }
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "preview-\(address)"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertTrue(loaded, "\(address) loaded in the in-app browser")
        print("STEP preview: \(address) loaded: \(loaded); title: \(app.navigationBars.firstMatch.identifier)")
        app.buttons["Done"].tap()
    }

    func testLiveThrowawaySite() throws {
        guard ProcessInfo.processInfo.environment["PATCHY_REMOTE_LIVE_CHANGES"] == "1" else {
            throw XCTSkip("Changes the real Mac; set PATCHY_REMOTE_LIVE_CHANGES=1 to run.")
        }
        let app = try launchLive()
        liveApp = app
        search(app, for: testName)
        XCTAssertFalse(app.staticTexts[testAddress].firstMatch.waitForExistence(timeout: 3),
                       "\(testAddress) is already on the Mac; remove it first")
        clearSearch(app)

        let folder = "\(testName)-\(stamp())"
        addSite(in: app, folder: folder, timeout: liveTimeout)
        liveSiteAdded = true
        print("STEP add: \(testAddress) added in ~/\(folder)")

        openSite(in: app, timeout: liveTimeout)
        print("STEP open: site screen shown")

        shareWithPublicLink(in: app)
        stopSharing(in: app)
        openLog("Errors", in: app)
        openLog("Visits", in: app)

        goBackToMac(app)
        restartServer(in: app)

        openSite(in: app, timeout: liveTimeout)
        removeSite(in: app, timeout: liveTimeout)
        liveSiteAdded = false
        print("STEP remove: \(testAddress) removed")
    }

    // MARK: Flows

    /// Add Site with a new folder made in the Mac's home folder. Ends on the Mac screen.
    private func addSite(in app: XCUIApplication, folder: String, timeout: TimeInterval) {
        app.buttons["Add Site"].firstMatch.tap()

        let sheetBar = app.navigationBars["New Site"]
        XCTAssertTrue(sheetBar.waitForExistence(timeout: self.timeout), "New Site opens")
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: self.timeout))
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: self.timeout), "The name field has focus")
        field.typeText(testName)
        let add = sheetBar.buttons["Add Site"]
        XCTAssertFalse(add.isEnabled, "Add Site waits for a folder")

        app.staticTexts["No folder chosen yet"].tap()
        let newFolder = app.buttons["New Folder"]
        XCTAssertTrue(newFolder.waitForExistence(timeout: timeout), "The Mac's home folder opens")
        XCTAssertTrue(waitForEnabled(newFolder, timeout: timeout), "The home folder's listing arrives")
        newFolder.tap()

        let alert = app.alerts["New Folder"]
        XCTAssertTrue(alert.waitForExistence(timeout: self.timeout))
        let folderField = alert.textFields.firstMatch
        XCTAssertTrue(folderField.waitForExistence(timeout: self.timeout))
        folderField.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: self.timeout), "The folder name field has focus")
        folderField.typeText(folder)
        XCTAssertEqual(folderField.value as? String, folder, "The folder name was typed")
        // A tap while the keyboard is still settling can miss the alert's button; tap until it closes.
        let create = alert.buttons["Create"]
        for _ in 0..<3 where alert.exists {
            if create.isHittable { create.tap() }
            _ = wait(forGone: alert, timeout: 2)
        }
        XCTAssertFalse(alert.exists, "New Folder closes after Create")

        // Creating opens the new folder; choose it.
        XCTAssertTrue(app.navigationBars[folder].waitForExistence(timeout: timeout), "The new folder opens")
        let use = app.buttons["Use This Folder"]
        XCTAssertTrue(waitForEnabled(use, timeout: timeout), "Use This Folder can be tapped")
        use.tap()

        XCTAssertTrue(app.staticTexts[folder].waitForExistence(timeout: self.timeout), "New Site shows the chosen folder")
        XCTAssertTrue(waitForEnabled(add, timeout: self.timeout), "Add Site is ready")
        add.tap()
        XCTAssertTrue(wait(forGone: sheetBar, timeout: timeout + 30), "New Site closes once the site is added")
    }

    /// From the Mac screen: search for the test site and open it.
    private func openSite(in app: XCUIApplication, timeout: TimeInterval) {
        // Search rather than scroll: a real Mac can have dozens of sites.
        search(app, for: testName)
        let row = app.staticTexts[testAddress].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: timeout), "\(testAddress) is in the list")
        row.tap()
        XCTAssertTrue(app.navigationBars[testAddress].waitForExistence(timeout: timeout), "\(testAddress) opens")
    }

    /// On the site screen: Remove Site…, confirm, and the site leaves the list.
    private func removeSite(in app: XCUIApplication, timeout: TimeInterval) {
        let remove = app.buttons["Remove Site…"]
        XCTAssertTrue(scrollTo(remove, in: app), "The site screen has Remove Site…")
        XCTAssertTrue(waitForEnabled(remove, timeout: timeout), "Remove Site… is ready once the Mac is idle")
        remove.tap()

        let confirm = app.buttons["Remove Site"]
        XCTAssertTrue(confirm.waitForExistence(timeout: self.timeout), "Remove asks first")
        confirm.tap()

        XCTAssertTrue(wait(forGone: app.navigationBars[testAddress], timeout: timeout + 30), "The site screen closes once it's removed")
        XCTAssertTrue(wait(forGone: app.staticTexts[testAddress].firstMatch, timeout: timeout), "\(testAddress) is gone from the list")
    }

    /// Share with the trycloudflare.com choice (or the single Share button when no domain is connected).
    private func shareWithPublicLink(in app: XCUIApplication) {
        let share = app.buttons["Share"]
        XCTAssertTrue(share.waitForExistence(timeout: timeout), "The site screen has Share")
        XCTAssertTrue(waitForEnabled(share, timeout: liveTimeout), "Share is ready")
        share.tap()
        let publicLink = app.buttons["Share with a Public Link (trycloudflare.com)"]
        if publicLink.waitForExistence(timeout: 3) {
            publicLink.tap()
            print("STEP share: chose Share with a Public Link (trycloudflare.com) from the menu")
        } else {
            print("STEP share: no domain connected, Share made a trycloudflare link directly")
        }

        let link = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'trycloudflare.com'")).firstMatch
        let failed = app.buttons["Try Again"]
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline, !link.exists, !failed.exists { _ = link.waitForExistence(timeout: 1) }
        if failed.exists {
            let reason = app.staticTexts.allElementsBoundByIndex.map(\.label).filter { !$0.isEmpty }.joined(separator: " | ")
            XCTFail("Sharing failed: \(reason)")
        }
        XCTAssertTrue(link.exists, "The share card shows a trycloudflare.com link")
        XCTAssertTrue(app.buttons["Copy Link"].exists, "The share card has Copy Link")
        print("STEP share: card shows \(link.label)")
    }

    private func stopSharing(in app: XCUIApplication) {
        let stop = app.buttons["Stop Sharing"]
        XCTAssertTrue(scrollTo(stop, in: app), "The share card has Stop Sharing")
        XCTAssertTrue(waitForEnabled(stop, timeout: liveTimeout))
        stop.tap()
        XCTAssertTrue(wait(forGone: stop, timeout: liveTimeout), "The share card goes away")
        XCTAssertTrue(app.buttons["Share"].waitForExistence(timeout: liveTimeout), "Share is offered again")
        print("STEP stop sharing: card gone, Share back")
    }

    /// Opens the Errors or Visits row under Today and says what the log screen showed.
    private func openLog(_ kind: String, in app: XCUIApplication) {
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", kind)).firstMatch
        XCTAssertTrue(scrollTo(row, in: app), "The site screen has \(kind) under Today")
        row.tap()
        XCTAssertTrue(app.navigationBars[kind].waitForExistence(timeout: timeout), "\(kind) opens")
        let failure = app.staticTexts["Couldn’t read the log"]
        let deadline = Date().addingTimeInterval(liveTimeout)
        var texts: [String] = []
        while Date() < deadline {
            texts = app.staticTexts.allElementsBoundByIndex.map(\.label).filter { !$0.isEmpty && $0 != kind }
            if failure.exists || !texts.isEmpty, app.activityIndicators.count == 0 { break }
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTAssertFalse(failure.exists, "\(kind) could be read: \(texts.joined(separator: " | "))")
        print("STEP \(kind.lowercased()): \(texts.prefix(3).joined(separator: " | "))")
        app.navigationBars[kind].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars[testAddress].waitForExistence(timeout: timeout), "Back on the site screen")
    }

    /// On the Mac screen: Restart, then wait for the server to report running again.
    private func restartServer(in app: XCUIApplication) {
        let restart = app.buttons["Restart"]
        XCTAssertTrue(restart.waitForExistence(timeout: timeout), "The server card has Restart")
        XCTAssertTrue(waitForEnabled(restart, timeout: liveTimeout))
        restart.tap()
        // The card shows progress while the Mac restarts, then Running again.
        _ = waitForDisabled(restart, timeout: 10)
        XCTAssertTrue(waitForEnabled(restart, timeout: liveTimeout + 30), "Restart finishes")
        let running = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Running'")).firstMatch
        XCTAssertTrue(running.waitForExistence(timeout: liveTimeout), "The server is running again")
        print("STEP restart: \(running.label)")
    }

    /// Best effort after a failed step: back to the Mac screen, stop sharing, remove the test site.
    private func cleanUp(_ app: XCUIApplication) {
        continueAfterFailure = true
        for _ in 0..<3 where app.alerts.count > 0 { app.alerts.firstMatch.buttons.firstMatch.tap() }
        for _ in 0..<3 where app.buttons["Cancel"].exists { app.buttons["Cancel"].firstMatch.tap(); Thread.sleep(forTimeInterval: 1) }
        if !app.navigationBars[testAddress].exists {
            goBackToMac(app)
            search(app, for: testName)
            let row = app.staticTexts[testAddress].firstMatch
            guard row.waitForExistence(timeout: liveTimeout) else {
                print("STEP cleanup: \(testAddress) isn't listed; nothing to remove")
                return
            }
            row.tap()
        }
        let stop = app.buttons["Stop Sharing"]
        if stop.exists, waitForEnabled(stop, timeout: liveTimeout) {
            stop.tap()
            _ = wait(forGone: stop, timeout: liveTimeout)
        }
        removeSite(in: app, timeout: liveTimeout)
        print("STEP cleanup: \(app.staticTexts[testAddress].firstMatch.exists ? "REMOVE FAILED" : "removed")")
    }

    // MARK: Launching

    private func launchDemo() -> XCUIApplication {
        let app = XCUIApplication()
        // One Mac, so the iPhone opens straight on its screen.
        app.launchArguments = ["-PatchyRemoteDemo", "YES", "-PatchyRemoteDemoMacs", "1", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        return app
    }

    private func launchLive() throws -> XCUIApplication {
        let usePaired = ProcessInfo.processInfo.environment["PATCHY_REMOTE_USE_PAIRED"] == "1"
        let code = usePaired ? nil : try pairCode()
        let app = XCUIApplication()
        app.launchArguments = (code.map { ["-PatchyRemotePairCode", $0] } ?? []) + ["-PatchyRemoteUnlocked", "YES", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        // With more than one Mac paired the iPhone starts on the Macs list.
        let macs = app.navigationBars["Macs"]
        let addSite = app.buttons["Add Site"]
        let deadline = Date().addingTimeInterval(liveTimeout)
        while Date() < deadline, !addSite.exists, !macs.exists {
            failIfPairingFailed(app)
            _ = addSite.waitForExistence(timeout: 1)
        }
        if macs.exists {
            let name = ProcessInfo.processInfo.environment["PATCHY_REMOTE_MAC_NAME"]
            let cell = name.map { app.cells.containing(.staticText, identifier: $0).firstMatch } ?? app.cells.firstMatch
            XCTAssertTrue(cell.waitForExistence(timeout: timeout), "The paired Mac is listed")
            cell.tap()
        }
        XCTAssertTrue(addSite.waitForExistence(timeout: liveTimeout), "Pairing finished and the Mac screen opened")
        XCTAssertTrue(waitForEnabled(addSite, timeout: liveTimeout), "The phone is connected to the Mac")
        XCTAssertTrue(serverText(in: app).waitForExistence(timeout: liveTimeout), "The Mac's state arrived")
        print("STEP connect: \(serverText(in: app).label)")
        return app
    }

    private func failIfPairingFailed(_ app: XCUIApplication) {
        if app.staticTexts["Couldn’t pair"].exists {
            let reason = app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | ")
            XCTFail("Pairing failed: \(reason)")
        }
    }

    /// `PATCHY_REMOTE_PAIR_CODE`, or the code in `PATCHY_REMOTE_INVITE_FILE` once the Mac has written it.
    private func pairCode() throws -> String {
        let environment = ProcessInfo.processInfo.environment
        if let code = environment["PATCHY_REMOTE_PAIR_CODE"]?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty {
            return code
        }
        guard let path = environment["PATCHY_REMOTE_INVITE_FILE"], !path.isEmpty else {
            throw XCTSkip("No live Mac: set TEST_RUNNER_PATCHY_REMOTE_INVITE_FILE, TEST_RUNNER_PATCHY_REMOTE_PAIR_CODE or TEST_RUNNER_PATCHY_REMOTE_USE_PAIRED=1.")
        }
        let deadline = Date().addingTimeInterval(liveTimeout)
        while Date() < deadline {
            if let text = try? String(contentsOfFile: path, encoding: .utf8) {
                let code = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !code.isEmpty { return code }
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTFail("No pairing code appeared in \(path). Is the Debug Patchy UI running with -PatchyDebugRemoteInviteFile?")
        throw XCTSkip("No pairing code")
    }

    // MARK: Helpers

    /// The server card's combined text, "Running · PHP 8.4, 12 sites" or "Stopped, …".
    private func serverText(in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Running' OR label BEGINSWITH 'Stopped'")).firstMatch
    }

    private func search(_ app: XCUIApplication, for text: String) {
        let field = app.searchFields["Search sites"]
        if !field.exists { app.swipeDown() }
        XCTAssertTrue(field.waitForExistence(timeout: timeout), "The Mac screen has Search sites")
        field.tap()
        if let current = field.value as? String, !current.isEmpty, current != "Search sites" {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        field.typeText(text)
    }

    /// Empties and closes the search; while it's open the toolbar (Add Site) is hidden.
    private func clearSearch(_ app: XCUIApplication) {
        let clear = app.buttons["Clear text"]
        if clear.exists, clear.isHittable { clear.tap() }
        for label in ["close", "Close", "Cancel"] {
            let button = app.buttons[label]
            if button.exists, button.isHittable { button.tap(); break }
        }
        _ = app.buttons["Add Site"].waitForExistence(timeout: 3)
    }

    /// Pops back to the Mac screen and closes the search, so the server card is in view.
    private func goBackToMac(_ app: XCUIApplication) {
        for _ in 0..<4 where !app.buttons["Restart"].isHittableSafe && !app.buttons["Start Server"].isHittableSafe {
            let back = app.navigationBars.firstMatch.buttons.firstMatch
            guard back.exists, back.label != "Add Site" else { break }
            back.tap()
            Thread.sleep(forTimeInterval: 0.8)
            clearSearch(app)
        }
        clearSearch(app)
    }

    /// The first site row's address: rows are the cells whose first text has a dot and no spaces.
    private func firstSiteAddress(in app: XCUIApplication) -> String? {
        let deadline = Date().addingTimeInterval(liveTimeout)
        let pattern = NSPredicate(format: "label MATCHES %@", "^[a-z0-9-]+(\\.[a-z0-9-]+)+$")
        while Date() < deadline {
            let match = app.cells.staticTexts.matching(pattern).firstMatch
            if match.exists { return match.label }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return nil
    }

    /// Swipes up until the element is on screen; SwiftUI lists only make rows near the screen.
    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        for _ in 0..<8 {
            if element.exists, element.isHittable { return true }
            app.swipeUp()
        }
        return element.exists && element.isHittable
    }

    private func wait(forGone element: XCUIElement, timeout: TimeInterval? = nil) -> Bool {
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: element)
        return XCTWaiter.wait(for: [gone], timeout: timeout ?? self.timeout) == .completed
    }

    private func waitForEnabled(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let enabled = expectation(for: NSPredicate(format: "exists == true AND enabled == true"), evaluatedWith: element)
        return XCTWaiter.wait(for: [enabled], timeout: timeout) == .completed
    }

    private func waitForDisabled(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let disabled = expectation(for: NSPredicate(format: "enabled == false"), evaluatedWith: element)
        return XCTWaiter.wait(for: [disabled], timeout: timeout) == .completed
    }

    private func stamp() -> String {
        String(Int(Date().timeIntervalSince1970))
    }
}

private extension XCUIElement {
    var isHittableSafe: Bool { exists && isHittable }
}

extension XCUIElement {
    /// Replaces a text field's contents.
    func clearAndType(_ text: String) {
        if let current = value as? String, !current.isEmpty {
            typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count + 4))
        }
        typeText(text)
    }
}
