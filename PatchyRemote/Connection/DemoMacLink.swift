import Foundation
import Observation
import PatchyRemoteKit

/// A made-up Mac for `-PatchyRemoteDemo YES`: the same sites and groups as Patchy UI's demo mode,
/// a small home folder to browse, and commands that take a moment and change the state the way the
/// real Mac would. Nothing here touches the network.
@MainActor
@Observable
final class DemoMacLink: MacLink {
    let mac: RemotePairedMac
    private(set) var status: RemoteClient.Status = .idle
    private(set) var state: RemoteState?
    /// A Mac that never answers, to show the offline row and the reconnect banner.
    private let offline: Bool
    private var initialState: RemoteState
    static let home = "/Users/demo"
    private var folders: [String: [RemoteFolderEntry]] = [:]

    init(mac: RemotePairedMac, state: RemoteState, offline: Bool = false) {
        self.mac = mac
        self.initialState = state
        self.offline = offline
        self.folders = Self.demoFolders(sites: state.sites)
    }

    func connect(hello: RemoteHello) {
        guard status != .connected, status != .connecting else { return }
        status = .connecting
        Task {
            try? await Task.sleep(for: .milliseconds(offline ? 1500 : 350))
            if offline {
                status = .failed(String(localized: "Patchy UI isn’t reachable. Check that the Mac is awake and on the same network."))
            } else {
                state = initialState
                status = .connected
            }
        }
    }

    func previewRelay() -> PreviewRelay? { nil }

    func disconnect() {
        if let state { initialState = state }
        status = .idle
    }

    func send(_ command: RemoteCommand) async throws -> RemoteResult {
        guard status == .connected, var state else {
            throw RemoteFailure(code: .failed, message: String(localized: "Not connected to your Mac."))
        }
        func busy(_ text: String, seconds: Double = 1.2) async {
            state.busy = text
            self.state = state
            try? await Task.sleep(for: .seconds(seconds))
            state.busy = nil
        }
        defer { self.state = state }

        switch command {
        case .hello, .getState:
            return .state(state)
        case .previewInfo:
            // The demo browser shows a made-up page, so there's no certificate to trust.
            return .preview(RemotePreviewInfo(rootCertificate: nil))
        case .unpairThisDevice:
            try? await Task.sleep(for: .milliseconds(300))
            return .ok
        case .readLog(let address, let kind, let lines):
            guard let site = state.site(address) else { return Self.notFound }
            try? await Task.sleep(for: .milliseconds(250))
            return .log(Self.log(for: site, kind: kind, lines: lines))
        case .updateComposer(let address):
            guard let index = state.sites.firstIndex(where: { $0.address == address }),
                  let action = state.sites[index].composerAction else { return Self.notFound }
            await busy(action == "Update Total CMS" ? "Updating Total CMS and its plugins…" : "Updating packages…", seconds: 3)
        case .setUpFasterImages:
            await busy("Setting up faster images…", seconds: 2.5)
            for index in state.sites.indices where state.sites[index].imagesText != nil {
                state.sites[index].imagesText = "Fast image processing"
                state.sites[index].offersFasterImages = false
            }
        case .createGroup(let name, let sites):
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            for index in state.groups.indices { state.groups[index].sites.removeAll { sites.contains($0) } }
            state.groups.append(RemoteGroup(id: UUID(), name: trimmed.isEmpty ? "Untitled Group" : trimmed, sites: sites))
        case .renameGroup(let id, let name):
            guard let index = state.groups.firstIndex(where: { $0.id == id }) else { return Self.notFound }
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            state.groups[index].name = trimmed.isEmpty ? "Untitled Group" : trimmed
        case .deleteGroup(let id):
            state.groups.removeAll { $0.id == id }
        case .moveSite(let address, let groupID):
            for index in state.groups.indices { state.groups[index].sites.removeAll { $0 == address } }
            if let groupID, let index = state.groups.firstIndex(where: { $0.id == groupID }) {
                state.groups[index].sites.append(address)
            }
        case .startServer:
            await busy("Starting the server…")
            state.serverRunning = true
        case .stopServer:
            await busy("Stopping the server…")
            state.serverRunning = false
            for index in state.sites.indices { state.sites[index].share = nil }
        case .restartServer:
            await busy("Restarting the server…")
            state.serverRunning = true
        case .switchPHP(let version):
            await busy("Switching to PHP \(version)…", seconds: 2)
            state.activePHP = version
        case .refreshCertificates:
            await busy("Refreshing certificates…", seconds: 2)
        case .share(let address, let mode):
            guard let index = state.sites.firstIndex(where: { $0.address == address }) else { return Self.notFound }
            guard state.serverRunning else {
                return .failure(RemoteFailure(code: .invalid, message: "The server isn’t running. Start it, then share again."))
            }
            state.sites[index].share = RemoteShare(phase: .starting, mode: mode)
            self.state = state
            try? await Task.sleep(for: .seconds(1.5))
            state.sites[index].share = Self.share(for: state.sites[index], mode: mode, domain: state.sharingDomain)
            if case .named(let name, _) = mode { state.sites[index].shareName = name }
        case .stopSharing(let address):
            guard let index = state.sites.firstIndex(where: { $0.address == address }) else { return Self.notFound }
            try? await Task.sleep(for: .milliseconds(500))
            state.sites[index].share = nil
        case .addSite(let add):
            let address = add.name.contains(".") ? add.name.lowercased() : add.name.lowercased() + ".test"
            guard !state.sites.contains(where: { $0.address == address }) else {
                return .failure(RemoteFailure(code: .invalid, message: "\(address) already exists. Pick a different address."))
            }
            await busy("Adding \(address)…", seconds: add.installTotalCMS ? 3 : 1.5)
            let folder = add.installTotalCMS ? add.folder + "/public" : add.folder
            state.sites.append(RemoteSite(address: address, aliases: add.includeWWW && address.split(separator: ".").count == 2 ? ["www.\(address)"] : [],
                                          folder: folder, statusText: "Secure · 825 days left"))
            state.sites.sort { $0.address < $1.address }
            if let groupID = add.groupID, let group = state.groups.firstIndex(where: { $0.id == groupID }) {
                state.groups[group].sites.append(address)
            }
        case .removeSite(let address):
            guard state.sites.contains(where: { $0.address == address }) else { return Self.notFound }
            await busy("Removing \(address)…")
            state.sites.removeAll { $0.address == address }
            for index in state.groups.indices { state.groups[index].sites.removeAll { $0 == address } }
        case .changeFolder(let address, let folder):
            guard let index = state.sites.firstIndex(where: { $0.address == address }) else { return Self.notFound }
            await busy("Changing the folder…")
            state.sites[index].folder = folder
            state.sites[index].folderExists = true
            if state.sites[index].health == .error {
                state.sites[index].health = .ok
                state.sites[index].statusText = "Secure · 412 days left"
            }
        case .listFolder(let path):
            try? await Task.sleep(for: .milliseconds(150))
            return try listing(path ?? Self.home)
        case .createFolder(let parent, let name):
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.contains("/"), !trimmed.hasPrefix(".") else {
                return .failure(RemoteFailure(code: .invalid, message: "That name can’t be used for a folder."))
            }
            let path = parent + "/" + trimmed
            if folders[parent]?.contains(where: { $0.name == trimmed }) == true {
                return .failure(RemoteFailure(code: .invalid, message: "There’s already something named “\(trimmed)” in this folder."))
            }
            folders[parent, default: []].append(RemoteFolderEntry(name: trimmed, path: path, isFolder: true))
            folders[path] = []
            return try listing(path)
        }
        return .ok
    }

    private static let notFound = RemoteResult.failure(RemoteFailure(code: .notFound, message: "That site isn’t on this Mac anymore."))

    private func listing(_ path: String) throws -> RemoteResult {
        guard path == Self.home || path.hasPrefix(Self.home + "/") else {
            return .failure(RemoteFailure(code: .outsideHome, message: "Patchy Remote can only see folders inside your home folder."))
        }
        let entries = (folders[path] ?? []).sorted {
            $0.isFolder != $1.isFolder ? $0.isFolder : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        let display = "~" + path.dropFirst(Self.home.count)
        let parent = path == Self.home ? nil : (path as NSString).deletingLastPathComponent
        return .folder(RemoteFolderListing(path: path, displayPath: String(display), parent: parent, entries: entries))
    }

    private static func log(for site: RemoteSite, kind: RemoteLogKind, lines: Int) -> RemoteLog {
        let count = kind == .errors ? (site.errorsToday ?? 0) : min(site.visitsToday ?? 0, 60)
        let start = Date().addingTimeInterval(-Double(count) * 420)
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let pages = ["/", "/about", "/blog/spring-menu", "/contact", "/assets/site.css", "/images/hero.jpg", "/tcms/admin"]
        let errors = [
            "PHP Warning:  Undefined array key \"slug\" in \(site.folder)/templates/post.php on line 42",
            "PHP Deprecated:  Creation of dynamic property Cart::$total is deprecated in \(site.folder)/src/Cart.php on line 18",
            "File does not exist: \(site.folder)/favicon.ico",
        ]
        let text: [String] = (0..<count).map { index in
            let time = formatter.string(from: start.addingTimeInterval(Double(index) * 420))
            if kind == .errors { return "\(time)  \(errors[index % errors.count])" }
            return "\(time)  GET \(pages[index % pages.count])  200  192.168.1.\(20 + index % 9)"
        }
        let summary: String = kind == .errors
            ? (count == 0 ? "No errors today" : count == 1 ? "1 error today" : "\(count) errors today")
            : ((site.visitsToday ?? 0) == 0 ? "No visits today" : "\(site.visitsToday ?? 0) visits today")
        return RemoteLog(address: site.address, kind: kind, lines: Array(text.suffix(lines)), summary: summary)
    }

    private static func share(for site: RemoteSite, mode: RemoteShareMode, domain: String?) -> RemoteShare {
        let name = site.shareName ?? defaultShareName(for: site.address)
        func random() -> String { String((0..<8).map { _ in "abcdefghijkmnpqrstuvwxyz23456789".randomElement()! }) }
        func password() -> String { "\(random().prefix(4))-\(random().prefix(4))-\(random().prefix(4))" }
        switch mode {
        case .standard where domain == nil, .anonymous:
            let words = ["quiet", "river", "maple", "lantern", "orbit", "cedar", "harvest", "pixel"].shuffled()
            return RemoteShare(phase: .sharing, mode: mode, url: "https://\(words[0])-\(words[1])-\(words[2]).trycloudflare.com", isTemporary: true)
        case .standard, .domainWithoutPassword:
            return RemoteShare(phase: .sharing, mode: mode, url: "https://\(name).\(domain ?? "example.com")")
        case .domainWithPassword:
            return RemoteShare(phase: .sharing, mode: mode, url: "https://\(name).\(domain ?? "example.com")", username: "client", password: password())
        case .temporary:
            return RemoteShare(phase: .sharing, mode: mode, url: "https://\(random()).\(domain ?? "example.com")", isTemporary: true)
        case .temporaryWithPassword:
            return RemoteShare(phase: .sharing, mode: mode, url: "https://\(random()).\(domain ?? "example.com")", username: "client", password: password(), isTemporary: true)
        case .named(let chosen, let withPassword):
            return RemoteShare(phase: .sharing, mode: mode, url: "https://\(chosen).\(domain ?? "example.com")",
                               username: withPassword ? "client" : nil, password: withPassword ? password() : nil)
        }
    }

    private static func demoFolders(sites: [RemoteSite]) -> [String: [RemoteFolderEntry]] {
        var tree: [String: [RemoteFolderEntry]] = [:]
        let used = Dictionary(sites.map { ($0.folder, $0.address) }, uniquingKeysWith: { first, _ in first })
        func add(_ path: String) {
            var current = home
            for part in path.split(separator: "/") {
                let next = current + "/" + part
                if tree[current]?.contains(where: { $0.path == next }) != true {
                    tree[current, default: []].append(RemoteFolderEntry(name: String(part), path: next, isFolder: true, siteAddress: used[next]))
                }
                if tree[next] == nil { tree[next] = [] }
                current = next
            }
        }
        for site in sites where site.folder.hasPrefix(home + "/") { add(String(site.folder.dropFirst(home.count + 1))) }
        for folder in ["Desktop", "Documents", "Downloads", "Developer/Clients/Lakeside Books", "Websites/new-projects"] { add(folder) }
        tree[home, default: []].append(RemoteFolderEntry(name: "notes.txt", path: home + "/notes.txt", isFolder: false))
        tree[home + "/Websites", default: []].append(RemoteFolderEntry(name: "README.md", path: home + "/Websites/README.md", isFolder: false))
        return tree
    }
}

/// The name before the domain that Patchy gives a site's shared address: harbor-yoga.test → harbor-yoga,
/// docs.harbor-yoga.test → docs-harbor-yoga. Mirrors PatchyKit's `ShareMode.defaultName`.
func defaultShareName(for address: String) -> String {
    var parts = address.split(separator: ".")
    if parts.count > 1 { parts.removeLast() }
    return parts.joined(separator: "-")
}

extension DemoMacLink {
    /// The demo's two Macs: one with the sites from Patchy UI's demo, and one that's asleep.
    static func demoLinks() -> [DemoMacLink] {
        let home = Self.home
        func site(_ address: String, _ folder: String, www: Bool = false, days: Int = 700,
                  health: RemoteSite.Health = .ok, status: String? = nil, exists: Bool = true) -> RemoteSite {
            RemoteSite(address: address, aliases: www ? ["www.\(address)"] : [], folder: home + "/" + folder,
                       folderExists: exists, health: health, statusText: status ?? "Secure · \(days) days left")
        }
        var sites = [
            site("bakery-demo.test", "Websites/bakery-demo.test", www: true, days: 701),
            site("blog.test", "Sites/blog", www: true, days: 655),
            site("brightside-dental.test", "Developer/Clients/Brightside Dental/website/public", www: true, days: 512),
            site("docs.harbor-yoga.test", "Developer/Clients/Harbor Yoga/docs", days: 402),
            site("harbor-yoga.test", "Developer/Clients/Harbor Yoga/public_html", www: true, days: 402),
            site("members.northwind.test", "Developer/Clients/Northwind/members/public", days: 233),
            site("northwind.test", "Developer/Clients/Northwind/site/public", www: true, days: 233),
            site("pet-rescue.test", "Websites/pet-rescue.test", www: true, days: 705),
            site("recipes.test", "Sites/recipes", www: true, health: .warning, status: "Certificate ends in 12 days"),
            site("shop.northwind.test", "Developer/Clients/Northwind/shop/public", days: 233),
            site("summer-camp.test", "Websites/summer-camp.test", www: true, days: 544),
            site("wordpress-sandbox.test", "Developer/Sandbox/wordpress", www: true, health: .error, status: "Folder is missing", exists: false),
        ]
        for index in sites.indices {
            sites[index].errorsToday = [0, 0, 2, 0, 1, 0, 3, 0, 0, 0, 0, 5][index % 12]
            sites[index].visitsToday = [14, 6, 41, 3, 88, 9, 128, 22, 0, 17, 11, 4][index % 12]
        }
        for address in ["northwind.test", "harbor-yoga.test", "bakery-demo.test"] {
            guard let index = sites.firstIndex(where: { $0.address == address }) else { continue }
            sites[index].composerAction = "Update Total CMS"
            sites[index].imagesText = "Standard image processing"
            sites[index].offersFasterImages = true
        }
        if let index = sites.firstIndex(where: { $0.address == "wordpress-sandbox.test" }) {
            sites[index].composerAction = "Update Packages"
        }
        if let index = sites.firstIndex(where: { $0.address == "northwind.test" }) {
            sites[index].share = RemoteShare(phase: .sharing, mode: .domainWithPassword, url: "https://northwind.example.com",
                                             username: "client", password: "plum-otter-4821")
        }
        let groups = [
            RemoteGroup(id: UUID(uuidString: "6A1C4E1E-1D0B-4C35-9C0D-3C6E5B0E7A01")!, name: "Northwind",
                        sites: ["northwind.test", "members.northwind.test", "shop.northwind.test"]),
            RemoteGroup(id: UUID(uuidString: "6A1C4E1E-1D0B-4C35-9C0D-3C6E5B0E7A02")!, name: "Harbor Yoga",
                        sites: ["harbor-yoga.test", "docs.harbor-yoga.test"]),
        ]
        let studio = RemoteState(macName: "Studio Mac", appVersion: "1.5.1.5", patchyVersion: "1.5.1",
                                 serverRunning: true, serverText: "Running · PHP 8.4", activePHP: "8.4",
                                 installedPHP: ["8.2", "8.3", "8.4"], trustEnabled: true, canShare: true,
                                 sharingDomain: "example.com", sites: sites, groups: groups, previewPort: 1)
        let laptop = RemoteState(macName: "MacBook Air", appVersion: "1.5.1.5", patchyVersion: "1.5.1",
                                 serverRunning: false, serverText: "Stopped", activePHP: "8.3", installedPHP: ["8.3"],
                                 sites: [site("portfolio.test", "Sites/portfolio", www: true, days: 300)])
        func mac(_ id: String, _ name: String) -> RemotePairedMac {
            RemotePairedMac(macID: UUID(uuidString: id)!, macName: name, serviceName: name, hosts: [], port: 0,
                            deviceID: UUID(), key: Data(count: 32))
        }
        return [
            DemoMacLink(mac: mac("1E5D2C1A-0000-4000-8000-000000000001", "Studio Mac"), state: studio),
            DemoMacLink(mac: mac("1E5D2C1A-0000-4000-8000-000000000002", "MacBook Air"), state: laptop, offline: true),
        ]
    }
}
