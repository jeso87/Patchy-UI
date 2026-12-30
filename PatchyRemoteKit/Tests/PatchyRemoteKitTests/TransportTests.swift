import Foundation
import Network
import Testing
@testable import PatchyRemoteKit

// In-process loopback tests: a real RemoteServer and real clients on 127.0.0.1 (TLS 1.2 PSK +
// WebSocket), with a fake Patchy UI as the delegate.

@MainActor
final class FakeMac: RemoteServerDelegate {
    let macID = UUID()
    var keys: [UUID: Data] = [:]
    var secret: Data?
    var approve = true
    /// When set, approval waits until this is resumed.
    var holdApproval = false
    private var heldApproval: CheckedContinuation<Void, Never>?
    var pairingRequests: [RemoteHello] = []
    var handled: [(RemoteCommand, UUID)] = []
    var connectedHistory: [Set<UUID>] = []
    var retired = 0
    var state = RemoteState(macName: "Studio", appVersion: "1.5.1.5", serverRunning: true, serverText: "Running · PHP 8.4")
    /// Per-command answers; default: hello/getState → state, listFolder → a listing, others → ok.
    var answer: ((RemoteCommand) async -> RemoteResult)?

    func remoteServer(_ server: RemoteServer, keyForDevice deviceID: UUID) -> Data? { keys[deviceID] }
    func remoteServerPairingSecret(_ server: RemoteServer) -> Data? { secret }

    func remoteServer(_ server: RemoteServer, approvePairing hello: RemoteHello) async -> RemotePairingGrant? {
        pairingRequests.append(hello)
        if holdApproval { await withCheckedContinuation { heldApproval = $0 } }
        guard approve else { return nil }
        let key = DeviceAuth.randomBytes()
        keys[hello.deviceID] = key
        secret = nil
        return RemotePairingGrant(macID: macID, macName: "Studio", key: key)
    }

    func releaseApproval() { heldApproval?.resume(); heldApproval = nil }

    func remoteServer(_ server: RemoteServer, handle command: RemoteCommand, from deviceID: UUID) async -> RemoteResult {
        handled.append((command, deviceID))
        if let answer { return await answer(command) }
        switch command {
        case .hello, .getState: return .state(state)
        case .listFolder(let path):
            return .folder(RemoteFolderListing(path: path ?? "/Users/me", displayPath: "~", parent: nil,
                                               entries: [RemoteFolderEntry(name: "Sites", path: "/Users/me/Sites", isFolder: true)]))
        default: return .ok
        }
    }

    func remoteServer(_ server: RemoteServer, connectedDevicesChanged devices: Set<UUID>) { connectedHistory.append(devices) }
    func remoteServerPairingInviteRetired(_ server: RemoteServer) { retired += 1 }

    var commands: [RemoteCommand] { handled.map(\.0) }
}

@MainActor
func waitUntil(_ timeout: Duration = .seconds(10), _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

@MainActor
struct Rig {
    let mac = FakeMac()
    let server: RemoteServer
    let route = RemoteClient.Route(bonjour: false, attemptTimeout: .seconds(3))

    init(advertise: Bool = false, name: String = "PatchyRemoteKitTests-\(UUID().uuidString.prefix(8))") {
        server = RemoteServer(serviceName: name)
        server.advertises = advertise
        server.delegate = mac
    }

    func start() async throws {
        server.start()
        try await settle()
    }

    /// Waits for the listener to come back after a key change.
    func settle() async throws {
        let settled = await waitUntil { server.isRunning && server.port != nil && !server.isRestarting }
        try #require(settled)
    }

    func invite(expires: Date = .now + 300) -> RemotePairingInvite {
        let secret = DeviceAuth.randomBytes()
        mac.secret = secret
        server.reloadKeys()
        return RemotePairingInvite(macID: mac.macID, macName: "Studio", serviceName: server.serviceName, hosts: ["127.0.0.1"],
                                   port: server.port ?? 0, secret: secret, expiresAt: expires)
    }

    func hello(_ id: UUID = UUID(), name: String = "Test iPhone") -> RemoteHello {
        RemoteHello(deviceID: id, deviceName: name, appVersion: "1.0")
    }

    func pairDevice(name: String = "Test iPhone") async throws -> RemotePairedMac {
        let paired = try await RemoteClient.pair(invite: invite(), hello: hello(name: name), route: route)
        try await settle()
        return paired
    }

    func client(_ mac: RemotePairedMac) -> RemoteClient {
        let client = RemoteClient(mac: mac)
        client.route = route
        return client
    }

    func connected(_ paired: RemotePairedMac) async throws -> RemoteClient {
        let client = client(paired)
        client.connect(hello: hello(paired.deviceID))
        let ok = await waitUntil { client.status == .connected }
        try #require(ok, "status: \(client.status)")
        return client
    }

    /// A raw authenticated session, below RemoteClient, for tests that misbehave on purpose.
    func rawSession(identity: String, key: Data, proofKey: Data? = nil) async throws -> ClientSession {
        let endpoint = try #require(RemoteNetwork.endpoint(host: "127.0.0.1", port: server.port ?? 0))
        let channel = try await NetworkChannel.open(to: endpoint, identity: identity, key: key)
        let session = ClientSession(channel: channel)
        try await session.authenticate(identity: identity, key: proofKey ?? key)
        return session
    }
}

func failureCode(_ body: () async throws -> Void) async -> RemoteFailure.Code? {
    do { try await body(); return nil } catch let failure as RemoteFailure { return failure.code } catch { return nil }
}

@MainActor
@Suite struct TransportTests {
    @Test func pairingApprovedThenConnects() async throws {
        let rig = Rig()
        try await rig.start()
        let paired = try await rig.pairDevice(name: "Ana's iPhone")
        #expect(rig.mac.pairingRequests.map(\.deviceName) == ["Ana's iPhone"])
        #expect(paired.macID == rig.mac.macID)
        #expect(rig.mac.keys[paired.deviceID] == paired.key)
        #expect(paired.port == rig.server.port)
        #expect(rig.mac.retired == 1)

        let client = try await rig.connected(paired)
        #expect(client.state?.serverText == "Running · PHP 8.4")
        #expect(await waitUntil { rig.server.connectedDevices == [paired.deviceID] })
        #expect(rig.mac.connectedHistory.last == [paired.deviceID])
        client.disconnect()
        rig.server.stop()
    }

    @Test func pairingDeclined() async throws {
        let rig = Rig()
        try await rig.start()
        rig.mac.approve = false
        let code = await failureCode { _ = try await rig.pairDevice() }
        #expect(code == .pairingDeclined)
        #expect(rig.mac.pairingRequests.count == 1)
        #expect(rig.mac.keys.isEmpty)
        rig.server.stop()
    }

    @Test func pairedCommandRoundTrip() async throws {
        let rig = Rig()
        try await rig.start()
        let client = try await rig.connected(try await rig.pairDevice())

        #expect(try await client.send(.startServer) == .ok)
        guard case .folder(let listing) = try await client.send(.listFolder(path: nil)) else { Issue.record("no listing"); return }
        #expect(listing.entries.first?.name == "Sites")

        rig.mac.answer = { command in
            if case .removeSite = command { return .failure(RemoteFailure(code: .notFound, message: "No such site.")) }
            if case .restartServer = command { try? await Task.sleep(for: .milliseconds(300)) }
            return .ok
        }
        #expect(await failureCode { _ = try await client.send(.removeSite(address: "nope.test")) } == .notFound)

        // Concurrent requests are each answered by id, even out of order.
        async let slow = client.send(.restartServer)
        async let fast = client.send(.switchPHP(version: "8.3"))
        #expect(try await fast == .ok)
        #expect(try await slow == .ok)
        #expect(rig.mac.commands.contains(.switchPHP(version: "8.3")))
        #expect(rig.mac.handled.allSatisfy { $0.1 == client.mac.deviceID })
        client.disconnect()
        rig.server.stop()
    }

    @Test func wrongKeyIsRejected() async throws {
        let rig = Rig()
        try await rig.start()
        var paired = try await rig.pairDevice()
        paired.key = DeviceAuth.randomBytes()
        let client = rig.client(paired)
        client.connect(hello: rig.hello(paired.deviceID))
        // A wrong key for a known identity stalls the handshake until the attempt times out.
        #expect(await waitUntil(.seconds(6)) { if case .failed = client.status { return true }; return false })
        try await Task.sleep(for: .seconds(2))
        #expect(client.status != .connected)
        #expect(rig.mac.handled.isEmpty)
        #expect(rig.server.connectedDevices.isEmpty)
        client.disconnect()
        rig.server.stop()
    }

    @Test func unknownDeviceIsRejected() async throws {
        let rig = Rig()
        try await rig.start()
        let stranger = RemotePairedMac(macID: rig.mac.macID, macName: "Studio", serviceName: rig.server.serviceName, hosts: ["127.0.0.1"],
                                       port: rig.server.port ?? 0, deviceID: UUID(), key: DeviceAuth.randomBytes())
        let client = rig.client(stranger)
        client.connect(hello: rig.hello(stranger.deviceID))
        try await Task.sleep(for: .seconds(2.5))
        #expect(client.status != .connected)
        #expect(rig.mac.handled.isEmpty)

        // Claiming a paired device's identity in the proof while holding another key fails too.
        let paired = try await rig.pairDevice()
        let code = await failureCode {
            let session = try await rig.rawSession(identity: paired.deviceID.uuidString, key: paired.key, proofKey: DeviceAuth.randomBytes())
            let result = try await session.request(.hello(rig.hello(paired.deviceID)))
            if case .failure(let failure) = result { throw failure }
        }
        #expect(code == .notPaired)
        #expect(rig.mac.handled.isEmpty)
        client.disconnect()
        rig.server.stop()
    }

    @Test func connectionIsBoundToItsDevice() async throws {
        let rig = Rig()
        try await rig.start()
        let a = try await rig.pairDevice(name: "A")
        let b = try await rig.pairDevice(name: "B")
        // Authenticated as A, saying hello as B.
        let session = try await rig.rawSession(identity: a.deviceID.uuidString, key: a.key)
        let result = try await session.request(.hello(rig.hello(b.deviceID)))
        #expect(result == .failure(rig.server.notPairedFailure))
        #expect(await waitUntil { session.isClosed })
        #expect(rig.mac.handled.isEmpty)
        // And a command before hello isn't let through.
        let early = try await rig.rawSession(identity: a.deviceID.uuidString, key: a.key)
        #expect(await failureCode {
            let result = try await early.request(.startServer)
            if case .failure(let failure) = result { throw failure }
        } == .notPaired)
        #expect(rig.mac.handled.isEmpty)
        rig.server.stop()
    }

    @Test func pairingConnectionCannotSendCommands() async throws {
        let rig = Rig()
        try await rig.start()
        let invite = rig.invite()
        try await rig.settle()
        // A command instead of hello.
        let session = try await rig.rawSession(identity: RemoteProtocol.pairingIdentity, key: invite.secret)
        #expect(try await session.request(.getState) == .failure(rig.server.notPairedFailure))
        #expect(await waitUntil { session.isClosed })

        // A command while the pairing request waits for the person at the Mac.
        rig.mac.holdApproval = true
        let waiting = try await rig.rawSession(identity: RemoteProtocol.pairingIdentity, key: invite.secret)
        async let pairing = waiting.request(.hello(rig.hello()), timeout: .seconds(20))
        #expect(await waitUntil { rig.mac.pairingRequests.count == 1 })
        #expect(try await waiting.request(.stopServer) == .failure(rig.server.notPairedFailure))
        #expect(try await waiting.request(.listFolder(path: nil)) == .failure(rig.server.notPairedFailure))
        rig.mac.releaseApproval()
        guard case .paired = try await pairing else { Issue.record("not paired"); return }
        #expect(rig.mac.handled.isEmpty)
        rig.server.stop()
    }

    @Test func broadcastReachesClients() async throws {
        let rig = Rig()
        try await rig.start()
        let one = try await rig.connected(try await rig.pairDevice(name: "One"))
        let two = try await rig.connected(try await rig.pairDevice(name: "Two"))
        #expect(await waitUntil { rig.server.connectedDevices.count == 2 })
        let state = RemoteState(macName: "Studio", appVersion: "1.5.1.5", serverRunning: false, serverText: "Stopped",
                                sites: [RemoteSite(address: "harbor-cafe.test", folder: "/Users/me/Sites/harbor")])
        rig.server.broadcast(state)
        #expect(await waitUntil { one.state == state && two.state == state })
        one.disconnect()
        two.disconnect()
        rig.server.stop()
    }

    @Test func disconnectDropsClient() async throws {
        let rig = Rig()
        try await rig.start()
        let paired = try await rig.pairDevice()
        let client = try await rig.connected(paired)
        #expect(await waitUntil { rig.server.connectedDevices == [paired.deviceID] })
        // Unpair on the Mac.
        rig.mac.keys[paired.deviceID] = nil
        rig.server.disconnect(deviceID: paired.deviceID)
        #expect(await waitUntil { client.status != .connected })
        #expect(rig.server.connectedDevices.isEmpty)
        #expect(rig.mac.connectedHistory.last == [])
        try await Task.sleep(for: .seconds(2))
        #expect(client.status != .connected)
        #expect(await failureCode { _ = try await client.send(.getState) } == .failed)
        client.disconnect()
        rig.server.stop()
    }

    @Test func expiredInviteFails() async throws {
        let rig = Rig()
        try await rig.start()
        // Expired on the phone's clock.
        let old = rig.invite(expires: .now - 1)
        #expect(await failureCode { _ = try await RemoteClient.pair(invite: old, hello: rig.hello(), route: rig.route) } == .pairingDeclined)
        // Closed on the Mac (expired or taken off screen) while the listener still holds its key.
        let invite = rig.invite()
        rig.mac.secret = nil
        #expect(await failureCode { _ = try await RemoteClient.pair(invite: invite, hello: rig.hello(), route: rig.route) } == .pairingDeclined)
        #expect(rig.mac.pairingRequests.isEmpty)
        rig.server.stop()
    }

    @Test func inviteRetiresAfterThreeAttempts() async throws {
        let rig = Rig()
        try await rig.start()
        rig.mac.approve = false
        let invite = rig.invite()
        for _ in 0..<3 {
            #expect(await failureCode { _ = try await RemoteClient.pair(invite: invite, hello: rig.hello(), route: rig.route) } == .pairingDeclined)
        }
        #expect(rig.mac.retired == 1)
        rig.mac.approve = true
        let fourth = await failureCode { _ = try await RemoteClient.pair(invite: invite, hello: rig.hello(), route: rig.route) }
        #expect(fourth != nil)
        #expect(rig.mac.pairingRequests.count == 3)
        rig.server.stop()
    }

    @Test func deviceFromAnEarlierLaunchGetsIn() async throws {
        // The Mac knows the device (Keychain), but this server has never seen it.
        let rig = Rig()
        let deviceID = UUID()
        let key = DeviceAuth.randomBytes()
        rig.mac.keys[deviceID] = key
        try await rig.start()
        let paired = RemotePairedMac(macID: rig.mac.macID, macName: "Studio", serviceName: rig.server.serviceName, hosts: ["127.0.0.1"],
                                     port: rig.server.port ?? 0, deviceID: deviceID, key: key)
        let client = try await rig.connected(paired)
        #expect(try await client.send(.getState) == .state(rig.mac.state))
        client.disconnect()
        rig.server.stop()
    }

    @Test func clientReconnectsAfterServerRestarts() async throws {
        let rig = Rig()
        try await rig.start()
        let client = try await rig.connected(try await rig.pairDevice())
        let port = rig.server.port
        rig.server.stop()
        #expect(await waitUntil { client.status != .connected })
        rig.server.start()
        #expect(await waitUntil { rig.server.isRunning })
        #expect(rig.server.port == port)
        #expect(await waitUntil(.seconds(15)) { client.status == .connected })
        #expect(try await client.send(.restartServer) == .ok)
        client.disconnect()
        rig.server.stop()
    }

    @Test func oversizedRequestIsRefused() async throws {
        let rig = Rig()
        try await rig.start()
        let client = try await rig.connected(try await rig.pairDevice())
        let huge = String(repeating: "x", count: RemoteLimits.maxMessageSize + 1)
        #expect(await failureCode { _ = try await client.send(.createFolder(parent: "/Users/me", name: huge)) } == .invalid)
        #expect(try await client.send(.getState) == .state(rig.mac.state))
        client.disconnect()
        rig.server.stop()
    }

    @Test func findsTheMacByBonjour() async throws {
        let rig = Rig(advertise: true)
        try await rig.start()
        var paired = try await rig.pairDevice()
        paired.hosts = []
        let client = RemoteClient(mac: paired)
        client.route = RemoteClient.Route(bonjour: true, attemptTimeout: .seconds(6))
        client.connect(hello: rig.hello(paired.deviceID))
        #expect(await waitUntil(.seconds(20)) { client.status == .connected })
        client.disconnect()
        rig.server.stop()
    }

    @Test func framesRoundTrip() throws {
        let frames: [ChannelFrame] = [
            .challenge(nonce: Data(repeating: 1, count: 32), ephemeral: Data(repeating: 6, count: 32)),
            .challenge(nonce: Data(repeating: 1, count: 32), ephemeral: nil),
            .auth(identity: "pairing", proof: Data(repeating: 2, count: 32), ephemeral: Data(repeating: 7, count: 32)),
            .auth(identity: "pairing", proof: Data(repeating: 2, count: 32), ephemeral: nil),
            .message(.request(RemoteRequest(command: .getState))),
        ]
        for frame in frames { #expect(try ChannelFrame.decode(frame.encoded()) == frame) }
        let key = Data(repeating: 3, count: 32), nonce = Data(repeating: 4, count: 32)
        let proof = DeviceAuth.proof(key: key, nonce: nonce, identity: "A")
        #expect(DeviceAuth.verify(proof: proof, key: key, nonce: nonce, identity: "A"))
        #expect(!DeviceAuth.verify(proof: proof, key: key, nonce: nonce, identity: "B"))
        #expect(!DeviceAuth.verify(proof: proof, key: Data(repeating: 5, count: 32), nonce: nonce, identity: "A"))
    }
}
