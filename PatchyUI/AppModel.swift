import AppKit
import Observation
import PatchyKit
import ServiceManagement

enum DetailTab: String, CaseIterable, Identifiable {
    case overview, errors, visits

    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: String(localized: "Overview", comment: "Tab in a site's details.")
        case .errors: String(localized: "Errors", comment: "Tab in a site's details showing its error log.")
        case .visits: String(localized: "Visits", comment: "Tab in a site's details showing its access log.")
        }
    }
}

struct Busy: Equatable {
    var steps: [String]
    var index = 0

    var text: String { steps[min(index, steps.count - 1)] }
}

struct Banner: Equatable {
    var severity: Severity
    var text: String
    /// Address to offer "Open in Browser" for.
    var openAddress: String?
}

struct ErrorInfo: Equatable {
    enum Recovery: Equatable {
        case none, stopThenStart, startServer
    }

    var title: String
    var message: String
    var details: String
    var recovery: Recovery = .none
}

enum PendingAction: Equatable {
    case start, stop, restart, add
    case remove(String)
    case folder(address: String, path: String)
    case php(String)
}

enum Sheet: Equatable {
    case add
    case remove(String)
    case folder(String)
    case trust
    case refreshCertificates
    case error(ErrorInfo)
    case installCloudflared(String, mode: ShareMode)
    case shareName(String)
}

enum TrustStep: Equatable {
    case explain, password, working, done
}

/// What the group-name dialog is for.
enum GroupNamePrompt: Equatable {
    /// A new group, optionally starting with one site in it.
    case new(assigning: String?)
    case rename(UUID)
}

struct PasswordPrompt: Equatable {
    var error: String?
    var checking = false
}

struct AddDraft: Equatable {
    enum Phase: Equatable {
        case form, progress, error
    }

    var name = ""
    var folder: URL? {
        didSet { if folder != oldValue { totalCMSInstalled = false } }
    }
    /// The group the new site joins, if any.
    var groupID: UUID?
    var includeWWW = true
    var confirmedReal = false
    var phase: Phase = .form
    var steps: [String] = []
    var failedIndex = 0
    var errorMessage = ""
    var errorDetails = ""
    /// The add stopped because Patchy's one-time setup hasn't run, so the sheet offers to run it.
    var needsSetup = false
    /// Install Total CMS 3 with Composer into `folder` before adding the site.
    var installTotalCMS = false
    var tcms = TotalCMSOptions()
    /// Total CMS installed into `folder`; a retry only adds the site, never runs Composer again.
    var totalCMSInstalled = false

    /// The folder Patchy serves: the project's `public` folder for a Total CMS install, including
    /// one that already happened (so unticking the box afterwards never serves the project root).
    var siteFolder: URL? {
        guard let folder else { return nil }
        return installTotalCMS || totalCMSInstalled ? TotalCMS.docroot(for: folder) : folder
    }

    /// Total CMS is already in the folder (this sheet installed it, or an earlier attempt did before
    /// Close), so Add Site only adds the site.
    var skipsInstall: Bool {
        guard installTotalCMS else { return totalCMSInstalled }
        return totalCMSInstalled || folder.map(TotalCMS.isInstalledProject) == true
    }

    /// Why a Total CMS install can't start yet, or nil.
    func totalCMSProblem(activePHP: String?) -> String? {
        guard installTotalCMS, !skipsInstall else { return nil }
        if let folder, !ProjectFolder.isEmpty(folder) {
            return String(localized: "Choose an empty folder. Total CMS installs into a new, empty folder.")
        }
        guard let activePHP else {
            return String(localized: "Patchy UI can’t tell which PHP your server runs, so it can’t install Total CMS. Start the server and try again.")
        }
        guard TotalCMS.supports(php: activePHP) else {
            return String(localized: "Total CMS needs PHP 8.2 or newer. Your server runs PHP \(activePHP). Switch PHP from the toolbar, then try again.",
                          comment: "Shown in the Add Site sheet. The placeholder is a PHP version such as 8.1.")
        }
        return nil
    }

    func steps(composerMissing: Bool) -> [String] {
        var steps: [String] = []
        if installTotalCMS, !skipsInstall {
            if composerMissing { steps.append(String(localized: "Installing Composer", comment: "Progress step shown while a change runs.")) }
            steps.append(String(localized: "Installing Total CMS 3 (this can take a minute)", comment: "Progress step shown while a change runs."))
        }
        steps.append(String(localized: "Setting up the site", comment: "Progress step shown while a change runs."))
        return steps
    }

    var finalAddress: String { AddressRules.finalAddress(from: name) }
    var suffix: String { AddressRules.usesDefaultSuffix(name) ? ".test" : "" }

    func problemText(existing: [String]) -> String? {
        switch AddressRules.problem(with: name, existing: existing) {
        case .invalidCharacters: String(localized: "Use only letters, numbers, hyphens (-), and dots (.).")
        case .unfinished: String(localized: "That address looks unfinished. It can’t start or end with a dot or hyphen.")
        case .alreadyExists(let address): String(localized: "\(address) already exists. Pick a different address.")
        case nil: nil
        }
    }

    func isValidAddress(existing: [String]) -> Bool {
        !finalAddress.isEmpty && problemText(existing: existing) == nil
    }

    var isReal: Bool { AddressRules.isRealAddress(finalAddress) }
    var offersWWW: Bool { AddressRules.offersWWW(finalAddress) }

    func canSubmit(existing: [String], activePHP: String?) -> Bool {
        isValidAddress(existing: existing) && folder != nil && (!isReal || confirmedReal)
            && totalCMSProblem(activePHP: activePHP) == nil
    }
}

@MainActor
@Observable
final class AppModel {
    enum Phase: Equatable {
        case checking
        case notInstalled(homebrewMissing: Bool)
        case ready
    }

    var phase: Phase = .checking
    var snapshot = PatchySnapshot()
    var selection: String?
    /// Goes up when the app picks a site the person may not be looking at (the menu bar, a new
    /// site), so the sidebar scrolls it into view. A click in the sidebar leaves it alone: that
    /// row is already in view, and scrolling would move the list under the pointer.
    private(set) var revealSelection = 0
    var filter = ""
    var tab: DetailTab = .overview
    var busy: Busy?
    var sheet: Sheet?
    var banner: Banner?
    var add = AddDraft()
    /// Where the app's own preferences live; tests swap in a scratch suite.
    var settings: UserDefaults = .standard
    /// Each site's Composer project, by address, once looked up. Missing means none or not looked yet.
    var composerProjects: [String: ComposerProject] = [:]
    /// Whether the active PHP can use libvips, for Total CMS sites that have it. Nil until checked,
    /// and re-checked whenever the active PHP changes, since the setting belongs to a PHP version.
    var imageProcessing: ImageProcessing?
    /// `-PatchyDebugImages ready|standard|unavailable` shows the Images row in that state on every site.
    @ObservationIgnored var debugImageProcessing = false
    var folderDraft: URL?
    var trustStep: TrustStep = .explain
    var trustError: String?
    var passwordPrompt: PasswordPrompt?
    var recheckInProgress = false

    /// Sites being shared, by address. A failed share stays until it's dismissed.
    var shares: [String: ShareState] = [:]
    /// Shares asked to stop that haven't finished stopping.
    var stoppingShares: Set<String> = []
    @ObservationIgnored private var shareSessions: [String: ShareSession] = [:]
    /// The kind of link each failed share was making, so Try Again makes the same kind.
    @ObservationIgnored private var failedShareModes: [String: ShareMode] = [:]
    /// Whether the previous read found the server stopped; see `sharesToStop`.
    @ObservationIgnored private var serverSeenDown = false
    /// Shares at a fixed address, by site, kept in `shares.json` so the next launch can start them
    /// again. Stop Sharing forgets one; quitting the app or shutting down the Mac doesn't.
    @ObservationIgnored private var savedShares: [String: SavedShare] = [:]
    /// Saved shares still to start again, once the server is running.
    @ObservationIgnored private var pendingRestores: [String: SavedShare] = [:]
    /// Restored shares not yet working, with the number of tries so far. A failure retries a few
    /// times, since the network is often still coming up right after login.
    @ObservationIgnored private var restoreAttempts: [String: Int] = [:]
    @ObservationIgnored private var shareSavingDisabled = false
    @ObservationIgnored private let shareStore = AppModel.runsUnderTests
        ? SavedShareStore(file: AppModel.testDataFolder.appending(path: "shares.json")) : SavedShareStore.standard

    var compatibilityDismissed = false

    /// Sidebar groups. They live only in this app; Patchy knows nothing about them.
    var groups = SiteGroups() {
        didSet { if groups != oldValue, !groupSavingDisabled { groupStore.save(groups) } }
    }
    /// Debug layouts try out groups without writing them to the real file.
    @ObservationIgnored private var groupSavingDisabled = false
    /// What the name dialog will do when confirmed. Kept apart from `groupNameDialogShown`
    /// because SwiftUI closes an alert before it runs the button that was clicked; if closing
    /// cleared this, the button would find nothing to do.
    @ObservationIgnored private var groupNamePrompt: GroupNamePrompt?
    var groupNameDialogShown = false
    var groupNameDialogIsRename = false
    var groupNameDraft = ""
    @ObservationIgnored let groupStore = AppModel.runsUnderTests
        ? SiteGroupStore(file: AppModel.testDataFolder.appending(path: "groups.json")) : SiteGroupStore.standard

    /// True inside the hosted app tests. The app's own files (groups, saved shares) then live in a
    /// scratch folder, so a test can never overwrite the person's data. A test once emptied the
    /// real groups.json, 2026-12-30.
    nonisolated static let runsUnderTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        || ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil
    nonisolated static let testDataFolder = FileManager.default.temporaryDirectory
        .appending(path: "PatchyUITests-\(ProcessInfo.processInfo.processIdentifier)", directoryHint: .isDirectory)

    /// Created on first use so `--dump-state` never starts Sparkle.
    @ObservationIgnored lazy var updater = AppUpdater()

    /// Set by the app so the model can bring the main window forward when it needs the user.
    @ObservationIgnored var openMainWindow: (() -> Void)?

    @ObservationIgnored private var client: PatchyClient?
    @ObservationIgnored private var pendingAction: PendingAction?
    /// Set when someone picks Not Now: for the rest of this session, changes go ahead and macOS
    /// asks for the Mac password instead of the app offering password-free mode each time.
    @ObservationIgnored private var trustDeclined = false
    @ObservationIgnored private var sessionPassword: String?
    @ObservationIgnored private var passwordContinuation: CheckedContinuation<String?, Never>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    /// Counts reads of Patchy's state, so a slow read that finishes after a newer one is dropped.
    @ObservationIgnored private var refreshCount = 0
    /// Set while a paired iPhone or iPad is connected, which keeps the state fresh like an active window.
    @ObservationIgnored var remoteKeepsFresh = false {
        didSet { if remoteKeepsFresh, !oldValue { refreshSoon() } }
    }
    /// Set while a phone's command runs: sudo then never asks on the Mac, where nobody may be
    /// looking. `passwordWasRefused` records that it would have.
    @ObservationIgnored var refusesPasswordPrompts = false
    @ObservationIgnored var passwordWasRefused = false
    /// Patchy Remote's host. Listens only once Remote is turned on in Settings.
    @ObservationIgnored lazy var remote = RemoteHost(model: self)
    /// Set while the menu bar panel shows, which keeps the state fresh like an active window.
    @ObservationIgnored var panelVisible = false {
        didSet { if panelVisible, !oldValue { refreshSoon() } }
    }
    #if DEBUG
    @ObservationIgnored fileprivate var pauseRefreshForDebug = false
    #endif

    // MARK: Derived state

    var sites: [Site] { snapshot.sites }
    var serverRunning: Bool { snapshot.serverRunning }
    var isBusy: Bool { busy != nil }
    var trustEnabled: Bool { snapshot.trust == .enabled }
    var selectedSite: Site? { sites.first { $0.address == selection } }
    var addresses: [String] { sites.map(\.address) }

    var isFiltering: Bool { !filter.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Sites matching the filter by address, folder, or the name of their group.
    var visibleSites: [Site] {
        let query = filter.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return sites }
        return sites.filter {
            $0.address.contains(query) || $0.folder.lowercased().contains(query)
                || (groups.group(of: $0.address)?.name.lowercased().contains(query) ?? false)
        }
    }

    func site(_ address: String) -> Site? { sites.first { $0.address == address } }

    // MARK: Groups

    var sidebarSections: SiteGroups.Sections { groups.sections(for: visibleSites.map(\.address)) }
    var sortedGroups: [SiteGroup] { groups.sections(for: []).groups.map(\.group) }
    var groupSuggestion: SiteGroups.Suggestion? { groups.suggestions(for: addresses).first }

    func moveSite(_ address: String, to groupID: UUID?) {
        groups.assign(address, to: groupID)
    }

    /// Sites dragged onto a group, or onto Other Sites when `groupID` is nil. Anything that isn't
    /// a site's address (text dragged in from another app) is ignored.
    @discardableResult
    func dropSites(_ addresses: [String], on groupID: UUID?) -> Bool {
        let moving = addresses.filter { site($0) != nil && groups.group(of: $0)?.id != groupID }
        moving.forEach { moveSite($0, to: groupID) }
        return !moving.isEmpty
    }

    func promptNewGroup(assigning address: String? = nil) {
        showGroupNameDialog(.new(assigning: address), draft: "")
    }

    func promptRenameGroup(_ group: SiteGroup) {
        showGroupNameDialog(.rename(group.id), draft: group.name)
    }

    private func showGroupNameDialog(_ prompt: GroupNamePrompt, draft: String) {
        groupNamePrompt = prompt
        groupNameDraft = draft
        if case .rename = prompt { groupNameDialogIsRename = true } else { groupNameDialogIsRename = false }
        // Shown a moment after the draft is set; an alert's text field ignores text set in the
        // same update that presents it, and a rename would open with an empty field.
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            groupNameDialogShown = true
        }
    }

    func commitGroupName() {
        let trimmed = groupNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let groupName = trimmed.isEmpty ? String(localized: "Untitled Group", comment: "Name given to a sidebar group left unnamed.") : trimmed
        switch groupNamePrompt {
        case .new(let address):
            groups.createGroup(named: groupName, sites: address.map { [$0] } ?? [])
        case .rename(let id):
            groups.rename(id, to: groupName)
        case nil:
            break
        }
        groupNamePrompt = nil
    }

    func cancelGroupName() {
        groupNamePrompt = nil
    }

    func deleteGroup(_ group: SiteGroup) {
        groups.delete(group.id)
    }

    func setGroup(_ group: SiteGroup, expanded: Bool) {
        groups.setCollapsed(!expanded, for: group.id)
    }

    func applyGroupSuggestion(_ suggestion: SiteGroups.Suggestion) {
        groups.createGroup(named: suggestion.name, sites: suggestion.sites)
    }

    func dismissGroupSuggestion(_ suggestion: SiteGroups.Suggestion) {
        groups.dismiss(suggestion)
    }

    func status(of site: Site) -> SiteStatus {
        SiteStatus(site: site, serverRunning: serverRunning)
    }

    var unroutedCount: Int { serverRunning ? sites.filter { !$0.isRouted }.count : 0 }
    var problemSites: [Site] { sites.filter { status(of: $0).hasProblem } }
    var phpLabel: String { snapshot.activePHP.map { "PHP \($0)" } ?? "PHP" }

    var serverTitle: String {
        if isBusy { return String(localized: "Working…") }
        if !serverRunning { return String(localized: "Stopped") }
        return unroutedCount > 0 ? String(localized: "Needs repair") : String(localized: "Running")
    }

    var serverPillText: String {
        if let busy { return busy.text }
        if !serverRunning { return String(localized: "Stopped") }
        return unroutedCount > 0 ? String(localized: "Running · needs repair") : String(localized: "Running · \(phpLabel)", comment: "Server status in the toolbar. The placeholder is “PHP 8.4”.")
    }

    var footerText: String {
        guard !sites.isEmpty else { return "" }
        return Phrases.footer(siteCount: sites.count, problems: problemSites.count)
    }

    // MARK: Version match

    static let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"

    /// The app's version names the Patchy release it was made for; anything else may misbehave.
    var compatibility: PatchyCompatibility {
        PatchyCompatibility.check(appVersion: Self.appVersion, patchyVersion: snapshot.patchyVersion)
    }

    static let patchyUpgradeCommand = "brew upgrade joeworkman/patchy/patchy"

    func copyPatchyUpgradeCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Self.patchyUpgradeCommand, forType: .string)
    }

    // MARK: Loading

    /// True inside the unit-test host. The app then stays idle: no polling and no Sparkle.
    static let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        || ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil

    func launch() {
        guard pollTask == nil, !Self.isRunningTests else { return }
        _ = updater
        groups = groupStore.load()
        loadSavedShares()
        remote.launch()
        // Links shouldn't outlive the app. Patchy stops cloudflared when asked. They stay saved,
        // so with Open at Login on they come back next time.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopAllSharing(forget: false) }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSoon() }
        }
        pollTask = Task { [weak self] in
            await self?.detect()
            #if DEBUG
            self?.applyDebugLaunchState()
            #endif
            var waited = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                waited += 1
                if waited >= self.pollInterval, self.phase == .ready, !self.isBusy {
                    waited = 0
                    await self.refresh()
                }
            }
        }
    }

    /// Seconds between reads. Each read runs `patchy status` and `list`, which take a few seconds
    /// of work, so they run often only while someone is looking.
    private var pollInterval: Int { NSApp.isActive || panelVisible || remoteKeepsFresh ? 3 : 30 }

    private func refreshSoon() {
        guard phase == .ready, !isBusy else { return }
        Task { await refresh() }
    }

    func detect() async {
        switch PatchyEnvironment.detect() {
        case .ready(var environment):
            #if DEBUG
            if let path = UserDefaults.standard.string(forKey: "PatchyDebugPatchyPath") {
                environment.patchyOverride = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            }
            #endif
            client = PatchyClient(environment: environment)
            await refresh()
            phase = .ready
        case .missingPatchy:
            client = nil
            phase = .notInstalled(homebrewMissing: false)
        case .missingHomebrew:
            client = nil
            phase = .notInstalled(homebrewMissing: true)
        }
    }

    func checkAgain() {
        guard !recheckInProgress else { return }
        recheckInProgress = true
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            await detect()
            recheckInProgress = false
        }
    }

    func refresh() async {
        guard let client else { return }
        #if DEBUG
        if pauseRefreshForDebug { return }
        #endif
        refreshCount += 1
        let count = refreshCount
        let read = await client.snapshot()
        guard count == refreshCount else { return }
        guard let fresh = read else {
            // Patchy couldn't say, as an older one without --json can't. Keep what's shown; the
            // version banner explains when it's the wrong Patchy.
            let version = await client.version()?.version
            if version != snapshot.patchyVersion { snapshot.patchyVersion = version }
            return
        }
        if fresh != snapshot { snapshot = fresh }
        let serverWasDown = serverSeenDown
        serverSeenDown = !snapshot.serverRunning
        for address in Self.sharesToStop(Array(shareSessions.keys), snapshot: snapshot, serverWasDown: serverWasDown) {
            stopSharing(address)
        }
        for address in shares.keys where shareSessions[address] == nil && site(address) == nil {
            shares[address] = nil
            failedShareModes[address] = nil
        }
        if snapshot.serverRunning {
            for address in savedShares.keys where site(address) == nil && pendingRestores[address] == nil {
                saveShare(address, nil)
            }
        }
        restorePendingShares()
        if selection == nil || !sites.contains(where: { $0.address == selection }) {
            selection = sites.first?.address
        }
    }

    var environment: PatchyEnvironment? { client?.environment }

    /// mkcert's root certificate, for Patchy Remote's in-app browser. Nil without Patchy.
    func localCARootCertificate() async -> Data? {
        await client?.localCARootCertificate()
    }

    // MARK: Running commands

    private typealias CommandBody = @Sendable (PatchyClient, AskpassServer?, @escaping PatchyClient.Output) async -> CommandResult

    /// Runs one changing command at a time, showing what it's doing and re-reading state when it ends.
    /// With `--json` Patchy reports no progress, only its result, so each change shows one step.
    /// `steps` shows a longer list with `step` as the current one; `refresh: false` skips re-reading
    /// Patchy's state when the command didn't change it (Composer).
    private func runTask(step: String, steps: [String]? = nil, refresh shouldRefresh: Bool = true, password: String? = nil,
                         _ body: @escaping CommandBody) async -> CommandResult {
        guard let client, busy == nil else { return CommandResult(exitCode: -1, output: "") }
        busy = Busy(steps: steps ?? [step], index: steps?.firstIndex(of: step) ?? 0)
        banner = nil
        sessionPassword = password

        let askpass = try? AskpassServer { [weak self] _ in
            await self?.passwordForSudo() ?? nil
        }
        let result = await body(client, askpass, { _ in })
        askpass?.stop()
        sessionPassword = nil
        if passwordPrompt != nil { cancelPasswordPrompt() }
        if shouldRefresh { await refresh() }
        busy = nil
        return result
    }

    // MARK: Passwords

    private func passwordForSudo() async -> String? {
        if let sessionPassword { return sessionPassword }
        if refusesPasswordPrompts {
            passwordWasRefused = true
            return nil
        }
        openMainWindow?()
        return await withCheckedContinuation { continuation in
            passwordContinuation = continuation
            passwordPrompt = PasswordPrompt()
        }
    }

    func submitPassword(_ password: String) {
        guard passwordPrompt != nil, passwordPrompt?.checking == false else { return }
        passwordPrompt?.checking = true
        passwordPrompt?.error = nil
        Task {
            switch await PasswordCheck.validate(password) {
            case .valid:
                sessionPassword = password
                passwordPrompt = nil
                passwordContinuation?.resume(returning: password)
                passwordContinuation = nil
            case .wrong:
                passwordPrompt = PasswordPrompt(error: String(localized: "That doesn’t match your Mac password. Try again.", comment: "Shown under a password field."))
            case .notAllowed:
                passwordPrompt = PasswordPrompt(error: String(localized: "This Mac account isn’t allowed to make this change. Use an administrator account.", comment: "Shown under a password field."))
            }
        }
    }

    func cancelPasswordPrompt() {
        passwordPrompt = nil
        passwordContinuation?.resume(returning: nil)
        passwordContinuation = nil
    }

    // MARK: Password-free mode

    /// Changes that touch routing are offered password-free setup first, as the design asks.
    private func requireTrust(for action: PendingAction) -> Bool {
        if trustEnabled || trustDeclined { return true }
        pendingAction = action
        trustStep = .explain
        trustError = nil
        sheet = .trust
        openMainWindow?()
        return false
    }

    func openTrustSetup() {
        pendingAction = nil
        trustStep = .explain
        trustError = nil
        sheet = .trust
        openMainWindow?()
    }

    var trustIsUpdate: Bool { snapshot.trust == .outdated }
    var trustHasPendingAction: Bool { pendingAction != nil }

    /// Not Now on the offer that came before a change carries on with that change; macOS then
    /// asks for the Mac password.
    func dismissTrust() {
        let pending = pendingAction
        pendingAction = nil
        sheet = pending == .add ? .add : nil
        guard let pending else { return }
        trustDeclined = true
        run(pending)
    }

    func submitTrustPassword(_ password: String) {
        guard trustStep == .password else { return }
        trustStep = .working
        trustError = nil
        Task {
            switch await PasswordCheck.validate(password) {
            case .wrong:
                trustError = String(localized: "That doesn’t match your Mac password. Try again.", comment: "Shown under a password field.")
                trustStep = .password
                return
            case .notAllowed:
                trustError = String(localized: "This Mac account isn’t allowed to set this up. Use an administrator account.", comment: "Shown under a password field.")
                trustStep = .password
                return
            case .valid:
                break
            }
            let result = await runTask(step: String(localized: "Setting up password-free mode…", comment: "Progress step shown while a change runs."), password: password) { client, askpass, output in
                guard let askpass else { return CommandResult(exitCode: -1, output: "Could not prepare the password helper.") }
                return await client.setUpTrust(askpass: askpass, onOutput: output)
            }
            guard trustEnabled else {
                pendingAction = nil
                let message: String
                if result.errorCode == PatchyError.unsafePath {
                    message = String(localized: "Patchy can’t set this up safely on this Mac, so nothing was changed. You can keep using the app; it will ask for your Mac password when a change needs it.", comment: "Message in an error sheet.")
                } else if result.errorCode == PatchyError.terminalRequired {
                    // sudo wouldn't take the password from the app. Terminal always works.
                    message = String(localized: "Your Mac wouldn’t let the app pass your password along. You can turn on password-free mode yourself instead: open Terminal (in Applications > Utilities), type patchy trust, press Return and enter your Mac password. Then come back here.", comment: "Message in an error sheet.")
                } else {
                    message = String(localized: "Nothing was changed. Show Details has the exact message from Patchy.", comment: "Message in an error sheet.")
                }
                sheet = .error(ErrorInfo(title: String(localized: "Couldn’t set up password-free mode", comment: "Title of an error sheet."), message: message, details: result.details))
                return
            }
            trustStep = .done
            try? await Task.sleep(for: .milliseconds(900))
            let pending = pendingAction
            pendingAction = nil
            sheet = pending == .add ? .add : nil
            if let pending { run(pending) }
        }
    }

    private func run(_ action: PendingAction) {
        switch action {
        case .start: start()
        case .stop: stop()
        case .restart: restart()
        case .add: submitAdd()
        case .remove(let address): confirmRemove(address)
        case .folder(let address, let path): saveFolder(for: address, path: path)
        case .php(let version): switchPHP(to: version)
        }
    }

    // MARK: Server

    func start() {
        guard !isBusy, requireTrust(for: .start) else { return }
        Task { if let failure = await performStart() { sheet = .error(failure) } }
    }

    // The perform… functions carry out a change without asking anything or showing a sheet, and
    // answer what the error sheet would say (nil when it worked). The window's actions wrap them
    // with confirmations and sheets; Patchy Remote calls them directly.

    func performStart() async -> ErrorInfo? {
        let result = await runTask(step: String(localized: "Starting the server…", comment: "Progress step shown while a change runs.")) { client, askpass, output in
            await client.start(askpass: askpass, onOutput: output)
        }
        return serverRunning ? nil : Self.startFailure(result)
    }

    func stop() {
        guard !isBusy, requireTrust(for: .stop) else { return }
        Task { if let failure = await performStop() { sheet = .error(failure) } }
    }

    func performStop() async -> ErrorInfo? {
        let real = sites.filter(\.isRealAddress).map(\.address)
        stopAllSharing()
        let result = await runTask(step: String(localized: "Stopping the server…", comment: "Progress step shown while a change runs.")) { client, askpass, output in
            await client.stop(askpass: askpass, onOutput: output)
        }
        if serverRunning {
            return ErrorInfo(title: String(localized: "The server didn’t stop", comment: "Title of an error sheet."),
                             message: String(localized: "It’s still running and your sites still open. Try again, or look at Show Details.", comment: "Message in an error sheet."),
                             details: result.details)
        }
        if !real.isEmpty { banner = Banner(severity: .info, text: Phrases.liveAgain(real)) }
        return nil
    }

    func restart() {
        guard !isBusy, requireTrust(for: .restart) else { return }
        Task { if let failure = await performRestart() { sheet = .error(failure) } }
    }

    func performRestart() async -> ErrorInfo? {
        let neededRepair = unroutedCount > 0
        let result = await runTask(step: String(localized: "Restarting the server…", comment: "Progress step shown while a change runs.")) { client, askpass, output in
            await client.restart(askpass: askpass, onOutput: output)
        }
        if !serverRunning { return Self.startFailure(result) }
        if neededRepair, unroutedCount == 0 {
            banner = Banner(severity: .ok, text: String(localized: "Repaired. Every address points at this Mac again.", comment: "Banner under the toolbar."))
        } else if unroutedCount > 0 {
            return ErrorInfo(title: String(localized: "Some addresses still aren’t pointing at this Mac", comment: "Title of an error sheet."),
                             message: String(localized: "The server restarted, but it couldn’t update where your addresses point. Try Repair again.", comment: "Message in an error sheet."),
                             details: result.details)
        }
        return nil
    }

    func stopThenStart() {
        guard !isBusy else { return }
        sheet = nil
        Task {
            let result = await runTask(step: String(localized: "Starting the server…", comment: "Progress step shown while a change runs.")) { client, askpass, output in
                _ = await client.stop(askpass: askpass, onOutput: output)
                return await client.start(askpass: askpass, onOutput: output)
            }
            if !serverRunning { sheet = .error(Self.startFailure(result, offerReset: false)) }
        }
    }

    static func startFailure(_ result: CommandResult, offerReset: Bool = true) -> ErrorInfo {
        if result.errorCode == PatchyError.serviceStuck, offerReset {
            return ErrorInfo(title: String(localized: "The server is stuck", comment: "Title of an error sheet."),
                             message: String(localized: "The background service that runs the server didn’t respond. Stopping and starting it again resets it.", comment: "Message in an error sheet."),
                             details: result.details, recovery: .stopThenStart)
        }
        if result.errorCode == PatchyError.portInUse {
            return ErrorInfo(title: String(localized: "Another app is using the web ports", comment: "Title of an error sheet."),
                             message: Phrases.portsInUse(holders: portHolders(in: result.result?.details ?? "")),
                             details: result.details)
        }
        return ErrorInfo(title: String(localized: "The server didn’t start", comment: "Title of an error sheet."),
                         message: String(localized: "Your sites won’t open until it’s running. Show Details has the exact message from Patchy.", comment: "Message in an error sheet."),
                         details: result.details)
    }

    /// The apps holding the web ports, from the `lsof` table Patchy puts in `port_in_use`'s details:
    /// a COMMAND header, then one indented row per app.
    static func portHolders(in details: String) -> [String] {
        let lines = details.split(whereSeparator: \.isNewline)
        guard let header = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("COMMAND ") }) else { return [] }
        var holders: [String] = []
        for line in lines[(header + 1)...] {
            guard line.hasPrefix("  "), let name = line.split(whereSeparator: \.isWhitespace).first else { break }
            if !holders.contains(String(name)) { holders.append(String(name)) }
        }
        return holders
    }

    // MARK: Sites

    func openAdd(name: String = "", folder: URL? = nil) {
        guard !isBusy, phase == .ready else { return }
        add = AddDraft(name: name, folder: folder)
        add.tcms = TotalCMSOptions.saved(in: settings)
        sheet = .add
        openMainWindow?()
    }

    /// The Settings switch that adds "Install Total CMS 3" to New Site. On by default.
    static let offerTotalCMSKey = "OfferTotalCMS"
    static let offerTotalCMSDefault = true

    /// Debug builds show the Total CMS option with `-PatchyDebugTCMS YES`, without changing the setting.
    var debugOffersTotalCMS: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "PatchyDebugTCMS")
        #else
        false
        #endif
    }

    private var fakeAdd: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "PatchyDebugFakeAdd")
        #else
        false
        #endif
    }

    func submitAdd() {
        guard !isBusy, add.canSubmit(existing: addresses, activePHP: snapshot.activePHP),
              add.folder != nil, add.siteFolder != nil else { return }
        guard requireTrust(for: .add) else { return }
        let draft = add
        let steps = addSteps(for: draft)
        add.steps = steps
        add.phase = .progress
        sheet = .add
        Task {
            let outcome = await performAdd(draft, opensTotalCMS: true) { self.add.totalCMSInstalled = true }
            switch outcome {
            case .added(let address, let failure):
                selection = address
                revealSelection += 1
                tab = .overview
                filter = ""
                add = AddDraft()
                sheet = failure.map { .error($0) }
            case .failed(let index, let message, let details, let needsSetup):
                add.failedIndex = index
                add.errorMessage = message
                add.errorDetails = details
                add.needsSetup = needsSetup
                add.phase = .error
                sheet = .add
            }
        }
    }

    enum AddOutcome: Equatable {
        /// The site exists. `failure` is set when the server isn't running afterwards.
        case added(address: String, failure: ErrorInfo?)
        /// Nothing was added; the sheet's error step shows this.
        case failed(index: Int, message: String, details: String, needsSetup: Bool)
    }

    private func composerMissing(for draft: AddDraft) -> Bool {
        draft.installTotalCMS && !draft.skipsInstall && !(environment?.composerInstalled ?? false) && !fakeAdd
    }

    func addSteps(for draft: AddDraft) -> [String] {
        draft.steps(composerMissing: composerMissing(for: draft))
    }

    /// Adds the site a draft describes, installing Total CMS first when it asks for that.
    /// `onTotalCMSInstalled` runs once the install worked, so a retry only adds the site.
    func performAdd(_ draft: AddDraft, opensTotalCMS: Bool, onTotalCMSInstalled: @escaping () -> Void = {}) async -> AddOutcome {
        guard let projectFolder = draft.folder, let folder = draft.siteFolder else {
            return .failed(index: 0, message: Self.addFailureMessage(code: nil), details: "", needsSetup: false)
        }
        let address = draft.finalAddress
        let includeWWW = draft.offersWWW && draft.includeWWW
        let installsTotalCMS = draft.installTotalCMS && !draft.skipsInstall
        let composerMissing = composerMissing(for: draft)
        let steps = draft.steps(composerMissing: composerMissing)
        let step = steps[steps.count - 1]
        if installsTotalCMS {
            if let failure = await installTotalCMS(into: projectFolder, options: draft.tcms, steps: steps, composerMissing: composerMissing) {
                return failure
            }
            onTotalCMSInstalled()
        }
        let usedTotalCMS = draft.installTotalCMS || draft.totalCMSInstalled
        let frontendUnbuilt = usedTotalCMS && draft.tcms.layout == .root && draft.tcms.frontend && !(environment?.nodeInstalled ?? true)
        let result = await runTask(step: step, steps: steps) { client, askpass, output in
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "PatchyDebugFakeAdd") {
                try? await Task.sleep(for: .seconds(3))
                return CommandResult(exitCode: 0, output: "")
            }
            #endif
            return await client.addSite(address: address, folder: folder.path, includeWWW: includeWWW,
                                        askpass: askpass, onOutput: output)
        }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "PatchyDebugFakeAdd"), var fake = snapshot.sites.first {
            // Pretend the site now exists, so the real success path runs without touching Patchy.
            pauseRefreshForDebug = true
            fake.address = address
            snapshot.sites = (snapshot.sites + [fake]).sorted { $0.address < $1.address }
        }
        #endif
        guard sites.contains(where: { $0.address == address }) else {
            return .failed(index: steps.count - 1, message: Self.addFailureMessage(code: result.errorCode),
                           details: "$ patchy add \(address) \(folder.path)\n" + result.details,
                           needsSetup: result.errorCode == PatchyError.setupRequired)
        }
        if let groupID = draft.groupID { groups.assign(address, to: groupID) }
        guard serverRunning else {
            var failure = Self.startFailure(result)
            failure.title = String(localized: "\(address) was added, but the server isn’t running", comment: "Title of an error sheet.")
            return .added(address: address, failure: failure)
        }
        if frontendUnbuilt {
            banner = Banner(severity: .ok, text: String(localized: "\(address) is ready. Total CMS’s frontend tools are installed but not built, because Node isn’t on this Mac. You can build them later.", comment: "Banner under the toolbar."), openAddress: address)
        } else {
            banner = Banner(severity: .ok, text: String(localized: "\(address) is ready. Its folder is \(folder.displayPath).", comment: "Banner under the toolbar."), openAddress: address)
        }
        // Total CMS's setup wizard runs the first time the site is opened.
        if usedTotalCMS, opensTotalCMS, !fakeAdd, let site = site(address) { openInBrowser(site) }
        return .added(address: address, failure: nil)
    }

    /// Installs Composer if needed, then Total CMS 3 into the empty project folder. Returns the
    /// failure when either fails; no site is added then.
    private func installTotalCMS(into folder: URL, options: TotalCMSOptions, steps: [String], composerMissing: Bool) async -> AddOutcome? {
        guard let environment else { return .failed(index: 0, message: Self.addFailureMessage(code: nil), details: "", needsSetup: false) }
        let fake = fakeAdd
        if composerMissing {
            let result = await runTask(step: steps[0], steps: steps, refresh: false) { client, _, output in
                await client.installComposer(onOutput: output)
            }
            guard environment.composerInstalled else {
                return .failed(index: 0, message: String(localized: "Composer couldn’t be installed, so nothing was changed. Show Details has the exact message from Homebrew."),
                               details: "$ brew install composer\n" + result.output, needsSetup: false)
            }
        }
        let index = composerMissing ? 1 : 0
        let command = ComposerCommand.createProject(folder: folder, options: options, php: snapshot.activePHP ?? "", in: environment)
        if !fake { ProjectFolder.removeFinderLeftovers(folder) }
        let result = await runTask(step: steps[index], steps: steps, refresh: false) { client, _, output in
            if fake {
                try? await Task.sleep(for: .seconds(2))
                return CommandResult(exitCode: 0, output: "")
            }
            return await client.run(command, onOutput: output)
        }
        guard fake || options.installSucceeded(result, in: folder) else {
            return .failed(index: index, message: String(localized: "Total CMS couldn’t be installed, so the site wasn’t added. The folder was left as it is so you can look inside; empty it or choose another before trying again."),
                           details: command.displayLine + "\n" + result.output, needsSetup: false)
        }
        return nil
    }

    /// Runs `patchy setup`, which Patchy 1.4.1+ requires before `add`, then adds the site again.
    func finishSetupAndAdd() {
        guard !isBusy, add.needsSetup else { return }
        let step = String(localized: "Finishing Patchy’s setup", comment: "Progress step shown while a change runs.")
        add.needsSetup = false
        add.steps = [step]
        add.phase = .progress
        sheet = .add
        Task {
            let result = await runTask(step: step) { client, askpass, output in
                guard let askpass else { return CommandResult(exitCode: -1, output: "") }
                return await client.runSetup(askpass: askpass, onOutput: output)
            }
            if result.succeeded {
                submitAdd()
            } else {
                add.failedIndex = 0
                add.errorDetails = "$ patchy setup\n" + result.output
                add.errorMessage = String(localized: "Patchy’s setup didn’t finish, so the site wasn’t added. Your other sites are fine; Show Details has the exact message from Patchy.")
                add.phase = .error
                sheet = .add
            }
        }
    }

    static func addFailureMessage(code: String?) -> String {
        switch code {
        case PatchyError.setupRequired:
            String(localized: "Patchy hasn’t finished setting up on this Mac, so nothing was added. Finish Setup completes it, then adds the site.")
        case PatchyError.configInvalid:
            String(localized: "The setup check found a problem, so Patchy undid every step. Nothing was added and your other sites are fine.")
        case PatchyError.siteExists:
            String(localized: "A site with this address already exists, so nothing was changed.")
        case PatchyError.hostsUpdateFailed, PatchyError.sudoRequired, PatchyError.cancelled:
            String(localized: "Patchy couldn’t point the address at this Mac, so nothing was created. Your other sites are fine.")
        default:
            String(localized: "Something stopped the setup partway. Your other sites are fine; Show Details has the exact message from Patchy.")
        }
    }

    func askRemove(_ address: String? = nil) {
        guard !isBusy, phase == .ready, let target = address ?? selection else { return }
        sheet = .remove(target)
    }

    func confirmRemove(_ address: String) {
        guard !isBusy, requireTrust(for: .remove(address)) else { return }
        sheet = nil
        let index = sites.firstIndex { $0.address == address } ?? 0
        Task {
            if let failure = await performRemove(address) {
                sheet = .error(failure)
            } else {
                selection = sites.isEmpty ? nil : sites[min(index, sites.count - 1)].address
                tab = .overview
            }
        }
    }

    func performRemove(_ address: String) async -> ErrorInfo? {
        stopSharing(address)
        let result = await runTask(step: String(localized: "Removing \(address)…", comment: "Progress step shown while a change runs.")) { client, askpass, output in
            await client.removeSites([address], askpass: askpass, onOutput: output)
        }
        if sites.contains(where: { $0.address == address }) {
            return ErrorInfo(title: String(localized: "Couldn’t remove \(address)", comment: "Title of an error sheet."),
                             message: String(localized: "The site is still set up exactly as it was. Show Details has the exact message from Patchy.", comment: "Message in an error sheet."),
                             details: result.details)
        }
        groups.remove(address)
        banner = Banner(severity: .ok, text: String(localized: "\(address) was removed. Its folder is still in place.", comment: "Banner under the toolbar."))
        return nil
    }

    func openFolderEdit() {
        guard !isBusy, let selection else { return }
        folderDraft = nil
        sheet = .folder(selection)
    }

    func saveFolder(for address: String, path: String) {
        guard !isBusy else { return }
        // Patchy restarts only a running server, and only the restart touches routing.
        if serverRunning, !requireTrust(for: .folder(address: address, path: path)) { return }
        sheet = nil
        Task { if let failure = await performChangeFolder(of: address, to: path) { sheet = .error(failure) } }
    }

    /// Whether changing a site's folder needs password-free mode: only the restart touches routing.
    var folderChangeTouchesRouting: Bool { serverRunning }

    func performChangeFolder(of address: String, to path: String) async -> ErrorInfo? {
        let restart = serverRunning
        let result = await runTask(step: String(localized: "Pointing \(address) at the new folder…", comment: "Progress step shown while a change runs.")) { client, askpass, output in
            await client.changeFolder(of: address, to: path, askpass: askpass, onOutput: output)
        }
        let display = (path as NSString).abbreviatingWithTildeInPath
        guard sites.first(where: { $0.address == address })?.folder == path else {
            return ErrorInfo(title: String(localized: "Couldn’t change the folder for \(address)", comment: "Title of an error sheet."),
                             message: String(localized: "The setup check found a problem, so the site still uses its previous folder. Nothing else changed.", comment: "Message in an error sheet."),
                             details: result.details)
        }
        if restart, !serverRunning {
            var failure = Self.startFailure(result)
            failure.title = String(localized: "The folder changed, but the server isn’t running", comment: "Title of an error sheet.")
            return failure
        }
        banner = Banner(severity: .ok, text: String(localized: "\(address) now serves files from \(display).", comment: "Banner under the toolbar."))
        return nil
    }

    // MARK: Certificates and PHP    // MARK: Certificates and PHP

    func askRefreshCertificates() {
        guard !isBusy else { return }
        sheet = .refreshCertificates
        openMainWindow?()
    }

    func refreshCertificates() {
        guard !isBusy else { return }
        sheet = nil
        Task { if let failure = await performRefreshCertificates() { sheet = .error(failure) } }
    }

    func performRefreshCertificates() async -> ErrorInfo? {
        let count = sites.count
        let result = await runTask(step: Phrases.makingCertificates(siteCount: count)) { client, askpass, output in
            await client.refreshCertificates(askpass: askpass, onOutput: output)
        }
        if sites.contains(where: { status(of: $0).certificateNeedsRefresh }) || !result.succeeded {
            return ErrorInfo(title: String(localized: "Couldn’t refresh certificates", comment: "Title of an error sheet."),
                             message: String(localized: "Some sites may still show a browser warning. If you cancelled a password prompt, try again and enter your Mac password.", comment: "Message in an error sheet."),
                             details: result.details)
        }
        banner = Banner(severity: .ok, text: String(localized: "Certificates refreshed. If a browser still shows a warning, quit and reopen it.", comment: "Banner under the toolbar."))
        return nil
    }

    func switchPHP(to version: String) {
        guard !isBusy, version != snapshot.activePHP else { return }
        Task {
            if let failure = await performSwitchPHP(to: version) {
                openMainWindow?()
                sheet = .error(failure)
            }
        }
    }

    func performSwitchPHP(to version: String) async -> ErrorInfo? {
        let result = await runTask(step: String(localized: "Switching every site to PHP \(version)…", comment: "Progress step shown while a change runs.")) { client, askpass, output in
            await client.switchPHP(to: version, askpass: askpass, onOutput: output)
        }
        if snapshot.activePHP == version, serverRunning {
            banner = Banner(severity: .ok, text: String(localized: "Every site now runs on PHP \(version).", comment: "Banner under the toolbar."))
            return nil
        }
        return ErrorInfo(title: String(localized: "Couldn’t switch to PHP \(version)", comment: "Title of an error sheet."),
                         message: snapshot.activePHP.map { String(localized: "Your sites are running on PHP \($0).") } ?? String(localized: "Show Details has the exact message from Patchy."),
                         details: result.details)
    }

    // MARK: Sharing

    enum ShareDecision: Equatable { case start, install, ignore }

    /// Whether a click on Share starts a share, asks to install cloudflared first, or does nothing.
    static func shareDecision(canShare: Bool, serverRunning: Bool, alreadySharing: Bool, cloudflaredInstalled: Bool) -> ShareDecision {
        guard canShare, serverRunning, !alreadySharing else { return .ignore }
        return cloudflaredInstalled ? .start : .install
    }

    /// Shares to end: all of them once the server has been seen stopped twice in a row, otherwise
    /// those whose site is gone. A restart takes the server down for a moment, and one read in that
    /// moment mustn't end shares; the tunnel waits it out.
    static func sharesToStop(_ shared: [String], snapshot: PatchySnapshot, serverWasDown: Bool) -> [String] {
        guard snapshot.serverRunning else { return serverWasDown ? shared.sorted() : [] }
        let present = Set(snapshot.sites.map(\.address))
        return shared.filter { !present.contains($0) }.sorted()
    }

    var canShare: Bool { snapshot.supportsSharing }

    /// The domain Patchy shares at, if one is connected. In Debug, `-PatchyDebugShareDomain` stands in for one.
    var sharingDomain: String? {
        #if DEBUG
        if let domain = UserDefaults.standard.string(forKey: "PatchyDebugShareDomain") { return domain }
        #endif
        return snapshot.sharingDomain
    }

    func isSharing(_ address: String) -> Bool {
        switch shares[address] {
        case .starting?, .sharing?: true
        default: false
        }
    }

    /// Shared sites with a working link, for the menu bar.
    var sharedAddresses: [String] {
        shares.compactMap { address, state in if case .sharing = state { address } else { nil } }.sorted()
    }

    func share(_ site: Site, mode: ShareMode = .standard) {
        guard let client else { return }
        let decision = Self.shareDecision(canShare: canShare, serverRunning: serverRunning,
                                          alreadySharing: shareSessions[site.address] != nil,
                                          cloudflaredInstalled: snapshot.cloudflaredInstalled)
        switch decision {
        case .ignore:
            return
        case .install:
            sheet = .installCloudflared(site.address, mode: mode)
            openMainWindow?()
        case .start:
            let address = site.address
            let session = ShareSession(environment: client.environment, address: address, mode: mode) { [weak self] state in
                MainActor.assumeIsolated { self?.shareChanged(address, state) }
            }
            shareSessions[address] = session
            shares[address] = .starting
            session.start()
        }
    }

    private func shareChanged(_ address: String, _ state: ShareState) {
        switch state {
        case .stopped:
            shareSessions[address] = nil
            stoppingShares.remove(address)
            shares[address] = nil
        case .failed(let failure):
            let mode = shareSessions[address]?.mode ?? .standard
            shareSessions[address] = nil
            stoppingShares.remove(address)
            if failure.code == PatchyError.cloudflaredMissing {
                shares[address] = nil
                sheet = .installCloudflared(address, mode: mode)
                openMainWindow?()
            } else if !retryRestoredShare(address, mode: mode) {
                shareFailed(address, failure, mode: mode)
            }
        case .starting:
            if shareSessions[address] != nil { shares[address] = state }
        case .sharing(let access):
            // A link that comes up after Stop was clicked is on its way down; saving it would
            // bring back a share the person stopped.
            guard let session = shareSessions[address], !stoppingShares.contains(address) else { return }
            shares[address] = state
            saveShare(address, SavedShare.isWorthRestoring(access)
                ? SavedShare(address: address, mode: session.mode, domain: sharingDomain) : nil)
            if restoreAttempts.removeValue(forKey: address) != nil, session.mode.asksForPassword {
                banner = Banner(severity: .info, text: String(localized: "\(address) is shared again, with a new password. Use Copy Address and Password to send it.", comment: "Banner under the toolbar, after Patchy UI opened and shared a site again that it was sharing when it quit. “Copy Address and Password” is a button."))
            }
        }
    }

    /// Reads the saved shares. They're started again only when Patchy UI opens at login (Settings ›
    /// General); otherwise the list starts empty.
    private func loadSavedShares() {
        #if DEBUG
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "PatchyDebugDemo") || defaults.string(forKey: "PatchyDebugShare") != nil {
            shareSavingDisabled = true
            return
        }
        // A Debug build shares Application Support with the installed app but isn't the login
        // item, so it leaves the file alone unless asked to restore.
        let forced = defaults.bool(forKey: "PatchyDebugRestoreShares")
        if !forced {
            shareSavingDisabled = true
            return
        }
        #else
        let forced = false
        #endif
        guard forced || SMAppService.mainApp.status == .enabled, restoresShares else {
            shareStore.save([])
            return
        }
        for share in shareStore.load() { savedShares[share.address] = share }
        pendingRestores = savedShares
    }

    /// The Settings switch under Open at Login: share sites again when the app opens. On by default.
    static let restoreSharesKey = "RestoreShares"
    static let restoreSharesDefault = true

    private var restoresShares: Bool {
        settings.object(forKey: Self.restoreSharesKey) as? Bool ?? Self.restoreSharesDefault
    }

    /// The switch was flipped. Off forgets the file and anything still waiting to start; on writes
    /// the shares running now, so they come back next time.
    func restoreSharesChanged() {
        guard !shareSavingDisabled else { return }
        if restoresShares {
            shareStore.save(Array(savedShares.values))
        } else {
            shareStore.save([])
            pendingRestores = [:]
        }
    }

    /// Keeps the list in memory either way, so turning the switch on later can save what's shared;
    /// the file is written only while the switch is on.
    private func saveShare(_ address: String, _ share: SavedShare?) {
        guard savedShares[address] != share, !shareSavingDisabled else { return }
        savedShares[address] = share
        if restoresShares { shareStore.save(Array(savedShares.values)) }
    }

    /// Starts saved shares again once Patchy reports the server running. Called after every read.
    private func restorePendingShares() {
        for (address, saved) in pendingRestores.sorted(by: { $0.key < $1.key }) {
            switch ShareRestore.decision(for: saved, snapshot: snapshot, domain: sharingDomain) {
            case .wait:
                continue
            case .forget:
                pendingRestores[address] = nil
                saveShare(address, nil)
            case .start:
                pendingRestores[address] = nil
                guard shareSessions[address] == nil, let site = site(address) else { continue }
                restoreAttempts[address] = 1
                share(site, mode: saved.mode)
            }
        }
    }

    /// A restored share that failed tries again after a pause, showing as starting meanwhile.
    /// Returns false once it has run out of tries, so the failure is shown as usual.
    private func retryRestoredShare(_ address: String, mode: ShareMode) -> Bool {
        guard let attempt = restoreAttempts[address] else { return false }
        guard let delay = ShareRestore.retryDelay(afterAttempt: attempt) else {
            restoreAttempts[address] = nil
            return false
        }
        restoreAttempts[address] = attempt + 1
        shares[address] = .starting
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, self.restoreAttempts[address] != nil, self.shareSessions[address] == nil else { return }
            // Read Patchy again and repeat the restore check, so a retry never shares a site
            // that's gone, or on a domain other than the one it was saved with.
            await self.refresh()
            guard self.restoreAttempts[address] != nil, self.shareSessions[address] == nil else { return }
            let decision = self.savedShares[address].map {
                ShareRestore.decision(for: $0, snapshot: self.snapshot, domain: self.sharingDomain)
            }
            guard decision == .start, let site = self.site(address) else {
                self.restoreAttempts[address] = nil
                self.shares[address] = nil
                if decision == .forget { self.saveShare(address, nil) }
                return
            }
            self.share(site, mode: mode)
        }
        return true
    }

    func shareFailed(_ address: String, _ failure: ShareFailure, mode: ShareMode) {
        shares[address] = .failed(failure)
        failedShareModes[address] = mode
    }

    /// The kind of link Try Again makes: the one that failed, or the default.
    func retryMode(for address: String) -> ShareMode {
        failedShareModes[address] ?? .standard
    }

    /// True while any site is shared or starting to be.
    var hasRunningShares: Bool {
        shares.values.contains { if case .failed = $0 { false } else { $0 != .stopped } }
    }

    /// Change Address…: asks for the name before the domain, then shares at it.
    func askShareName(_ address: String) {
        sheet = .shareName(address)
        openMainWindow?()
    }

    /// Disconnects the sharing domain, so Share makes anonymous links again. Running shares on
    /// the domain would lose their tunnels, so this waits until none are running.
    func disconnectSharingDomain() {
        guard !isBusy, !hasRunningShares, let domain = sharingDomain else { return }
        Task {
            let result = await runTask(step: String(localized: "Disconnecting \(domain)…", comment: "Progress step shown while the sharing domain is disconnected. The placeholder is a domain like example.com.")) { client, _, output in
                await client.resetSharing(onOutput: output)
            }
            if sharingDomain == nil {
                for address in savedShares.keys { saveShare(address, nil) }
                pendingRestores.removeAll()
                restoreAttempts.removeAll()
                banner = (result.result?.warnings.contains { $0.code == PatchyError.tunnelDeleteFailed } ?? false)
                    ? Banner(severity: .warning, text: String(localized: "Disconnected \(domain). Some tunnels are still on Cloudflare; you can delete them in the Cloudflare dashboard under Networks › Tunnels.", comment: "Banner under the toolbar. The placeholder is a domain like example.com. “Networks › Tunnels” is a place in Cloudflare's dashboard."))
                    : Banner(severity: .ok, text: String(localized: "Disconnected \(domain). Share now makes public links on trycloudflare.com.", comment: "Banner under the toolbar. The placeholder is a domain like example.com."))
            } else {
                sheet = .error(ErrorInfo(title: String(localized: "Couldn’t disconnect \(domain)", comment: "Title of an error sheet. The placeholder is a domain like example.com."),
                                         message: String(localized: "Show Details has the exact message from Patchy."),
                                         details: result.details))
            }
        }
    }

    /// Stops a share. `forget` also drops it from the shares started again at the next launch;
    /// only quitting the app keeps them.
    func stopSharing(_ address: String, forget: Bool = true) {
        if forget {
            saveShare(address, nil)
            pendingRestores[address] = nil
        }
        if restoreAttempts.removeValue(forKey: address) != nil, shareSessions[address] == nil {
            // Waiting to try a restored share again: there's nothing running to stop.
            shares[address] = nil
            return
        }
        guard let session = shareSessions[address] else { return }
        stoppingShares.insert(address)
        session.stop()
    }

    func stopAllSharing(forget: Bool = true) {
        for address in shareSessions.keys { stopSharing(address, forget: forget) }
        if forget {
            for address in Array(restoreAttempts.keys) { stopSharing(address) }
        }
    }

    func retryShare(_ address: String) {
        let mode = retryMode(for: address)
        shares[address] = nil
        failedShareModes[address] = nil
        if let site = site(address) { share(site, mode: mode) }
    }

    func dismissShareProblem(_ address: String) {
        if case .failed? = shares[address] { shares[address] = nil }
        failedShareModes[address] = nil
        saveShare(address, nil)
    }

    func showShareProblem(_ address: String) {
        guard case .failed(let failure)? = shares[address] else { return }
        sheet = .error(ErrorInfo(title: String(localized: "Couldn’t share \(address)", comment: "Title of an error sheet."),
                                 message: ShareCopy.problem(failure),
                                 details: failure.details))
    }

    private func access(_ address: String) -> ShareAccess? {
        if case .sharing(let access)? = shares[address] { access } else { nil }
    }

    func copyShareLink(_ address: String) {
        guard let access = access(address) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(access.url.absoluteString, forType: .string)
    }

    func copyShareDetails(_ address: String) {
        guard let access = access(address) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ShareCopy.clientMessage(for: access), forType: .string)
    }

    func installCloudflared(thenShare address: String, mode: ShareMode) {
        guard !isBusy else { return }
        Task {
            if let failure = await performInstallCloudflared() {
                sheet = .error(failure)
                return
            }
            sheet = nil
            if let site = site(address) { share(site, mode: mode) }
        }
    }

    func performInstallCloudflared() async -> ErrorInfo? {
        let result = await runTask(step: String(localized: "Installing cloudflared…", comment: "Progress step shown while a change runs.")) { client, _, output in
            await client.installCloudflared(onOutput: output)
        }
        guard snapshot.cloudflaredInstalled else {
            return ErrorInfo(title: String(localized: "Couldn’t install cloudflared", comment: "Title of an error sheet."),
                             message: String(localized: "Nothing was changed. Show Details has the exact message from Homebrew.", comment: "Message in an error sheet."),
                             details: result.output)
        }
        return nil
    }

    /// The kind of link a site's share is making, or made before it failed.
    func shareMode(for address: String) -> ShareMode? {
        shareSessions[address]?.mode ?? failedShareModes[address]
    }

    // MARK: Composer sites

    static func updateButtonTitle(_ project: ComposerProject) -> String {
        project.usesTotalCMS ? String(localized: "Update Total CMS", comment: "Button in a site's header.")
                             : String(localized: "Update Packages", comment: "Button in a site's header. Runs Composer's update.")
    }

    /// Looks for the site's `composer.json` off the main thread; the header shows Update when there is one.
    func loadComposerProject(for site: Site) async {
        let folder = URL(fileURLWithPath: site.folder)
        let project = await Task.detached { ComposerProject.find(siteFolder: folder) }.value
        composerProjects[site.address] = project
    }

    func updatePackages(_ site: Site) {
        guard !isBusy, composerProjects[site.address] != nil, environment != nil else { return }
        Task { if let failure = await performUpdatePackages(site) { sheet = .error(failure) } }
    }

    /// Runs Composer's update for a site with a composer.json, installing Composer first if needed.
    func performUpdatePackages(_ site: Site) async -> ErrorInfo? {
        guard let project = composerProjects[site.address], let environment else { return nil }
        guard let php = snapshot.activePHP else {
            return ErrorInfo(title: String(localized: "Couldn’t update \(site.address)", comment: "Title of an error sheet."),
                             message: String(localized: "Start the server first, so Patchy UI knows which PHP to update with."),
                             details: "")
        }
        let address = site.address
        let command = ComposerCommand.update(project: project.folder, php: php, in: environment)
        let step = project.usesTotalCMS ? String(localized: "Updating Total CMS and its plugins", comment: "Progress step shown while a change runs.")
                                         : String(localized: "Updating packages", comment: "Progress step shown while a change runs.")
        if !environment.composerInstalled {
            let install = String(localized: "Installing Composer", comment: "Progress step shown while a change runs.")
            let result = await runTask(step: install, steps: [install, step], refresh: false) { client, _, output in
                await client.installComposer(onOutput: output)
            }
            guard environment.composerInstalled else {
                return ErrorInfo(title: String(localized: "Couldn’t install Composer", comment: "Title of an error sheet."),
                                 message: String(localized: "Nothing was changed. Show Details has the exact message from Homebrew.", comment: "Message in an error sheet."),
                                 details: "$ brew install composer\n" + result.output)
            }
        }
        let result = await runTask(step: step, refresh: false) { client, _, output in
            await client.run(command, onOutput: output)
        }
        guard result.succeeded else {
            return ErrorInfo(title: String(localized: "Couldn’t update \(address)", comment: "Title of an error sheet."),
                             message: String(localized: "Nothing else was changed. Show Details has the exact message from Composer."),
                             details: command.displayLine + "\n" + result.output)
        }
        banner = Banner(severity: .ok, text: project.usesTotalCMS
                        ? String(localized: "Total CMS and its plugins are up to date.", comment: "Banner under the toolbar.")
                        : String(localized: "Packages are up to date.", comment: "Banner under the toolbar."))
        return nil
    }

    // MARK: Faster images (libvips)

    /// Asks the active PHP whether it can use libvips. Cheap (one `php -r`), so the overview asks
    /// each time it shows a Total CMS site that has the libvips package.
    func loadImageProcessing() async {
        guard let client, let php = snapshot.activePHP else {
            imageProcessing = nil
            return
        }
        if debugImageProcessing { return }
        let state = await client.imageProcessing(php: php)
        // A switch that finished meanwhile asks again; drop this older answer.
        if snapshot.activePHP == php { imageProcessing = state }
    }

    /// Installs libvips if needed, turns on `ffi.enable` for the active PHP with a file in its
    /// `conf.d`, and restarts a running server so Apache's PHP reads it. Judged by asking PHP again.
    func setUpFasterImages() {
        guard !isBusy, !debugImageProcessing, environment != nil, imageProcessing?.canSetUp == true else { return }
        Task { if let failure = await performSetUpFasterImages() { sheet = .error(failure) } }
    }

    /// Installs libvips if needed, turns on `ffi.enable` for the active PHP and restarts a running
    /// server. Nil when PHP can use libvips afterwards (or nothing could be set up).
    func performSetUpFasterImages() async -> ErrorInfo? {
        guard !debugImageProcessing, let environment, let state = imageProcessing, state.canSetUp else { return nil }
        let install = String(localized: "Installing libvips", comment: "Progress step shown while a change runs. libvips is an image library; keep the name.")
        let enable = String(localized: "Turning on libvips for PHP \(state.php)", comment: "Progress step shown while a change runs. libvips is an image library; keep the name.")
        let restart = String(localized: "Restarting the server…", comment: "Progress step shown while a change runs.")
        let needsInstall = !environment.vipsInstalled
        let needsRestart = serverRunning
        let steps = (needsInstall ? [install] : []) + [enable] + (needsRestart ? [restart] : [])
        let title = String(localized: "Couldn’t set up faster images", comment: "Title of an error sheet.")
        if needsInstall {
            let result = await runTask(step: install, steps: steps, refresh: false) { client, _, output in
                await client.installVips(onOutput: output)
            }
            guard environment.vipsInstalled else {
                return ErrorInfo(title: title,
                                 message: String(localized: "libvips couldn’t be installed, so nothing was changed. Show Details has the exact message from Homebrew.", comment: "Message in an error sheet. libvips is an image library; keep the name."),
                                 details: "$ brew install vips\n" + result.output)
            }
        }
        let written = await runTask(step: enable, steps: steps, refresh: false) { _, _, _ in
            do {
                try state.writeSetting()
                return CommandResult(exitCode: 0, output: "")
            } catch {
                return CommandResult(exitCode: 1, output: error.localizedDescription)
            }
        }
        guard written.succeeded else {
            return ErrorInfo(title: title,
                             message: String(localized: "Patchy UI couldn’t save the PHP setting. Show Details has the exact message.", comment: "Message in an error sheet."),
                             details: "\(state.settingFile()?.path ?? "")\n\(written.output)")
        }
        var restartResult = CommandResult(exitCode: 0, output: "")
        if needsRestart {
            restartResult = await runTask(step: restart, steps: steps) { client, askpass, output in
                await client.restart(askpass: askpass, onOutput: output)
            }
        }
        await loadImageProcessing()
        guard imageProcessing?.ready == true else {
            return ErrorInfo(title: title,
                             message: String(localized: "The setup finished, but PHP still can’t use libvips. Show Details has what PHP reports.", comment: "Message in an error sheet. libvips is an image library; keep the name."),
                             details: (imageProcessing?.summary ?? "") + "\n\n" + restartResult.details)
        }
        banner = Banner(severity: .ok, text: String(localized: "Faster images are on. Total CMS now uses libvips.", comment: "Banner under the toolbar. libvips is an image library; keep the name."))
        return nil
    }

    // MARK: Site shortcuts

    func openInBrowser(_ site: Site) {
        NSWorkspace.shared.open(site.url)
    }

    func copyAddress(_ site: Site) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(site.url.absoluteString, forType: .string)
    }

    func revealFolder(_ site: Site) {
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: site.folder)
    }

    /// Every site as the menu bar panel shows it: a problem's few words, nothing for a healthy site.
    var menuPanelRows: [MenuPanelList.Row] {
        sites.map { site in
            let status = status(of: site)
            return MenuPanelList.Row(address: site.address, severity: status.severity,
                                     note: status.hasProblem ? status.summary : "")
        }
    }

    /// Opens the main window on one site.
    func showSite(_ address: String) {
        selection = address
        revealSelection += 1
        tab = .overview
        filter = ""
        openMainWindow?()
    }

    func showAttention() {
        if let first = problemSites.first {
            selection = first.address
            revealSelection += 1
            tab = .overview
            filter = ""
        }
        openMainWindow?()
    }

    func closeSheet() {
        if sheet == .add, add.phase == .progress { return }
        if sheet == .add { add = AddDraft() }
        sheet = nil
        pendingAction = nil
    }
}

#if DEBUG
extension AppModel {
    /// Made-up sites and groups for screenshots, so nothing real is shown. Nothing is read from or
    /// written to Patchy or the groups file while this is on.
    fileprivate func loadDemoData() {
        pauseRefreshForDebug = true
        groupSavingDisabled = true
        let day: TimeInterval = 86_400
        func site(_ address: String, _ folder: String, www: Bool = false, days: Double = 700) -> Site {
            Site(address: address, aliases: www ? ["www.\(address)"] : [],
                 folder: NSHomeDirectory() + "/" + folder, folderExists: true,
                 certificate: .valid(expires: Date().addingTimeInterval(days * day + 3600)), isRouted: true)
        }
        var demo = PatchySnapshot()
        demo.sites = [
            site("bakery-demo.test", "Websites/bakery-demo.test", www: true, days: 701),
            site("blog.test", "Sites/blog", www: true, days: 655),
            site("brightside-dental.test", "Developer/Clients/Brightside Dental/website/public", www: true, days: 512),
            site("docs.harbor-yoga.test", "Developer/Clients/Harbor Yoga/docs", days: 402),
            site("harbor-yoga.test", "Developer/Clients/Harbor Yoga/public_html", www: true, days: 402),
            site("members.northwind.test", "Developer/Clients/Northwind/members/public", days: 233),
            site("northwind.test", "Developer/Clients/Northwind/site/public", www: true, days: 233),
            site("pet-rescue.test", "Websites/pet-rescue.test", www: true, days: 705),
            site("recipes.test", "Sites/recipes", www: true, days: 12),
            site("shop.northwind.test", "Developer/Clients/Northwind/shop/public", days: 233),
            site("summer-camp.test", "Websites/summer-camp.test", www: true, days: 544),
            site("wordpress-sandbox.test", "Developer/Sandbox/wordpress", www: true, days: 620),
        ].sorted { $0.address < $1.address }
        demo.serverRunning = true
        demo.activePHP = snapshot.activePHP ?? "8.4"
        demo.installedPHP = snapshot.installedPHP
        demo.trust = .enabled
        demo.patchyVersion = snapshot.patchyVersion
        demo.supportsSharing = snapshot.supportsSharing
        demo.sharingDomain = snapshot.sharingDomain
        demo.cloudflaredInstalled = snapshot.cloudflaredInstalled
        snapshot = demo
        var demoGroups = SiteGroups()
        demoGroups.createGroup(named: "Northwind", sites: ["northwind.test", "members.northwind.test", "shop.northwind.test"])
        demoGroups.createGroup(named: "Harbor Yoga", sites: ["harbor-yoga.test", "docs.harbor-yoga.test"])
        groups = demoGroups
        selection = "northwind.test"
    }

    /// Opens the app in a given state for checking layouts, e.g.
    /// `-PatchyDebugSheet add -PatchyDebugName harborcafe.com -PatchyDebugTab errors -PatchyDebugSite mysite.test`.
    /// Nothing here runs a command.
    func applyDebugLaunchState() {
        let defaults = UserDefaults.standard
        switch defaults.string(forKey: "PatchyDebugAppearance") {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        if defaults.bool(forKey: "PatchyDebugDemo") { loadDemoData() }
        if let images = defaults.string(forKey: "PatchyDebugImages") {
            debugImageProcessing = true
            imageProcessing = ImageProcessing(php: snapshot.activePHP ?? "8.5", ffiLoaded: images != "unavailable",
                                              ffiEnable: images == "ready" ? "1" : "preload",
                                              scanFolder: URL(fileURLWithPath: "/tmp/patchy-ui-debug/conf.d"),
                                              vipsInstalled: images == "ready")
        }
        if let site = defaults.string(forKey: "PatchyDebugSite"), addresses.contains(site) { selection = site }
        if let tab = defaults.string(forKey: "PatchyDebugTab").flatMap(DetailTab.init(rawValue:)) { self.tab = tab }
        if defaults.string(forKey: "PatchyDebugPhase") == "notinstalled" { phase = .notInstalled(homebrewMissing: false) }
        if defaults.string(forKey: "PatchyDebugPhase") == "empty" { snapshot.sites = []; selection = nil; pauseRefreshForDebug = true }
        if defaults.bool(forKey: "PatchyDebugGroups") {
            // Turn the first two suggestions into groups, in memory only.
            groupSavingDisabled = true
            for suggestion in groups.suggestions(for: addresses).prefix(2) { applyGroupSuggestion(suggestion) }
        }
        if let address = defaults.string(forKey: "PatchyDebugShare"), addresses.contains(address) {
            // Shows a site as shared without starting anything.
            let name = address.split(separator: ".").first.map(String.init) ?? address
            switch defaults.string(forKey: "PatchyDebugShareState") {
            case "starting": shares[address] = .starting
            case "stable": shares[address] = .sharing(ShareAccess(url: URL(string: "https://\(name).example.com")!, username: "preview", password: "k7Rm-4vQx-92Ld"))
            case "failed": shares[address] = .failed(ShareFailure(code: PatchyError.tunnelFailed, details: "cloudflared stopped before the link was ready:\nERR failed to request quick Tunnel", wasSharing: false))
            default: shares[address] = .sharing(ShareAccess(url: URL(string: "https://quiet-river-banana.trycloudflare.com")!, isTemporary: true))
            }
        }
        switch defaults.string(forKey: "PatchyDebugSheet") {
        case "add":
            let name = defaults.string(forKey: "PatchyDebugName") ?? ""
            add = AddDraft(name: name, folder: URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Websites/\(AddressRules.finalAddress(from: name))"))
            add.tcms = TotalCMSOptions.saved(in: settings)
            sheet = .add
        case "addprogress":
            add = AddDraft(name: "harbor-cafe", phase: .progress, steps: ["Setting up the site"])
            sheet = .add
        case "adderror":
            add = AddDraft(name: "harbor-cafe", phase: .error, errorMessage: Self.addFailureMessage(code: PatchyError.configInvalid), errorDetails: "$ patchy add harbor-cafe.test\nApache rejected harbor-cafe.test's config, so the site was rolled back")
            sheet = .add
        case "addsetup":
            add = AddDraft(name: "harbor-cafe", folder: URL(fileURLWithPath: NSHomeDirectory()), phase: .error, errorMessage: Self.addFailureMessage(code: PatchyError.setupRequired), errorDetails: "$ patchy add harbor-cafe.test\nPatchy isn't set up yet. Run patchy setup first, then add the site again.", needsSetup: true)
            sheet = .add
        case "addsuccess":
            // Replays what the window does when an add finishes, without adding anything.
            add = AddDraft(name: "harbor-cafe", folder: URL(fileURLWithPath: NSHomeDirectory()))
            sheet = .add
            Task {
                // Start on the form so the address field takes keyboard focus, as it does for a person.
                try? await Task.sleep(for: .seconds(2))
                add.steps = ["Setting up the site"]
                add.phase = .progress
                busy = Busy(steps: add.steps)
                try? await Task.sleep(for: .seconds(2))
                // A new row arrives in the same update as the selection change, as in a real add.
                pauseRefreshForDebug = true
                var fake = snapshot.sites[0]
                fake.address = "patchyui-fake.test"
                snapshot.sites = (snapshot.sites + [fake]).sorted { $0.address < $1.address }
                busy = nil
                selection = defaults.string(forKey: "PatchyDebugSelectAfter") ?? fake.address
                revealSelection += 1
                tab = .overview
                filter = ""
                add = AddDraft()
                sheet = nil
                banner = Banner(severity: .ok, text: "harbor-cafe.test is ready.", openAddress: selection)
            }
        case "remove": if let selection { sheet = .remove(selection) }
        case "folder": if let selection { sheet = .folder(selection) }
        case "trust": openTrustSetup()
        case "trustpassword": openTrustSetup(); trustStep = .password
        case "password": passwordPrompt = PasswordPrompt()
        case "certs": sheet = .refreshCertificates
        case "cloudflared": if let selection { sheet = .installCloudflared(selection, mode: .standard) }
        case "error": sheet = .error(Self.startFailure(CommandResult(exitCode: 1, output: #"{"schema":1,"ok":false,"error":"port_in_use","message":"Apache didn't start","details":"Apache's startup error:\n  (48)Address already in use: AH00072: make_sock: could not bind to address [::]:80\nSomething else is listening on port 80/443:\n  COMMAND PID USER\n  nginx 412 joe","warnings":[]}"#)))
        default: break
        }
    }
}
#endif
