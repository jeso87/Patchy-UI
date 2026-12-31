import Foundation
import PatchyKit
import PatchyRemoteKit

extension RemoteShareMode {
    init(_ mode: ShareMode) {
        switch mode {
        case .standard: self = .standard
        case .temporary: self = .temporary
        case .temporaryWithPassword: self = .temporaryWithPassword
        case .domainWithPassword: self = .domainWithPassword
        case .domainWithoutPassword: self = .domainWithoutPassword
        case .named(let name, let password): self = .named(name, password: password)
        case .anonymous: self = .anonymous
        }
    }

    var shareMode: ShareMode {
        switch self {
        case .standard: .standard
        case .temporary: .temporary
        case .temporaryWithPassword: .temporaryWithPassword
        case .domainWithPassword: .domainWithPassword
        case .domainWithoutPassword: .domainWithoutPassword
        case .named(let name, let password): .named(name, password: password)
        case .anonymous: .anonymous
        }
    }
}

extension RemoteSite.Health {
    init(_ severity: Severity) {
        switch severity {
        case .error: self = .error
        case .warning: self = .warning
        case .ok, .off, .info: self = .ok
        }
    }
}

@MainActor
enum RemoteStateBuilder {
    nonisolated static var macName: String { Host.current().localizedName ?? "Mac" }

    /// Everything the phone shows, from what the Mac's window shows.
    /// `counts` are today's error and visit counts by site, which RemoteHost reads while a phone is connected.
    /// `previewPort` is the preview proxy's, while it's listening.
    static func state(of model: AppModel, macName: String = macName, counts: [String: LogCounts] = [:],
                      previewPort: UInt16? = nil) -> RemoteState {
        let sections = model.groups.sections(for: model.addresses)
        let order = sections.groups.flatMap(\.sites) + sections.ungrouped
        let sites = order.compactMap { model.site($0) }.map { site(site: $0, in: model, counts: counts[$0.address]) }
        let groups = sections.groups.map {
            RemoteGroup(id: $0.group.id, name: $0.group.name, sites: $0.sites, isCollapsed: $0.group.isCollapsed)
        }
        let problem: String? = switch model.phase {
        case .ready: nil
        case .checking: String(localized: "Checking your Mac…")
        case .notInstalled: String(localized: "Patchy isn’t on this Mac yet")
        }
        return RemoteState(
            macName: macName,
            appVersion: AppModel.appVersion,
            patchyVersion: model.snapshot.patchyVersion,
            patchyReady: model.phase == .ready,
            problem: problem,
            serverRunning: model.serverRunning,
            serverText: model.serverPillText,
            activePHP: model.snapshot.activePHP,
            installedPHP: model.snapshot.installedPHP.map(\.version),
            trustEnabled: model.trustEnabled,
            canShare: model.canShare,
            sharingDomain: model.canShare ? model.sharingDomain : nil,
            busy: model.busy?.text,
            banner: banner(of: model),
            sites: sites,
            groups: groups,
            offersTotalCMS: offersTotalCMS(model),
            previewPort: previewPort)
    }

    /// The Settings switch that adds "Install Total CMS 3" to New Site, so the phone shows it too.
    static func offersTotalCMS(_ model: AppModel) -> Bool {
        model.settings.object(forKey: AppModel.offerTotalCMSKey) as? Bool ?? AppModel.offerTotalCMSDefault
    }

    static func banner(of model: AppModel) -> String? {
        if case .error(let info)? = model.sheet { return info.title }
        return model.banner?.text
    }

    static func site(site: Site, in model: AppModel, counts: LogCounts? = nil) -> RemoteSite {
        let status = model.status(of: site)
        var shareName: String?
        if let domain = model.sharingDomain {
            shareName = String(ShareCopy.host(for: site, sharingDomain: domain).dropLast(domain.count + 1))
        }
        var remote = RemoteSite(address: site.address, aliases: site.aliases, folder: site.folder,
                                folderExists: site.folderExists, health: RemoteSite.Health(status.severity),
                                statusText: status.summary, share: share(of: site.address, in: model),
                                shareName: shareName)
        let project = model.composerProjects[site.address]
        remote.composerAction = project.map(AppModel.updateButtonTitle)
        // The overview's Images row: only for projects with the libvips package, once PHP has answered.
        if project?.usesVips == true, let images = model.imageProcessing {
            remote.imagesText = images.ready ? String(localized: "Fast image processing") : String(localized: "Standard image processing")
            remote.offersFasterImages = !images.ready && images.canSetUp
        }
        remote.errorsToday = counts?.errors
        remote.visitsToday = counts?.visits
        return remote
    }

    static func share(of address: String, in model: AppModel) -> RemoteShare? {
        let mode = RemoteShareMode(model.shareMode(for: address) ?? .standard)
        switch model.shares[address] {
        case nil, .stopped?:
            return nil
        case .starting?:
            return RemoteShare(phase: .starting, mode: mode)
        case .sharing(let access)?:
            return RemoteShare(phase: .sharing, mode: mode, url: access.url.absoluteString,
                               username: access.username, password: access.password, isTemporary: access.isTemporary)
        case .failed(let failure)?:
            return RemoteShare(phase: .failed, mode: mode, failure: ShareCopy.problem(failure))
        }
    }
}
