import Foundation
import Network
import Security

// The local network transport: TLS 1.2 with pre-shared keys, WebSocket framing, one JSON frame per
// WebSocket text message. Found by Bonjour on the same network, or by address (Tailscale, VPN) away
// from it.
//
// Ciphersuites: ECDHE-PSK (TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256, RFC 5489/7905) first, so each
// session's traffic keys come from an ephemeral key exchange authenticated by the PSK: a recording
// stays unreadable even if the device key (or invite secret) is learned later. Plain PSK
// (TLS_PSK_WITH_AES_128_GCM_SHA256) stays as a fallback for a TLS stack without ECDHE-PSK; an
// attacker can't force it, since the handshake transcript is authenticated with the PSK.

enum RemoteNetwork {
    /// The identity registered so the server's PSK selection runs even with no real keys yet. Never selected.
    static let placeholderIdentity = "-"

    static func parameters(tls: NWProtocolTLS.Options) -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        tcp.connectionTimeout = 6
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.includePeerToPeer = true
        parameters.allowLocalEndpointReuse = true
        let webSocket = NWProtocolWebSocket.Options()
        webSocket.autoReplyPing = true
        webSocket.maximumMessageSize = RemoteLimits.maxMessageSize
        parameters.defaultProtocolStack.applicationProtocols.insert(webSocket, at: 0)
        return parameters
    }

    /// In order of preference.
    static let ciphersuites: [UInt16] = [UInt16(TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256), UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256)]

    private static func baseTLS(keys: [(identity: String, key: Data)]) -> NWProtocolTLS.Options {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        for (identity, key) in keys {
            sec_protocol_options_add_pre_shared_key(options, dispatchData(key), dispatchData(Data(identity.utf8)))
        }
        for suite in ciphersuites {
            sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: suite)!)
        }
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        return tls
    }

    static func clientTLS(identity: String, key: Data) -> NWProtocolTLS.Options {
        baseTLS(keys: [(identity, key)])
    }

    /// Network.framework copies the keys when a listener starts, so the server registers every key it
    /// knows and restarts the listener when that set changes. The selection block sees the identity the
    /// phone offers: a registered one is chosen; anything else fails the handshake and is reported to
    /// `unknown` (on the main queue) so the server can check whether it has since learned a key for it.
    static func serverTLS(keys: [String: Data], registry: KeyRegistry, unknown: @escaping @Sendable (String) -> Void) -> NWProtocolTLS.Options {
        var pairs = keys.map { (identity: $0.key, key: $0.value) }
        if pairs.isEmpty { pairs = [(placeholderIdentity, DeviceAuth.randomBytes())] }
        registry.set(Set(keys.keys))
        let tls = baseTLS(keys: pairs)
        let queue = DispatchQueue(label: "PatchyRemoteKit.psk")
        sec_protocol_options_set_pre_shared_key_selection_block(tls.securityProtocolOptions, { _, hint, complete in
            let identity = hint.map { String(decoding: Data($0 as DispatchData), as: UTF8.self) } ?? ""
            if !identity.isEmpty, registry.contains(identity) {
                complete(hint)
            } else {
                complete(nil)
                DispatchQueue.main.async { unknown(identity) }
            }
        }, queue)
        return tls
    }

    static func dispatchData(_ data: Data) -> __DispatchData {
        data.withUnsafeBytes { DispatchData(bytes: $0) as __DispatchData }
    }

    /// The WebSocket client needs a URL endpoint for a bare address (a host/port endpoint has no Host header).
    static func endpoint(host: String, port: UInt16) -> NWEndpoint? {
        var host = host.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { return nil }
        if host.contains(":"), !host.hasPrefix("[") {
            host = "[" + host.replacingOccurrences(of: "%", with: "%25") + "]"
        }
        guard let url = URL(string: "wss://\(host):\(port)/") else { return nil }
        return .url(url)
    }

    static func bonjourEndpoint(serviceName: String) -> NWEndpoint {
        .service(name: serviceName, type: RemoteProtocol.bonjourType, domain: "local.", interface: nil)
    }
}

/// The identities the running listener holds keys for. Read from the TLS queue.
final class KeyRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var identities: Set<String> = []

    func set(_ identities: Set<String>) {
        lock.lock(); defer { lock.unlock() }
        self.identities = identities
    }

    func contains(_ identity: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return identities.contains(identity)
    }
}

/// An error from opening a network channel.
struct ChannelOpenError: Error {
    var underlying: NWError?
    var timedOut = false
    /// The TLS handshake failed: wrong or unknown key (or the Mac hasn't loaded it yet).
    var isTLSFailure: Bool {
        if case .tls = underlying { return true }
        return false
    }
}

@MainActor
final class NetworkChannel: RemoteChannel {
    let connection: NWConnection
    var onFrame: ((ChannelFrame) -> Void)? {
        didSet { flush() }
    }
    var onClose: ((Error?) -> Void)?
    private(set) var isClosed = false
    /// TLS and WebSocket are up. Until then nothing sent can complete.
    private(set) var isReady = false
    private var buffered: [ChannelFrame] = []
    private var onReady: ((Result<Void, ChannelOpenError>) -> Void)?

    init(connection: NWConnection) {
        self.connection = connection
    }

    /// Starts an accepted connection.
    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.handle(state) }
        }
        receive()
        connection.start(queue: .main)
    }

    /// Opens a connection to `endpoint` and returns once TLS and WebSocket are up.
    static func open(to endpoint: NWEndpoint, identity: String, key: Data, timeout: Duration = .seconds(6)) async throws -> NetworkChannel {
        let connection = NWConnection(to: endpoint, using: RemoteNetwork.parameters(tls: RemoteNetwork.clientTLS(identity: identity, key: key)))
        let channel = NetworkChannel(connection: connection)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            channel.onReady = { result in continuation.resume(with: result.mapError { $0 as Error }) }
            channel.start()
            Task { @MainActor [weak channel] in
                try? await Task.sleep(for: timeout)
                channel?.readyFailed(ChannelOpenError(underlying: nil, timedOut: true))
            }
        }
        return channel
    }

    /// The address the connection reached, once it's up.
    var remoteHost: NWEndpoint.Host? {
        if case .hostPort(let host, _)? = connection.currentPath?.remoteEndpoint { return host }
        return nil
    }

    func send(_ frame: ChannelFrame) {
        transmit(frame) { _ in }
    }

    func close(after frame: ChannelFrame?) {
        guard !isClosed else { return }
        // Not up yet (a stalled or half-done handshake): a send would wait as long as the peer
        // likes, so close at once.
        guard let frame, isReady else { finish(nil); return }
        transmit(frame) { [weak self] _ in self?.finish(nil) }
        // And never wait longer than this for a peer that doesn't read.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: RemoteLimits.closeDeadline)
            self?.finish(nil)
        }
    }

    // MARK: -

    private func transmit(_ frame: ChannelFrame, then: @escaping @MainActor (NWError?) -> Void) {
        guard !isClosed, let data = try? frame.encoded() else { then(nil); return }
        guard data.count <= RemoteLimits.maxMessageSize else { then(nil); return }
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "frame", metadata: [metadata])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { [weak self] error in
            MainActor.assumeIsolated {
                if let error { self?.finish(error) }
                then(error)
            }
        })
    }

    private func readyFailed(_ error: ChannelOpenError) {
        guard let onReady else { return }
        self.onReady = nil
        isClosed = true
        connection.stateUpdateHandler = nil
        connection.cancel()
        onReady(.failure(error))
    }

    private func handle(_ state: NWConnection.State) {
        switch state {
        case .ready:
            isReady = true
            if let onReady {
                self.onReady = nil
                onReady(.success(()))
            }
        case .waiting(let error):
            // A client waits forever by default; for us a failed attempt is a failed attempt.
            if onReady != nil { readyFailed(ChannelOpenError(underlying: error)) } else { finish(error) }
        case .failed(let error):
            if onReady != nil { readyFailed(ChannelOpenError(underlying: error)) } else { finish(error) }
        case .cancelled:
            if onReady != nil { readyFailed(ChannelOpenError(underlying: nil)) } else { finish(nil) }
        default:
            break
        }
    }

    private func receive() {
        connection.receiveMessage { [weak self] data, context, isComplete, error in
            MainActor.assumeIsolated {
                guard let self, !self.isClosed else { return }
                let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
                if metadata?.opcode == .close { self.finish(nil); return }
                if let data, !data.isEmpty {
                    guard let frame = try? ChannelFrame.decode(data) else {
                        // Not ours: drop the connection rather than guess.
                        self.finish(nil)
                        return
                    }
                    self.deliver(frame)
                }
                if let error { self.finish(error); return }
                if data == nil, isComplete, context?.isFinal == true { self.finish(nil); return }
                if !self.isClosed { self.receive() }
            }
        }
    }

    private func deliver(_ frame: ChannelFrame) {
        if let onFrame { onFrame(frame) } else { buffered.append(frame) }
    }

    private func flush() {
        guard let onFrame, !buffered.isEmpty else { return }
        let frames = buffered
        buffered = []
        for frame in frames where !isClosed { onFrame(frame) }
    }

    private func finish(_ error: Error?) {
        guard !isClosed else { return }
        isClosed = true
        connection.stateUpdateHandler = nil
        connection.cancel()
        let onClose = self.onClose
        self.onClose = nil
        onFrame = nil
        onClose?(error)
    }
}
