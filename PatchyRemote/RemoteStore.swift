import Foundation
import Observation
import PatchyRemoteKit
import UIKit

/// The app's state: the paired Macs and their connections, pairing, and the one alert on screen.
@MainActor
@Observable
final class RemoteStore {
    struct Problem: Identifiable {
        let id = UUID()
        var title: String
        var message: String
        var details: String?
    }

    enum PairingPhase: Equatable {
        case idle
        /// Connected with the invite; waiting for the person at the Mac to click Pair.
        case waiting(macName: String)
        case failed(String)
    }

    private(set) var links: [any MacLink] = []
    /// Made-up Macs: `-PatchyRemoteDemo YES`, or the sample Mac opened from the welcome screen.
    private(set) var isDemo: Bool
    /// The sample Mac from "Explore with a Sample Mac": shown with a banner and a way back.
    private(set) var isSample = false
    /// The trial and the unlock. Pairing, changes on a Mac and Preview need `entitlement.canRun`.
    let entitlement: Entitlement
    /// The Mac the iPad sidebar shows, and the iPhone's start when there's only one.
    var selectedMacID: UUID?
    /// Set while a command from this phone is on its way, per Mac, so its controls wait.
    private(set) var sending: Set<UUID> = []
    var problem: Problem?
    var pairing: PairingPhase = .idle
    private var isActive = false

    init() {
        let defaults = UserDefaults.standard
        let demoLaunch = defaults.bool(forKey: "PatchyRemoteDemo")
        isDemo = demoLaunch
        #if DEBUG
        // Live UI tests pair and change things without a purchase; `-PatchyRemoteShowUnlock YES`
        // shows the unlock sheet as a new user sees it, for App Review's screenshot.
        let testsUnlocked = defaults.bool(forKey: "PatchyRemoteUnlocked") || defaults.string(forKey: "PatchyRemotePairCode") != nil
        let trialDays = defaults.object(forKey: "PatchyRemoteTrialDays") == nil ? nil : defaults.integer(forKey: "PatchyRemoteTrialDays")
        entitlement = Entitlement(alwaysUnlocked: demoLaunch || testsUnlocked, preview: defaults.bool(forKey: "PatchyRemoteShowUnlock"),
                                  trialDaysLeft: trialDays)
        #else
        entitlement = Entitlement(alwaysUnlocked: demoLaunch)
        #endif
        if isDemo {
            var demo = DemoMacLink.demoLinks()
            if defaults.string(forKey: "PatchyRemoteDemoMacs") == "1" { demo = Array(demo.prefix(1)) }
            if defaults.string(forKey: "PatchyRemoteDemoMacs") == "0" { demo = [] }
            links = demo
        } else {
            links = Self.pairedLinks()
        }
        selectedMacID = links.first?.mac.macID
        #if DEBUG
        // Live end-to-end tests in the Simulator: `-PatchyRemotePairCode <code>` pairs as Paste Code would.
        if !isDemo, let code = defaults.string(forKey: "PatchyRemotePairCode"), let invite = RemotePairingInvite(encoded: code) {
            Task { @MainActor [weak self] in _ = await self?.pair(with: invite) }
        }
        #endif
    }

    var selectedLink: (any MacLink)? {
        links.first { $0.mac.macID == selectedMacID } ?? links.first
    }

    func link(for macID: UUID) -> (any MacLink)? {
        links.first { $0.mac.macID == macID }
    }

    // MARK: Connections

    func hello(deviceID: UUID = DeviceIdentity.id) -> RemoteHello {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        return RemoteHello(deviceID: deviceID, deviceName: UIDevice.current.name, appVersion: version)
    }

    /// Connections are kept only while the app is on screen; the transport reconnects on its own
    /// while it is.
    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        for link in links {
            if active { link.connect(hello: hello(deviceID: link.mac.deviceID)) } else { link.disconnect() }
        }
    }

    /// The Macs this device is paired with. UI tests can start as a fresh install with
    /// `-PatchyRemoteIgnorePaired YES` (Debug builds only).
    private static func pairedLinks() -> [any MacLink] {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "PatchyRemoteIgnorePaired") { return [] }
        #endif
        return PairedMacStore.load().map { LiveMacLink(mac: $0) }
    }

    // MARK: Sample Mac

    /// "Explore with a Sample Mac": one made-up Mac with sites, groups, shares and logs, so the app
    /// can be tried without a Mac. Nothing is sent anywhere and nothing is saved.
    func startSample() {
        guard !isDemo else { return }
        for link in links { link.disconnect() }
        isDemo = true
        isSample = true
        links = Array(DemoMacLink.demoLinks().prefix(1))
        selectedMacID = links.first?.mac.macID
        if isActive { for link in links { link.connect(hello: hello(deviceID: link.mac.deviceID)) } }
    }

    /// Back to the welcome screen, or to the Macs this device is paired with.
    func endSample() {
        guard isSample else { return }
        for link in links { link.disconnect() }
        isSample = false
        isDemo = false
        pairing = .idle
        links = Self.pairedLinks()
        selectedMacID = links.first?.mac.macID
        if isActive { for link in links { link.connect(hello: hello(deviceID: link.mac.deviceID)) } }
    }

    func reconnect(_ link: any MacLink) {
        link.disconnect()
        link.connect(hello: hello(deviceID: link.mac.deviceID))
    }

    func isSending(to link: any MacLink) -> Bool { sending.contains(link.mac.macID) }

    /// Whether a change may run now; if not, the unlock sheet comes up. The sample Mac is always free.
    func mayChange() -> Bool {
        isDemo || entitlement.allowRun()
    }

    /// Commands that only read, which work after the trial too.
    static func onlyReads(_ command: RemoteCommand) -> Bool {
        switch command {
        case .hello, .getState, .readLog, .listFolder, .previewInfo, .unpairThisDevice: true
        default: false
        }
    }

    /// Runs one command on a Mac. Failures become the alert, in the Mac's own words. Returns
    /// whether the Mac carried it out.
    @discardableResult
    func run(_ command: RemoteCommand, on link: any MacLink, failureTitle: String) async -> Bool {
        guard Self.onlyReads(command) || mayChange() else { return false }
        let macID = link.mac.macID
        sending.insert(macID)
        defer { sending.remove(macID) }
        do {
            _ = try await link.perform(command)
            return true
        } catch {
            show(error, title: failureTitle)
            return false
        }
    }

    func show(_ error: Error, title: String) {
        problem = Problem(title: title, message: Self.explanation(for: error), details: (error as? RemoteFailure)?.details)
    }

    static func explanation(for error: Error) -> String {
        guard let failure = error as? RemoteFailure else { return error.localizedDescription }
        switch failure.code {
        case .passwordRequired:
            return String(localized: "This change needs your Mac password, which Patchy Remote never asks for. On your Mac, open Patchy UI and set up password-free mode, then try again.")
        case .busy:
            return failure.message.isEmpty ? String(localized: "Your Mac is busy with another change. Try again when it’s done.") : failure.message
        case .notPaired:
            return String(localized: "This Mac no longer recognizes this device. Remove it here, then pair again from Patchy UI’s Settings.")
        case .unsupportedVersion:
            return String(localized: "Patchy UI on your Mac and Patchy Remote need to be updated to the same version.")
        default:
            return failure.message
        }
    }

    // MARK: Pairing

    func pair(with invite: RemotePairingInvite) async -> Bool {
        // A real Mac replaces the sample one.
        if isSample { endSample() }
        guard mayChange() else { return false }
        guard invite.isOpen() else {
            pairing = .failed(String(localized: "This pairing code has expired. On your Mac, click Pair iPhone or iPad… again for a new one."))
            return false
        }
        pairing = .waiting(macName: invite.macName)
        do {
            let mac: RemotePairedMac
            if isDemo {
                try await Task.sleep(for: .seconds(2))
                mac = RemotePairedMac(macID: invite.macID, macName: invite.macName, serviceName: invite.serviceName,
                                      hosts: invite.hosts, port: invite.port, deviceID: DeviceIdentity.id, key: Data(count: 32))
            } else {
                mac = try await RemoteClient.pair(invite: invite, hello: hello())
                guard PairedMacStore.save(mac) else {
                    pairing = .failed(String(localized: "Patchy Remote couldn’t save the pairing on this device. Try again."))
                    return false
                }
            }
            add(mac)
            pairing = .idle
            return true
        } catch let failure as RemoteFailure where failure.code == .pairingDeclined {
            pairing = .failed(String(localized: "Pairing was declined on the Mac, or no one answered in time. Try again with a new code."))
        } catch {
            pairing = .failed(Self.explanation(for: error))
        }
        return false
    }

    func cancelPairing() { pairing = .idle }

    private func add(_ mac: RemotePairedMac) {
        if let index = links.firstIndex(where: { $0.mac.macID == mac.macID }) {
            links[index].disconnect()
            links.remove(at: index)
        }
        let link: any MacLink = isDemo
            ? DemoMacLink(mac: mac, state: RemoteState(macName: mac.macName, appVersion: "1.5.1.5", serverRunning: true,
                                                       serverText: "Running · PHP 8.4", activePHP: "8.4", installedPHP: ["8.4"]))
            : LiveMacLink(mac: mac)
        links.append(link)
        links.sort { $0.mac.macName.localizedStandardCompare($1.mac.macName) == .orderedAscending }
        selectedMacID = mac.macID
        if isActive { link.connect(hello: hello(deviceID: mac.deviceID)) }
    }

    /// Forget This Mac: asks the Mac to unpair this device (best effort, at most a few seconds),
    /// then deletes the key here whatever the answer. If the Mac couldn't be told, the alert says
    /// to unpair it there too.
    func forget(_ macID: UUID) async {
        guard let link = link(for: macID) else { return }
        let name = link.displayName
        var unpairedOnMac = false
        if link.status == .connected {
            unpairedOnMac = await withTaskGroup(of: Bool.self) { group in
                group.addTask { @MainActor in
                    (try? await link.perform(.unpairThisDevice)) != nil
                }
                group.addTask {
                    try? await Task.sleep(for: .seconds(5))
                    return false
                }
                let first = await group.next() ?? false
                group.cancelAll()
                return first
            }
        }
        guard let index = links.firstIndex(where: { $0.mac.macID == macID }) else { return }
        links[index].disconnect()
        links.remove(at: index)
        if !isDemo { PairedMacStore.remove(macID) }
        if selectedMacID == macID { selectedMacID = links.first?.mac.macID }
        if !unpairedOnMac {
            problem = Problem(title: String(localized: "Forgotten on this device"),
                              message: String(localized: "\(name) couldn’t be reached, so it still lists this device. On the Mac, open Patchy UI’s Settings › Remote and click Unpair next to it."))
        }
    }
}
