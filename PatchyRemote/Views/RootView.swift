import PatchyRemoteKit
import SwiftUI

enum Route: Hashable {
    case mac(UUID)
    case site(UUID, String)
}

/// Sheets shown over the whole app.
enum RootSheet: Identifiable, Hashable {
    case pair
    case addSite(UUID)
    case changeFolder(UUID, String)
    case shareName(UUID, String)

    var id: Self { self }
}

struct RootView: View {
    @Environment(RemoteStore.self) private var store
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var path: [Route] = []
    /// The iPad's selected site in the sidebar.
    @State private var selectedSite: String?
    @State private var sheet: RootSheet?
    @State private var debugApplied = false

    var body: some View {
        Group {
            if store.links.isEmpty {
                NavigationStack { WelcomeView() }
            } else if sizeClass == .regular {
                split
            } else {
                stack
            }
        }
        .environment(\.openRootSheet, OpenRootSheet { sheet = $0 })
        .sheet(item: $sheet) { sheet in
            sheetContent(sheet)
                .problemAlert()
                .presentationBackground(RemoteTheme.sheetBackground)
        }
        // Under a sheet, the sheet shows the alert instead.
        .problemAlert(enabled: sheet == nil)
        .task { applyDebugLaunchState() }
        .onChange(of: store.selectedMacID) { _, _ in selectedSite = nil }
    }

    // MARK: iPhone

    private var stack: some View {
        NavigationStack(path: $path) {
            Group {
                if store.links.count > 1 {
                    MacsListView()
                } else if let link = store.links.first {
                    MacView(link: link, selection: nil)
                }
            }
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .mac(let macID):
                    if let link = store.link(for: macID) { MacView(link: link, selection: nil) }
                case .site(let macID, let address):
                    if let link = store.link(for: macID) { SiteView(link: link, address: address) }
                }
            }
        }
    }

    // MARK: iPad

    private var split: some View {
        NavigationSplitView {
            if let link = store.selectedLink {
                MacView(link: link, selection: $selectedSite)
                    .navigationSplitViewColumnWidth(min: 300, ideal: 340, max: 420)
            }
        } detail: {
            NavigationStack {
                if let link = store.selectedLink, let address = selectedSite, link.state?.site(address) != nil {
                    SiteView(link: link, address: address)
                        .id(address)
                } else {
                    ContentUnavailableView("Select a site to see its details.", systemImage: "rectangle.stack")
                        .background(RemoteTheme.background)
                }
            }
        }
    }

    @ViewBuilder private func sheetContent(_ sheet: RootSheet) -> some View {
        switch sheet {
        case .pair:
            NavigationStack { PairingView(isSheet: true) }
        case .addSite(let macID):
            if let link = store.link(for: macID) { AddSiteView(link: link) }
        case .changeFolder(let macID, let address):
            if let link = store.link(for: macID) { ChangeFolderView(link: link, address: address) }
        case .shareName(let macID, let address):
            if let link = store.link(for: macID) { ShareNameView(link: link, address: address) }
        }
    }

    /// Opens the app in a given state for screenshots, e.g. `-PatchyRemoteDemo YES -PatchyRemoteDemoSite
    /// northwind.test -PatchyRemoteDemoScreen add`. Only in demo mode; nothing is sent anywhere.
    private func applyDebugLaunchState() {
        guard store.isDemo, !debugApplied else { return }
        debugApplied = true
        let defaults = UserDefaults.standard
        guard let macID = store.links.first?.mac.macID else {
            if defaults.string(forKey: "PatchyRemoteDemoScreen") == "waiting" { store.pairing = .waiting(macName: "Studio Mac") }
            return
        }
        if let address = defaults.string(forKey: "PatchyRemoteDemoSite") {
            Task {
                // The demo Mac answers after a moment; select once its sites are there.
                try? await Task.sleep(for: .milliseconds(500))
                if sizeClass == .regular {
                    selectedSite = address
                } else {
                    path = store.links.count > 1 ? [.mac(macID), .site(macID, address)] : [.site(macID, address)]
                }
            }
        } else if defaults.bool(forKey: "PatchyRemoteDemoOpenMac"), store.links.count > 1, sizeClass != .regular {
            path = [.mac(macID)]
        }
        switch defaults.string(forKey: "PatchyRemoteDemoScreen") {
        case "pair", "paste", "waiting":
            if defaults.string(forKey: "PatchyRemoteDemoScreen") == "waiting" { store.pairing = .waiting(macName: "Studio Mac") }
            sheet = .pair
        case "add", "folder":
            Task { try? await Task.sleep(for: .milliseconds(600)); sheet = .addSite(macID) }
        case "changefolder":
            Task { try? await Task.sleep(for: .milliseconds(600)); sheet = .changeFolder(macID, defaults.string(forKey: "PatchyRemoteDemoSite") ?? "northwind.test") }
        case "sharename":
            Task { try? await Task.sleep(for: .milliseconds(600)); sheet = .shareName(macID, defaults.string(forKey: "PatchyRemoteDemoSite") ?? "harbor-yoga.test") }
        default:
            break
        }
    }
}

/// Lets any screen open one of the root sheets.
struct OpenRootSheet {
    var open: (RootSheet) -> Void = { _ in }
    init(_ open: @escaping (RootSheet) -> Void = { _ in }) { self.open = open }
    func callAsFunction(_ sheet: RootSheet) { open(sheet) }
}

extension EnvironmentValues {
    @Entry var openRootSheet = OpenRootSheet()
}

/// Every paired Mac, when there's more than one.
struct MacsListView: View {
    @Environment(RemoteStore.self) private var store
    @Environment(\.openRootSheet) private var openSheet

    var body: some View {
        List {
            ForEach(store.links, id: \.mac.macID) { link in
                NavigationLink(value: Route.mac(link.mac.macID)) {
                    MacRow(link: link)
                }
                .listRowBackground(RemoteTheme.row)
            }
        }
        .themedList()
        .navigationTitle("Macs")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { openSheet(.pair) } label: { Label("Pair Another Mac", systemImage: "plus") }
            }
        }
    }
}

struct MacRow: View {
    let link: any MacLink

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "desktopcomputer")
                .font(.title2)
                .foregroundStyle(RemoteTheme.secondaryText)
                .frame(width: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: link.displayName).font(.headline)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(RemoteTheme.secondaryText)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 4)
    }

    private var subtitle: String {
        switch link.status {
        case .connected:
            guard let state = link.state else { return String(localized: "Connected") }
            return "\(state.serverText) · \(siteCount(state.sites.count))"
        case .connecting, .idle:
            return String(localized: "Connecting…")
        case .failed:
            return String(localized: "Not reachable")
        }
    }
}

func siteCount(_ count: Int) -> String {
    count == 1 ? String(localized: "1 site") : String(localized: "\(count) sites")
}

/// The store's one alert: a failure in the Mac's own words.
private struct ProblemAlert: ViewModifier {
    @Environment(RemoteStore.self) private var store
    var enabled: Bool

    func body(content: Content) -> some View {
        content.alert(store.problem?.title ?? "",
                      isPresented: Binding(get: { enabled && store.problem != nil }, set: { if !$0 { store.problem = nil } }),
                      presenting: store.problem) { _ in
            Button("OK", role: .cancel) { store.problem = nil }
        } message: { problem in
            if let details = problem.details, !details.isEmpty {
                Text(verbatim: problem.message + "\n\n" + details)
            } else {
                Text(verbatim: problem.message)
            }
        }
    }
}

extension View {
    func problemAlert(enabled: Bool = true) -> some View { modifier(ProblemAlert(enabled: enabled)) }
}
