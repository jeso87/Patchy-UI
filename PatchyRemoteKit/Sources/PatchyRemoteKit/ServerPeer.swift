import CryptoKit
import Foundation

/// The Mac's end of one connection, on any `RemoteChannel`. It challenges the phone, checks the proof
/// against the key the Mac holds for the claimed identity *now*, requires `hello` with the same
/// device ID, and only then lets commands through. A pairing connection can do nothing but pair.
///
/// A device connection remembers which key it proved (as a digest) and is closed as soon as the Mac
/// holds a different key for that device, or none: checked at hello, before every command and
/// before every broadcast, so pairing again or unpairing revokes the old connection at once.
@MainActor
final class ServerPeer {
    enum Phase {
        case awaitingAuth(nonce: Data)
        case awaitingHello(Identity)
        case pairing
        case paired(UUID, keyDigest: Data)
        case closed
    }

    enum Identity {
        case pairing(secret: Data, exchange: PairingExchange)
        case device(UUID, keyDigest: Data)
    }

    let channel: RemoteChannel
    private(set) var phase: Phase
    private weak var server: RemoteServer?
    /// This connection's ephemeral key, for pairing's key agreement. Never leaves memory.
    private let ephemeral = Curve25519.KeyAgreement.PrivateKey()
    private var strayPairingRequests = 0

    var deviceID: UUID? {
        if case .paired(let id, _) = phase { return id }
        return nil
    }

    /// Hasn't proved any key yet.
    var isUnauthenticated: Bool {
        if case .awaitingAuth = phase { return true }
        return false
    }

    /// Authenticated with the invite secret.
    var isPairing: Bool {
        switch phase {
        case .pairing, .awaitingHello(.pairing): return true
        default: return false
        }
    }

    /// Authenticated as `deviceID`, before or after hello.
    func claims(_ deviceID: UUID) -> Bool {
        switch phase {
        case .paired(let id, _), .awaitingHello(.device(let id, _)): return id == deviceID
        default: return false
        }
    }

    init(channel: RemoteChannel, server: RemoteServer, handshakeTimeout: Duration = RemoteLimits.handshakeTimeout) {
        self.channel = channel
        self.server = server
        let nonce = DeviceAuth.randomBytes()
        phase = .awaitingAuth(nonce: nonce)
        channel.onClose = { [weak self] _ in self?.closed() }
        channel.onFrame = { [weak self] frame in self?.received(frame) }
        channel.send(.challenge(nonce: nonce, ephemeral: ephemeral.publicKey.rawRepresentation))
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: handshakeTimeout)
            guard let self else { return }
            switch self.phase {
            // A hard close: `refuse` never waits on a peer that doesn't read (see `close(after:)`).
            case .awaitingAuth, .awaitingHello: self.refuse(RemoteFailure(code: .invalid, message: RemoteServer.Copy.noHello))
            default: break
            }
        }
    }

    func close() {
        channel.close()
        closed()
    }

    func send(_ message: RemoteMessage) {
        channel.send(.message(message))
    }

    /// Whether the key this connection proved is still the device's key on the Mac.
    var isKeyCurrent: Bool {
        guard case .paired(let id, let digest) = phase else { return false }
        return server?.keyIsCurrent(digest, for: id) == true
    }

    /// Closes a device connection whose key was replaced or removed, telling the phone why.
    func revoke() {
        guard let server else { close(); return }
        refuse(server.notPairedFailure)
    }

    // MARK: -

    private func received(_ frame: ChannelFrame) {
        guard let server else { close(); return }
        switch phase {
        case .awaitingAuth(let nonce):
            guard case .auth(let identity, let proof, let phoneEphemeral) = frame else { return refuse(server.notPairedFailure) }
            let serverEphemeral = ephemeral.publicKey.rawRepresentation
            if identity == RemoteProtocol.pairingIdentity {
                guard let secret = server.currentPairingSecret() else { return refuse(server.inviteClosedFailure) }
                guard let phoneEphemeral,
                      DeviceAuth.verify(proof: proof, key: secret, nonce: nonce, identity: identity,
                                        serverEphemeral: serverEphemeral, phoneEphemeral: phoneEphemeral),
                      let exchange = PairingExchange(nonce: nonce, serverPrivate: ephemeral, phoneEphemeral: phoneEphemeral)
                else { return refuse(server.notPairedFailure) }
                guard server.pairingPeerCount < RemoteLimits.maxPairingPeers else {
                    return refuse(RemoteFailure(code: .pairingDeclined, message: RemoteServer.Copy.anotherPairing))
                }
                phase = .awaitingHello(.pairing(secret: secret, exchange: exchange))
            } else {
                guard let id = UUID(uuidString: identity), let key = server.key(for: id),
                      DeviceAuth.verify(proof: proof, key: key, nonce: nonce, identity: identity,
                                        serverEphemeral: serverEphemeral, phoneEphemeral: phoneEphemeral)
                else { return refuse(server.notPairedFailure) }
                phase = .awaitingHello(.device(id, keyDigest: DeviceAuth.digest(key)))
            }

        case .awaitingHello(let identity):
            guard case .message(.request(let request)) = frame, case .hello(let hello) = request.command else {
                return refuse(server.notPairedFailure, answering: frame)
            }
            guard hello.protocolVersion == RemoteProtocol.version else {
                return refuse(RemoteFailure(code: .unsupportedVersion, message: RemoteServer.Copy.version), answering: frame)
            }
            switch identity {
            case .device(let id, let digest):
                guard hello.deviceID == id, server.keyIsCurrent(digest, for: id) else { return refuse(server.notPairedFailure, answering: frame) }
                phase = .paired(id, keyDigest: digest)
                server.peerPaired(self)
                handle(request, from: id)
            case .pairing(let secret, let exchange):
                phase = .pairing
                Task { @MainActor in
                    var result = await server.pair(hello: hello, secret: secret, peer: self)
                    guard case .pairing = self.phase else { return }
                    self.phase = .closed
                    if case .paired(var grant) = result {
                        // The device key never crosses the wire in a form the invite secret alone opens.
                        guard let sealed = try? exchange.seal(deviceKey: grant.key, inviteSecret: secret, macID: grant.macID, deviceID: hello.deviceID) else {
                            self.channel.close()
                            return
                        }
                        grant.key = sealed
                        result = .paired(grant)
                    }
                    self.channel.close(after: .message(.response(RemoteResponse(id: request.id, result: result))))
                }
            }

        case .pairing:
            // Anything but the hello already sent is refused; the pairing request stays open, up to a point.
            if case .message(.request(let request)) = frame {
                strayPairingRequests += 1
                guard strayPairingRequests <= RemoteLimits.maxStrayPairingRequests else { return refuse(server.notPairedFailure, answering: frame) }
                send(.response(RemoteResponse(id: request.id, result: .failure(server.notPairedFailure))))
            }

        case .paired(let id, _):
            if case .message(.request(let request)) = frame {
                // Re-check on every command: pairing again or unpairing takes effect at once.
                guard isKeyCurrent else { return refuse(server.notPairedFailure, answering: frame) }
                handle(request, from: id)
            }

        case .closed:
            break
        }
    }

    private func handle(_ request: RemoteRequest, from id: UUID) {
        guard let server else { return }
        Task { @MainActor in
            let result = await server.handle(request.command, from: id)
            guard case .paired = self.phase else { return }
            self.send(.response(RemoteResponse(id: request.id, result: result)))
        }
    }

    /// Ends the connection with a reason the phone can show: as the answer to the request that
    /// caused it, or as a connection-level response.
    private func refuse(_ failure: RemoteFailure, answering frame: ChannelFrame? = nil) {
        var id = RemoteLimits.connectionResponseID
        if case .message(.request(let request))? = frame { id = request.id }
        let wasPaired = deviceID != nil
        phase = .closed
        if wasPaired { server?.peerUnpaired(self) }
        // Both, so a phone waiting on either learns why.
        if id != RemoteLimits.connectionResponseID {
            channel.send(.message(.response(RemoteResponse(id: id, result: .failure(failure)))))
        }
        channel.close(after: .message(.response(RemoteResponse(id: RemoteLimits.connectionResponseID, result: .failure(failure)))))
    }

    private func closed() {
        let wasPaired = deviceID != nil
        phase = .closed
        server?.peerClosed(self, wasPaired: wasPaired)
    }
}
