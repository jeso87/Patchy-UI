import Foundation
import PatchyKit
import PatchyRemoteKit

/// Carries out a paired phone's commands through the same AppModel actions as the window, minus
/// the confirmations (the phone asks) and sheets (the phone shows the answer).
///
/// Nothing a phone sends is trusted: each command is checked against the Mac's own state first,
/// the same way the window's buttons are enabled or not.
@MainActor
struct RemoteCommands {
    let model: AppModel
    var macName: String = RemoteStateBuilder.macName
    /// The only folder tree a phone may browse or use; tests swap in a scratch one.
    var home: URL = RemoteFiles.home
    /// Today's log counts by site, as RemoteHost last read them.
    var counts: [String: LogCounts] = [:]
    /// The preview proxy's port, for the state.
    var previewPort: UInt16?

    func handle(_ command: RemoteCommand) async -> RemoteResult {
        switch command {
        case .hello(let hello):
            guard hello.protocolVersion == RemoteProtocol.version else { return .failure(Self.unsupportedVersion) }
            return .state(state)
        case .getState:
            return .state(state)
        case .listFolder(let path):
            return RemoteFiles.list(path, sites: model.sites, home: home)
        case .createFolder(let parent, let name):
            return RemoteFiles.create(parent: parent, name: name, sites: model.sites, home: home)
        case .stopSharing(let address):
            guard model.site(address) != nil || model.shares[address] != nil else { return .failure(Self.notFound(address)) }
            if case .failed? = model.shares[address] {
                model.dismissShareProblem(address)
            } else {
                model.stopSharing(address)
            }
            return .ok
        case .share(let address, let mode):
            return await share(address, mode: mode)
        case .readLog(let address, let kind, let lines):
            guard let site = model.site(address) else { return .failure(Self.notFound(address)) }
            return .log(await RemoteLogs.read(site: site, kind: kind, lines: lines))
        case .createGroup(let name, let sites):
            model.groups.createGroup(named: Self.groupName(name), sites: sites.filter { model.site($0) != nil })
            return .ok
        case .renameGroup(let id, let name):
            guard model.groups.groups.contains(where: { $0.id == id }) else { return .failure(Self.groupMissing) }
            model.groups.rename(id, to: Self.groupName(name))
            return .ok
        case .deleteGroup(let id):
            guard let group = model.groups.groups.first(where: { $0.id == id }) else { return .failure(Self.groupMissing) }
            model.deleteGroup(group)
            return .ok
        case .moveSite(let address, let groupID):
            guard model.site(address) != nil else { return .failure(Self.notFound(address)) }
            if let groupID, !model.groups.groups.contains(where: { $0.id == groupID }) { return .failure(Self.groupMissing) }
            model.moveSite(address, to: groupID)
            return .ok
        case .updateComposer(let address):
            return await updateComposer(address)
        case .setUpFasterImages:
            return await setUpFasterImages()
        case .previewInfo:
            return .preview(RemotePreviewInfo(rootCertificate: await model.localCARootCertificate()))
        case .unpairThisDevice:
            // RemoteHost handles this: it needs the device's identity.
            return .failure(RemoteFailure(code: .invalid, message: ""))
        default:
            return await change(command)
        }
    }

    var state: RemoteState { RemoteStateBuilder.state(of: model, macName: macName, counts: counts, previewPort: previewPort) }

    // MARK: Changes that run Patchy

    /// Why a change can't start now, or nil.
    func refusal(for command: RemoteCommand) -> RemoteFailure? {
        guard model.phase == .ready else {
            return RemoteFailure(code: .invalid, message: RemoteStateBuilder.state(of: model, macName: macName).problem ?? "")
        }
        if model.isBusy { return Self.busy }
        switch command {
        case .startServer, .stopServer, .restartServer:
            return model.trustEnabled ? nil : Self.passwordRequired
        case .switchPHP(let version):
            guard model.snapshot.installedPHP.contains(where: { $0.version == version }) else {
                return RemoteFailure(code: .invalid, message: String(localized: "PHP \(version) isn’t installed on the Mac.", comment: "Patchy Remote: shown on the phone. The placeholder is a PHP version such as 8.3."))
            }
            return nil
        case .refreshCertificates:
            return model.sites.isEmpty ? RemoteFailure(code: .invalid, message: String(localized: "No sites yet")) : nil
        case .removeSite(let address):
            guard model.site(address) != nil else { return Self.notFound(address) }
            return model.trustEnabled ? nil : Self.passwordRequired
        case .changeFolder(let address, let folder):
            guard model.site(address) != nil else { return Self.notFound(address) }
            if case .failure(let failure) = RemoteFiles.siteFolder(folder, home: home) { return failure }
            return model.folderChangeTouchesRouting && !model.trustEnabled ? Self.passwordRequired : nil
        case .addSite(let request):
            switch draft(for: request) {
            case .failure(let failure): return failure
            case .success: return model.trustEnabled ? nil : Self.passwordRequired
            }
        default:
            return nil
        }
    }

    private func change(_ command: RemoteCommand) async -> RemoteResult {
        if let refusal = refusal(for: command) { return .failure(refusal) }
        model.refusesPasswordPrompts = true
        model.passwordWasRefused = false
        defer { model.refusesPasswordPrompts = false }
        let failure: ErrorInfo?
        switch command {
        case .startServer:
            failure = await model.performStart()
        case .stopServer:
            failure = await model.performStop()
        case .restartServer:
            failure = await model.performRestart()
        case .switchPHP(let version):
            if version == model.snapshot.activePHP { return .ok }
            failure = await model.performSwitchPHP(to: version)
        case .refreshCertificates:
            failure = await model.performRefreshCertificates()
        case .removeSite(let address):
            failure = await model.performRemove(address)
        case .changeFolder(let address, let folder):
            guard case .success(let url) = RemoteFiles.siteFolder(folder, home: home) else { return .failure(RemoteFiles.folderMissing) }
            if model.site(address)?.folder == url.path { return .ok }
            failure = await model.performChangeFolder(of: address, to: url.path)
        case .addSite(let request):
            guard case .success(let draft) = draft(for: request) else { return .failure(RemoteFailure(code: .invalid, message: Self.addFailureFallback)) }
            switch await model.performAdd(draft, opensTotalCMS: false) {
            case .added(_, let notice):
                failure = notice
            case .failed(_, let message, let details, let needsSetup):
                if needsSetup { return .failure(Self.setupRequired) }
                if model.passwordWasRefused { return .failure(Self.passwordRequired) }
                return .failure(RemoteFailure(code: .failed, message: message, details: details))
            }
        default:
            return .failure(RemoteFailure(code: .invalid, message: ""))
        }
        guard let failure else { return .ok }
        if model.passwordWasRefused { return .failure(Self.passwordRequired) }
        return .failure(Self.failure(failure))
    }

    /// The Add Site sheet's draft for a phone's request, checked the way the sheet checks it.
    func draft(for request: RemoteAddSite) -> Result<AddDraft, RemoteFailure> {
        let folder: URL
        switch RemoteFiles.siteFolder(request.folder, home: home) {
        case .failure(let failure): return .failure(failure)
        case .success(let url): folder = url
        }
        if request.installTotalCMS, !RemoteStateBuilder.offersTotalCMS(model) {
            return .failure(RemoteFailure(code: .invalid, message: String(localized: "Installing Total CMS is turned off in Patchy UI’s Settings on the Mac.", comment: "Patchy Remote: shown on the phone when it asks to install Total CMS but the Mac's setting is off.")))
        }
        var draft = AddDraft(name: request.name.trimmingCharacters(in: .whitespacesAndNewlines), folder: folder)
        draft.includeWWW = request.includeWWW
        draft.installTotalCMS = request.installTotalCMS
        draft.tcms = TotalCMSOptions.saved(in: model.settings)
        // The phone asks before adding a real web address, as the sheet does.
        draft.confirmedReal = true
        if let groupID = request.groupID, model.groups.groups.contains(where: { $0.id == groupID }) {
            draft.groupID = groupID
        }
        if draft.finalAddress.isEmpty {
            return .failure(RemoteFailure(code: .invalid, message: String(localized: "Type a name for the site.", comment: "Patchy Remote: shown on the phone when Add Site has no name.")))
        }
        if let problem = draft.problemText(existing: model.addresses) { return .failure(RemoteFailure(code: .invalid, message: problem)) }
        if let problem = draft.totalCMSProblem(activePHP: model.snapshot.activePHP) { return .failure(RemoteFailure(code: .invalid, message: problem)) }
        guard draft.canSubmit(existing: model.addresses, activePHP: model.snapshot.activePHP) else {
            return .failure(RemoteFailure(code: .invalid, message: Self.addFailureFallback))
        }
        return .success(draft)
    }

    /// Runs a change with sudo never asking on the Mac, and turns its failure into an answer.
    private func refusingPasswords(_ body: () async -> ErrorInfo?) async -> RemoteResult {
        model.refusesPasswordPrompts = true
        model.passwordWasRefused = false
        defer { model.refusesPasswordPrompts = false }
        guard let failure = await body() else { return .ok }
        if model.passwordWasRefused { return .failure(Self.passwordRequired) }
        return .failure(Self.failure(failure))
    }

    // MARK: Composer and faster images

    private func updateComposer(_ address: String) async -> RemoteResult {
        if let refusal = readyRefusal() { return .failure(refusal) }
        guard let site = model.site(address) else { return .failure(Self.notFound(address)) }
        if model.composerProjects[address] == nil { await model.loadComposerProject(for: site) }
        guard model.composerProjects[address] != nil, model.environment != nil else {
            return .failure(RemoteFailure(code: .invalid, message: String(localized: "This site has no Composer project to update.", comment: "Patchy Remote: shown on the phone when it asks to update a site without a composer.json.")))
        }
        if model.isBusy { return .failure(Self.busy) }
        return await refusingPasswords { await model.performUpdatePackages(site) }
    }

    private func setUpFasterImages() async -> RemoteResult {
        if let refusal = readyRefusal() { return .failure(refusal) }
        if model.imageProcessing == nil { await model.loadImageProcessing() }
        guard let images = model.imageProcessing else {
            return .failure(RemoteFailure(code: .invalid, message: String(localized: "Start the server first, so Patchy UI knows which PHP to set up.", comment: "Patchy Remote: shown on the phone when Set Up Faster Images can’t tell the server’s PHP.")))
        }
        if images.ready { return .ok }
        guard images.canSetUp, !model.debugImageProcessing else {
            return .failure(RemoteFailure(code: .invalid, message: String(localized: "This PHP can’t load libvips, so Total CMS uses its standard image tools.")))
        }
        if model.isBusy { return .failure(Self.busy) }
        // Setting it up restarts a running server, which touches routing.
        if model.serverRunning, !model.trustEnabled { return .failure(Self.passwordRequired) }
        return await refusingPasswords { await model.performSetUpFasterImages() }
    }

    private func readyRefusal() -> RemoteFailure? {
        guard model.phase == .ready else { return RemoteFailure(code: .invalid, message: state.problem ?? "") }
        return model.isBusy ? Self.busy : nil
    }

    // MARK: Sharing

    private func share(_ address: String, mode: RemoteShareMode) async -> RemoteResult {
        guard model.phase == .ready else { return .failure(RemoteFailure(code: .invalid, message: state.problem ?? "")) }
        guard let site = model.site(address) else { return .failure(Self.notFound(address)) }
        guard model.canShare else {
            return .failure(RemoteFailure(code: .invalid, message: String(localized: "The Patchy on the Mac can’t share sites. Update Patchy, then try again.", comment: "Patchy Remote: shown on the phone when the Mac's Patchy has no share command.")))
        }
        guard model.serverRunning else {
            return .failure(RemoteFailure(code: .invalid, message: String(localized: "The server isn’t running. Start it, then share again.", comment: "Shown when sharing a site failed.")))
        }
        if model.isSharing(address) { return .ok }
        let shareMode = mode.shareMode
        if case .named(let name, _) = shareMode, !ShareMode.isValidName(name) {
            return .failure(RemoteFailure(code: .invalid, message: String(localized: "That name can’t be used in a web address. Use lowercase letters, numbers and hyphens.", comment: "Shown when sharing a site failed.")))
        }
        if !model.snapshot.cloudflaredInstalled {
            if model.isBusy { return .failure(Self.busy) }
            if let failure = await model.performInstallCloudflared() { return .failure(Self.failure(failure)) }
        }
        if case .failed? = model.shares[address] { model.dismissShareProblem(address) }
        model.share(site, mode: shareMode)
        return .ok
    }

    // MARK: Answers

    static func failure(_ info: ErrorInfo) -> RemoteFailure {
        RemoteFailure(code: .failed, message: info.message.isEmpty ? info.title : "\(info.title)\n\(info.message)",
                      details: info.details.isEmpty ? nil : info.details)
    }

    static var busy: RemoteFailure {
        RemoteFailure(code: .busy, message: String(localized: "Patchy UI is in the middle of another change. Try again when it’s done.", comment: "Patchy Remote: shown on the phone when the Mac is busy."))
    }

    static var passwordRequired: RemoteFailure {
        RemoteFailure(code: .passwordRequired, message: String(localized: "This change needs your Mac password. Turn on password-free mode in Patchy UI on your Mac, in Settings › Password-Free, then try again.", comment: "Patchy Remote: shown on the phone. “Settings › Password-Free” is the Settings tab of that name."))
    }

    static var setupRequired: RemoteFailure {
        RemoteFailure(code: .passwordRequired, message: String(localized: "Patchy hasn’t finished setting up on the Mac. Add one site in Patchy UI on the Mac to finish it, then try again.", comment: "Patchy Remote: shown on the phone when Patchy's one-time setup needs the Mac password."))
    }

    static func notFound(_ address: String) -> RemoteFailure {
        RemoteFailure(code: .notFound, message: String(localized: "\(address) isn’t on the Mac anymore.", comment: "Patchy Remote: shown on the phone. The placeholder is a site address."))
    }

    static var unsupportedVersion: RemoteFailure {
        RemoteFailure(code: .unsupportedVersion, message: String(localized: "Patchy Remote and Patchy UI need updating to work together. Update both, then try again.", comment: "Patchy Remote: shown when the phone and Mac apps speak different versions."))
    }

    /// A group name as the window's dialog takes it: trimmed, "Untitled Group" when empty, kept short.
    static func groupName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? String(localized: "Untitled Group", comment: "Name given to a sidebar group left unnamed.") : trimmed
        return String(name.prefix(100))
    }

    static var groupMissing: RemoteFailure {
        RemoteFailure(code: .notFound, message: String(localized: "That group isn’t on the Mac anymore.", comment: "Patchy Remote: shown on the phone when a group it named was deleted on the Mac."))
    }

    static var addFailureFallback: String { AppModel.addFailureMessage(code: nil) }
}
