import Foundation

// The contract between Patchy UI on the Mac and the Patchy Remote app on an iPhone or iPad.
//
// Everything here is plain Codable data. Nothing in it is trusted because of what it says: the Mac
// only acts for a connection that authenticated with a paired device's key (see `RemoteServer`),
// and it re-checks every command against its own state, exactly as a click in its own window would.
//
// Changing a case or field that is already shipped breaks paired phones. Add new optional fields or
// new cases instead, and raise `RemoteProtocol.version` only when an old phone can no longer work.

public enum RemoteProtocol {
    /// Raised only for a change an older phone or Mac can't handle.
    public static let version = 1
    /// The Bonjour service Patchy UI advertises while Remote is turned on.
    public static let bonjourType = "_patchyui._tcp"
    /// The TLS-PSK identity a phone uses while pairing, before it has a key of its own.
    public static let pairingIdentity = "pairing"
}

// MARK: - Messages

/// One WebSocket message, in either direction.
public enum RemoteMessage: Codable, Sendable, Equatable {
    case request(RemoteRequest)
    case response(RemoteResponse)
    /// Sent by the Mac to every connected, paired phone whenever its state changes.
    case state(RemoteState)
}

public struct RemoteRequest: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var command: RemoteCommand

    public init(id: UUID = UUID(), command: RemoteCommand) {
        self.id = id
        self.command = command
    }
}

public struct RemoteResponse: Codable, Sendable, Equatable {
    /// The request this answers.
    public var id: UUID
    public var result: RemoteResult

    public init(id: UUID, result: RemoteResult) {
        self.id = id
        self.result = result
    }
}

/// What a phone can ask for. These mirror what a person can do in the Mac app's window.
public enum RemoteCommand: Codable, Sendable, Equatable {
    /// First message on every connection. While pairing, the Mac asks its user to approve the
    /// device and answers `.paired`; on a paired connection it answers `.state`.
    case hello(RemoteHello)
    case getState

    case startServer
    case stopServer
    case restartServer
    /// Switch the server to an installed PHP version, such as "8.4".
    case switchPHP(version: String)
    case refreshCertificates

    case share(address: String, mode: RemoteShareMode)
    case stopSharing(address: String)

    case addSite(RemoteAddSite)
    case removeSite(address: String)
    case changeFolder(address: String, folder: String)

    /// The folders and files in a folder on the Mac. nil lists the home folder. Paths outside the
    /// home folder are refused (`RemoteFailure.Code.outsideHome`).
    case listFolder(path: String?)
    /// Makes a folder named `name` inside `parent` and answers with the new folder's listing.
    case createFolder(parent: String, name: String)

    /// The phone's Forget This Mac: the Mac deletes this device's key and drops its connections.
    /// Answers `.ok` before the connection closes.
    case unpairThisDevice

    // Added for parity with the Mac window (protocol 1, newer Macs only; an older Mac answers
    // `.failure(.invalid)` because it can't decode the command).

    /// The newest lines of a site's error or access log, as the Errors and Visits tabs show them.
    case readLog(address: String, kind: RemoteLogKind, lines: Int)
    /// Update Total CMS / Update Packages: `composer update` with the server's PHP.
    case updateComposer(address: String)
    /// Set Up Faster Images for the server's PHP (libvips + ffi.enable).
    case setUpFasterImages
    case createGroup(name: String, sites: [String])
    case renameGroup(id: UUID, name: String)
    /// Deletes the group only; its sites become ungrouped.
    case deleteGroup(id: UUID)
    /// nil moves the site out of any group.
    case moveSite(address: String, groupID: UUID?)
    /// What the in-app browser needs to open sites through the preview proxy. Answered with `.preview`.
    case previewInfo
}

public enum RemoteLogKind: String, Codable, Sendable { case errors, visits }

public struct RemoteHello: Codable, Sendable, Equatable {
    public var protocolVersion: Int
    public var deviceID: UUID
    /// The name the Mac shows when asking to pair, and in Settings › Remote.
    public var deviceName: String
    public var appVersion: String

    public init(protocolVersion: Int = RemoteProtocol.version, deviceID: UUID, deviceName: String, appVersion: String) {
        self.protocolVersion = protocolVersion
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.appVersion = appVersion
    }
}

public enum RemoteResult: Codable, Sendable, Equatable {
    /// The command was carried out. The new state follows as a `.state` message.
    case ok
    case state(RemoteState)
    case folder(RemoteFolderListing)
    /// Pairing was approved on the Mac. The phone stores the key and reconnects with it.
    case paired(RemotePairingGrant)
    case failure(RemoteFailure)
    /// The answer to `readLog`.
    case log(RemoteLog)
    /// The answer to `previewInfo`.
    case preview(RemotePreviewInfo)
}

/// For the in-app browser (see the design, "Preview").
public struct RemotePreviewInfo: Codable, Sendable, Equatable {
    /// The certificate (DER) of the local CA that signs Patchy's sites (mkcert's root), so the browser
    /// can trust those sites and nothing else. nil when the Mac can't find it; pages then fail to load.
    public var rootCertificate: Data?

    public init(rootCertificate: Data?) {
        self.rootCertificate = rootCertificate
    }
}

public struct RemoteLog: Codable, Sendable, Equatable {
    public var address: String
    public var kind: RemoteLogKind
    /// Oldest first, already shortened the way the Mac's tab shows them.
    public var lines: [String]
    /// Plain summary, such as "3 errors today" or "No visits today".
    public var summary: String

    public init(address: String, kind: RemoteLogKind, lines: [String], summary: String) {
        self.address = address
        self.kind = kind
        self.lines = lines
        self.summary = summary
    }
}

public struct RemoteFailure: Codable, Sendable, Equatable, Error {
    public enum Code: String, Codable, Sendable {
        /// The key isn't (or is no longer) paired with this Mac.
        case notPaired
        /// The person on the Mac declined pairing, or didn't answer in time.
        case pairingDeclined
        /// Something else is running on the Mac; try again when `RemoteState.busy` clears.
        case busy
        /// The change needs the Mac password and password-free mode is off. It can only be set
        /// up on the Mac.
        case passwordRequired
        /// No site with that address.
        case notFound
        /// A path outside the home folder.
        case outsideHome
        /// The command doesn't make sense in the Mac's current state, or a field is invalid.
        case invalid
        /// Patchy ran and failed; `message` explains in plain words.
        case failed
        /// The Mac speaks a protocol this phone doesn't (or the reverse).
        case unsupportedVersion
    }

    public var code: Code
    /// Plain-language explanation from the Mac, already localized for the Mac's language.
    public var message: String
    /// The raw output behind "Show Details", if any.
    public var details: String?

    public init(code: Code, message: String, details: String? = nil) {
        self.code = code
        self.message = message
        self.details = details
    }
}

// MARK: - State

/// Everything the phone shows. The Mac sends a fresh copy after every change; the phone never
/// computes status itself.
public struct RemoteState: Codable, Sendable, Equatable {
    public var macName: String
    public var appVersion: String
    public var patchyVersion: String?
    /// False when Patchy isn't installed or can't answer; `problem` says why.
    public var patchyReady: Bool
    public var problem: String?

    public var serverRunning: Bool
    /// The toolbar text on the Mac, such as "Running · PHP 8.4".
    public var serverText: String
    public var activePHP: String?
    public var installedPHP: [String]
    public var trustEnabled: Bool

    /// The share feature exists (Patchy lists it).
    public var canShare: Bool
    /// The domain from `patchy share setup`, if one is connected.
    public var sharingDomain: String?

    /// Set while a change is running on the Mac, with its progress text.
    public var busy: String?
    /// The last change's failure, as the Mac's banner shows it.
    public var banner: String?

    public var sites: [RemoteSite]
    public var groups: [RemoteGroup]
    /// The Mac's Settings › General switch "Offer to install Total CMS 3 when adding a site".
    /// nil from a Mac that predates the field: treat as on.
    public var offersTotalCMS: Bool?
    /// The preview proxy's port on the Mac, while it's listening. nil from a Mac without Preview.
    public var previewPort: UInt16?

    public init(macName: String, appVersion: String, patchyVersion: String? = nil, patchyReady: Bool = true,
                problem: String? = nil, serverRunning: Bool = false, serverText: String = "",
                activePHP: String? = nil, installedPHP: [String] = [], trustEnabled: Bool = false,
                canShare: Bool = false, sharingDomain: String? = nil, busy: String? = nil,
                banner: String? = nil, sites: [RemoteSite] = [], groups: [RemoteGroup] = [],
                offersTotalCMS: Bool? = nil, previewPort: UInt16? = nil) {
        self.macName = macName
        self.appVersion = appVersion
        self.patchyVersion = patchyVersion
        self.patchyReady = patchyReady
        self.problem = problem
        self.serverRunning = serverRunning
        self.serverText = serverText
        self.activePHP = activePHP
        self.installedPHP = installedPHP
        self.trustEnabled = trustEnabled
        self.canShare = canShare
        self.sharingDomain = sharingDomain
        self.busy = busy
        self.banner = banner
        self.sites = sites
        self.groups = groups
        self.offersTotalCMS = offersTotalCMS
        self.previewPort = previewPort
    }
}

public struct RemoteSite: Codable, Sendable, Equatable, Identifiable, Hashable {
    public enum Health: String, Codable, Sendable { case ok, warning, error }

    public var address: String
    public var aliases: [String]
    public var folder: String
    public var folderExists: Bool
    public var health: Health
    /// The Mac's plain-language status line, such as "Secure · 233 days left".
    public var statusText: String
    public var share: RemoteShare?
    /// The name chosen with Change Address…, remembered per site.
    public var shareName: String?
    /// "Update Total CMS" or "Update Packages" when the site has a composer.json; nil otherwise.
    public var composerAction: String?
    /// The Images row for a Total CMS site that can use libvips: its status text, and whether
    /// Set Up Faster Images is offered. nil when the row isn't shown.
    public var imagesText: String?
    public var offersFasterImages: Bool?
    /// Today's counts, as the overview's Today section shows them.
    public var errorsToday: Int?
    public var visitsToday: Int?

    public var id: String { address }

    public init(address: String, aliases: [String] = [], folder: String, folderExists: Bool = true,
                health: Health = .ok, statusText: String = "", share: RemoteShare? = nil, shareName: String? = nil) {
        self.address = address
        self.aliases = aliases
        self.folder = folder
        self.folderExists = folderExists
        self.health = health
        self.statusText = statusText
        self.share = share
        self.shareName = shareName
    }
}

public struct RemoteShare: Codable, Sendable, Equatable, Hashable {
    public enum Phase: String, Codable, Sendable { case starting, sharing, failed }

    public var phase: Phase
    public var mode: RemoteShareMode
    public var url: String?
    public var username: String?
    public var password: String?
    /// A random link, new each share.
    public var isTemporary: Bool
    /// Set when `phase` is `.failed`: the Mac's explanation.
    public var failure: String?

    public init(phase: Phase, mode: RemoteShareMode, url: String? = nil, username: String? = nil,
                password: String? = nil, isTemporary: Bool = false, failure: String? = nil) {
        self.phase = phase
        self.mode = mode
        self.url = url
        self.username = username
        self.password = password
        self.isTemporary = isTemporary
        self.failure = failure
    }
}

/// Mirrors PatchyKit's `ShareMode`, which the phone can't import.
public enum RemoteShareMode: Codable, Sendable, Equatable, Hashable {
    case standard
    case temporary
    case temporaryWithPassword
    case domainWithPassword
    case domainWithoutPassword
    case named(String, password: Bool)
    case anonymous
}

public struct RemoteGroup: Codable, Sendable, Equatable, Identifiable, Hashable {
    public var id: UUID
    public var name: String
    public var sites: [String]
    public var isCollapsed: Bool

    public init(id: UUID, name: String, sites: [String], isCollapsed: Bool = false) {
        self.id = id
        self.name = name
        self.sites = sites
        self.isCollapsed = isCollapsed
    }
}

// MARK: - Adding a site and browsing folders

public struct RemoteAddSite: Codable, Sendable, Equatable {
    /// What the person typed: a name ("harbor-cafe", Patchy adds .test) or a full address.
    public var name: String
    /// The project folder on the Mac. With `installTotalCMS`, the site is served from its `public` folder.
    public var folder: String
    public var includeWWW: Bool
    public var installTotalCMS: Bool
    public var groupID: UUID?

    public init(name: String, folder: String, includeWWW: Bool = true, installTotalCMS: Bool = false, groupID: UUID? = nil) {
        self.name = name
        self.folder = folder
        self.includeWWW = includeWWW
        self.installTotalCMS = installTotalCMS
        self.groupID = groupID
    }
}

public struct RemoteFolderListing: Codable, Sendable, Equatable {
    /// Absolute path on the Mac.
    public var path: String
    /// The path for people, with ~ for the home folder.
    public var displayPath: String
    /// nil at the home folder: the phone can't go above it.
    public var parent: String?
    public var entries: [RemoteFolderEntry]

    public init(path: String, displayPath: String, parent: String?, entries: [RemoteFolderEntry]) {
        self.path = path
        self.displayPath = displayPath
        self.parent = parent
        self.entries = entries
    }
}

public struct RemoteFolderEntry: Codable, Sendable, Equatable, Identifiable, Hashable {
    public var name: String
    public var path: String
    public var isFolder: Bool
    /// The address of a site already using this folder, if any.
    public var siteAddress: String?

    public var id: String { path }

    public init(name: String, path: String, isFolder: Bool, siteAddress: String? = nil) {
        self.name = name
        self.path = path
        self.isFolder = isFolder
        self.siteAddress = siteAddress
    }
}

// MARK: - Pairing

/// What the Mac's QR code holds. One use, five minutes. Never stored by the Mac after it's used.
public struct RemotePairingInvite: Codable, Sendable, Equatable {
    public static let prefix = "PATCHYREMOTE1:"

    public var macID: UUID
    public var macName: String
    /// The Bonjour service name, to find the Mac on the local network.
    public var serviceName: String
    /// Addresses the phone can also try directly (Tailscale, VPN), with the port.
    public var hosts: [String]
    public var port: UInt16
    /// 32 random bytes: the TLS pre-shared key for the pairing connection.
    public var secret: Data
    public var expiresAt: Date

    public init(macID: UUID, macName: String, serviceName: String, hosts: [String], port: UInt16, secret: Data, expiresAt: Date) {
        self.macID = macID
        self.macName = macName
        self.serviceName = serviceName
        self.hosts = hosts
        self.port = port
        self.secret = secret
        self.expiresAt = expiresAt
    }
}

/// The Mac's answer once its user clicks Pair.
public struct RemotePairingGrant: Codable, Sendable, Equatable {
    public var macID: UUID
    public var macName: String
    /// This device's own pre-shared key from now on: 32 random bytes as the delegate returns it and
    /// as the phone stores it. On the wire this field carries the key sealed with AES-GCM under a key
    /// from the pairing's X25519 exchange (60 bytes), so the invite secret alone never reveals it.
    public var key: Data

    public init(macID: UUID, macName: String, key: Data) {
        self.macID = macID
        self.macName = macName
        self.key = key
    }
}

/// What the phone keeps (in its Keychain) for each paired Mac.
public struct RemotePairedMac: Codable, Sendable, Equatable, Identifiable {
    public var macID: UUID
    public var macName: String
    public var serviceName: String
    public var hosts: [String]
    public var port: UInt16
    public var deviceID: UUID
    public var key: Data

    public var id: UUID { macID }

    public init(macID: UUID, macName: String, serviceName: String, hosts: [String], port: UInt16, deviceID: UUID, key: Data) {
        self.macID = macID
        self.macName = macName
        self.serviceName = serviceName
        self.hosts = hosts
        self.port = port
        self.deviceID = deviceID
        self.key = key
    }
}

/// What the Mac keeps (in its Keychain) for each paired phone.
public struct RemotePairedDevice: Codable, Sendable, Equatable, Identifiable {
    public var deviceID: UUID
    public var name: String
    public var key: Data
    public var pairedAt: Date
    public var lastSeen: Date?

    public var id: UUID { deviceID }

    public init(deviceID: UUID, name: String, key: Data, pairedAt: Date, lastSeen: Date? = nil) {
        self.deviceID = deviceID
        self.name = name
        self.key = key
        self.pairedAt = pairedAt
        self.lastSeen = lastSeen
    }
}
