import Foundation
import PatchyKit
import PatchyRemoteKit
import Testing
@testable import Patchy_UI

/// Patchy Remote's Mac side, without a network: folder rules, state mapping, command checks and pairing.
@MainActor
@Suite struct RemoteHostTests {
    // MARK: Fixtures

    /// A scratch folder standing in for the home folder.
    final class Home {
        let url: URL
        init() throws {
            url = FileManager.default.temporaryDirectory.appending(path: "patchyui-remote-\(UUID().uuidString)", directoryHint: .isDirectory)
                .standardizedFileURL.resolvingSymlinksInPath()
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        deinit { try? FileManager.default.removeItem(at: url) }

        @discardableResult
        func folder(_ path: String) throws -> URL {
            let folder = url.appending(path: path, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }

        func file(_ path: String) throws {
            try Data("x".utf8).write(to: url.appending(path: path))
        }
    }

    func model(trusted: Bool = true, running: Bool = true, sites: [String] = ["harbor.test", "blog.test"]) -> AppModel {
        let model = AppModel()
        model.phase = .ready
        var snapshot = PatchySnapshot()
        snapshot.serverRunning = running
        snapshot.trust = trusted ? .enabled : .notInstalled
        snapshot.activePHP = "8.4"
        snapshot.installedPHP = [PHPInstall(version: "8.4", fullVersion: "8.4.11")]
        snapshot.supportsSharing = true
        snapshot.cloudflaredInstalled = true
        snapshot.sites = sites.map { Site(address: $0, folder: NSHomeDirectory() + "/Sites/\($0)",
                                          certificate: .valid(expires: Date().addingTimeInterval(400 * 86_400))) }
        model.snapshot = snapshot
        return model
    }

    func failureCode(_ result: RemoteResult) -> RemoteFailure.Code? {
        if case .failure(let failure) = result { failure.code } else { nil }
    }

    // MARK: Folders

    @Test func pathsOutsideHomeAreRefused() throws {
        let home = try Home()
        #expect(RemoteFiles.resolve("/etc", home: home.url) == nil)
        #expect(RemoteFiles.resolve(home.url.path + "/../..", home: home.url) == nil)
        #expect(RemoteFiles.resolve("relative/path", home: home.url) == nil)
        // A sibling whose name starts like the home folder isn't inside it.
        #expect(RemoteFiles.resolve(home.url.path + "-other", home: home.url) == nil)
        #expect(RemoteFiles.resolve(nil, home: home.url)?.path == home.url.path)
        #expect(RemoteFiles.resolve("~/Sites", home: home.url)?.path == home.url.path + "/Sites")
    }

    @Test func aSymlinkOutOfHomeIsRefused() throws {
        let home = try Home()
        try FileManager.default.createSymbolicLink(at: home.url.appending(path: "escape"), withDestinationURL: URL(fileURLWithPath: "/private/etc"))
        #expect(RemoteFiles.resolve(home.url.path + "/escape", home: home.url) == nil)
        #expect(failureCode(RemoteFiles.list(home.url.path + "/escape", sites: [], home: home.url)) == .outsideHome)
    }

    @Test func listingHidesDotFilesAndPutsFoldersFirst() throws {
        let home = try Home()
        try home.folder("Websites/harbor")
        try home.folder("Archive")
        try home.folder(".hidden")
        try home.file("notes.txt")
        try home.file(".env")
        guard case .folder(let listing) = RemoteFiles.list(nil, sites: [], home: home.url) else { Issue.record("no listing"); return }
        #expect(listing.entries.map(\.name) == ["Archive", "Websites", "notes.txt"])
        #expect(listing.parent == nil)
        #expect(listing.entries.last?.isFolder == false)

        guard case .folder(let inner) = RemoteFiles.list(home.url.path + "/Websites", sites: [], home: home.url) else { Issue.record("no listing"); return }
        #expect(inner.parent == home.url.path)
    }

    @Test func listingMarksFoldersSitesUse() throws {
        let home = try Home()
        let harbor = try home.folder("Websites/harbor")
        let project = try home.folder("Websites/northwind")
        try home.folder("Websites/northwind/public")
        let sites = [Site(address: "harbor.test", folder: harbor.path),
                     Site(address: "northwind.test", folder: project.path + "/public")]
        guard case .folder(let listing) = RemoteFiles.list(home.url.path + "/Websites", sites: sites, home: home.url) else { Issue.record("no listing"); return }
        #expect(listing.entries.first { $0.name == "harbor" }?.siteAddress == "harbor.test")
        #expect(listing.entries.first { $0.name == "northwind" }?.siteAddress == "northwind.test")
    }

    @Test func creatingFolders() throws {
        let home = try Home()
        guard case .folder(let made) = RemoteFiles.create(parent: home.url.path, name: "harbor-cafe", sites: [], home: home.url) else { Issue.record("not made"); return }
        #expect(made.path == home.url.path + "/harbor-cafe")
        // Already there: just listed.
        guard case .folder = RemoteFiles.create(parent: home.url.path, name: "harbor-cafe", sites: [], home: home.url) else { Issue.record("not listed"); return }
        try home.file("taken")
        #expect(failureCode(RemoteFiles.create(parent: home.url.path, name: "taken", sites: [], home: home.url)) == .invalid)
        for bad in ["", ".secret", "a/b", "..", "a:b"] {
            #expect(failureCode(RemoteFiles.create(parent: home.url.path, name: bad, sites: [], home: home.url)) == .invalid)
        }
        #expect(failureCode(RemoteFiles.create(parent: "/tmp", name: "x", sites: [], home: home.url)) == .outsideHome)
        #expect(failureCode(RemoteFiles.create(parent: home.url.path + "/missing", name: "x", sites: [], home: home.url)) == .notFound)
    }

    // MARK: Addresses

    @Test func addressesAPhoneCanUse() {
        #expect(RemoteAddresses.classify("127.0.0.1") == nil)
        #expect(RemoteAddresses.classify("169.254.3.4") == nil)
        #expect(RemoteAddresses.classify("fe80::1") == nil)
        #expect(RemoteAddresses.classify("192.168.1.20")?.isTailscale == false)
        #expect(RemoteAddresses.classify("100.101.102.103")?.isTailscale == true)
        #expect(RemoteAddresses.classify("100.20.1.1")?.isTailscale == false)
        #expect(RemoteAddresses.classify("fd7a:115c:a1e0::1")?.isTailscale == true)
    }

    // MARK: State

    @Test func shareModesRoundTrip() {
        let modes: [ShareMode] = [.standard, .temporary, .temporaryWithPassword, .domainWithPassword,
                                  .domainWithoutPassword, .named("harbor", password: true), .anonymous]
        for mode in modes { #expect(RemoteShareMode(mode).shareMode == mode) }
    }

    @Test func stateFollowsTheSidebar() {
        let model = model(sites: ["a.test", "b.test", "c.test"])
        let group = model.groups.createGroup(named: "Clients", sites: ["c.test"])
        model.shares["b.test"] = .sharing(ShareAccess(url: URL(string: "https://b.example.com")!, username: "preview", password: "pw"))
        model.shares["a.test"] = .failed(ShareFailure(code: PatchyError.tunnelFailed, details: "", wasSharing: false))
        model.busy = Busy(steps: ["Restarting the server…"])
        let state = RemoteStateBuilder.state(of: model, macName: "Studio")
        #expect(state.macName == "Studio")
        #expect(state.sites.map(\.address) == ["c.test", "a.test", "b.test"])
        #expect(state.groups == [RemoteGroup(id: group, name: "Clients", sites: ["c.test"])])
        #expect(state.sites.first { $0.address == "b.test" }?.share?.password == "pw")
        #expect(state.sites.first { $0.address == "b.test" }?.share?.phase == .sharing)
        #expect(state.sites.first { $0.address == "a.test" }?.share?.phase == .failed)
        #expect(state.sites.first { $0.address == "c.test" }?.share == nil)
        #expect(state.busy == "Restarting the server…")
        #expect(state.serverText == "Restarting the server…")
        #expect(state.installedPHP == ["8.4"])
        #expect(state.trustEnabled)
        #expect(state.patchyReady)
    }

    @Test func healthComesFromSiteStatus() {
        let model = model(sites: ["ok.test", "nofolder.test"])
        model.snapshot.sites[1].folderExists = false
        let state = RemoteStateBuilder.state(of: model, macName: "Mac")
        #expect(state.sites.first { $0.address == "ok.test" }?.health == .ok)
        #expect(state.sites.first { $0.address == "nofolder.test" }?.health == .error)
        #expect(state.sites.first { $0.address == "nofolder.test" }?.statusText == model.status(of: model.snapshot.sites[1]).summary)
    }

    // MARK: Commands

    @Test func theStateCarriesThePreviewPort() async {
        let model = model()
        #expect(RemoteStateBuilder.state(of: model, macName: "Mac").previewPort == nil)
        let commands = RemoteCommands(model: model, macName: "Mac", previewPort: 50123)
        guard case .state(let state) = await commands.handle(.getState) else { Issue.record("no state"); return }
        #expect(state.previewPort == 50123)
    }

    @Test func previewInfoAnswersWithoutPatchy() async {
        // A test model has no Patchy client, so there's no certificate to send; it still answers.
        let commands = RemoteCommands(model: model(), macName: "Mac")
        #expect(await commands.handle(.previewInfo) == .preview(RemotePreviewInfo(rootCertificate: nil)))
    }

    @Test func aBusyMacSaysSo() async {
        let model = model()
        model.busy = Busy(steps: ["Working"])
        let commands = RemoteCommands(model: model, macName: "Mac")
        #expect(failureCode(await commands.handle(.restartServer)) == .busy)
        #expect(failureCode(await commands.handle(.removeSite(address: "harbor.test"))) == .busy)
    }

    @Test func routingChangesNeedPasswordFreeMode() async {
        let model = model(trusted: false)
        let commands = RemoteCommands(model: model, macName: "Mac")
        for command: RemoteCommand in [.startServer, .stopServer, .restartServer, .removeSite(address: "harbor.test")] {
            #expect(failureCode(await commands.handle(command)) == .passwordRequired)
        }
        // Never a sheet on the Mac: the phone explains.
        #expect(model.sheet == nil)
    }

    @Test func unknownSitesAndBadInput() async throws {
        let home = try Home()
        let model = model()
        let commands = RemoteCommands(model: model, macName: "Mac")
        #expect(failureCode(await commands.handle(.removeSite(address: "nope.test"))) == .notFound)
        #expect(failureCode(await commands.handle(.share(address: "nope.test", mode: .standard))) == .notFound)
        #expect(failureCode(await commands.handle(.stopSharing(address: "nope.test"))) == .notFound)
        #expect(failureCode(await commands.handle(.changeFolder(address: "harbor.test", folder: "/etc"))) == .outsideHome)
        #expect(failureCode(await commands.handle(.switchPHP(version: "7.4"))) == .invalid)
        #expect(failureCode(await commands.handle(.share(address: "harbor.test", mode: .named("Not Valid", password: false)))) == .invalid)
        #expect(failureCode(await commands.handle(.hello(RemoteHello(protocolVersion: 99, deviceID: UUID(), deviceName: "x", appVersion: "1")))) == .unsupportedVersion)
        _ = home
    }

    @Test func addSiteIsCheckedLikeTheSheet() async throws {
        let home = try Home()
        let folder = try home.folder("Websites/fresh").path
        let model = model()
        let commands = RemoteCommands(model: model, macName: "Mac", home: home.url)
        #expect(failureCode(await commands.handle(.addSite(RemoteAddSite(name: "harbor", folder: folder)))) == .invalid)
        #expect(failureCode(await commands.handle(.addSite(RemoteAddSite(name: "bad name!", folder: folder)))) == .invalid)
        #expect(failureCode(await commands.handle(.addSite(RemoteAddSite(name: "", folder: folder)))) == .invalid)
        #expect(failureCode(await commands.handle(.addSite(RemoteAddSite(name: "fresh", folder: "/etc")))) == .outsideHome)
        // A Total CMS install needs an empty folder.
        try home.file("Websites/fresh/index.php")
        #expect(failureCode(await commands.handle(.addSite(RemoteAddSite(name: "fresh", folder: folder, installTotalCMS: true)))) == .invalid)
        if case .success(let draft) = commands.draft(for: RemoteAddSite(name: "fresh", folder: folder, includeWWW: false)) {
            #expect(draft.finalAddress == "fresh.test")
            #expect(draft.includeWWW == false)
        } else {
            Issue.record("a valid request was refused")
        }
    }

    @Test func totalCMSFollowsTheMacsSetting() async throws {
        let home = try Home()
        let folder = try home.folder("Websites/empty").path
        let model = model()
        let defaults = UserDefaults(suiteName: "patchyui-remote-tests-\(UUID().uuidString)")!
        model.settings = defaults
        let commands = RemoteCommands(model: model, macName: "Mac", home: home.url)
        #expect(RemoteStateBuilder.state(of: model, macName: "Mac").offersTotalCMS == true)
        defaults.set(false, forKey: AppModel.offerTotalCMSKey)
        #expect(RemoteStateBuilder.state(of: model, macName: "Mac").offersTotalCMS == false)
        #expect(failureCode(await commands.handle(.addSite(RemoteAddSite(name: "fresh", folder: folder, installTotalCMS: true)))) == .invalid)
        if case .failure = commands.draft(for: RemoteAddSite(name: "fresh", folder: folder)) { Issue.record("a plain add was refused") }
    }

    @Test func siteFoldersExcludeHomeLibraryAndHidden() async throws {
        let home = try Home()
        try home.folder("Library/Application Support")
        try home.folder(".ssh")
        try home.folder("Sites/.git")
        try home.folder("Sites/ok")
        try FileManager.default.createSymbolicLink(at: home.url.appending(path: "Sites/sneaky"), withDestinationURL: home.url.appending(path: ".ssh"))
        let model = model()
        let commands = RemoteCommands(model: model, macName: "Mac", home: home.url)
        for bad in [home.url.path, home.url.path + "/Library", home.url.path + "/library", home.url.path + "/Library/Application Support",
                    home.url.path + "/.ssh", home.url.path + "/Sites/.git", home.url.path + "/Sites/sneaky"] {
            #expect(failureCode(await commands.handle(.addSite(RemoteAddSite(name: "fresh", folder: bad)))) == .invalid, "\(bad)")
            #expect(failureCode(await commands.handle(.changeFolder(address: "harbor.test", folder: bad))) == .invalid, "\(bad)")
        }
        guard case .success = RemoteFiles.siteFolder(home.url.path + "/Sites/ok", home: home.url) else { Issue.record("ok refused"); return }
        // Hidden folders can't be listed or created in either.
        #expect(failureCode(await commands.handle(.listFolder(path: home.url.path + "/.ssh"))) == .invalid)
        #expect(failureCode(await commands.handle(.listFolder(path: home.url.path + "/Sites/sneaky"))) == .invalid)
        #expect(failureCode(await commands.handle(.createFolder(parent: home.url.path + "/.ssh", name: "x"))) == .invalid)
        #expect(failureCode(await commands.handle(.createFolder(parent: home.url.path, name: ".hidden"))) == .invalid)
        // Nor can ~/Library, in any letter case, and the home listing leaves it out.
        #expect(failureCode(await commands.handle(.listFolder(path: home.url.path + "/Library"))) == .invalid)
        #expect(failureCode(await commands.handle(.listFolder(path: home.url.path + "/library/Application Support"))) == .invalid)
        #expect(failureCode(await commands.handle(.createFolder(parent: home.url.path + "/Library", name: "x"))) == .invalid)
        // The home folder itself can still be browsed.
        guard case .folder(let listing) = await commands.handle(.listFolder(path: nil)) else { Issue.record("home not listed"); return }
        #expect(!listing.entries.contains { $0.name == "Library" })
    }

    @Test func sharingNeedsARunningServer() async {
        let model = model(running: false)
        let commands = RemoteCommands(model: model, macName: "Mac")
        #expect(failureCode(await commands.handle(.share(address: "harbor.test", mode: .standard))) == .invalid)
    }

    @Test func getStateAnswersWithState() async {
        let commands = RemoteCommands(model: model(), macName: "Mac")
        guard case .state(let state) = await commands.handle(.getState) else { Issue.record("no state"); return }
        #expect(state.sites.count == 2)
    }

    // MARK: Parity: logs, groups, Composer, faster images

    @Test func readLogGivesTheTailCapped() async throws {
        let home = try Home()
        let log = home.url.appending(path: "error.log")
        try (1...600).map { "line \($0)" }.joined(separator: "\n").appending("\n").write(to: log, atomically: true, encoding: .utf8)
        let model = model(sites: ["harbor.test"])
        model.snapshot.sites[0].errorLog = log.path
        let commands = RemoteCommands(model: model, macName: "Mac")
        guard case .log(let answer) = await commands.handle(.readLog(address: "harbor.test", kind: .errors, lines: 5000)) else { Issue.record("no log"); return }
        #expect(answer.lines.count == RemoteLogs.maxLines)
        #expect(answer.lines.last == "line 600")
        #expect(answer.lines.first == "line 101")
        #expect(!answer.summary.isEmpty)
        guard case .log(let few) = await commands.handle(.readLog(address: "harbor.test", kind: .errors, lines: 3)) else { Issue.record("no log"); return }
        #expect(few.lines == ["line 598", "line 599", "line 600"])
        // No access log: an empty list, not a failure.
        guard case .log(let visits) = await commands.handle(.readLog(address: "harbor.test", kind: .visits, lines: 10)) else { Issue.record("no log"); return }
        #expect(visits.lines.isEmpty)
        #expect(failureCode(await commands.handle(.readLog(address: "nope.test", kind: .errors, lines: 10))) == .notFound)
    }

    @Test func aLongLogDropsTheCutFirstLine() throws {
        let home = try Home()
        let log = home.url.appending(path: "big.log")
        let line = String(repeating: "x", count: 99)
        try Array(repeating: line, count: 4000).joined(separator: "\n").write(to: log, atomically: true, encoding: .utf8)
        let tail = RemoteLogs.tail(of: log, count: 500)
        #expect(tail.count == 500)
        #expect(tail.allSatisfy { $0 == line })
    }

    @Test func groupsFromThePhone() async {
        let model = model(sites: ["a.test", "b.test", "c.test"])
        let commands = RemoteCommands(model: model, macName: "Mac")
        #expect(await commands.handle(.createGroup(name: "  Clients ", sites: ["a.test", "gone.test"])) == .ok)
        let group = model.groups.groups.first
        #expect(group?.name == "Clients")
        #expect(group?.sites == ["a.test"])
        guard let id = group?.id else { return }
        #expect(await commands.handle(.moveSite(address: "b.test", groupID: id)) == .ok)
        #expect(model.groups.group(of: "b.test")?.id == id)
        #expect(await commands.handle(.moveSite(address: "b.test", groupID: nil)) == .ok)
        #expect(model.groups.group(of: "b.test") == nil)
        #expect(await commands.handle(.renameGroup(id: id, name: "")) == .ok)
        #expect(model.groups.groups.first?.name == RemoteCommands.groupName(""))
        #expect(failureCode(await commands.handle(.renameGroup(id: UUID(), name: "x"))) == .notFound)
        #expect(failureCode(await commands.handle(.moveSite(address: "a.test", groupID: UUID()))) == .notFound)
        #expect(failureCode(await commands.handle(.moveSite(address: "nope.test", groupID: nil))) == .notFound)
        #expect(await commands.handle(.deleteGroup(id: id)) == .ok)
        #expect(model.groups.groups.isEmpty)
        // Deleting a group only ungroups its sites.
        #expect(model.site("a.test") != nil)
        #expect(failureCode(await commands.handle(.deleteGroup(id: id))) == .notFound)
    }

    @Test func composerUpdateNeedsAProject() async throws {
        let home = try Home()
        let model = model(sites: ["harbor.test"])
        model.snapshot.sites[0].folder = try home.folder("harbor").path
        let commands = RemoteCommands(model: model, macName: "Mac")
        #expect(failureCode(await commands.handle(.updateComposer(address: "harbor.test"))) == .invalid)
        #expect(failureCode(await commands.handle(.updateComposer(address: "nope.test"))) == .notFound)
        model.busy = Busy(steps: ["Working"])
        #expect(failureCode(await commands.handle(.updateComposer(address: "harbor.test"))) == .busy)
    }

    func images(ready: Bool, canSetUp: Bool) -> ImageProcessing {
        ImageProcessing(php: "8.4", ffiLoaded: canSetUp || ready, ffiEnable: ready ? "1" : "preload",
                        scanFolder: URL(fileURLWithPath: "/tmp/patchyui-test/conf.d"), vipsInstalled: ready)
    }

    @Test func fasterImagesChecksLikeTheRow() async {
        let model = model(trusted: false)
        let commands = RemoteCommands(model: model, macName: "Mac")
        model.imageProcessing = images(ready: true, canSetUp: true)
        #expect(await commands.handle(.setUpFasterImages) == .ok)
        model.imageProcessing = ImageProcessing(php: "8.4", ffiLoaded: false, ffiEnable: "", scanFolder: nil, vipsInstalled: false)
        #expect(failureCode(await commands.handle(.setUpFasterImages)) == .invalid)
        model.imageProcessing = images(ready: false, canSetUp: true)
        // It restarts the running server, so trust off needs the password.
        #expect(failureCode(await commands.handle(.setUpFasterImages)) == .passwordRequired)
        model.busy = Busy(steps: ["Working"])
        #expect(failureCode(await commands.handle(.setUpFasterImages)) == .busy)
        #expect(model.sheet == nil)
    }

    @Test func overviewDetailsReachTheState() {
        let model = model(sites: ["cms.test", "plain.test"])
        model.composerProjects["cms.test"] = ComposerProject(folder: URL(fileURLWithPath: "/tmp/cms"), usesTotalCMS: true, usesVips: true)
        model.imageProcessing = images(ready: false, canSetUp: true)
        let state = RemoteStateBuilder.state(of: model, macName: "Mac", counts: ["cms.test": LogCounts(errors: 3, visits: 40)])
        let cms = state.sites.first { $0.address == "cms.test" }
        let plain = state.sites.first { $0.address == "plain.test" }
        #expect(cms?.composerAction == AppModel.updateButtonTitle(model.composerProjects["cms.test"]!))
        #expect(cms?.offersFasterImages == true)
        #expect(cms?.imagesText != nil)
        #expect(cms?.errorsToday == 3)
        #expect(cms?.visitsToday == 40)
        #expect(plain?.composerAction == nil)
        #expect(plain?.imagesText == nil)
        #expect(plain?.errorsToday == nil)
    }

    // MARK: Pairing

    /// The host holds its model unowned, as the app's model outlives it; the tests keep it alive.
    func host() -> (RemoteHost, MemoryDeviceStore, AppModel) {
        let defaults = UserDefaults(suiteName: "patchyui-remote-tests-\(UUID().uuidString)")!
        defaults.set(true, forKey: RemoteDefaults.enabled)
        defaults.set(52_381, forKey: RemoteDefaults.port)
        let store = MemoryDeviceStore()
        let model = model()
        return (RemoteHost(model: model, store: store, defaults: defaults, macName: "Studio"), store, model)
    }

    func waitForRequest(_ host: RemoteHost) async {
        for _ in 0..<200 where host.pairingRequest == nil { await Task.yield() }
    }

    @Test func pairingNeedsAnOpenInvite() async {
        let (host, _, model) = host()
        defer { withExtendedLifetime(model) {} }
        let hello = RemoteHello(deviceID: UUID(), deviceName: "iPhone", appVersion: "1.0")
        #expect(await host.requestPairing(hello) == nil)
        #expect(host.invite == nil)
    }

    @Test func pairApprovedStoresTheDevice() async throws {
        let (host, store, model) = host()
        defer { withExtendedLifetime(model) {} }
        host.startPairing()
        let invite = try #require(host.invite)
        #expect(invite.secret.count == 32)
        #expect(invite.port == 52_381)
        let decoded = try #require(RemotePairingInvite(encoded: invite.encoded))
        #expect(decoded.secret == invite.secret && decoded.port == invite.port && decoded.macID == invite.macID)
        #expect(abs(decoded.expiresAt.timeIntervalSince(invite.expiresAt)) < 1)
        let hello = RemoteHello(deviceID: UUID(), deviceName: "  Joan’s iPhone\n", appVersion: "1.0")
        let pending = Task { await host.requestPairing(hello) }
        await waitForRequest(host)
        #expect(host.pairingRequest?.name == "Joan’s iPhone")
        host.answerPairing(true)
        let grant = try #require(await pending.value)
        #expect(grant.key.count == 32)
        #expect(grant.macName == "Studio")
        #expect(store.devices.map(\.deviceID) == [hello.deviceID])
        #expect(store.devices.first?.key == grant.key)
        // One use: the invite is gone.
        #expect(host.invite == nil)
    }

    @Test func dontPairDeclines() async throws {
        let (host, store, model) = host()
        defer { withExtendedLifetime(model) {} }
        host.startPairing()
        let pending = Task { await host.requestPairing(RemoteHello(deviceID: UUID(), deviceName: "iPad", appVersion: "1.0")) }
        await waitForRequest(host)
        // A second request while one waits is turned away.
        #expect(await host.requestPairing(RemoteHello(deviceID: UUID(), deviceName: "Other", appVersion: "1.0")) == nil)
        host.answerPairing(false)
        #expect(await pending.value == nil)
        #expect(store.devices.isEmpty)
        #expect(host.invite == nil)
    }

    @Test func unpairForgetsTheKey() async throws {
        let (host, store, model) = host()
        defer { withExtendedLifetime(model) {} }
        host.startPairing()
        let id = UUID()
        let pending = Task { await host.requestPairing(RemoteHello(deviceID: id, deviceName: "iPad", appVersion: "1.0")) }
        await waitForRequest(host)
        host.answerPairing(true)
        _ = await pending.value
        host.unpair(id)
        #expect(store.devices.isEmpty)
        #expect(host.devices.isEmpty)
    }

    @Test func turningRemoteOffEndsPairing() {
        let (host, _, model) = host()
        defer { withExtendedLifetime(model) {} }
        host.startPairing()
        host.setEnabled(false)
        #expect(host.invite == nil)
        #expect(!host.enabled)
    }

    @Test func longOrEmptyNamesAreTidied() {
        #expect(RemoteHost.displayName(String(repeating: "x", count: 100)).count == RemoteHost.maxNameLength + 1)
        #expect(!RemoteHost.displayName(" \n ").isEmpty)
    }

    // MARK: Broadcasts

    @Test func broadcastsAreCoalesced() async throws {
        let coalescer = BroadcastCoalescer(interval: .milliseconds(100))
        var fired = 0
        coalescer.schedule { fired += 1 }
        coalescer.schedule { fired += 1 }
        coalescer.schedule { fired += 1 }
        try await Task.sleep(for: .milliseconds(30))
        #expect(fired == 1)
        coalescer.schedule { fired += 1 }
        try await Task.sleep(for: .milliseconds(30))
        // Within the interval: waits.
        #expect(fired == 1)
        try await Task.sleep(for: .milliseconds(150))
        #expect(fired == 2)
    }
}
