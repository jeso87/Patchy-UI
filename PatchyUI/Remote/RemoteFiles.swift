import Foundation
import PatchyKit
import PatchyRemoteKit

/// Folder browsing for Patchy Remote, limited to the home folder.
///
/// Every path a phone sends is standardized and its symlinks resolved before it's checked, so
/// `~/../..` or a link pointing out of the home folder never reaches anything outside it.
enum RemoteFiles {
    /// The most entries one listing carries, so a huge folder can't fill a message.
    static let maxEntries = 2000

    static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    /// The folder a phone means, resolved, or nil when it's outside `home` (or not absolute).
    /// `nil` and "~" mean the home folder itself.
    static func resolve(_ path: String?, home: URL = home) -> URL? {
        let root = home.standardizedFileURL.resolvingSymlinksInPath()
        guard var text = path?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return root }
        if text == "~" || text.hasPrefix("~/") { text = root.path + text.dropFirst() }
        guard text.hasPrefix("/") else { return nil }
        let url = URL(fileURLWithPath: text).standardizedFileURL.resolvingSymlinksInPath()
        return isInside(url, root: root) ? url : nil
    }

    static func isInside(_ url: URL, root: URL) -> Bool {
        let path = url.path
        return path == root.path || path.hasPrefix(root.path.hasSuffix("/") ? root.path : root.path + "/")
    }

    /// True when any part of the path below the home folder is hidden (starts with a dot).
    static func hasHiddenComponent(_ url: URL, root: URL) -> Bool {
        url.path.dropFirst(root.path.count).split(separator: "/").contains { $0.hasPrefix(".") }
    }

    /// True for ~/Library and anything inside it (any letter case). Its folder names describe the
    /// person's apps and accounts, so a phone never browses there.
    static func isInLibrary(_ url: URL, root: URL) -> Bool {
        let library = root.appending(path: "Library").path.lowercased()
        let lower = url.path.lowercased()
        return lower == library || lower.hasPrefix(library + "/")
    }

    /// A folder that exists inside the home folder, isn't hidden and isn't in ~/Library: what a phone may list.
    static func existingFolder(_ path: String, home: URL = home) -> Result<URL, RemoteFailure> {
        guard let url = resolve(path, home: home) else { return .failure(outsideHome) }
        let root = home.standardizedFileURL.resolvingSymlinksInPath()
        if hasHiddenComponent(url, root: root) || isInLibrary(url, root: root) { return .failure(notAllowed) }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue else {
            return .failure(folderMissing)
        }
        return .success(url)
    }

    /// A folder a site may be served from, or pointed to: inside the home folder, but not the home
    /// folder itself, nothing in ~/Library, and nothing hidden.
    static func siteFolder(_ path: String, home: URL = home) -> Result<URL, RemoteFailure> {
        let url: URL
        switch existingFolder(path, home: home) {
        case .failure(let failure): return .failure(failure)
        case .success(let found): url = found
        }
        let root = home.standardizedFileURL.resolvingSymlinksInPath()
        let library = root.appending(path: "Library").path.lowercased()
        let lower = url.path.lowercased()
        if url.path == root.path || lower == library || lower.hasPrefix(library + "/") { return .failure(notAllowed) }
        return .success(url)
    }

    static func list(_ path: String?, sites: [Site], home: URL = home) -> RemoteResult {
        switch existingFolder(path ?? "", home: home) {
        case .failure(let failure): return .failure(failure)
        case .success(let url): return .folder(listing(of: url, sites: sites, home: home))
        }
    }

    /// Makes `name` inside `parent` and lists it. A folder that's already there is simply listed.
    static func create(parent: String, name: String, sites: [Site], home: URL = home) -> RemoteResult {
        let parentURL: URL
        switch existingFolder(parent, home: home) {
        case .failure(let failure): return .failure(failure)
        case .success(let url): parentURL = url
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidFolderName(trimmed) else {
            return .failure(RemoteFailure(code: .invalid, message: String(localized: "Use a folder name without slashes that doesn’t start with a dot.", comment: "Patchy Remote: shown on the phone when a new folder's name can't be used.")))
        }
        let url = parentURL.appending(path: trimmed, directoryHint: .isDirectory)
        var isFolder: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) {
            guard isFolder.boolValue else {
                return .failure(RemoteFailure(code: .invalid, message: String(localized: "There’s already a file with that name. Choose another name.", comment: "Patchy Remote: shown on the phone when a new folder's name is taken by a file.")))
            }
        } else {
            do {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            } catch {
                return .failure(RemoteFailure(code: .failed, message: String(localized: "The Mac couldn’t make that folder.", comment: "Patchy Remote: shown on the phone when creating a folder failed."),
                                              details: error.localizedDescription))
            }
        }
        return list(url.path, sites: sites, home: home)
    }

    static func isValidFolderName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 255 && !name.hasPrefix(".") && !name.contains("/") && !name.contains(":")
            && !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    static func listing(of folder: URL, sites: [Site], home: URL = home) -> RemoteFolderListing {
        let root = home.standardizedFileURL.resolvingSymlinksInPath()
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isHiddenKey]
        let contents = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                                     options: [.skipsHiddenFiles])) ?? []
        let used = usedFolders(sites)
        var entries: [RemoteFolderEntry] = contents.compactMap { url in
            let name = url.lastPathComponent
            guard !name.hasPrefix(".") else { return nil }
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isHidden == true { return nil }
            if isInLibrary(url.standardizedFileURL.resolvingSymlinksInPath(), root: root) { return nil }
            let isFolder = values?.isDirectory == true && values?.isPackage != true
            let path = url.standardizedFileURL.path
            return RemoteFolderEntry(name: name, path: path, isFolder: isFolder, siteAddress: isFolder ? used[path] : nil)
        }
        entries.sort { lhs, rhs in
            if lhs.isFolder != rhs.isFolder { return lhs.isFolder }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        if entries.count > maxEntries { entries = Array(entries.prefix(maxEntries)) }
        let path = folder.standardizedFileURL.path
        let isHome = path == root.path
        return RemoteFolderListing(path: path, displayPath: (path as NSString).abbreviatingWithTildeInPath,
                                   parent: isHome ? nil : folder.deletingLastPathComponent().standardizedFileURL.path,
                                   entries: entries)
    }

    /// The folders sites use, by path: a site's own folder, and for a site served from a `public`
    /// folder (Total CMS), the project folder above it too.
    static func usedFolders(_ sites: [Site]) -> [String: String] {
        var used: [String: String] = [:]
        for site in sites {
            let folder = URL(fileURLWithPath: site.folder).standardizedFileURL.resolvingSymlinksInPath()
            used[folder.path] = used[folder.path] ?? site.address
            if folder.lastPathComponent == "public" {
                let project = folder.deletingLastPathComponent().path
                used[project] = used[project] ?? site.address
            }
        }
        return used
    }

    static var outsideHome: RemoteFailure {
        RemoteFailure(code: .outsideHome, message: String(localized: "Patchy Remote can only use folders inside your home folder.", comment: "Patchy Remote: shown on the phone for a folder outside the Mac's home folder."))
    }

    static var notAllowed: RemoteFailure {
        RemoteFailure(code: .invalid, message: String(localized: "Patchy Remote can’t use that folder. Choose one inside your home folder, other than the home folder itself, Library or a hidden folder.", comment: "Patchy Remote: shown on the phone for a folder a site can't use. “Library” is the Library folder in the home folder."))
    }

    static var folderMissing: RemoteFailure {
        RemoteFailure(code: .notFound, message: String(localized: "That folder isn’t on the Mac anymore.", comment: "Patchy Remote: shown on the phone when a folder it asked for is gone."))
    }
}
