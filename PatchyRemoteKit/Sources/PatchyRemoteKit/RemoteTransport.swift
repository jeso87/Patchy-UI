import Foundation
import Network
import Observation

// The public API of the connection (see docs/design/specs/2026-12-30-remote-design.md, "Transport").
// Signatures may gain parameters with defaults; don't remove or rename anything the apps use without
// updating them. Layers: `RemoteChannel` (frames; `NetworkChannel` is the TLS-PSK + WebSocket one),
// `DeviceAuth` (binds a connection to a key), `ClientSession` / `ServerPeer` (requests, timeouts,
// state), and these two classes on top.

// MARK: - Mac side

/// What Patchy UI provides to the server. Called on the main actor.
@MainActor
public protocol RemoteServerDelegate: AnyObject {
    /// The pre-shared key of a paired device, or nil if `deviceID` isn't paired.
    func remoteServer(_ server: RemoteServer, keyForDevice deviceID: UUID) -> Data?
    /// The secret of the invite on screen right now, if any. Pairing connections use it as their key.
    /// Return nil once the invite has expired or been used. Call `reloadKeys()` after showing a new one.
    func remoteServerPairingSecret(_ server: RemoteServer) -> Data?
    /// A phone that knows the invite secret asks to pair. Show it on the Mac and wait for a click.
    /// Return a grant to pair, nil to decline. Store the device and its key before returning the
    /// grant: the phone reconnects with it at once. After two minutes the server stops waiting and
    /// declines; the task is cancelled then, so dismiss the request when it is.
    func remoteServer(_ server: RemoteServer, approvePairing hello: RemoteHello) async -> RemotePairingGrant?
    /// A command from a paired device, including the `hello` that opens each paired connection
    /// (answer it with `.state`). Never called for a pairing connection.
    func remoteServer(_ server: RemoteServer, handle command: RemoteCommand, from deviceID: UUID) async -> RemoteResult
    /// Connected paired devices changed (for Settings › Remote and "last seen").
    func remoteServer(_ server: RemoteServer, connectedDevicesChanged devices: Set<UUID>)
    /// The invite on screen can't be used any more: it paired a device, or reached its limit of
    /// attempts. Take it off the screen (and return nil from `remoteServerPairingSecret`).
    func remoteServerPairingInviteRetired(_ server: RemoteServer)
}

extension RemoteServerDelegate {
    public func remoteServerPairingInviteRetired(_ server: RemoteServer) {}
}

/// Listens for phones: Bonjour on the local network, TLS 1.2 with pre-shared keys, WebSocket framing,
/// one JSON `RemoteMessage` per WebSocket message.
///
/// Network.framework copies pre-shared keys when a listener starts, so the server registers the keys
/// it knows (the invite secret and every device it has seen) and restarts the listener on the same
/// port when that set changes; open connections stay up. A paired device the server hasn't seen since
/// launch fails its first handshake, which makes the server look its key up and reload; the phone's
/// next try (within a second) gets in.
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
    /// The preview proxy's port while it's listening (`RemoteState.previewPort`).
    public private(set) var previewPort: UInt16?
    /// The in-app browser's proxy. Set the site names it may open with `setAllowedHosts`.
    @ObservationIgnored public let preview = PreviewProxy()

    /// `port` nil lets the system choose; the chosen one is remembered by Patchy UI so invites stay valid.
    /// If the requested port is taken, the system chooses another; read `port` once running.
    public init(serviceName: String, port: UInt16? = nil) {
        self.serviceName = serviceName
        self.requestedPort = port
    }

    let requestedPort: UInt16?

    @ObservationIgnored private var wanted = false
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let registry = KeyRegistry()
    @ObservationIgnored private var registeredKeys: [String: Data] = [:]
    @ObservationIgnored private var knownDevices: Set<UUID> = []
    @ObservationIgnored private var peers: [ObjectIdentifier: ServerPeer] = [:]
    @ObservationIgnored private var retiredSecrets: Set<Data> = []
    @ObservationIgnored private var pairingAttempts: [Data: Int] = [:]
    @ObservationIgnored private var pairingInProgress = false
    /// The device keys the preview proxy was last started with.
    @ObservationIgnored private var previewKeys: [String: Data]?
    /// True between a key change and the new listener being ready. Connections that arrive then can
    /// hang until the phone's attempt times out and it tries again.
    @ObservationIgnored private(set) var isRestarting = false
    /// Advertise on Bonjour. Off in tests that only use addresses.
    @ObservationIgnored var advertises = true
    /// How long a new connection has to authenticate and say hello. Shorter in tests.
    @ObservationIgnored var handshakeTimeout = RemoteLimits.handshakeTimeout
    /// Connections closed on arrival because too many were still unauthenticated.
    @ObservationIgnored private(set) var refusedConnections = 0

    /// Open connections that haven't proved a key yet.
    var unauthenticatedPeerCount: Int { peers.values.filter(\.isUnauthenticated).count }
    /// Open connections authenticated with the invite secret.
    var pairingPeerCount: Int { peers.values.filter(\.isPairing).count }
    var peerCount: Int { peers.count }

    public func start() {
        guard !wanted else { return }
        wanted = true
        lastError = nil
        registeredKeys = desiredKeys()
        preview.onPort = { [weak self] port in
            MainActor.assumeIsolated {
                guard let self, self.wanted || port == nil else { return }
                self.previewPort = port
            }
        }
        restartPreviewIfNeeded()
        // After a stop, come back on the same port so phones find the Mac where they left it.
        startListener(on: (port ?? requestedPort).flatMap(NWEndpoint.Port.init(rawValue:)) ?? .any, attempt: 0, isRestart: false)
    }

    public func stop() {
        guard wanted else { return }
        wanted = false
        generation += 1
        listener?.cancel()
        listener = nil
        isRunning = false
        isRestarting = false
        preview.stop()
        previewKeys = nil
        previewPort = nil
        let open = Array(peers.values)
        peers = [:]
        for peer in open { peer.close() }
        updateConnectedDevices()
    }

    /// Sends the state to every connected, paired device.
    public func broadcast(_ state: RemoteState) {
        for peer in peers.values where peer.deviceID != nil {
            // A connection whose key was replaced or removed gets nothing more.
            if peer.isKeyCurrent { peer.send(.state(state)) } else { peer.revoke() }
        }
    }

    /// Drops a device's connections, for example after it's unpaired. Its key is dropped from the
    /// listener too once the delegate no longer returns it.
    public func disconnect(deviceID: UUID) {
        for peer in peers.values where peer.claims(deviceID) { peer.close() }
        reloadKeys()
    }

    /// Asks the delegate for the keys again (a new invite, an unpaired device) and restarts the
    /// listener if they changed. Open connections stay up.
    public func reloadKeys() {
        guard wanted else { return }
        let desired = desiredKeys()
        guard desired != registeredKeys else { return }
        registeredKeys = desired
        restartPreviewIfNeeded()
        guard let port = port.flatMap(NWEndpoint.Port.init(rawValue:)) else {
            // Still starting: start again with the new keys.
            startListener(on: requestedPort.flatMap(NWEndpoint.Port.init(rawValue:)) ?? .any, attempt: 0, isRestart: false)
            return
        }
        startListener(on: port, attempt: 0, isRestart: true)
    }

    /// Takes a connection from any transport.
    func accept(_ channel: RemoteChannel) {
        // Each pending connection costs a little until its handshake times out; cap how many
        // strangers can hold one at once.
        guard unauthenticatedPeerCount < RemoteLimits.maxUnauthenticatedPeers else {
            refusedConnections += 1
            channel.close()
            return
        }
        let peer = ServerPeer(channel: channel, server: self, handshakeTimeout: handshakeTimeout)
        if !channel.isClosed { peers[ObjectIdentifier(peer)] = peer }
    }

    // MARK: Keys

    private func desiredKeys() -> [String: Data] {
        var keys: [String: Data] = [:]
        for id in knownDevices {
            if let key = delegate?.remoteServer(self, keyForDevice: id) { keys[id.uuidString] = key } else { knownDevices.remove(id) }
        }
        if let secret = currentPairingSecret() { keys[RemoteProtocol.pairingIdentity] = secret }
        return keys
    }

    /// The preview proxy holds device keys only: a pairing code must never open the Mac's sites.
    private func restartPreviewIfNeeded() {
        let keys = registeredKeys.filter { $0.key != RemoteProtocol.pairingIdentity }
        guard keys != previewKeys else { return }
        previewKeys = keys
        preview.start(keys: keys) { [weak self] identity in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.unknownIdentity(identity) } }
        }
    }

    func currentPairingSecret() -> Data? {
        guard let secret = delegate?.remoteServerPairingSecret(self), !retiredSecrets.contains(secret) else { return nil }
        return secret
    }

    func key(for deviceID: UUID) -> Data? {
        delegate?.remoteServer(self, keyForDevice: deviceID)
    }

    /// Whether the key with this digest is still the one the Mac holds for the device.
    func keyIsCurrent(_ digest: Data, for deviceID: UUID) -> Bool {
        key(for: deviceID).map(DeviceAuth.digest) == digest
    }

    /// A handshake offered an identity the listener has no key for. If the delegate has one now
    /// (a device paired before launch, a new invite), load it.
    private func unknownIdentity(_ identity: String) {
        guard wanted else { return }
        if identity == RemoteProtocol.pairingIdentity {
            if currentPairingSecret() != nil { reloadKeys() }
        } else if let id = UUID(uuidString: identity), !knownDevices.contains(id), key(for: id) != nil {
            knownDevices.insert(id)
            reloadKeys()
        }
    }

    private func retire(_ secret: Data) {
        guard !retiredSecrets.contains(secret) else { return }
        retiredSecrets.insert(secret)
        pairingAttempts[secret] = nil
        delegate?.remoteServerPairingInviteRetired(self)
        reloadKeys()
    }

    // MARK: Listener

    private func startListener(on port: NWEndpoint.Port, attempt: Int, isRestart: Bool) {
        generation += 1
        let current = generation
        isRestarting = true
        guard let old = listener else {
            bind(on: port, attempt: attempt, isRestart: isRestart)
            return
        }
        // Let the old listener give up the port first: with address reuse both could hold it for a
        // moment, and a connection that lands on the closing one just hangs.
        listener = nil
        old.stateUpdateHandler = { [weak self] state in
            guard case .cancelled = state else { return }
            MainActor.assumeIsolated {
                guard let self, current == self.generation, self.wanted else { return }
                self.bind(on: port, attempt: attempt, isRestart: isRestart)
            }
        }
        old.cancel()
    }

    private func bind(on port: NWEndpoint.Port, attempt: Int, isRestart: Bool) {
        generation += 1
        let current = generation
        let tls = RemoteNetwork.serverTLS(keys: registeredKeys, registry: registry) { [weak self] identity in
            MainActor.assumeIsolated { self?.unknownIdentity(identity) }
        }
        let newListener: NWListener
        do {
            newListener = try NWListener(using: RemoteNetwork.parameters(tls: tls), on: port)
        } catch {
            listenerFailed(error as? NWError, port: port, attempt: attempt, isRestart: isRestart, generation: current)
            return
        }
        if advertises { newListener.service = NWListener.Service(name: serviceName, type: RemoteProtocol.bonjourType) }
        newListener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                guard let self, self.wanted, current == self.generation || self.isRunning else { connection.cancel(); return }
                let channel = NetworkChannel(connection: connection)
                channel.start()
                self.accept(channel)
            }
        }
        newListener.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self, current == self.generation else { return }
                switch state {
                case .ready:
                    self.port = newListener.port?.rawValue
                    self.isRunning = true
                    self.isRestarting = false
                    self.lastError = nil
                case .failed(let error):
                    self.listenerFailed(error, port: port, attempt: attempt, isRestart: isRestart, generation: current)
                default:
                    break
                }
            }
        }
        listener = newListener
        newListener.start(queue: .main)
    }

    private func listenerFailed(_ error: NWError?, port: NWEndpoint.Port, attempt: Int, isRestart: Bool, generation failed: Int) {
        guard wanted, failed == generation else { return }
        listener?.cancel()
        listener = nil
        let inUse: Bool = {
            if case .posix(let code)? = error { return code == .EADDRINUSE }
            return false
        }()
        if inUse, attempt < 10 {
            // A restart can race the old listener letting go of the port.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(100 * (attempt + 1)))
                guard self.wanted, failed == self.generation else { return }
                if !isRestart, attempt >= 2, self.port == nil {
                    self.startListener(on: .any, attempt: 0, isRestart: false)
                } else {
                    self.startListener(on: port, attempt: attempt + 1, isRestart: isRestart)
                }
            }
            return
        }
        isRunning = false
        isRestarting = false
        lastError = inUse ? Copy.portInUse : Copy.cantListen
        // Networks come and go (sleep, Wi-Fi changes): keep trying while Remote is on.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            guard self.wanted, failed == self.generation else { return }
            self.startListener(on: self.port.flatMap(NWEndpoint.Port.init(rawValue:)) ?? port, attempt: 0, isRestart: isRestart)
        }
    }

    // MARK: Peers

    func peerPaired(_ peer: ServerPeer) {
        if let id = peer.deviceID { knownDevices.insert(id) }
        updateConnectedDevices()
    }

    /// A paired connection was refused (its key changed); it closes shortly.
    func peerUnpaired(_ peer: ServerPeer) {
        updateConnectedDevices()
    }

    func peerClosed(_ peer: ServerPeer, wasPaired: Bool) {
        peers[ObjectIdentifier(peer)] = nil
        if wasPaired { updateConnectedDevices() }
    }

    private func updateConnectedDevices() {
        let devices = Set(peers.values.compactMap(\.deviceID))
        guard devices != connectedDevices else { return }
        connectedDevices = devices
        delegate?.remoteServer(self, connectedDevicesChanged: devices)
    }

    /// The peer has already checked that its key is the device's current one.
    func handle(_ command: RemoteCommand, from deviceID: UUID) async -> RemoteResult {
        guard let delegate else { return .failure(notPairedFailure) }
        return await delegate.remoteServer(self, handle: command, from: deviceID)
    }

    /// A pairing connection authenticated with `secret` says hello.
    func pair(hello: RemoteHello, secret: Data, peer: ServerPeer) async -> RemoteResult {
        guard currentPairingSecret() == secret else { return .failure(inviteClosedFailure) }
        guard !pairingInProgress else { return .failure(RemoteFailure(code: .pairingDeclined, message: Copy.anotherPairing)) }
        let attempts = (pairingAttempts[secret] ?? 0) + 1
        pairingAttempts[secret] = attempts
        if attempts >= RemoteLimits.pairingAttemptsPerInvite { retire(secret) }
        guard let delegate else { return .failure(RemoteFailure(code: .pairingDeclined, message: Copy.declined)) }
        pairingInProgress = true
        defer { pairingInProgress = false }
        let grant = await withTimeout(RemoteLimits.pairingTimeout, fallback: RemotePairingGrant?.none) { [weak delegate, weak self] in
            guard let delegate, let self else { return nil }
            return await delegate.remoteServer(self, approvePairing: hello)
        }
        guard let grant, wanted else { return .failure(RemoteFailure(code: .pairingDeclined, message: Copy.declined)) }
        retire(secret)
        // A new key for this device: every connection that proved the old one goes now.
        for other in peers.values where other !== peer && other.claims(hello.deviceID) { other.revoke() }
        knownDevices.insert(hello.deviceID)
        reloadKeys()
        return .paired(grant)
    }

    var notPairedFailure: RemoteFailure { RemoteFailure(code: .notPaired, message: Copy.notPaired) }
    var inviteClosedFailure: RemoteFailure { RemoteFailure(code: .pairingDeclined, message: Copy.inviteClosed) }

    /// English: these reach the phone before the Mac app's own (localized) answers can.
    enum Copy {
        static let notPaired = "This device isn't paired with Patchy UI on this Mac. Pair it again from Settings › Remote on the Mac."
        static let inviteClosed = "This pairing code can't be used any more. Show a new code on the Mac and scan it again."
        static let declined = "Pairing wasn't approved on the Mac."
        static let anotherPairing = "Another device is pairing with this Mac right now. Try again in a moment."
        static let version = "This version of Patchy Remote doesn't match Patchy UI on the Mac. Update both apps."
        static let noHello = "The device didn't finish connecting in time."
        static let portInUse = "Another app is using the network port Patchy Remote needs."
        static let cantListen = "Patchy Remote couldn't start listening on this Mac's network. It will keep trying."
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
    /// The Mac's address as the current connection reached it; the preview proxy listens there too.
    @ObservationIgnored public private(set) var previewHost: NWEndpoint.Host?

    /// A relay for the in-app browser to the Mac's preview proxy, with this device's key; start it
    /// for the site names to open. nil until connected to a Mac that offers Preview.
    public func previewRelay() -> PreviewRelay? {
        guard status == .connected, let host = previewHost, let raw = state?.previewPort,
              let port = NWEndpoint.Port(rawValue: raw) else { return nil }
        return PreviewRelay(macHost: host, macPort: port, deviceID: mac.deviceID, key: mac.key)
    }


    public init(mac: RemotePairedMac) {
        self.mac = mac
    }

    /// Where to look for the Mac. Bonjour off in tests that only use addresses.
    struct Route: Sendable {
        var bonjour = true
        var attemptTimeout: Duration = .seconds(6)
        static let standard = Route()
    }

    @ObservationIgnored var route = Route.standard
    @ObservationIgnored private var wanted = false
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var session: ClientSession?
    @ObservationIgnored private var sessionClosed: CheckedContinuation<Void, Never>?

    /// Waits between reconnection rounds after consecutive failures.
    static let backoff: [Duration] = [.seconds(1), .seconds(2), .seconds(5), .seconds(10)]

    /// Connects (Bonjour service first, then each of `mac.hosts`) and keeps reconnecting while the
    /// app is in the foreground until `disconnect()`.
    public func connect(hello: RemoteHello) {
        guard !wanted else { return }
        wanted = true
        status = .connecting
        loop = Task { @MainActor [weak self] in await self?.run(hello: hello) }
    }

    public func disconnect() {
        wanted = false
        loop?.cancel()
        loop = nil
        session?.close()
        session = nil
        resumeSessionClosed()
        status = .idle
    }

    /// Sends a command and waits for its answer. Throws `RemoteFailure` for a failure result and
    /// for a lost connection (code `.failed`).
    public func send(_ command: RemoteCommand) async throws -> RemoteResult {
        guard let session, !session.isClosed else { throw RemoteFailure(code: .failed, message: Copy.notConnected) }
        let result = try await session.request(command)
        if case .failure(let failure) = result { throw failure }
        if case .state(let state) = result { self.state = state }
        return result
    }

    /// Pairs with the Mac in an invite: connects with the invite secret, sends `hello`, and waits for
    /// the person on the Mac to approve (up to two minutes).
    public static func pair(invite: RemotePairingInvite, hello: RemoteHello) async throws -> RemotePairedMac {
        try await pair(invite: invite, hello: hello, route: .standard)
    }

    static func pair(invite: RemotePairingInvite, hello: RemoteHello, route: Route) async throws -> RemotePairedMac {
        guard invite.isOpen() else { throw RemoteFailure(code: .pairingDeclined, message: Copy.expired) }
        // The Mac loads a new invite's secret on the first try, so allow a few rounds.
        var lastError: Error = RemoteFailure(code: .failed, message: Copy.unreachable)
        for round in 0..<4 {
            if round > 0 { try await Task.sleep(for: backoff[min(round - 1, backoff.count - 1)]) }
            guard invite.isOpen() else { throw RemoteFailure(code: .pairingDeclined, message: Copy.expired) }
            do {
                let (session, result) = try await open(serviceName: invite.serviceName, hosts: invite.hosts, port: invite.port,
                                                       identity: RemoteProtocol.pairingIdentity, key: invite.secret, hello: hello,
                                                       helloTimeout: RemoteLimits.pairingTimeout + .seconds(10), route: route)
                session.close()
                guard case .paired(let sealed) = result else { throw RemoteFailure(code: .failed, message: Copy.unexpected) }
                let grant = try session.openGrant(sealed, inviteSecret: invite.secret, deviceID: hello.deviceID)
                return RemotePairedMac(macID: grant.macID, macName: grant.macName, serviceName: invite.serviceName,
                                       hosts: invite.hosts, port: invite.port, deviceID: hello.deviceID, key: grant.key)
            } catch let failure as RemoteFailure {
                throw failure
            } catch {
                lastError = error
            }
        }
        throw RemoteFailure(code: .failed, message: Copy.unreachable, details: String(describing: lastError))
    }

    // MARK: -

    private func run(hello: RemoteHello) async {
        var failures = 0
        var tlsRounds = 0
        while wanted, !Task.isCancelled {
            do {
                let (session, result) = try await Self.open(serviceName: mac.serviceName, hosts: mac.hosts, port: mac.port,
                                                            identity: mac.deviceID.uuidString, key: mac.key, hello: hello,
                                                            helloTimeout: RemoteLimits.requestTimeout, route: route)
                guard wanted, !Task.isCancelled else { session.close(); return }
                if case .state(let state) = result { self.state = state }
                previewHost = session.remoteHost
                session.onState = { [weak self] state in self?.state = state }
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    sessionClosed = continuation
                    session.onClose = { [weak self] _ in self?.resumeSessionClosed() }
                    self.session = session
                    status = .connected
                    failures = 0
                    tlsRounds = 0
                    if session.isClosed { resumeSessionClosed() }
                }
                self.session = nil
                guard wanted, !Task.isCancelled else { return }
                status = .failed(Copy.lost)
                failures = 1
            } catch let failure as RemoteFailure where failure.code == .notPaired || failure.code == .unsupportedVersion {
                status = .failed(failure.message)
                wanted = false
                return
            } catch let failure as RemoteFailure {
                failures += 1
                status = .failed(failure.message)
            } catch {
                failures += 1
                if let error = error as? OpenFailure, error.sawTLSFailure { tlsRounds += 1 }
                status = .failed(tlsRounds >= 3 ? Copy.keyRefused : Copy.unreachable)
            }
            let wait = Self.backoff[min(max(failures - 1, 0), Self.backoff.count - 1)]
            try? await Task.sleep(for: wait)
        }
    }

    private func resumeSessionClosed() {
        let continuation = sessionClosed
        sessionClosed = nil
        continuation?.resume()
    }

    struct OpenFailure: Error {
        var errors: [Error]
        var sawTLSFailure: Bool { errors.contains { ($0 as? ChannelOpenError)?.isTLSFailure == true } }
    }

    /// Tries Bonjour, then each address; on the first that connects, authenticates and says hello.
    /// Throws the Mac's `RemoteFailure` if it refuses, or `OpenFailure` if nothing answered.
    static func open(serviceName: String, hosts: [String], port: UInt16, identity: String, key: Data,
                     hello: RemoteHello, helloTimeout: Duration, route: Route) async throws -> (ClientSession, RemoteResult) {
        var endpoints: [NWEndpoint] = []
        if route.bonjour, !serviceName.isEmpty { endpoints.append(RemoteNetwork.bonjourEndpoint(serviceName: serviceName)) }
        endpoints += hosts.compactMap { RemoteNetwork.endpoint(host: $0, port: port) }
        var errors: [Error] = []
        for endpoint in endpoints {
            try Task.checkCancellation()
            let channel: NetworkChannel
            do {
                channel = try await NetworkChannel.open(to: endpoint, identity: identity, key: key, timeout: route.attemptTimeout)
            } catch {
                errors.append(error)
                continue
            }
            let session = ClientSession(channel: channel)
            session.remoteHost = channel.remoteHost
            let result: RemoteResult
            do {
                try await session.authenticate(identity: identity, key: key)
                result = try await session.request(.hello(hello), timeout: helloTimeout)
            } catch let failure as RemoteFailure where failure != ClientSession.lostConnection && failure != ClientSession.noAnswer {
                // The Mac refused this identity: no other route will do better.
                session.close()
                throw failure
            } catch {
                session.close()
                errors.append(error)
                continue
            }
            if case .failure(let failure) = result { session.close(); throw failure }
            return (session, result)
        }
        throw OpenFailure(errors: errors)
    }

    enum Copy {
        static let unreachable = "Patchy UI isn't reachable. Check that the Mac is awake, Patchy UI is open with Patchy Remote turned on, and both are on the same network."
        static let keyRefused = "Patchy UI on the Mac didn't accept this device. If it was unpaired on the Mac, pair it again."
        static let lost = "The connection to the Mac was lost. Reconnecting…"
        static let notConnected = "Not connected to the Mac."
        static let expired = "This pairing code has expired. Show a new code on the Mac and scan it again."
        static let unexpected = "The Mac sent an answer Patchy Remote didn't expect."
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
