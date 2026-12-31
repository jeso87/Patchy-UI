import Foundation
import Network
import Testing
@testable import PatchyRemoteKit

// The preview proxy on loopback: a paired device's URLSession, configured like the in-app browser
// (HTTP CONNECT over TLS PSK, matchDomains), reaches a stand-in for Apache on 127.0.0.1.

/// Answers every request with "hello from <Host header>".
final class TinyHTTPServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "TinyHTTPServer")
    private(set) var port: UInt16 = 0

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [queue] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let host = request.split(separator: "\r\n").first { $0.lowercased().hasPrefix("host:") }
                    .map { $0.dropFirst(5).trimmingCharacters(in: .whitespaces) } ?? "?"
                let body = "hello from \(host)"
                let response = "HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                connection.send(content: Data(response.utf8), contentContext: .finalMessage, isComplete: true,
                                completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }

    func start() async throws {
        let ready = AsyncStream<UInt16> { continuation in
            listener.stateUpdateHandler = { [weak listener] state in
                if case .ready = state, let port = listener?.port?.rawValue { continuation.yield(port); continuation.finish() }
            }
        }
        listener.start(queue: queue)
        for await port in ready { self.port = port }
    }

    func stop() { listener.cancel() }
}

@MainActor
@Suite(.serialized) struct PreviewProxyTests {
    /// GET through the proxy with a fresh ephemeral session; the body, or nil if it failed.
    func fetch(_ url: String, proxy: ProxyConfiguration) async -> String? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.proxyConfigurations = [proxy]
        configuration.timeoutIntervalForRequest = 5
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        guard let (data, response) = try? await session.data(from: URL(string: url)!),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @MainActor struct Setup {
        let rig: Rig
        let web: TinyHTTPServer
        let paired: RemotePairedMac
        let client: RemoteClient
        var previewPort: NWEndpoint.Port { NWEndpoint.Port(rawValue: rig.server.previewPort ?? 0)! }

        /// A relay like the phone's, started for these names.
        func relay(key: Data? = nil, identity: UUID? = nil) -> PreviewRelay {
            PreviewRelay(macHost: "127.0.0.1", macPort: previewPort, deviceID: identity ?? paired.deviceID, key: key ?? paired.key)
        }
        func url(_ host: String) -> String { "http://\(host):\(web.port)/page" }
    }

    func proxy(_ relay: PreviewRelay, domains: [String] = ["site.test", "other.test"]) async throws -> ProxyConfiguration {
        try await relay.start(domains: domains)
    }

    func setUp() async throws -> Setup {
        let rig = Rig()
        try await rig.start()
        let web = try TinyHTTPServer()
        try await web.start()
        let paired = try await rig.pairDevice()
        let client = try await rig.connected(paired)
        let ready = await waitUntil { rig.server.previewPort != nil }
        try #require(ready)
        rig.server.preview.allowedPorts = [web.port]
        rig.server.preview.setAllowedHosts(["site.test", "www.site.test"])
        return Setup(rig: rig, web: web, paired: paired, client: client)
    }

    func tearDown(_ setup: Setup) {
        setup.client.disconnect()
        setup.rig.server.stop()
        setup.web.stop()
    }

    @Test func pairedDeviceOpensASite() async throws {
        let setup = try await setUp()
        defer { tearDown(setup) }
        let relay = setup.relay()
        defer { relay.stop() }
        let body = await fetch(setup.url("site.test"), proxy: try await proxy(relay))
        #expect(body == "hello from site.test:\(setup.web.port)")
    }

    @Test func clientKnowsTheMacsAddressButNeedsAPreviewPort() async throws {
        let setup = try await setUp()
        defer { tearDown(setup) }
        #expect(setup.client.previewHost != nil)
        // The fake Mac's state has no previewPort, like a Mac without Preview.
        #expect(setup.client.previewRelay() == nil)
    }

    @Test func aHostThatIsNotASiteIsRefused() async throws {
        let setup = try await setUp()
        defer { tearDown(setup) }
        let relay = setup.relay()
        defer { relay.stop() }
        #expect(await fetch(setup.url("other.test"), proxy: try await proxy(relay)) == nil)
        #expect(setup.rig.server.preview.allows(host: "SITE.test.", port: setup.web.port))
        #expect(!setup.rig.server.preview.allows(host: "site.test", port: 22))
    }

    @Test func aWrongKeyCantConnect() async throws {
        let setup = try await setUp()
        defer { tearDown(setup) }
        let relay = setup.relay(key: DeviceAuth.randomBytes())
        defer { relay.stop() }
        #expect(await fetch(setup.url("site.test"), proxy: try await proxy(relay)) == nil)
    }

    @Test func thePairingSecretCantOpenSites() async throws {
        let setup = try await setUp()
        defer { tearDown(setup) }
        let invite = setup.rig.invite()
        try await setup.rig.settle()
        // As this device with the invite secret, and as the pairing identity itself: neither is registered.
        let asDevice = setup.relay(key: invite.secret)
        defer { asDevice.stop() }
        #expect(await fetch(setup.url("site.test"), proxy: try await proxy(asDevice)) == nil)
        let tcp = NWProtocolTCP.Options()
        let connection = NWConnection(to: .hostPort(host: "127.0.0.1", port: setup.previewPort),
                                      using: NWParameters(tls: RemoteNetwork.clientTLS(identity: RemoteProtocol.pairingIdentity, key: invite.secret), tcp: tcp))
        let ready = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            var done = false
            connection.stateUpdateHandler = { state in
                guard !done else { return }
                switch state {
                case .ready: done = true; continuation.resume(returning: true)
                case .failed, .waiting, .cancelled: done = true; continuation.resume(returning: false)
                default: break
                }
            }
            connection.start(queue: .global())
        }
        connection.cancel()
        #expect(!ready, "a handshake with the pairing secret must fail")
    }

    @Test func theRelayWantsItsPassword() async throws {
        let setup = try await setUp()
        defer { tearDown(setup) }
        let relay = setup.relay()
        defer { relay.stop() }
        var proxy = try await proxy(relay)
        proxy.applyCredential(username: PreviewRelay.username, password: "wrong")
        #expect(await fetch(setup.url("site.test"), proxy: proxy) == nil)
        #expect(relay.authorizes("CONNECT a:443 HTTP/1.1\r\nProxy-Authorization: Basic " + Data("patchy:\(relay.password)".utf8).base64EncodedString()))
        #expect(!relay.authorizes("CONNECT a:443 HTTP/1.1\r\nHost: a:443"))
    }

    @Test func unpairingEndsAccess() async throws {
        let setup = try await setUp()
        defer { tearDown(setup) }
        let relay = setup.relay()
        defer { relay.stop() }
        let configuration = try await proxy(relay)
        #expect(await fetch(setup.url("site.test"), proxy: configuration) != nil)
        setup.rig.mac.keys[setup.paired.deviceID] = nil
        setup.rig.server.disconnect(deviceID: setup.paired.deviceID)
        try await Task.sleep(for: .milliseconds(300))
        #expect(await fetch(setup.url("site.test"), proxy: configuration) == nil)
        #expect(setup.rig.server.preview.tunnelCount == 0)
    }

    @Test func connectRequestsAreParsedStrictly() {
        #expect(PreviewTunnel.target(of: Data("CONNECT site.test:443 HTTP/1.1\r\nHost: site.test:443".utf8))! == ("site.test", 443))
        #expect(PreviewTunnel.target(of: Data("GET http://site.test/ HTTP/1.1".utf8)) == nil)
        #expect(PreviewTunnel.target(of: Data("CONNECT site.test HTTP/1.1".utf8)) == nil)
        #expect(PreviewTunnel.target(of: Data("CONNECT [::1]:443 HTTP/1.1".utf8)) == nil)
        #expect(PreviewTunnel.target(of: Data("CONNECT site.test:99999 HTTP/1.1".utf8)) == nil)
    }
}
