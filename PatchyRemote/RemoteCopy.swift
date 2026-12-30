import Foundation
import PatchyRemoteKit

/// The phone's copy for sharing, matching Patchy UI's `ShareCopy` word for word where the same
/// thing is said.
enum RemoteShareCopy {
    struct Choice: Hashable {
        let title: String
        /// Nil for Change Address…, which asks for a name first.
        let mode: RemoteShareMode?
        let section: Int
    }

    /// The host a site is shared at on the domain: the name chosen with Change Address…, or the one
    /// Patchy gives it (harbor.test → harbor.example.com).
    static func host(for site: RemoteSite, sharingDomain domain: String) -> String {
        if let url = site.share?.url, let host = URL(string: url)?.host, host.hasSuffix(".\(domain)"), site.share?.isTemporary == false {
            return host
        }
        return "\(site.shareName ?? defaultShareName(for: site.address)).\(domain)"
    }

    /// The Mac's Share menu once a domain is connected. Empty without one: Share then makes an
    /// anonymous link.
    static func choices(for site: RemoteSite, sharingDomain: String?) -> [Choice] {
        guard let domain = sharingDomain else { return [] }
        let host = host(for: site, sharingDomain: domain)
        return [
            Choice(title: String(localized: "Share at \(host)"), mode: .domainWithoutPassword, section: 0),
            Choice(title: String(localized: "Share at \(host), with Password"), mode: .domainWithPassword, section: 0),
            Choice(title: String(localized: "Change Address…"), mode: nil, section: 0),
            Choice(title: String(localized: "Share at a Random \(domain) Address"), mode: .temporary, section: 1),
            Choice(title: String(localized: "Share at a Random \(domain) Address, with Password"), mode: .temporaryWithPassword, section: 1),
            Choice(title: String(localized: "Share with a Public Link (trycloudflare.com)"), mode: .anonymous, section: 2),
        ]
    }

    static func notice(for share: RemoteShare) -> String {
        if share.password != nil {
            return String(localized: "Anyone with this address and password can see this site until you stop sharing.")
        }
        if share.isTemporary {
            return String(localized: "Anyone with this link can see this site until you stop sharing.")
        }
        return String(localized: "Anyone with this address can see this site until you stop sharing.")
    }

    /// What Copy Address and Password copies and what Share… sends: ready to paste into a message.
    static func clientMessage(for share: RemoteShare) -> String {
        let url = share.url ?? ""
        guard let username = share.username, let password = share.password else { return url }
        let usernameLabel = String(localized: "Username")
        let passwordLabel = String(localized: "Password")
        return "\(url)\n\(usernameLabel): \(username)\n\(passwordLabel): \(password)"
    }

    /// One DNS label, as Patchy accepts it.
    static func isValidName(_ name: String) -> Bool {
        name.wholeMatch(of: #/[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?/#) != nil
    }
}

/// The rules Patchy applies to new addresses, mirrored from PatchyKit's `AddressRules`, so the
/// phone explains them before sending anything.
enum RemoteAddressRules {
    static func finalAddress(from input: String) -> String {
        let raw = input.trimmingCharacters(in: .whitespaces).lowercased()
        guard !raw.isEmpty else { return "" }
        return raw.contains(".") ? raw : raw + ".test"
    }

    static func problem(with input: String, existing: [String]) -> String? {
        let raw = input.trimmingCharacters(in: .whitespaces).lowercased()
        guard !raw.isEmpty else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-")
        if raw.unicodeScalars.contains(where: { !allowed.contains($0) }) {
            return String(localized: "Use only letters, numbers, hyphens (-), and dots (.).")
        }
        if raw.hasPrefix(".") || raw.hasPrefix("-") || raw.hasSuffix(".") || raw.hasSuffix("-") || raw.contains("..") {
            return String(localized: "That address looks unfinished. It can’t start or end with a dot or hyphen.")
        }
        let address = finalAddress(from: raw)
        if existing.contains(address) { return String(localized: "\(address) already exists. Pick a different address.") }
        return nil
    }

    static func offersWWW(_ address: String) -> Bool {
        !address.hasPrefix("www.") && address.split(separator: ".", omittingEmptySubsequences: false).count == 2
    }

    static func isRealAddress(_ address: String) -> Bool {
        guard let tld = address.split(separator: ".").last else { return false }
        return tld != "test" && tld != "local"
    }
}

extension RemoteState {
    /// Sites as the Mac's sidebar shows them: each group in order, then the rest under Other Sites.
    func sections(matching search: String) -> [(group: RemoteGroup?, sites: [RemoteSite])] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        let visible = query.isEmpty ? sites : sites.filter {
            $0.address.contains(query) || $0.folder.lowercased().contains(query)
                || $0.aliases.contains { $0.contains(query) }
        }
        let byAddress = Dictionary(visible.map { ($0.address, $0) }, uniquingKeysWith: { first, _ in first })
        var grouped = Set<String>()
        var result: [(group: RemoteGroup?, sites: [RemoteSite])] = []
        for group in groups {
            let members = group.sites.compactMap { byAddress[$0] }
            grouped.formUnion(group.sites)
            if !members.isEmpty { result.append((group, members)) }
        }
        let rest = visible.filter { !grouped.contains($0.address) }
        if !rest.isEmpty { result.append((nil, rest)) }
        return result
    }

    func site(_ address: String) -> RemoteSite? { sites.first { $0.address == address } }
}

extension RemoteSite {
    /// The folder for people, with ~ for the home folder (`/Users/<name>/…`).
    var displayFolder: String {
        let parts = folder.split(separator: "/", omittingEmptySubsequences: false)
        if parts.count >= 3, parts[1] == "Users" {
            return "~" + (parts.count > 3 ? "/" + parts[3...].joined(separator: "/") : "")
        }
        return folder
    }

    var wwwAlias: String? { aliases.first { $0.hasPrefix("www.") } }
    var isRealAddress: Bool { RemoteAddressRules.isRealAddress(address) }
    var isShared: Bool { share != nil && share?.phase != .failed }
}
