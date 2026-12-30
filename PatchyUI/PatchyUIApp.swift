import AppKit
import PatchyKit
import SwiftUI

@main
struct PatchyUIApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: AppModel

    init() {
        // `Patchy UI --dump-state` prints what the app reads from this Mac, then exits.
        if CommandLine.arguments.contains("--dump-state") {
            Self.dumpState()
            exit(0)
        }
        let model = AppModel()
        _model = State(initialValue: model)
        // The menu bar item is AppKit's, made once the app has finished starting up.
        DispatchQueue.main.async {
            StatusItemController.shared = StatusItemController(model: model)
        }
    }

    var body: some Scene {
        Window("Patchy", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 820, minHeight: 540)
        }
        .defaultSize(width: 1060, height: 720)
        .commands {
            // The standard panel, with credits naming the author and Patchy, and the versions
            // this Mac runs.
            CommandGroup(replacing: .appInfo) {
                Button("About Patchy UI") { AboutPanel.show(model) }
            }
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { model.updater.checkForUpdates() }
            }
            CommandGroup(replacing: .newItem) {
                Button("Add Site…") { model.openAdd() }
                    .keyboardShortcut("n")
            }
            CommandMenu("Server") {
                if model.serverRunning {
                    Button(model.unroutedCount > 0 ? "Repair" : "Restart Server") { model.restart() }
                        .keyboardShortcut("r")
                    Button("Stop Server") { model.stop() }
                } else {
                    Button("Start Server") { model.start() }
                        .keyboardShortcut("r")
                }
                Divider()
                Button("Refresh Certificates…") { model.askRefreshCertificates() }
                if let log = model.snapshot.serverErrorLog {
                    Button("Reveal Server Error Log in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: log)])
                    }
                }
            }
        }

        Settings {
            SettingsView()
                .environment(model)
        }
    }

    private static func dumpState() {
        switch PatchyEnvironment.detect() {
        case .missingHomebrew: print("Homebrew not found")
        case .missingPatchy: print("Patchy not found")
        case .ready(let environment):
            // Runs before the app starts, so wait here for Patchy's answers.
            let done = DispatchSemaphore(value: 0)
            let box = SnapshotBox()
            Task.detached {
                box.value = await PatchyClient(environment: environment).snapshot()
                done.signal()
            }
            done.wait()
            guard let snapshot = box.value else {
                print("Patchy at \(environment.brewPrefix.path) didn't answer status --json and list --json")
                return
            }
            print("patchy \(snapshot.patchyVersion ?? "?") at \(environment.brewPrefix.path)")
            print("server running: \(snapshot.serverRunning)")
            print("php: active \(snapshot.activePHP ?? "?"), installed \(snapshot.installedPHP.map(\.fullVersion))")
            print("trust: \(snapshot.trust)")
            print("certificate authority installed: \(snapshot.certificateAuthorityInstalled)")
            print("sharing: \(snapshot.supportsSharing ? "supported" : "not in this Patchy"), domain \(snapshot.sharingDomain ?? "none"), cloudflared \(snapshot.cloudflaredInstalled ? "installed" : "missing")")
            print("sites: \(snapshot.sites.count)")
            for site in snapshot.sites {
                let status = SiteStatus(site: site, serverRunning: snapshot.serverRunning)
                print("  \(site.address)  aliases=\(site.aliases)  routed=\(site.isRouted)  folderExists=\(site.folderExists)  \(status.summary)  \(site.displayFolder)")
            }
        }
    }
}

private final class SnapshotBox: @unchecked Sendable {
    var value: PatchySnapshot?
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    static let showDockIconKey = "showDockIcon"

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: [Self.showDockIconKey: true])
        Self.applyDockIconPreference()
        PanelShortcut.shared.register()
    }

    /// Closing the window leaves the menu bar item running.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    static func applyDockIconPreference() {
        let show = UserDefaults.standard.bool(forKey: showDockIconKey)
        NSApp.setActivationPolicy(show ? .regular : .accessory)
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            switch model.phase {
            case .checking:
                ProgressView("Checking your Mac…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .notInstalled(let homebrewMissing):
                NotInstalledView(homebrewMissing: homebrewMissing)
            case .ready:
                MainView()
            }
        }
        .sheet(isPresented: sheetIsPresented) {
            SheetHost()
                .environment(model)
        }
        .modifier(RemotePairingAlert())
        .onAppear {
            model.connectWindowOpener(openWindow)
            model.launch()
        }
    }

    private var sheetIsPresented: Binding<Bool> {
        Binding(
            get: { model.sheet != nil || model.passwordPrompt != nil },
            set: { presented in
                guard !presented else { return }
                if model.passwordPrompt != nil { model.cancelPasswordPrompt() }
                model.closeSheet()
            })
    }
}

extension AppModel {
    func connectWindowOpener(_ openWindow: OpenWindowAction) {
        openMainWindow = {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}
