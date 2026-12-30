import Foundation
import Observation

// The public API of the connection, fixed so the Mac and phone apps can be built against it while
// the transport is written. The bodies are filled in by the PatchyRemoteKit work (see
// docs/design/specs/2026-12-30-remote-design.md, "Transport"). Signatures may gain parameters with
// defaults; don't remove or rename anything the apps use without updating them.

// MARK: - Mac side

/// What Patchy UI provides to the server. Called on the main actor.
@MainActor
public protocol RemoteServerDelegate: AnyObject {
    /// The pre-shared key of a paired device, or nil if `deviceID` isn't paired.
    func remoteServer(_ server: RemoteServer, keyForDevice deviceID: UUID) -> Data?
    /// The secret of the invite on screen right now, if any. Pairing connections use it as their key.
    func remoteServerPairingSecret(_ server: RemoteServer) -> Data?
    /// A phone that knows the invite secret asks to pair. Show it on the Mac and wait for a click.
    /// Return a grant to pair, nil to decline.
    func remoteServer(_ server: RemoteServer, approvePairing hello: RemoteHello) async -> RemotePairingGrant?
    /// A command from a paired device. Never called for a pairing connection.
    func remoteServer(_ server: RemoteServer, handle command: RemoteCommand, from deviceID: UUID) async -> RemoteResult
    /// Connected paired devices changed (for Settings › Remote and "last seen").
    func remoteServer(_ server: RemoteServer, connectedDevicesChanged devices: Set<UUID>)
}

/// Listens for phones: Bonjour on the local network, TLS 1.2 with pre-shared keys, WebSocket framing,
/// one JSON `RemoteMessage` per WebSocket message.
@MainActor
@Observable
public final class RemoteServer {
    public weak var delegate: RemoteServerDelegate?
    /// The Bonjour service name, normally the Mac's name.
    public let serviceName: String
    /// Set once listening.
    public private(set) var port: UInt16?
    public private(set) var isRunning = false
    public private(set) var connectedDevices: Set<UUID> = []
    /// Why the listener stopped or couldn't start, in plain words.
    public private(set) var lastError: String?

    /// `port` nil lets the system choose; the chosen one is remembered by Patchy UI so invites stay valid.
    public init(serviceName: String, port: UInt16? = nil) {
        self.serviceName = serviceName
        self.requestedPort = port
    }

    let requestedPort: UInt16?

    public func start() {
        // Implemented by the transport work.
    }

    public func stop() {
        // Implemented by the transport work.
    }

    /// Sends the state to every connected, paired device.
    public func broadcast(_ state: RemoteState) {
        // Implemented by the transport work.
    }

    /// Drops a device's connections, for example after it's unpaired.
    public func disconnect(deviceID: UUID) {
        // Implemented by the transport work.
    }
}

// MARK: - Phone side

/// One paired Mac, as the phone sees it.
@MainActor
@Observable
public final class RemoteClient {
    public enum Status: Equatable, Sendable {
        case idle
        case connecting
        case connected
        /// A plain-language reason, such as "Patchy UI isn't reachable. Check that the Mac is awake and on the same network."
        case failed(String)
    }

    public let mac: RemotePairedMac
    public private(set) var status: Status = .idle
    /// The latest state the Mac sent.
    public private(set) var state: RemoteState?

    public init(mac: RemotePairedMac) {
        self.mac = mac
    }

    /// Connects (Bonjour service first, then each of `mac.hosts`) and keeps reconnecting while the
    /// app is in the foreground until `disconnect()`.
    public func connect(hello: RemoteHello) {
        // Implemented by the transport work.
    }

    public func disconnect() {
        // Implemented by the transport work.
    }

    /// Sends a command and waits for its answer. Throws `RemoteFailure` for a failure result and
    /// for a lost connection (code `.failed`).
    public func send(_ command: RemoteCommand) async throws -> RemoteResult {
        throw RemoteFailure(code: .failed, message: "Not connected.")
    }

    /// Pairs with the Mac in an invite: connects with the invite secret, sends `hello`, and waits for
    /// the person on the Mac to approve (up to two minutes).
    public static func pair(invite: RemotePairingInvite, hello: RemoteHello) async throws -> RemotePairedMac {
        throw RemoteFailure(code: .failed, message: "Not implemented.")
    }
}

// MARK: - Invite encoding

extension RemotePairingInvite {
    /// The QR code's text.
    public var encoded: String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = .sortedKeys
        let data = (try? encoder.encode(self)) ?? Data()
        return Self.prefix + data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public init?(encoded text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix(Self.prefix) else { return nil }
        var base64 = String(text.dropFirst(Self.prefix.count))
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let data = Data(base64Encoded: base64),
              let invite = try? decoder.decode(RemotePairingInvite.self, from: data),
              invite.secret.count == 32 else { return nil }
        self = invite
    }

    public func isOpen(now: Date = .now) -> Bool { now < expiresAt }
}
