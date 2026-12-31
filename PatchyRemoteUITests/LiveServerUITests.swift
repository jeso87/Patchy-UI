import XCTest

/// The server-wide commands, live, through the real Patchy Remote app against a Debug Patchy UI on
/// this Mac. Start the Mac side and pair the same way as `LiveRemoteUITests` (invite file, pair code
/// or `PATCHY_REMOTE_USE_PAIRED=1`).
///
/// Changes the real Mac, so it runs only with `PATCHY_REMOTE_LIVE_SERVER=1` (as
/// `TEST_RUNNER_PATCHY_REMOTE_LIVE_SERVER=1` on the xcodebuild line). Each change is undone right after:
///
/// 1. `php`: switch PHP from the server card's PHP menu to another installed version, then back.
/// 2. `certs`: Refresh Certificates…, confirm, wait for Running again.
/// 3. `share`: add `patchyui-remote-domain.test` in a new folder `~/patchyui-remote-domain-<time>`,
///    share it at its own address on the connected domain without a password, check the link,
///    Stop Sharing, remove the site. tearDown removes the site if a step failed. The empty folder
///    stays on the Mac; delete it afterwards.
/// 4. `images`: find a Total CMS site that offers Set Up Faster Images and set it up. Skipped when
///    none does. `PATCHY_REMOTE_IMAGES_SITE=<address>` names the site instead of searching.
///
/// `PATCHY_REMOTE_LIVE_STEPS=php,certs,share,images` runs only the listed steps. Each step prints a
/// `STEP` line with what the app showed and how long it took.
final class LiveServerUITests: XCTestCase {
    private let timeout: TimeInterval = 20
    private let liveTimeout: TimeInterval = 60
    private let shareName = "patchyui-remote-domain"
    private var shareAddress: String { shareName + ".test" }

    private var liveApp: XCUIApplication?
    private var shareSiteAdded = false

    override func setUp() {
        continueAfterFailure = false
    }

    override func tearDown() {
        if let app = liveApp, shareSiteAdded {
            print("STEP cleanup: removing \(shareAddress) after a failed step")
            cleanUp(app)
        }
        liveApp = nil
        shareSiteAdded = false
        super.tearDown()
    }

    func testLiveServerCommands() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["PATCHY_REMOTE_LIVE_SERVER"] == "1" else {
            throw XCTSkip("Changes the whole server on the real Mac; set PATCHY_REMOTE_LIVE_SERVER=1 to run.")
        }
        let steps = Set((environment["PATCHY_REMOTE_LIVE_STEPS"] ?? "php,certs,share,images")
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })

        let app = try launchLive()
        liveApp = app

        if steps.contains("php") { timed("php") { switchPHPAndBack(in: app) } }
        if steps.contains("certs") { timed("certs") { refreshCertificates(in: app) } }
        if steps.contains("share") { timed("share") { shareOnDomain(in: app) } }
        if steps.contains("images") { timed("images") { setUpFasterImages(in: app) } }
    }

    // MARK: 1. PHP

    private func switchPHPAndBack(in app: XCUIApplication) {
        goBackToMac(app)
        let original = currentPHP(in: app)
        XCTAssertNotNil(original, "The server card's PHP menu shows the active version")
        guard let original else { return }
        print("STEP php: the Mac runs PHP \(original)")

        let others = openPHPMenu(in: app).filter { $0 != original }
        guard let target = others.sorted(by: versionOrder).last else {
            dismissMenu(app)
            print("STEP php: only PHP \(original) is installed; nothing to switch to")
            return
        }
        print("STEP php: installed besides \(original): \(others.joined(separator: ", "))")

        choosePHP(target, in: app)
        let switched = waitForServerText(containing: "PHP \(target)", in: app, timeout: liveTimeout + 60)
        XCTAssertTrue(switched, "The server line shows PHP \(target)")
        print("STEP php: switched, server shows \(serverText(in: app).label)")

        _ = openPHPMenu(in: app)
        choosePHP(original, in: app)
        let back = waitForServerText(containing: "PHP \(original)", in: app, timeout: liveTimeout + 60)
        XCTAssertTrue(back, "The server line shows PHP \(original) again")
        print("STEP php: switched back, server shows \(serverText(in: app).label)")
    }

    /// The menu button reads "PHP 8.5"; nil when the Mac didn't say.
    private func currentPHP(in app: XCUIApplication) -> String? {
        let menu = phpMenuButton(in: app)
        guard menu.waitForExistence(timeout: liveTimeout) else { return nil }
        let label = menu.label
        return label.hasPrefix("PHP ") ? String(label.dropFirst(4)) : nil
    }

    private func phpMenuButton(in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'PHP'")).firstMatch
    }

    /// Opens the PHP menu once the card's controls are ready; returns the versions it offers.
    private func openPHPMenu(in app: XCUIApplication) -> [String] {
        let menu = phpMenuButton(in: app)
        XCTAssertTrue(waitForEnabled(menu, timeout: liveTimeout + 60), "The PHP menu is ready")
        menu.tap()
        let refresh = app.buttons["Refresh Certificates…"]
        XCTAssertTrue(refresh.waitForExistence(timeout: timeout), "The PHP menu opened")
        return app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'PHP '")).allElementsBoundByIndex
            .filter { $0.isHittable }
            .map { String($0.label.dropFirst(4)) }
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    }

    private func choosePHP(_ version: String, in app: XCUIApplication) {
        let item = app.buttons.matching(NSPredicate(format: "label == %@", "PHP \(version)"))
            .allElementsBoundByIndex.last { $0.isHittable }
        XCTAssertNotNil(item, "The PHP menu lists PHP \(version)")
        item?.tap()
        print("STEP php: chose PHP \(version)")
    }

    private func dismissMenu(_ app: XCUIApplication) {
        app.navigationBars.firstMatch.tap()
        Thread.sleep(forTimeInterval: 0.5)
    }

    /// "8.10" after "8.9".
    private func versionOrder(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: .numeric) == .orderedAscending
    }

    // MARK: 2. Certificates

    private func refreshCertificates(in app: XCUIApplication) {
        goBackToMac(app)
        // In the ⋯ menu since the PHP menu lists only versions.
        app.buttons["More"].firstMatch.tap()
        app.buttons["Refresh Certificates…"].tap()
        let confirm = app.buttons["Refresh Certificates"]
        XCTAssertTrue(confirm.waitForExistence(timeout: timeout), "Refresh asks first")
        confirm.tap()
        print("STEP certs: confirmed")

        let menu = phpMenuButton(in: app)
        let started = waitForDisabled(menu, timeout: 10)
        print("STEP certs: \(started ? "Mac shows progress: \(busyText(in: app))" : "no progress seen (finished quickly?)")")
        XCTAssertTrue(waitForEnabled(menu, timeout: liveTimeout + 120), "Refreshing finishes")
        let running = waitForServerText(containing: "Running", in: app, timeout: liveTimeout)
        XCTAssertTrue(running, "The server is running again")
        XCTAssertFalse(app.alerts.firstMatch.exists, "No error: \(app.alerts.firstMatch.label)")
        print("STEP certs: done, server shows \(serverText(in: app).label)")
    }

    /// The server card's label while the Mac is busy (its progress text).
    private func busyText(in app: XCUIApplication) -> String {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS ' site'")).firstMatch.label
    }

    // MARK: 3. Share on the domain

    private func shareOnDomain(in app: XCUIApplication) {
        goBackToMac(app)
        search(app, for: shareName)
        XCTAssertFalse(app.staticTexts[shareAddress].firstMatch.waitForExistence(timeout: 3),
                       "\(shareAddress) is already on the Mac; remove it first")
        clearSearch(app)

        let folder = "\(shareName)-\(stamp())"
        addSite(in: app, name: shareName, folder: folder)
        shareSiteAdded = true
        print("STEP share: \(shareAddress) added in ~/\(folder)")

        openSite(shareAddress, in: app)

        let share = app.buttons["Share"]
        XCTAssertTrue(share.waitForExistence(timeout: timeout), "The site screen has Share")
        XCTAssertTrue(waitForEnabled(share, timeout: liveTimeout), "Share is ready")
        share.tap()
        // "Share at patchyui-remote-domain.87dash.com": the site's own address, no password.
        let choice = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH 'Share at ' AND NOT (label CONTAINS 'Password') AND NOT (label CONTAINS 'Random')")).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: timeout), "Share offers the domain choices (is a domain connected?)")
        let title = choice.label
        XCTAssertTrue(title.hasSuffix(".87dash.com"), "The choice is on 87dash.com: \(title)")
        choice.tap()
        print("STEP share: chose \(title)")

        let started = Date()
        let link = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH '.87dash.com' OR label ENDSWITH '.87dash.com/'")).firstMatch
        let failed = app.buttons["Try Again"]
        let deadline = Date().addingTimeInterval(120)
        while Date() < deadline, !link.exists, !failed.exists { _ = link.waitForExistence(timeout: 1) }
        if failed.exists {
            XCTFail("Sharing failed: \(visibleText(in: app))")
        }
        XCTAssertTrue(link.exists, "The share card shows a .87dash.com address")
        XCTAssertFalse(app.staticTexts["Username"].exists, "No password on this share")
        print("STEP share: card shows \(link.label) after \(Int(Date().timeIntervalSince(started))) s")

        let stop = app.buttons["Stop Sharing"]
        XCTAssertTrue(scrollTo(stop, in: app), "The share card has Stop Sharing")
        XCTAssertTrue(waitForEnabled(stop, timeout: liveTimeout))
        stop.tap()
        XCTAssertTrue(wait(forGone: stop, timeout: liveTimeout), "The share card goes away")
        XCTAssertTrue(app.buttons["Share"].waitForExistence(timeout: liveTimeout), "Share is offered again")
        print("STEP share: stopped, Share back")

        removeSite(shareAddress, in: app)
        shareSiteAdded = false
        print("STEP share: \(shareAddress) removed; folder ~/\(folder) left on the Mac")
    }

    // MARK: 4. Faster images

    private func setUpFasterImages(in app: XCUIApplication) {
        goBackToMac(app)
        let setUp = app.buttons["Set Up Faster Images"]
        let named = ProcessInfo.processInfo.environment["PATCHY_REMOTE_IMAGES_SITE"].flatMap { $0.isEmpty ? nil : $0 }
        let candidates = named.map { [$0] } ?? allSiteAddresses(in: app)
        print("STEP images: checking \(candidates.count) site(s)")

        var found: String?
        for address in candidates {
            openSite(address, in: app)
            let images = app.staticTexts["Images"]
            if scrollTo(images, in: app, tries: 6) {
                let text = imagesText(in: app)
                print("STEP images: \(address) shows \(text ?? "an Images row")")
                if scrollTo(setUp, in: app, tries: 2) {
                    found = address
                    break
                }
            }
            goBackToMac(app)
        }
        guard let address = found else {
            print("STEP images: no site offers Set Up Faster Images; skipped")
            return
        }
        print("STEP images: \(address) offers Set Up Faster Images")

        XCTAssertTrue(waitForEnabled(setUp, timeout: liveTimeout), "Set Up Faster Images is ready")
        setUp.tap()
        // The dialog's button has the same title as the row's; on iPhone it sits in an action sheet.
        XCTAssertTrue(app.staticTexts["Set up faster images?"].waitForExistence(timeout: timeout), "Set Up asks first")
        let sheetButton = app.sheets.buttons["Set Up Faster Images"]
        let confirm = sheetButton.exists ? sheetButton
            : app.buttons.matching(identifier: "Set Up Faster Images").allElementsBoundByIndex.last { $0.isHittable } ?? setUp
        confirm.tap()
        print("STEP images: confirmed")

        let ready = app.staticTexts["Fast image processing"]
        let deadline = Date().addingTimeInterval(300)
        while Date() < deadline, !ready.exists, !app.alerts.firstMatch.exists { _ = ready.waitForExistence(timeout: 2) }
        if app.alerts.firstMatch.exists {
            XCTFail("Set Up failed: \(app.alerts.firstMatch.label) \(app.alerts.firstMatch.staticTexts.allElementsBoundByIndex.map(\.label))")
        }
        XCTAssertTrue(ready.exists, "The Images row says Fast image processing")
        XCTAssertFalse(setUp.exists, "Set Up Faster Images is gone")
        print("STEP images: row shows \(ready.label)")
        goBackToMac(app)
        XCTAssertTrue(waitForServerText(containing: "Running", in: app, timeout: liveTimeout), "The server is running again")
        print("STEP images: server shows \(serverText(in: app).label)")
    }

    /// The text under the Images label: "Fast image processing" or "Standard image processing".
    private func imagesText(in app: XCUIApplication) -> String? {
        let match = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH 'image processing'")).firstMatch
        return match.exists ? match.label : nil
    }

    /// Every site address in the list, scrolling down through it, then back to the top.
    private func allSiteAddresses(in app: XCUIApplication) -> [String] {
        let pattern = NSPredicate(format: "label MATCHES %@", "^[a-z0-9-]+(\\.[a-z0-9-]+)+(, .*)?$")
        var seen: [String] = []
        var unchanged = 0
        for _ in 0..<30 where unchanged < 2 {
            let before = seen.count
            for element in app.cells.matching(pattern).allElementsBoundByIndex + app.buttons.matching(pattern).allElementsBoundByIndex {
                let address = String(element.label.split(separator: ",").first ?? "")
                if !address.isEmpty, !seen.contains(address) { seen.append(address) }
            }
            unchanged = seen.count == before ? unchanged + 1 : 0
            app.swipeUp()
        }
        for _ in 0..<10 { app.swipeDown() }
        return seen
    }

    // MARK: Site flows

    /// Add Site with a new folder made in the Mac's home folder. Ends on the Mac screen.
    private func addSite(in app: XCUIApplication, name: String, folder: String) {
        app.buttons["Add Site"].firstMatch.tap()

        let sheetBar = app.navigationBars["New Site"]
        XCTAssertTrue(sheetBar.waitForExistence(timeout: timeout), "New Site opens")
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: timeout))
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: timeout), "The name field has focus")
        field.typeText(name)
        let add = sheetBar.buttons["Add Site"]

        app.staticTexts["No folder chosen yet"].tap()
        let newFolder = app.buttons["New Folder"]
        XCTAssertTrue(newFolder.waitForExistence(timeout: liveTimeout), "The Mac's home folder opens")
        XCTAssertTrue(waitForEnabled(newFolder, timeout: liveTimeout), "The home folder's listing arrives")
        newFolder.tap()

        let alert = app.alerts["New Folder"]
        XCTAssertTrue(alert.waitForExistence(timeout: timeout))
        let folderField = alert.textFields.firstMatch
        XCTAssertTrue(folderField.waitForExistence(timeout: timeout))
        folderField.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: timeout), "The folder name field has focus")
        folderField.typeText(folder)
        XCTAssertEqual(folderField.value as? String, folder, "The folder name was typed")
        let create = alert.buttons["Create"]
        for _ in 0..<3 where alert.exists {
            if create.isHittable { create.tap() }
            _ = wait(forGone: alert, timeout: 2)
        }
        XCTAssertFalse(alert.exists, "New Folder closes after Create")

        XCTAssertTrue(app.navigationBars[folder].waitForExistence(timeout: liveTimeout), "The new folder opens")
        let use = app.buttons["Use This Folder"]
        XCTAssertTrue(waitForEnabled(use, timeout: liveTimeout), "Use This Folder can be tapped")
        use.tap()

        XCTAssertTrue(app.staticTexts[folder].waitForExistence(timeout: timeout), "New Site shows the chosen folder")
        XCTAssertTrue(waitForEnabled(add, timeout: timeout), "Add Site is ready")
        add.tap()
        XCTAssertTrue(wait(forGone: sheetBar, timeout: liveTimeout + 30), "New Site closes once the site is added")
    }

    /// From the Mac screen: search for the site and open it.
    private func openSite(_ address: String, in app: XCUIApplication) {
        search(app, for: address)
        let row = app.staticTexts[address].firstMatch
        let cell = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", address + ",")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: liveTimeout) || cell.exists, "\(address) is in the list")
        (row.exists ? row : cell).tap()
        XCTAssertTrue(app.navigationBars[address].waitForExistence(timeout: liveTimeout), "\(address) opens")
    }

    private func removeSite(_ address: String, in app: XCUIApplication) {
        let remove = app.buttons["Remove Site…"]
        XCTAssertTrue(scrollTo(remove, in: app), "The site screen has Remove Site…")
        XCTAssertTrue(waitForEnabled(remove, timeout: liveTimeout), "Remove Site… is ready once the Mac is idle")
        remove.tap()
        let confirm = app.buttons["Remove Site"]
        XCTAssertTrue(confirm.waitForExistence(timeout: timeout), "Remove asks first")
        confirm.tap()
        XCTAssertTrue(wait(forGone: app.navigationBars[address], timeout: liveTimeout + 30), "The site screen closes once it's removed")
        XCTAssertTrue(wait(forGone: app.staticTexts[address].firstMatch, timeout: liveTimeout), "\(address) is gone from the list")
    }

    /// Best effort after a failed step: back to the Mac screen, stop sharing, remove the share site.
    private func cleanUp(_ app: XCUIApplication) {
        continueAfterFailure = true
        for _ in 0..<3 where app.alerts.count > 0 { app.alerts.firstMatch.buttons.firstMatch.tap() }
        for _ in 0..<3 where app.buttons["Cancel"].exists { app.buttons["Cancel"].firstMatch.tap(); Thread.sleep(forTimeInterval: 1) }
        if !app.navigationBars[shareAddress].exists {
            goBackToMac(app)
            search(app, for: shareName)
            let row = app.staticTexts[shareAddress].firstMatch
            guard row.waitForExistence(timeout: liveTimeout) else {
                print("STEP cleanup: \(shareAddress) isn't listed; nothing to remove")
                return
            }
            row.tap()
        }
        let stop = app.buttons["Stop Sharing"]
        if stop.exists, waitForEnabled(stop, timeout: liveTimeout) {
            stop.tap()
            _ = wait(forGone: stop, timeout: liveTimeout)
        }
        removeSite(shareAddress, in: app)
        print("STEP cleanup: \(app.staticTexts[shareAddress].firstMatch.exists ? "REMOVE FAILED" : "removed")")
    }

    // MARK: Launching

    private func launchLive() throws -> XCUIApplication {
        let usePaired = ProcessInfo.processInfo.environment["PATCHY_REMOTE_USE_PAIRED"] == "1"
        let code = usePaired ? nil : try pairCode()
        let app = XCUIApplication()
        app.launchArguments = (code.map { ["-PatchyRemotePairCode", $0] } ?? []) + ["-PatchyRemoteUnlocked", "YES", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let macs = app.navigationBars["Macs"]
        let addSite = app.buttons["Add Site"]
        let deadline = Date().addingTimeInterval(liveTimeout)
        while Date() < deadline, !addSite.exists, !macs.exists {
            if app.staticTexts["Couldn’t pair"].exists { XCTFail("Pairing failed: \(visibleText(in: app))") }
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
        XCTFail("No pairing code appeared in \(path).")
        throw XCTSkip("No pairing code")
    }

    // MARK: Helpers

    private func timed(_ step: String, _ body: () -> Void) {
        let start = Date()
        body()
        print("STEP \(step): took \(Int(Date().timeIntervalSince(start))) s")
    }

    /// The server card's combined text, "Running · PHP 8.5, 12 sites" or "Stopped, …".
    private func serverText(in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Running' OR label BEGINSWITH 'Stopped'")).firstMatch
    }

    private func waitForServerText(containing text: String, in app: XCUIApplication, timeout: TimeInterval) -> Bool {
        let element = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Running' AND label CONTAINS %@", text)).firstMatch
        return element.waitForExistence(timeout: timeout)
    }

    private func visibleText(in app: XCUIApplication) -> String {
        app.staticTexts.allElementsBoundByIndex.map(\.label).filter { !$0.isEmpty }.joined(separator: " | ")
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
        for _ in 0..<3 where !app.buttons["Restart"].isHittableSafe && !app.buttons["Start Server"].isHittableSafe {
            app.swipeDown()
        }
    }

    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication, tries: Int = 8) -> Bool {
        for _ in 0..<tries {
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
