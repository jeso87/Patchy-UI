import Foundation
import Network

// The phone's half of Preview. WebKit loads pages in its own networking process, which doesn't carry
// a pre-shared key over to its proxy connections, so the in-app browser talks plain HTTP CONNECT to
// this relay on the phone's loopback address instead. The relay checks a password made for this one
// browser session (other apps on the phone can reach loopback too), then carries each tunnel to the
// Mac's preview proxy over TLS PSK with the device's key. The TLS inside the tunnel stays the
// browser's own, end to end with Apache.

public final class PreviewRelay: @unchecked Sendable {
    static let username = "patchy"
    static let maxTunnels = 32

    private let macHost: NWEndpoint.Host
    private let macPort: NWEndpoint.Port
    private let identity: String
    private let key: Data
    /// Random for each relay; WebKit sends it as the proxy password.
    let password = DeviceAuth.randomBytes(24).base64EncodedString()
    private let queue = DispatchQueue(label: "PatchyRemoteKit.previewRelay")
    private let lock = NSLock()
    private var listener: NWListener?
    private var tunnels: [ObjectIdentifier: RelayTunnel] = [:]
    private var stopped = false

    public init(macHost: NWEndpoint.Host, macPort: NWEndpoint.Port, deviceID: UUID, key: Data) {
        self.macHost = macHost
        self.macPort = macPort
        self.identity = deviceID.uuidString
        self.key = key
    }

    deinit { stop() }

    /// Starts listening on 127.0.0.1 and returns the browser's proxy settings: this relay, with its
    /// password, for the site names in `domains` only.
    public func start(domains: [String]) async throws -> ProxyConfiguration {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        keep(listener)
        let port: NWEndpoint.Port = try await withCheckedThrowingContinuation { continuation in
            // The handler runs on the relay's serial queue, so this flag is only touched there.
            let once = Once()
            listener.stateUpdateHandler = { [weak listener] state in
                switch state {
                case .ready: once.run { continuation.resume(returning: listener?.port ?? .any) }
                case .failed(let error): once.run { continuation.resume(throwing: error) }
                case .cancelled: once.run { continuation.resume(throwing: NWError.posix(.ECANCELED)) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
        var proxy = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: port))
        proxy.applyCredential(username: Self.username, password: password)
        proxy.matchDomains = domains
        proxy.allowFailover = false
        return proxy
    }

    private func keep(_ listener: NWListener) {
        lock.lock(); defer { lock.unlock() }
        self.listener = listener
    }

    public func stop() {
        lock.lock()
        stopped = true
        let listener = self.listener
        self.listener = nil
        let open = Array(tunnels.values)
        tunnels = [:]
        lock.unlock()
        listener?.cancel()
        for tunnel in open { tunnel.close() }
    }

    var tunnelCount: Int {
        lock.lock(); defer { lock.unlock() }
        return tunnels.count
    }

    private func accept(_ connection: NWConnection) {
        lock.lock()
        guard !stopped, tunnels.count < Self.maxTunnels else {
            lock.unlock()
            connection.cancel()
            return
        }
        let tunnel = RelayTunnel(inbound: connection, relay: self, queue: queue)
        tunnels[ObjectIdentifier(tunnel)] = tunnel
        lock.unlock()
        tunnel.start()
    }

    func tunnelClosed(_ tunnel: RelayTunnel) {
        lock.lock(); defer { lock.unlock() }
        tunnels[ObjectIdentifier(tunnel)] = nil
    }

    /// Whether a request head carries this relay's password.
    func authorizes(_ head: String) -> Bool {
        let expected = "Basic " + Data("\(Self.username):\(password)".utf8).base64EncodedString()
        return head.split(separator: "\r\n").contains { line in
            guard let colon = line.firstIndex(of: ":") else { return false }
            return line[..<colon].lowercased() == "proxy-authorization"
                && line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces) == expected
        }
    }

    /// A connection to the Mac's preview proxy.
    func macConnection() -> NWConnection {
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 6
        let parameters = NWParameters(tls: RemoteNetwork.clientTLS(identity: identity, key: key), tcp: tcp)
        parameters.includePeerToPeer = true
        return NWConnection(to: .hostPort(host: macHost, port: macPort), using: parameters)
    }
}

/// One browser connection: checks the password on `CONNECT host:port`, then hands the request on to
/// the Mac's proxy (which decides whether `host` may be opened) and copies bytes both ways.
final class RelayTunnel: @unchecked Sendable {
    private let inbound: NWConnection
    private var outbound: NWConnection?
    private weak var relay: PreviewRelay?
    private let queue: DispatchQueue
    private var head = Data()
    private var closed = false
    private var splice: Splice?

    init(inbound: NWConnection, relay: PreviewRelay, queue: DispatchQueue) {
        self.inbound = inbound
        self.relay = relay
        self.queue = queue
    }

    func start() {
        inbound.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.close()
            default: break
            }
        }
        inbound.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.outbound == nil else { return }
            self.close()
        }
        readHead()
    }

    func close() {
        guard !closed else { return }
        closed = true
        inbound.cancel()
        outbound?.cancel()
        relay?.tunnelClosed(self)
    }

    private func readHead() {
        inbound.receive(minimumIncompleteLength: 1, maximumLength: PreviewProxy.maxHead) { [weak self] data, _, isComplete, error in
            guard let self, !self.closed else { return }
            if let data { self.head.append(data) }
            if let end = self.head.range(of: Data("\r\n\r\n".utf8)) {
                let rest = self.head.subdata(in: end.upperBound..<self.head.endIndex)
                let request = self.head.subdata(in: self.head.startIndex..<end.lowerBound)
                self.handle(request: request, rest: rest)
            } else if self.head.count > PreviewProxy.maxHead {
                self.respond("431 Request Header Fields Too Large")
            } else if isComplete || error != nil {
                self.close()
            } else {
                self.readHead()
            }
        }
    }

    private func handle(request: Data, rest: Data) {
        guard let relay, let text = String(data: request, encoding: .utf8),
              let target = PreviewTunnel.target(of: request) else { return respond("400 Bad Request") }
        guard relay.authorizes(text) else {
            return respond("407 Proxy Authentication Required", extra: "Proxy-Authenticate: Basic realm=\"Patchy Remote\"\r\n")
        }
        let outbound = relay.macConnection()
        self.outbound = outbound
        // Only the request line and Host go on to the Mac; the password stays on the phone.
        let forward = "CONNECT \(target.host):\(target.port) HTTP/1.1\r\nHost: \(target.host):\(target.port)\r\n\r\n"
        outbound.stateUpdateHandler = { [weak self] state in
            guard let self, !self.closed else { return }
            switch state {
            case .ready:
                outbound.send(content: Data(forward.utf8) + rest, completion: .contentProcessed { _ in })
                self.splice = Splice(self.inbound, outbound) { [weak self] in self?.close() }
                self.splice?.start()
            case .waiting, .failed:
                self.respond("502 Bad Gateway")
            case .cancelled:
                self.close()
            default:
                break
            }
        }
        outbound.start(queue: queue)
    }

    private func respond(_ status: String, extra: String = "") {
        let response = Data("HTTP/1.1 \(status)\r\n\(extra)Content-Length: 0\r\nConnection: close\r\n\r\n".utf8)
        inbound.send(content: response, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
            self?.close()
        })
    }
}

/// Runs its block the first time only.
private final class Once: @unchecked Sendable {
    private var done = false
    func run(_ body: () -> Void) {
        guard !done else { return }
        done = true
        body()
    }
}
