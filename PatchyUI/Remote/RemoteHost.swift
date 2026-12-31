import AppKit
import Foundation
import Observation
import PatchyKit
import PatchyRemoteKit

/// Patchy Remote's side on the Mac: owns the listener while Remote is on, keeps the paired
/// devices, runs the pairing flow and sends each connected phone the Mac's state.
///
/// Off by default. A phone can only connect with a key this Mac gave it after someone clicked
/// Pair here, and every command goes through AppModel like a click in the window.
@MainActor
@Observable
final class RemoteHost: RemoteServerDelegate {
    struct PairingRequest: Identifiable, Equatable {
        let id = UUID()
        let hello: RemoteHello
        /// The device's name, tidied for showing.
        let name: String
    }

    /// How long an invite's code works.
    static let inviteLifetime: TimeInterval = 5 * 60
    /// How long a pairing request waits for Pair or Don't Pair.
    static let approvalTimeout: Duration = .seconds(120)
    /// The longest device name shown.
    static let maxNameLength = 60

    @ObservationIgnored unowned let model: AppModel
    @ObservationIgnored private let store: RemoteDeviceStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let writesDefaults: Bool
    @ObservationIgnored let macName: String

    private(set) var enabled: Bool
    private(set) var devices: [RemotePairedDevice]
    private(set) var connected: Set<UUID> = []
    private(set) var invite: RemotePairingInvite?
    private(set) var pairingRequest: PairingRequest?
    private(set) var server: RemoteServer?
    /// Today's error and visit counts by site, read while a phone is connected.
    private(set) var logCounts: [String: LogCounts] = [:]

    /// Demo mode shows the tab with made-up devices and never listens, unless `-PatchyDebugRemote YES`.
    @ObservationIgnored let isDemo: Bool
    @ObservationIgnored private var listensInDemo = false

    @ObservationIgnored private var pairingContinuation: CheckedContinuation<RemotePairingGrant?, Never>?
    @ObservationIgnored private var pairingTimeout: Task<Void, Never>?
    @ObservationIgnored private var inviteExpiry: Task<Void, Never>?
    @ObservationIgnored private var portWatch: Task<Void, Never>?
    @ObservationIgnored private let coalescer = BroadcastCoalescer()
    @ObservationIgnored private var lastSent: RemoteState?
    @ObservationIgnored private var observing = false
    @ObservationIgnored private var detailsTask: Task<Void, Never>?
    /// How often the details only the overview reads (Composer, images, today's counts) are re-read.
    static let detailsInterval: Duration = .seconds(10)

    init(model: AppModel, store: RemoteDeviceStore? = nil, defaults: UserDefaults = .standard,
         macName: String = RemoteStateBuilder.macName) {
        self.model = model
        self.defaults = defaults
        self.macName = macName
        var demo = false
        #if DEBUG
        demo = UserDefaults.standard.bool(forKey: "PatchyDebugDemo") && store == nil
        listensInDemo = UserDefaults.standard.bool(forKey: "PatchyDebugRemote")
        #endif
        isDemo = demo
        writesDefaults = !demo
        if demo {
            let hour: TimeInterval = 3600
            let devices = [
                RemotePairedDevice(deviceID: UUID(), name: "iPhone", key: Data(count: 32), pairedAt: Date().addingTimeInterval(-30 * 24 * hour), lastSeen: Date()),
                RemotePairedDevice(deviceID: UUID(), name: "Studio iPad", key: Data(count: 32), pairedAt: Date().addingTimeInterval(-9 * 24 * hour), lastSeen: Date().addingTimeInterval(-26 * hour)),
            ]
            self.store = MemoryDeviceStore(devices)
            self.devices = devices
            enabled = true
            connected = [devices[0].deviceID]
        } else {
            self.store = store ?? KeychainDeviceStore()
            devices = self.store.load()
            enabled = defaults.bool(forKey: RemoteDefaults.enabled)
        }
    }

    /// Called once the app has started: listens if Remote is on.
    func launch() {
        #if DEBUG
        if isDemo, let name = UserDefaults.standard.string(forKey: "PatchyDebugRemoteRequest") {
            // Shows a pairing request without anything connecting.
            pairingRequest = PairingRequest(hello: RemoteHello(deviceID: UUID(), deviceName: name, appVersion: "1.0"), name: name)
        }
        if isDemo, UserDefaults.standard.bool(forKey: "PatchyDebugRemoteInvite") { startPairing() }
        #endif
        if enabled { startListening() }
        #if DEBUG
        // Live end-to-end tests: `-PatchyDebugRemoteInviteFile <path>` makes an invite once listening
        // and writes its code to the file, as Copy Code would.
        if !isDemo, let path = UserDefaults.standard.string(forKey: "PatchyDebugRemoteInviteFile") {
            Task { [weak self] in
                for _ in 0..<100 {
                    guard let self else { return }
                    if self.port != nil {
                        self.startPairing()
                        if let code = self.invite?.encoded { try? code.write(toFile: path, atomically: true, encoding: .utf8) }
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
        }
        #endif
    }

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        if writesDefaults { defaults.set(on, forKey: RemoteDefaults.enabled) }
        if on {
            startListening()
        } else {
            stopListening()
        }
    }

    // MARK: Listening

    var isListening: Bool { isDemo && !listensInDemo ? enabled : server?.isRunning == true }
    var problem: String? { server?.lastError }

    /// The port phones connect to: the one in use, or the one remembered from last time.
    var port: UInt16? {
        if isDemo && !listensInDemo { return 52_381 }
        if let port = server?.port { return port }
        let stored = defaults.integer(forKey: RemoteDefaults.port)
        return (1...65_535).contains(stored) ? UInt16(stored) : nil
    }

    var macID: UUID {
        if let text = defaults.string(forKey: RemoteDefaults.macID), let id = UUID(uuidString: text) { return id }
        let id = UUID()
        if writesDefaults { defaults.set(id.uuidString, forKey: RemoteDefaults.macID) }
        return id
    }

    private func startListening() {
        guard server == nil, !(isDemo && !listensInDemo) else { return }
        let stored = defaults.integer(forKey: RemoteDefaults.port)
        let server = RemoteServer(serviceName: macName, port: (1...65_535).contains(stored) ? UInt16(stored) : nil)
        server.delegate = self
        self.server = server
        server.start()
        updatePreviewHosts()
        // The port is fixed once chosen, so invites and away-from-home addresses keep working.
        portWatch?.cancel()
        portWatch = Task { [weak self, weak server] in
            for _ in 0..<100 {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, let server, self.server === server else { return }
                if let port = server.port {
                    if self.writesDefaults { self.defaults.set(Int(port), forKey: RemoteDefaults.port) }
                    return
                }
            }
        }
        observeState()
    }

    private func stopListening() {
        portWatch?.cancel()
        cancelPairing()
        server?.stop()
        server = nil
        connected = []
        lastSent = nil
        model.remoteKeepsFresh = false
        followDetails()
    }

    // MARK: Pairing

    /// Makes a new one-use invite, valid five minutes. Any earlier one stops working.
    func startPairing(now: Date = Date()) {
        guard enabled, let port else { return }
        let invite = RemotePairingInvite(macID: macID, macName: macName, serviceName: server?.serviceName ?? macName,
                                         hosts: RemoteAddresses.current().map(\.host), port: port,
                                         secret: RemoteKeys.random(), expiresAt: now.addingTimeInterval(Self.inviteLifetime))
        self.invite = invite
        inviteExpiry?.cancel()
        inviteExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.inviteLifetime))
            guard let self, self.invite == invite else { return }
            self.invite = nil
        }
        // The listener picks up the new secret now, so the phone's first try doesn't meet a restart.
        server?.reloadKeys()
    }

    /// Stops showing the code, and declines a request that's waiting.
    func cancelPairing() {
        invite = nil
        inviteExpiry?.cancel()
        answerPairing(false)
    }

    /// Pair or Don't Pair, from Settings or the main window's alert.
    func answerPairing(_ approve: Bool, now: Date = Date()) {
        guard let request = pairingRequest else { return }
        pairingRequest = nil
        pairingTimeout?.cancel()
        // One invite pairs one device; declining retires it too, so a code someone else saw stops working.
        invite = nil
        inviteExpiry?.cancel()
        var grant: RemotePairingGrant?
        if approve {
            let key = RemoteKeys.random()
            let device = RemotePairedDevice(deviceID: request.hello.deviceID, name: request.name, key: key, pairedAt: now, lastSeen: now)
            devices.removeAll { $0.deviceID == device.deviceID }
            devices.append(device)
            store.save(devices)
            grant = RemotePairingGrant(macID: macID, macName: macName, key: key)
        }
        pairingContinuation?.resume(returning: grant)
        pairingContinuation = nil
    }

    func unpair(_ deviceID: UUID) {
        devices.removeAll { $0.deviceID == deviceID }
        store.save(devices)
        server?.disconnect(deviceID: deviceID)
        connected.remove(deviceID)
        model.remoteKeepsFresh = !connected.isEmpty
    }

    static func displayName(_ raw: String) -> String {
        let cleaned = String(String.UnicodeScalarView(raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return String(localized: "An iPhone or iPad", comment: "Settings › Remote: the name shown for a device that didn't give one.") }
        return cleaned.count > maxNameLength ? String(cleaned.prefix(maxNameLength)) + "…" : cleaned
    }

    // MARK: RemoteServerDelegate

    func remoteServer(_ server: RemoteServer, keyForDevice deviceID: UUID) -> Data? {
        guard enabled, server === self.server else { return nil }
        return devices.first { $0.deviceID == deviceID }?.key
    }

    func remoteServerPairingSecret(_ server: RemoteServer) -> Data? {
        guard enabled, server === self.server, let invite, invite.isOpen() else { return nil }
        return invite.secret
    }

    func remoteServer(_ server: RemoteServer, approvePairing hello: RemoteHello) async -> RemotePairingGrant? {
        await requestPairing(hello, from: server)
    }

    /// Shows the request and waits for a click. Only one request at a time; a second is declined.
    func requestPairing(_ hello: RemoteHello, from server: RemoteServer? = nil) async -> RemotePairingGrant? {
        // From the listener, the connection already proved it knows the invite's secret (and the
        // third attempt retires the invite before asking), so only a direct call needs one on screen.
        guard enabled, pairingRequest == nil, hello.protocolVersion == RemoteProtocol.version else { return nil }
        if let server { guard server === self.server else { return nil } } else if invite == nil { return nil }
        let request = PairingRequest(hello: hello, name: Self.displayName(hello.deviceName))
        pairingRequest = request
        bringRequestForward()
        #if DEBUG
        // Live end-to-end tests only: `-PatchyDebugRemoteAutoApprove YES` clicks Pair after a second.
        if !isDemo, UserDefaults.standard.bool(forKey: "PatchyDebugRemoteAutoApprove") {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                if self?.pairingRequest?.id == request.id { self?.answerPairing(true) }
            }
        }
        #endif
        // The listener gives up after 120 s and cancels this; the alert goes away then.
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pairingContinuation = continuation
                pairingTimeout = Task { [weak self] in
                    try? await Task.sleep(for: Self.approvalTimeout)
                    guard !Task.isCancelled else { return }
                    self?.answerPairing(false)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                if self?.pairingRequest?.id == request.id { self?.answerPairing(false) }
            }
        }
    }

    /// The listener stopped taking the invite's secret: a device paired, or it ran out of tries.
    func remoteServerPairingInviteRetired(_ server: RemoteServer) {
        guard server === self.server else { return }
        invite = nil
        inviteExpiry?.cancel()
    }

    private func bringRequestForward() {
        guard NSApp != nil, !AppModel.isRunningTests else { return }
        // Settings shows the request itself; otherwise the main window's alert does.
        let settingsShowing = NSApp.windows.contains { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true }
        if !settingsShowing { model.openMainWindow?() }
        NSApp.activate(ignoringOtherApps: true)
    }

    func remoteServer(_ server: RemoteServer, handle command: RemoteCommand, from deviceID: UUID) async -> RemoteResult {
        guard enabled, server === self.server, devices.contains(where: { $0.deviceID == deviceID }) else {
            return .failure(RemoteFailure(code: .notPaired, message: String(localized: "This iPhone or iPad isn’t paired with the Mac anymore. Pair it again from Patchy UI’s Settings.", comment: "Patchy Remote: shown on the phone after it was unpaired on the Mac.")))
        }
        if command == .unpairThisDevice {
            // Forget This Mac on the phone. The key goes first, so nothing more is accepted from
            // it; the connection closes once the answer is on its way.
            devices.removeAll { $0.deviceID == deviceID }
            store.save(devices)
            Task { [weak self, weak server] in
                try? await Task.sleep(for: .milliseconds(300))
                server?.disconnect(deviceID: deviceID)
                self?.connected.remove(deviceID)
                self?.model.remoteKeepsFresh = !(self?.connected.isEmpty ?? true)
            }
            return .ok
        }
        let result = await RemoteCommands(model: model, macName: macName, counts: logCounts, previewPort: server.previewPort).handle(command)
        stateChanged()
        return result
    }

    func remoteServer(_ server: RemoteServer, connectedDevicesChanged devices: Set<UUID>) {
        guard server === self.server else { return }
        let changed = devices.symmetricDifference(connected)
        if !changed.isEmpty {
            let now = Date()
            for index in self.devices.indices where changed.contains(self.devices[index].deviceID) {
                self.devices[index].lastSeen = now
            }
            store.save(self.devices)
        }
        let arrived = !devices.subtracting(connected).isEmpty
        connected = devices
        model.remoteKeepsFresh = !devices.isEmpty
        followDetails()
        if devices.isEmpty { lastSent = nil }
        if arrived { stateChanged() }
    }

    // MARK: Overview details

    /// While a phone is connected, keeps what only the window's overview reads up to date for every
    /// site: Composer projects, the Images row's PHP check, and today's error and visit counts.
    private func followDetails() {
        guard !connected.isEmpty else {
            detailsTask?.cancel()
            detailsTask = nil
            return
        }
        guard detailsTask == nil else { return }
        detailsTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.readDetails()
                try? await Task.sleep(for: Self.detailsInterval)
            }
        }
    }

    func readDetails() async {
        let sites = model.sites
        let projects = await RemoteLogs.composerProjects(for: sites)
        for site in sites where model.composerProjects[site.address] != projects[site.address] {
            model.composerProjects[site.address] = projects[site.address]
        }
        if projects.values.contains(where: \.usesVips), model.imageProcessing?.php != model.snapshot.activePHP {
            await model.loadImageProcessing()
        }
        let counts = await RemoteLogs.counts(for: sites)
        if counts != logCounts { logCounts = counts }
    }

    // MARK: Sending state

    /// Re-reads the state whenever something it's built from changes, and broadcasts it at most
    /// once per 250 ms.
    private func observeState() {
        guard !observing else { return }
        observing = true
        _ = withObservationTracking {
            currentState()
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.observing = false
                self?.stateChanged()
            }
        }
    }

    private func stateChanged() {
        guard server != nil else { return }
        observeState()
        updatePreviewHosts()
        coalescer.schedule { [weak self] in self?.broadcastNow() }
    }

    /// The state as phones see it; reading it also tracks the preview proxy's port.
    private func currentState() -> RemoteState {
        RemoteStateBuilder.state(of: model, macName: macName, counts: logCounts, previewPort: server?.previewPort)
    }

    /// The in-app browser may open each site's address and the names it also answers at.
    private func updatePreviewHosts() {
        server?.preview.setAllowedHosts(Set(model.sites.flatMap { [$0.address] + $0.aliases }))
    }

    private func broadcastNow() {
        guard let server else { return }
        observeState()
        guard !connected.isEmpty else { return }
        let state = currentState()
        guard state != lastSent else { return }
        lastSent = state
        server.broadcast(state)
    }
}

/// Runs an action at most once per interval: the first change goes out on the next turn, later
/// ones wait until the interval has passed, and every change in between rides along.
@MainActor
final class BroadcastCoalescer {
    let interval: Duration
    private var lastFire: ContinuousClock.Instant?
    private var pending: Task<Void, Never>?

    init(interval: Duration = .milliseconds(250)) { self.interval = interval }

    var isPending: Bool { pending != nil }

    func schedule(_ action: @escaping @MainActor () -> Void) {
        guard pending == nil else { return }
        let elapsed = lastFire.map { ContinuousClock.now - $0 }
        let wait = elapsed.map { $0 < interval ? interval - $0 : .zero } ?? .zero
        pending = Task { @MainActor [weak self] in
            if wait > .zero { try? await Task.sleep(for: wait) }
            guard let self else { return }
            self.pending = nil
            self.lastFire = .now
            action()
        }
    }
}
