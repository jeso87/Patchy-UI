import Foundation

// The layer between a transport and the sessions on top of it.
//
// A `RemoteChannel` carries whole frames in both directions and says when it closes. The sessions
// (`ClientSession`, `ServerPeer`) do everything else: device authentication, request/response
// matching, timeouts and state. The local network connection (`NetworkChannel`: TLS 1.2 PSK +
// WebSocket) is one implementation; a later relay (for example iCloud, end-to-end encrypted with the
// paired key) only has to implement this protocol to reuse all of that.

/// One frame on a channel. On the wire a `.message` is exactly a `RemoteMessage` JSON document; the
/// two transport frames are separate objects whose keys never collide with `RemoteMessage`'s.
enum ChannelFrame: Equatable, Sendable {
    /// Server → phone, first frame on every connection: a fresh random nonce and the server's
    /// ephemeral Curve25519 public key for this connection (used by pairing, see `PairingExchange`).
    case challenge(nonce: Data, ephemeral: Data?)
    /// Phone → server, answer to the challenge: who it is, proof that it holds that identity's key,
    /// and (pairing only) the phone's ephemeral Curve25519 public key, covered by the proof.
    case auth(identity: String, proof: Data, ephemeral: Data?)
    case message(RemoteMessage)
}

extension ChannelFrame {
    private struct Challenge: Codable { var nonce: Data; var ephemeral: Data? }
    private struct Auth: Codable { var identity: String; var proof: Data; var ephemeral: Data? }
    private struct Transport: Codable { var challenge: Challenge?; var auth: Auth? }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        switch self {
        case .challenge(let nonce, let ephemeral):
            return try encoder.encode(Transport(challenge: Challenge(nonce: nonce, ephemeral: ephemeral)))
        case .auth(let identity, let proof, let ephemeral):
            return try encoder.encode(Transport(auth: Auth(identity: identity, proof: proof, ephemeral: ephemeral)))
        case .message(let message): return try encoder.encode(message)
        }
    }

    static func decode(_ data: Data) throws -> ChannelFrame {
        let decoder = JSONDecoder()
        if let message = try? decoder.decode(RemoteMessage.self, from: data) { return .message(message) }
        let transport = try decoder.decode(Transport.self, from: data)
        if let challenge = transport.challenge { return .challenge(nonce: challenge.nonce, ephemeral: challenge.ephemeral) }
        if let auth = transport.auth { return .auth(identity: auth.identity, proof: auth.proof, ephemeral: auth.ephemeral) }
        throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Unknown frame"))
    }
}

/// A connection that carries frames. Callbacks arrive on the main actor. Frames received before
/// `onFrame` is set are kept and delivered when it is.
@MainActor
protocol RemoteChannel: AnyObject {
    var onFrame: ((ChannelFrame) -> Void)? { get set }
    /// Called once, when the channel closes for any reason (nil: closed on purpose).
    var onClose: ((Error?) -> Void)? { get set }
    var isClosed: Bool { get }
    func send(_ frame: ChannelFrame)
    /// Sends `frame` (if any), then closes once it has been handed to the transport, or after
    /// `RemoteLimits.closeDeadline` at the latest, so a peer that never reads can't keep it open.
    func close(after frame: ChannelFrame?)
}

extension RemoteChannel {
    func close() { close(after: nil) }
}

/// Limits shared by every transport.
enum RemoteLimits {
    /// Largest frame either side accepts.
    static let maxMessageSize = 4 * 1024 * 1024
    /// How long a request waits for its answer.
    static let requestTimeout: Duration = .seconds(30)
    /// How long a pairing request waits for the person at the Mac.
    static let pairingTimeout: Duration = .seconds(120)
    /// How long a new connection has to authenticate and say hello.
    static let handshakeTimeout: Duration = .seconds(15)
    /// How long `close(after:)` waits for its last frame to go out before closing anyway.
    static let closeDeadline: Duration = .seconds(2)
    /// Connections that haven't authenticated yet (no TLS handshake or no proof). New ones beyond
    /// this are closed at once; each pending one is closed after `handshakeTimeout`.
    static let maxUnauthenticatedPeers = 8
    /// Connections authenticated with the invite secret, at most, at once. Only one of them can be
    /// waiting for the person at the Mac; the others are answered and closed.
    static let maxPairingPeers = 2
    /// Requests a pairing connection may send while it waits for approval before it's closed.
    static let maxStrayPairingRequests = 4
    /// Authenticated pairing attempts one invite allows before it's retired.
    static let pairingAttemptsPerInvite = 3
    /// Identifies a response about the connection as a whole (failed authentication) rather than a request.
    static let connectionResponseID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
}

/// Runs `operation`, but answers `fallback` if it takes longer than `timeout`. Unlike a task group,
/// doesn't wait for an operation that ignores cancellation.
@MainActor
func withTimeout<T: Sendable>(_ timeout: Duration, fallback: T, _ operation: @escaping @MainActor () async -> T) async -> T {
    let once = OnceFlag()
    return await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
        let work = Task { @MainActor in
            let value = await operation()
            guard !once.done else { return }
            once.done = true
            continuation.resume(returning: value)
        }
        Task { @MainActor in
            try? await Task.sleep(for: timeout)
            guard !once.done else { return }
            once.done = true
            work.cancel()
            continuation.resume(returning: fallback)
        }
    }
}

/// A flag set once; only touched on the main actor.
@MainActor
final class OnceFlag {
    var done = false
    init() {}
}
