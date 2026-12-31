import Foundation
import Network

/// The phone's end of one authenticated connection, on any `RemoteChannel`: answers the server's
/// challenge, matches responses to requests by id, times requests out, and passes `.state` on.
@MainActor
final class ClientSession {
    /// The Mac's address as this connection reached it (after Bonjour resolved it), for the preview proxy.
    var remoteHost: NWEndpoint.Host?
    let channel: RemoteChannel
    var onState: ((RemoteState) -> Void)?
    /// Called once when the channel closes.
    var onClose: ((Error?) -> Void)?

    private var pending: [UUID: CheckedContinuation<RemoteResult, Error>] = [:]
    private var challengeWaiter: CheckedContinuation<(Data, Data?), Error>?
    private var receivedChallenge: (nonce: Data, ephemeral: Data?)?
    /// The pairing key agreement, once `authenticate` ran with the pairing identity.
    private var pairingExchange: PairingExchange?
    /// Set when the server refused the connection as a whole.
    private var connectionFailure: RemoteFailure?
    private(set) var isClosed = false

    static let lostConnection = RemoteFailure(code: .failed, message: "The connection to the Mac was lost.")
    static let tooLarge = RemoteFailure(code: .invalid, message: "That's too much to send to the Mac at once.")
    static let noAnswer = RemoteFailure(code: .failed, message: "Patchy UI on the Mac didn't answer in time.")
    static let badPairing = RemoteFailure(code: .failed, message: "The Mac's answer to pairing couldn't be checked. Show a new code on the Mac and scan it again.")

    init(channel: RemoteChannel) {
        self.channel = channel
        channel.onClose = { [weak self] error in self?.closed(error) }
        channel.onFrame = { [weak self] frame in self?.received(frame) }
        if channel.isClosed { closed(nil) }
    }

    /// Answers the server's challenge for `identity` with `key`.
    /// With the pairing identity, also starts the ephemeral key agreement that `openGrant` finishes.
    func authenticate(identity: String, key: Data, timeout: Duration = RemoteLimits.handshakeTimeout) async throws {
        let nonce: Data, serverEphemeral: Data?
        if let receivedChallenge {
            (nonce, serverEphemeral) = receivedChallenge
        } else {
            (nonce, serverEphemeral) = try await withCheckedThrowingContinuation { continuation in
                if isClosed { continuation.resume(throwing: connectionFailure ?? Self.lostConnection); return }
                challengeWaiter = continuation
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: timeout)
                    guard let self, let waiter = self.challengeWaiter else { return }
                    self.challengeWaiter = nil
                    waiter.resume(throwing: Self.noAnswer)
                    self.channel.close()
                }
            }
        }
        var phoneEphemeral: Data?
        if identity == RemoteProtocol.pairingIdentity {
            guard let serverEphemeral, let exchange = PairingExchange(nonce: nonce, serverEphemeral: serverEphemeral) else {
                channel.close()
                throw Self.badPairing
            }
            pairingExchange = exchange
            phoneEphemeral = exchange.phoneEphemeral
        }
        let proof = DeviceAuth.proof(key: key, nonce: nonce, identity: identity, serverEphemeral: serverEphemeral, phoneEphemeral: phoneEphemeral)
        channel.send(.auth(identity: identity, proof: proof, ephemeral: phoneEphemeral))
    }

    /// Opens the device key the Mac sealed for this pairing connection (see `PairingExchange`).
    func openGrant(_ grant: RemotePairingGrant, inviteSecret: Data, deviceID: UUID) throws -> RemotePairingGrant {
        guard let pairingExchange,
              let key = try? pairingExchange.open(sealed: grant.key, inviteSecret: inviteSecret, macID: grant.macID, deviceID: deviceID),
              key.count == 32 else { throw Self.badPairing }
        var grant = grant
        grant.key = key
        return grant
    }

    /// Sends a command and returns the Mac's result, including a `.failure` result. Throws only when
    /// the connection is lost or the Mac doesn't answer in time.
    func request(_ command: RemoteCommand, timeout: Duration = RemoteLimits.requestTimeout) async throws -> RemoteResult {
        let request = RemoteRequest(command: command)
        if let size = try? ChannelFrame.message(.request(request)).encoded().count, size > RemoteLimits.maxMessageSize {
            throw Self.tooLarge
        }
        return try await withCheckedThrowingContinuation { continuation in
            if isClosed { continuation.resume(throwing: connectionFailure ?? Self.lostConnection); return }
            pending[request.id] = continuation
            channel.send(.message(.request(request)))
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: timeout)
                guard let self, let waiter = self.pending.removeValue(forKey: request.id) else { return }
                waiter.resume(throwing: Self.noAnswer)
            }
        }
    }

    func close() { channel.close() }

    // MARK: -

    private func received(_ frame: ChannelFrame) {
        switch frame {
        case .challenge(let nonce, let ephemeral):
            guard receivedChallenge == nil else { return }
            receivedChallenge = (nonce, ephemeral)
            if let waiter = challengeWaiter {
                challengeWaiter = nil
                waiter.resume(returning: (nonce, ephemeral))
            }
        case .message(.response(let response)):
            if response.id == RemoteLimits.connectionResponseID, case .failure(let failure) = response.result {
                connectionFailure = failure
                failAll(failure)
            } else if let waiter = pending.removeValue(forKey: response.id) {
                waiter.resume(returning: response.result)
            }
        case .message(.state(let state)):
            onState?(state)
        case .message(.request), .auth:
            break // The Mac never asks the phone anything.
        }
    }

    private func failAll(_ error: Error) {
        if let waiter = challengeWaiter {
            challengeWaiter = nil
            waiter.resume(throwing: error)
        }
        let waiters = pending
        pending = [:]
        for waiter in waiters.values { waiter.resume(throwing: error) }
    }

    private func closed(_ error: Error?) {
        guard !isClosed else { return }
        isClosed = true
        failAll(connectionFailure ?? Self.lostConnection)
        let onClose = self.onClose
        self.onClose = nil
        onClose?(connectionFailure ?? error)
    }
}
