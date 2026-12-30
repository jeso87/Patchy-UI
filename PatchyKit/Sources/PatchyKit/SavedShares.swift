import Foundation

/// A share to start again when the app next opens: one whose link keeps its address, so links
/// already sent to people work again. Patchy keeps no share state of its own between runs.
public struct SavedShare: Codable, Equatable, Sendable {
    public var address: String
    public var mode: ShareMode
    /// The sharing domain the link was on. A share only comes back on the same domain, so a
    /// domain changed while the app was closed never publishes a site somewhere new.
    public var domain: String?

    public init(address: String, mode: ShareMode, domain: String?) {
        self.address = address
        self.mode = mode
        self.domain = domain
    }

    /// Only links at a fixed address are worth bringing back. A random or trycloudflare link
    /// would come back at a new address, so the old one is dead either way.
    public static func isWorthRestoring(_ access: ShareAccess) -> Bool {
        !access.isTemporary
    }
}

/// What to do with a saved share once the app has read Patchy's state.
public enum RestoreDecision: Equatable, Sendable {
    /// Start it now.
    case start
    /// Not yet: the server isn't running, or Patchy hasn't been read.
    case wait
    /// Forget it: the site is gone or no domain is connected any more.
    case forget
}

public enum ShareRestore {
    public static func decision(for share: SavedShare, snapshot: PatchySnapshot, domain: String?) -> RestoreDecision {
        guard snapshot.serverRunning else { return .wait }
        guard let domain, share.domain == domain, snapshot.sites.contains(where: { $0.address == share.address }) else { return .forget }
        return .start
    }

    /// Seconds to wait before attempt `attempt` (1-based) of a restored share that failed, or nil
    /// to give up. Right after login the network is often still coming up, so a few tries over
    /// about two minutes ride that out.
    public static func retryDelay(afterAttempt attempt: Int) -> Int? {
        let delays = [10, 20, 30, 60]
        return attempt <= delays.count ? delays[attempt - 1] : nil
    }
}

/// Keeps saved shares in a small JSON file in Application Support, beside the groups.
public struct SavedShareStore: Sendable {
    public let file: URL

    public init(file: URL) {
        self.file = file
    }

    public static var standard: SavedShareStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Library/Application Support")
        return SavedShareStore(file: support.appending(path: "Patchy UI/shares.json"))
    }

    public func load() -> [SavedShare] {
        guard let data = try? Data(contentsOf: file),
              let shares = try? JSONDecoder().decode([SavedShare].self, from: data) else { return [] }
        return shares
    }

    public func save(_ shares: [SavedShare]) {
        if shares.isEmpty {
            try? FileManager.default.removeItem(at: file)
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(shares.sorted { $0.address < $1.address }) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}

extension ShareMode: Codable {
    private enum CodingKeys: String, CodingKey { case kind, name, password }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(String.self, forKey: .kind) {
        case "standard": self = .standard
        case "temporary": self = .temporary
        case "temporaryWithPassword": self = .temporaryWithPassword
        case "domainWithPassword": self = .domainWithPassword
        case "domainWithoutPassword": self = .domainWithoutPassword
        case "named":
            self = .named(try container.decode(String.self, forKey: .name),
                          password: try container.decodeIfPresent(Bool.self, forKey: .password) ?? false)
        case "anonymous": self = .anonymous
        case let kind:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: container, debugDescription: "Unknown share kind \(kind)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .standard: try container.encode("standard", forKey: .kind)
        case .temporary: try container.encode("temporary", forKey: .kind)
        case .temporaryWithPassword: try container.encode("temporaryWithPassword", forKey: .kind)
        case .domainWithPassword: try container.encode("domainWithPassword", forKey: .kind)
        case .domainWithoutPassword: try container.encode("domainWithoutPassword", forKey: .kind)
        case .named(let name, let password):
            try container.encode("named", forKey: .kind)
            try container.encode(name, forKey: .name)
            try container.encode(password, forKey: .password)
        case .anonymous: try container.encode("anonymous", forKey: .kind)
        }
    }

    /// True when the link asks for a password, which Patchy makes new each share.
    public var asksForPassword: Bool {
        switch self {
        case .temporaryWithPassword, .domainWithPassword: true
        case .named(_, let password): password
        default: false
        }
    }
}
