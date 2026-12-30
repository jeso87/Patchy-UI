import CryptoKit
import Foundation
import Network
import Testing
@testable import PatchyRemoteKit

// Regression tests for the transport security review: stalled handshakes and connection floods,
// revoking connections when a device's key changes, and forward secrecy for the pairing grant.

/// A plain TCP connection to the server that never starts TLS: a stalled handshake.
@MainActor
final class StalledConnection {
    let connection: NWConnection
    private(set) var closedByServer = false

    init(port: UInt16) {
        connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .failed, .cancelled: self?.closedByServer = true
                default: break
                }
            }
        }
        connection.start(queue: .main)
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] _, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                if isComplete || error != nil { self.closedByServer = true; return }
                self.receive()
            }
        }
    }

    func cancel() { connection.cancel() }
}

extension Rig {
    /// A raw session that has said hello as `paired` and got the state back.
    func helloSession(_ paired: RemotePairedMac) async throws -> ClientSession {
        let session = try await rawSession(identity: paired.deviceID.uuidString, key: paired.key)
        let result = try await session.request(.hello(hello(paired.deviceID)))
        try #require(result == .state(mac.state), "hello: \(result)")
        return session
    }
}

@MainActor
@Suite struct TransportSecurityTests {
    // MARK: 1. Handshake timeout and connection caps

    @Test func stalledHandshakeIsClosedAtTheTimeout() async throws {
        let rig = Rig()
        rig.server.handshakeTimeout = .seconds(1)
        try await rig.start()
        let stalled = StalledConnection(port: try #require(rig.server.port))
        #expect(await waitUntil(.seconds(3)) { rig.server.peerCount == 1 })
        // Never finishes TLS, so a send could never complete: the timeout must close it anyway.
        #expect(await waitUntil(.seconds(4)) { rig.server.peerCount == 0 })
        #expect(await waitUntil(.seconds(3)) { stalled.closedByServer })
        stalled.cancel()
        rig.server.stop()
    }

    @Test func unauthenticatedConnectionsAreCapped() async throws {
        let rig = Rig()
        rig.server.handshakeTimeout = .seconds(3)
        try await rig.start()
        let port = try #require(rig.server.port)
        let cap = RemoteLimits.maxUnauthenticatedPeers
        let flood = (0..<(cap + 3)).map { _ in StalledConnection(port: port) }
        #expect(await waitUntil(.seconds(3)) { rig.server.refusedConnections == 3 })
        #expect(rig.server.unauthenticatedPeerCount == cap)
        // Refused ones are closed at once, long before the handshake timeout.
        #expect(await waitUntil(.seconds(2)) { flood.filter(\.closedByServer).count >= 3 })
        // Once the stalled ones time out, a real phone gets in.
        #expect(await waitUntil(.seconds(6)) { rig.server.unauthenticatedPeerCount == 0 })
        let client = try await rig.connected(try await rig.pairDevice())
        #expect(try await client.send(.getState) == .state(rig.mac.state))
        flood.forEach { $0.cancel() }
        client.disconnect()
        rig.server.stop()
    }

    @Test func pairingConnectionsAreCapped() async throws {
        let rig = Rig()
        try await rig.start()
        let invite = rig.invite()
        try await rig.settle()
        var held: [ClientSession] = []
        for _ in 0..<RemoteLimits.maxPairingPeers {
            held.append(try await rig.rawSession(identity: RemoteProtocol.pairingIdentity, key: invite.secret))
        }
        #expect(await waitUntil { rig.server.pairingPeerCount == RemoteLimits.maxPairingPeers })
        let extra = try await rig.rawSession(identity: RemoteProtocol.pairingIdentity, key: invite.secret)
        #expect(await failureCode {
            let result = try await extra.request(.hello(rig.hello()))
            if case .failure(let failure) = result { throw failure }
        } == .pairingDeclined)
        #expect(await waitUntil { extra.isClosed })
        #expect(rig.server.pairingPeerCount == RemoteLimits.maxPairingPeers)

        // A pairing connection that keeps sending requests while it waits is closed.
        rig.mac.holdApproval = true
        let waiting = held[0]
        let pairing = Task { try await waiting.request(.hello(rig.hello()), timeout: .seconds(20)) }
        #expect(await waitUntil { rig.mac.pairingRequests.count == 1 })
        for _ in 0..<RemoteLimits.maxStrayPairingRequests {
            #expect(try await waiting.request(.getState) == .failure(rig.server.notPairedFailure))
        }
        _ = try? await waiting.request(.getState)
        #expect(await waitUntil { waiting.isClosed })
        rig.mac.releaseApproval()
        _ = try? await pairing.value
        held.forEach { $0.close() }
        rig.server.stop()
    }

    // MARK: 2. Revoking connections when a device's key changes

    @Test func pairingAgainClosesTheOldConnections() async throws {
        let rig = Rig()
        try await rig.start()
        let first = try await rig.pairDevice()
        let client = try await rig.connected(first)
        let raw = try await rig.helloSession(first)
        #expect(await waitUntil { rig.server.connectedDevices == [first.deviceID] })

        // The same device pairs again: a new key.
        let second = try await RemoteClient.pair(invite: rig.invite(), hello: rig.hello(first.deviceID), route: rig.route)
        try await rig.settle()
        #expect(second.key != first.key)
        #expect(rig.mac.keys[first.deviceID] == second.key)
        #expect(await waitUntil { raw.isClosed })
        #expect(await waitUntil { client.status != .connected })
        let handledBefore = rig.mac.handled.count
        #expect(await failureCode { _ = try await client.send(.startServer) } != nil)
        #expect(rig.mac.handled.count == handledBefore)

        // The new key works; the old one stays out.
        client.disconnect()
        let fresh = try await rig.connected(second)
        #expect(try await fresh.send(.getState) == .state(rig.mac.state))
        let stale = rig.client(first)
        stale.connect(hello: rig.hello(first.deviceID))
        try await Task.sleep(for: .seconds(2))
        #expect(stale.status != .connected)
        stale.disconnect()
        fresh.disconnect()
        rig.server.stop()
    }

    @Test func aReplacedKeyStopsCommandsAndBroadcasts() async throws {
        let rig = Rig()
        try await rig.start()
        let paired = try await rig.pairDevice()
        let commands = try await rig.helloSession(paired)
        let listener = try await rig.helloSession(paired)
        var received: [RemoteState] = []
        listener.onState = { received.append($0) }
        let state = RemoteState(macName: "Studio", appVersion: "1.5.1.5", serverRunning: false, serverText: "Stopped")
        rig.server.broadcast(state)
        #expect(await waitUntil { received == [state] })

        // The Mac now holds a different key for the device (re-paired elsewhere, restored from backup…).
        rig.mac.keys[paired.deviceID] = DeviceAuth.randomBytes()
        let handledBefore = rig.mac.handled.count
        #expect(try await commands.request(.startServer) == .failure(rig.server.notPairedFailure))
        #expect(await waitUntil { commands.isClosed })
        #expect(rig.mac.handled.count == handledBefore)

        rig.server.broadcast(RemoteState(macName: "Studio", appVersion: "1.5.1.5", serverRunning: true, serverText: "Running"))
        #expect(await waitUntil { listener.isClosed })
        #expect(received == [state])
        #expect(await waitUntil { rig.server.connectedDevices.isEmpty })
        rig.server.stop()
    }

    @Test func aReplacedKeyIsRefusedAtHello() async throws {
        let rig = Rig()
        try await rig.start()
        let paired = try await rig.pairDevice()
        let session = try await rig.rawSession(identity: paired.deviceID.uuidString, key: paired.key)
        // Between the proof and hello, the key changes.
        try await Task.sleep(for: .milliseconds(200))
        rig.mac.keys[paired.deviceID] = DeviceAuth.randomBytes()
        #expect(try await session.request(.hello(rig.hello(paired.deviceID))) == .failure(rig.server.notPairedFailure))
        #expect(rig.mac.handled.isEmpty)
        rig.server.stop()
    }

    // MARK: 3. Forward secrecy for the pairing grant

    @Test func pairingExchangeAgreesAndHidesTheKey() throws {
        let nonce = DeviceAuth.randomBytes()
        let secret = DeviceAuth.randomBytes()
        let deviceKey = DeviceAuth.randomBytes()
        let macID = UUID(), deviceID = UUID()
        let serverPrivate = Curve25519.KeyAgreement.PrivateKey()
        let phone = try #require(PairingExchange(nonce: nonce, serverEphemeral: serverPrivate.publicKey.rawRepresentation))
        let server = try #require(PairingExchange(nonce: nonce, serverPrivate: serverPrivate, phoneEphemeral: phone.phoneEphemeral))

        let sealed = try server.seal(deviceKey: deviceKey, inviteSecret: secret, macID: macID, deviceID: deviceID)
        #expect(sealed != deviceKey)
        #expect(sealed.range(of: deviceKey) == nil)
        #expect(try phone.open(sealed: sealed, inviteSecret: secret, macID: macID, deviceID: deviceID) == deviceKey)

        // Someone who recorded everything on the wire (nonce, both public keys, the sealed grant) and
        // later learns the invite secret still can't open it: they lack both ephemeral private keys.
        let eavesdropper = try #require(PairingExchange(nonce: nonce, serverEphemeral: server.serverEphemeral))
        #expect(throws: (any Error).self) { try eavesdropper.open(sealed: sealed, inviteSecret: secret, macID: macID, deviceID: deviceID) }
        let impostor = try #require(PairingExchange(nonce: nonce, serverPrivate: Curve25519.KeyAgreement.PrivateKey(), phoneEphemeral: phone.phoneEphemeral))
        let forged = try impostor.seal(deviceKey: DeviceAuth.randomBytes(), inviteSecret: secret, macID: macID, deviceID: deviceID)
        #expect(throws: (any Error).self) { try phone.open(sealed: forged, inviteSecret: secret, macID: macID, deviceID: deviceID) }

        // Bound to the invite secret, the Mac and the device.
        #expect(throws: (any Error).self) { try phone.open(sealed: sealed, inviteSecret: DeviceAuth.randomBytes(), macID: macID, deviceID: deviceID) }
        #expect(throws: (any Error).self) { try phone.open(sealed: sealed, inviteSecret: secret, macID: UUID(), deviceID: deviceID) }
        #expect(throws: (any Error).self) { try phone.open(sealed: sealed, inviteSecret: secret, macID: macID, deviceID: UUID()) }
        var tampered = sealed
        tampered[tampered.count - 1] ^= 1
        #expect(throws: (any Error).self) { try phone.open(sealed: tampered, inviteSecret: secret, macID: macID, deviceID: deviceID) }

        // Invalid public keys are refused.
        #expect(PairingExchange(nonce: nonce, serverEphemeral: Data([1, 2, 3])) == nil)
        #expect(PairingExchange(nonce: nonce, serverPrivate: serverPrivate, phoneEphemeral: Data()) == nil)
    }

    @Test func pairingGrantIsSealedOnTheWire() async throws {
        let rig = Rig()
        try await rig.start()
        let invite = rig.invite()
        try await rig.settle()
        let hello = rig.hello()
        let session = try await rig.rawSession(identity: RemoteProtocol.pairingIdentity, key: invite.secret)
        let result = try await session.request(.hello(hello), timeout: .seconds(20))
        guard case .paired(let wire) = result else { Issue.record("not paired: \(result)"); return }
        let stored = try #require(rig.mac.keys[hello.deviceID])
        // What crossed the wire isn't the key, nor contains it…
        #expect(wire.key != stored)
        #expect(wire.key.range(of: stored) == nil)
        // …but the phone that took part opens it to exactly the key the Mac stored.
        #expect(try session.openGrant(wire, inviteSecret: invite.secret, deviceID: hello.deviceID).key == stored)
        #expect(throws: (any Error).self) { try session.openGrant(wire, inviteSecret: invite.secret, deviceID: UUID()) }
        rig.server.stop()
    }

    @Test func sessionsUseAnEphemeralKeyExchange() async throws {
        let rig = Rig()
        try await rig.start()
        let invite = rig.invite()
        try await rig.settle()
        let endpoint = try #require(RemoteNetwork.endpoint(host: "127.0.0.1", port: rig.server.port ?? 0))
        func suite(_ channel: PatchyRemoteKit.NetworkChannel) -> UInt16? {
            let metadata = channel.connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata
            return metadata.map { sec_protocol_metadata_get_negotiated_tls_ciphersuite($0.securityProtocolMetadata).rawValue }
        }
        let ecdhePSK = UInt16(TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256)
        let pairing = try await NetworkChannel.open(to: endpoint, identity: RemoteProtocol.pairingIdentity, key: invite.secret)
        #expect(suite(pairing) == ecdhePSK)
        pairing.close()
        let paired = try await rig.pairDevice()
        let device = try await NetworkChannel.open(to: endpoint, identity: paired.deviceID.uuidString, key: paired.key)
        #expect(suite(device) == ecdhePSK)
        device.close()
        rig.server.stop()
    }

    @Test func pairingWithoutAnEphemeralKeyIsRefused() async throws {
        let rig = Rig()
        try await rig.start()
        let invite = rig.invite()
        try await rig.settle()
        let endpoint = try #require(RemoteNetwork.endpoint(host: "127.0.0.1", port: rig.server.port ?? 0))
        let channel = try await NetworkChannel.open(to: endpoint, identity: RemoteProtocol.pairingIdentity, key: invite.secret)
        var challenge: (Data, Data?)?
        channel.onFrame = { frame in
            if case .challenge(let nonce, let ephemeral) = frame { challenge = (nonce, ephemeral) }
        }
        #expect(await waitUntil { challenge != nil })
        let (nonce, serverEphemeral) = try #require(challenge)
        #expect(serverEphemeral?.count == 32)
        // A valid proof of the invite secret, but no key agreement: the old, recordable flow.
        let proof = DeviceAuth.proof(key: invite.secret, nonce: nonce, identity: RemoteProtocol.pairingIdentity, serverEphemeral: serverEphemeral)
        channel.send(.auth(identity: RemoteProtocol.pairingIdentity, proof: proof, ephemeral: nil))
        #expect(await waitUntil { channel.isClosed })
        #expect(rig.mac.pairingRequests.isEmpty)
        rig.server.stop()
    }
}
