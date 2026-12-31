import Foundation
import Network

// The preview proxy: lets a paired phone's in-app browser open Patchy's sites at their real addresses
// (see docs/design/specs/2026-12-30-remote-design.md, "Preview").
//
// An HTTP CONNECT proxy behind TLS 1.2 PSK, holding the keys of paired devices only (never the invite
// secret). `CONNECT host:port` is accepted only for a Patchy site's name on port 443 or 80, and the
// tunnel always goes to 127.0.0.1, so it reaches Apache on this Mac and nothing else. Bytes are copied
// on a private queue; the TLS inside the tunnel is the browser's own, end to end with Apache.

/// Runs on its own queue. `RemoteServer` starts it with the device keys and restarts it when they
/// change; Patchy UI sets the site names it may open.
public final class PreviewProxy: @unchecked Sendable {
    /// Ports a tunnel may open on the Mac.
    var allowedPorts: Set<UInt16> = [80, 443]
    /// Where every tunnel goes.
    var targetHost: NWEndpoint.Host = "127.0.0.1"
    /// Test hook: how long a connection has to send its request.
    var headTimeout: TimeInterval = 10

    static let maxTunnels = 32
    static let maxHead = 8 * 1024

    let queue = DispatchQueue(label: "PatchyRemoteKit.preview")
    private let lock = NSLock()
    private var allowedHosts: Set<String> = []
    private var listener: NWListener?
    private var tunnels: [ObjectIdentifier: PreviewTunnel] = [:]
    private var generation = 0
    private let registry = KeyRegistry()
    /// Called on the main queue with the listening port (nil when stopped).
    var onPort: (@Sendable (UInt16?) -> Void)?

    public init() {}

    /// The site names the proxy may open, such as `northwind.test` and `www.northwind.test`.
    public func setAllowedHosts(_ hosts: Set<String>) {
        lock.lock(); defer { lock.unlock() }
        allowedHosts = Set(hosts.map(Self.normalized))
    }

    func allows(host: String, port: UInt16) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return allowedPorts.contains(port) && allowedHosts.contains(Self.normalized(host))
    }

    var tunnelCount: Int {
        lock.lock(); defer { lock.unlock() }
        return tunnels.count
    }

    static func normalized(_ host: String) -> String {
        var host = host.lowercased()
        while host.hasSuffix(".") { host.removeLast() }
        return host
    }

    /// (Re)starts with these device keys, on a port the system chooses. Open tunnels are dropped, so
    /// a device whose key is gone loses access at once.
    func start(keys: [String: Data], unknown: @escaping @Sendable (String) -> Void) {
        lock.lock()
        generation += 1
        let current = generation
        let old = listener
        listener = nil
        let open = Array(tunnels.values)
        tunnels = [:]
        lock.unlock()
        old?.cancel()
        for tunnel in open { tunnel.close() }

        let tls = RemoteNetwork.serverTLS(keys: keys, registry: registry, unknown: unknown)
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 6
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.includePeerToPeer = true
        let newListener: NWListener
        do {
            newListener = try NWListener(using: parameters, on: .any)
        } catch {
            report(nil)
            return
        }
        newListener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection, generation: current)
        }
        newListener.stateUpdateHandler = { [weak self, weak newListener] state in
            guard let self else { return }
            switch state {
            case .ready:
                guard self.isCurrent(current) else { return }
                self.report(newListener?.port?.rawValue)
            case .failed:
                guard self.isCurrent(current) else { return }
                self.report(nil)
                // Networks come and go: try again shortly with the same keys.
                self.queue.asyncAfter(deadline: .now() + 5) { [weak self] in
                    guard let self, self.isCurrent(current) else { return }
                    self.start(keys: keys, unknown: unknown)
                }
            default:
                break
            }
        }
        lock.lock()
        listener = newListener
        lock.unlock()
        newListener.start(queue: queue)
    }

    public func stop() {
        lock.lock()
        generation += 1
        let old = listener
        listener = nil
        let open = Array(tunnels.values)
        tunnels = [:]
        lock.unlock()
        old?.cancel()
        for tunnel in open { tunnel.close() }
        report(nil)
    }

    private func isCurrent(_ value: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return value == generation
    }

    private func report(_ port: UInt16?) {
        let onPort = onPort
        DispatchQueue.main.async { onPort?(port) }
    }

    private func accept(_ connection: NWConnection, generation current: Int) {
        lock.lock()
        guard current == generation, tunnels.count < Self.maxTunnels else {
            lock.unlock()
            connection.cancel()
            return
        }
        let tunnel = PreviewTunnel(inbound: connection, proxy: self)
        tunnels[ObjectIdentifier(tunnel)] = tunnel
        lock.unlock()
        tunnel.start()
    }

    func tunnelClosed(_ tunnel: PreviewTunnel) {
        lock.lock(); defer { lock.unlock() }
        tunnels[ObjectIdentifier(tunnel)] = nil
    }
}

/// One phone connection: reads `CONNECT host:port`, then copies bytes between the phone and Apache.
final class PreviewTunnel: @unchecked Sendable {
    private let inbound: NWConnection
    private var outbound: NWConnection?
    private weak var proxy: PreviewProxy?
    private let queue: DispatchQueue
    private var head = Data()
    private var closed = false
    private var splice: Splice?

    init(inbound: NWConnection, proxy: PreviewProxy) {
        self.inbound = inbound
        self.proxy = proxy
        self.queue = proxy.queue
    }

    func start() {
        inbound.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.close()
            default: break
            }
        }
        inbound.start(queue: queue)
        let timeout = proxy?.headTimeout ?? 10
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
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
        proxy?.tunnelClosed(self)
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
                self.refuse("431 Request Header Fields Too Large")
            } else if isComplete || error != nil {
                self.close()
            } else {
                self.readHead()
            }
        }
    }

    /// The first line must be `CONNECT host:port HTTP/1.x`.
    static func target(of request: Data) -> (host: String, port: UInt16)? {
        guard let text = String(data: request, encoding: .utf8),
              let line = text.split(separator: "\r\n", omittingEmptySubsequences: false).first else { return nil }
        let parts = line.split(separator: " ")
        guard parts.count == 3, parts[0] == "CONNECT", parts[2].hasPrefix("HTTP/1.") else { return nil }
        let authority = parts[1]
        guard let colon = authority.lastIndex(of: ":"), !authority.hasPrefix("[") else { return nil }
        let host = String(authority[..<colon])
        guard !host.isEmpty, let port = UInt16(authority[authority.index(after: colon)...]) else { return nil }
        return (host, port)
    }

    private func handle(request: Data, rest: Data) {
        guard let target = Self.target(of: request) else { return refuse("400 Bad Request") }
        guard let proxy, proxy.allows(host: target.host, port: target.port),
              let port = NWEndpoint.Port(rawValue: target.port) else { return refuse("403 Forbidden") }
        let outbound = NWConnection(host: proxy.targetHost, port: port, using: .tcp)
        self.outbound = outbound
        outbound.stateUpdateHandler = { [weak self] state in
            guard let self, !self.closed else { return }
            switch state {
            case .ready:
                self.inbound.send(content: Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8), completion: .contentProcessed { _ in })
                if !rest.isEmpty { outbound.send(content: rest, completion: .contentProcessed { _ in }) }
                self.splice = Splice(self.inbound, outbound) { [weak self] in self?.close() }
                self.splice?.start()
            case .waiting, .failed:
                self.refuse("502 Bad Gateway")
            case .cancelled:
                self.close()
            default:
                break
            }
        }
        outbound.start(queue: queue)
    }

    private func refuse(_ status: String) {
        let response = Data("HTTP/1.1 \(status)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
        inbound.send(content: response, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
            self?.close()
        })
    }
}

/// Copies bytes both ways between two started connections until both sides finish or either fails.
/// Callbacks run on the connections' queue.
final class Splice: @unchecked Sendable {
    private let a: NWConnection
    private let b: NWConnection
    private let onClose: () -> Void
    private var finishedSides = 0
    private var closed = false

    init(_ a: NWConnection, _ b: NWConnection, onClose: @escaping () -> Void) {
        self.a = a
        self.b = b
        self.onClose = onClose
    }

    func start() {
        pump(from: a, to: b)
        pump(from: b, to: a)
    }

    private func close() {
        guard !closed else { return }
        closed = true
        onClose()
    }

    private func pump(from source: NWConnection, to destination: NWConnection) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !self.closed else { return }
            if let data, !data.isEmpty {
                destination.send(content: data, completion: .contentProcessed { [weak self] sendError in
                    guard let self, !self.closed else { return }
                    if sendError != nil { self.close(); return }
                    if isComplete { self.finish(destination) } else { self.pump(from: source, to: destination) }
                })
            } else if error != nil {
                self.close()
            } else if isComplete {
                self.finish(destination)
            } else {
                self.pump(from: source, to: destination)
            }
        }
    }

    /// One side finished sending: pass the end on, and close once both have.
    private func finish(_ destination: NWConnection) {
        destination.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
        finishedSides += 1
        if finishedSides >= 2 { close() }
    }
}
