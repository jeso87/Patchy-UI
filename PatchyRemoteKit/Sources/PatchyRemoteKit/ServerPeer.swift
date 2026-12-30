import Foundation

/// The Mac's end of one connection, on any `RemoteChannel`. It challenges the phone, checks the proof
/// against the key the Mac holds for the claimed identity *now*, requires `hello` with the same
/// device ID, and only then lets commands through. A pairing connection can do nothing but pair.
@MainActor
final class ServerPeer {
    enum Phase {
        case awaitingAuth(nonce: Data)
        case awaitingHello(Identity)
        case pairing
        case paired(UUID)
        case closed
    }

    enum Identity {
        case pairing(secret: Data)
        case device(UUID)
    }

    let channel: RemoteChannel
    private(set) var phase: Phase
    private weak var server: RemoteServer?

    var deviceID: UUID? {
        if case .paired(let id) = phase { return id }
        return nil
    }

    init(channel: RemoteChannel, server: RemoteServer) {
        self.channel = channel
        self.server = server
        let nonce = DeviceAuth.randomBytes()
        phase = .awaitingAuth(nonce: nonce)
        channel.onClose = { [weak self] _ in self?.closed() }
        channel.onFrame = { [weak self] frame in self?.received(frame) }
        channel.send(.challenge(nonce: nonce))
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: RemoteLimits.handshakeTimeout)
            guard let self else { return }
            switch self.phase {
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

    // MARK: -

    private func received(_ frame: ChannelFrame) {
        guard let server else { close(); return }
        switch phase {
        case .awaitingAuth(let nonce):
            guard case .auth(let identity, let proof) = frame else { return refuse(server.notPairedFailure) }
            if identity == RemoteProtocol.pairingIdentity {
                guard let secret = server.currentPairingSecret() else { return refuse(server.inviteClosedFailure) }
                guard DeviceAuth.verify(proof: proof, key: secret, nonce: nonce, identity: identity) else { return refuse(server.notPairedFailure) }
                phase = .awaitingHello(.pairing(secret: secret))
            } else {
                guard let id = UUID(uuidString: identity), let key = server.key(for: id),
                      DeviceAuth.verify(proof: proof, key: key, nonce: nonce, identity: identity) else { return refuse(server.notPairedFailure) }
                phase = .awaitingHello(.device(id))
            }

        case .awaitingHello(let identity):
            guard case .message(.request(let request)) = frame, case .hello(let hello) = request.command else {
                return refuse(server.notPairedFailure, answering: frame)
            }
            guard hello.protocolVersion == RemoteProtocol.version else {
                return refuse(RemoteFailure(code: .unsupportedVersion, message: RemoteServer.Copy.version), answering: frame)
            }
            switch identity {
            case .device(let id):
                guard hello.deviceID == id else { return refuse(server.notPairedFailure, answering: frame) }
                phase = .paired(id)
                server.peerPaired(self)
                handle(request, from: id)
            case .pairing(let secret):
                phase = .pairing
                Task { @MainActor in
                    let result = await server.pair(hello: hello, secret: secret, peer: self)
                    guard case .pairing = self.phase else { return }
                    self.phase = .closed
                    self.channel.close(after: .message(.response(RemoteResponse(id: request.id, result: result))))
                }
            }

        case .pairing:
            // Anything but the hello already sent is refused; the pairing request stays open.
            if case .message(.request(let request)) = frame {
                send(.response(RemoteResponse(id: request.id, result: .failure(server.notPairedFailure))))
            }

        case .paired(let id):
            if case .message(.request(let request)) = frame { handle(request, from: id) }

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
        phase = .closed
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
