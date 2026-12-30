import PatchyRemoteKit
import SwiftUI

/// One Mac: its server, with Start/Stop/Restart and PHP, and its sites grouped like the Mac's sidebar.
struct MacView: View {
    @Environment(RemoteStore.self) private var store
    @Environment(\.openRootSheet) private var openSheet
    @Environment(\.horizontalSizeClass) private var sizeClass
    let link: any MacLink
    /// The iPad sidebar's selection; nil on iPhone, where rows push the site.
    var selection: Binding<String?>?
    @State private var search = ""
    @State private var confirmForget = false
    @State private var confirmRefresh = false
    @State private var groupPrompt: GroupPrompt?
    @State private var deletingGroup: RemoteGroup?
    /// The site whose Move to Group choices are showing (from a swipe).
    @State private var movingSite: String?

    var body: some View {
        Group {
            if let state = link.state {
                content(state)
            } else {
                ConnectingView(link: link)
            }
        }
        .navigationTitle(Text(verbatim: link.displayName))
        .toolbar { toolbar }
        .confirmationDialog(Text(verbatim: String(localized: "Forget \(link.displayName)?")), isPresented: $confirmForget, titleVisibility: .visible) {
            Button("Forget This Mac", role: .destructive) { Task { await store.forget(link.mac.macID) } }
        } message: {
            Text(verbatim: String(localized: "This device stops controlling \(link.displayName), and the Mac forgets this device. To pair again, use Pair iPhone or iPad… in Patchy UI’s Settings on the Mac."))
        }
        .groupPrompt($groupPrompt, link: link)
        .task {
            guard store.isDemo else { return }
            try? await Task.sleep(for: .milliseconds(900))
            switch UserDefaults.standard.string(forKey: "PatchyRemoteDemoScreen") {
            case "move": movingSite = "blog.test"
            case "newgroup": groupPrompt = .new(sites: [])
            case "deletegroup": deletingGroup = link.state?.groups.first
            default: break
            }
        }
        .confirmationDialog(Text(verbatim: String(localized: "Delete the group “\(deletingGroup?.name ?? "")”?")),
                            isPresented: Binding(get: { deletingGroup != nil }, set: { if !$0 { deletingGroup = nil } }),
                            titleVisibility: .visible, presenting: deletingGroup) { group in
            Button("Delete Group", role: .destructive) {
                send(.deleteGroup(id: group.id), failure: String(localized: "Couldn’t delete the group"))
            }
        } message: { _ in
            Text("Its sites move to Other Sites. The sites themselves don’t change.")
        }
        .confirmationDialog(Text(verbatim: String(localized: "Move \(movingSite ?? "") to…")),
                            isPresented: Binding(get: { movingSite != nil }, set: { if !$0 { movingSite = nil } }),
                            titleVisibility: .visible, presenting: movingSite) { address in
            let groups = link.state?.groups ?? []
            let current = groups.first { $0.sites.contains(address) }?.id
            ForEach(groups.filter { $0.id != current }) { group in
                Button(group.name) {
                    send(.moveSite(address: address, groupID: group.id), failure: String(localized: "Couldn’t move the site"))
                }
            }
            if current != nil {
                Button("Remove from Group") {
                    send(.moveSite(address: address, groupID: nil), failure: String(localized: "Couldn’t move the site"))
                }
            }
            Button("New Group…") { groupPrompt = .new(sites: [address]) }
        }
        .confirmationDialog("Refresh certificates?", isPresented: $confirmRefresh, titleVisibility: .visible) {
            Button("Refresh Certificates") { send(.refreshCertificates, failure: String(localized: "Couldn’t refresh certificates")) }
        } message: {
            Text("Patchy makes a new certificate for every site at once, so https:// keeps working without browser warnings. This can take up to a minute.")
        }
    }

    @ViewBuilder private func content(_ state: RemoteState) -> some View {
        let sections = state.sections(matching: search)
        List(selection: selection) {
            Section {
                ServerCard(link: link, state: state, confirmRefresh: $confirmRefresh)
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
            } header: {
                ConnectionBanner(link: link)
            } footer: {
                if !state.patchyReady, let problem = state.problem {
                    Label { Text(verbatim: problem) } icon: { HealthGlyph(kind: .error, size: 14) }
                } else if let banner = state.banner {
                    Label { Text(verbatim: banner) } icon: { HealthGlyph(kind: .warning, size: 14) }
                }
            }

            if state.sites.isEmpty {
                Section {
                    Text("No sites yet. Tap Add Site to make the first one.")
                        .foregroundStyle(.secondary)
                }
            } else if sections.isEmpty {
                Section {
                    Text(verbatim: String(localized: "No sites match “\(search)”."))
                        .foregroundStyle(.secondary)
                }
            }

            ForEach(sections, id: \.group?.id) { section in
                Section {
                    ForEach(section.sites) { site in
                        row(site)
                    }
                } header: {
                    if let group = section.group {
                        groupHeader(group)
                    } else if !state.groups.isEmpty {
                        Text("Other Sites")
                    }
                }
            }
        }
        .searchable(text: $search, prompt: Text("Search sites"))
        .refreshable { _ = try? await link.send(.getState) }
    }

    @ViewBuilder private func row(_ site: RemoteSite) -> some View {
        Group {
            if selection != nil {
                SiteRow(site: site).tag(site.address)
            } else {
                NavigationLink(value: Route.site(link.mac.macID, site.address)) { SiteRow(site: site) }
            }
        }
        .contextMenu {
            Menu {
                MoveToGroupItems(link: link, address: site.address, prompt: $groupPrompt)
            } label: {
                Label("Move to Group", systemImage: "folder")
            }
        }
        .swipeActions(edge: .trailing) {
            Button { movingSite = site.address } label: { Label("Group", systemImage: "folder") }
                .tint(.indigo)
        }
    }

    /// A group's name, with Rename… and Delete Group… beside it.
    private func groupHeader(_ group: RemoteGroup) -> some View {
        HStack {
            Text(verbatim: group.name)
            Spacer()
            Menu {
                Button { groupPrompt = .rename(group) } label: { Label("Rename…", systemImage: "pencil") }
                Button(role: .destructive) { deletingGroup = group } label: { Label("Delete Group…", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.footnote.weight(.semibold))
                    .frame(width: 32, height: 24)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text(verbatim: String(localized: "Options for \(group.name)")))
            .disabled(link.status != .connected)
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                openSheet(.addSite(link.mac.macID))
            } label: {
                Label("Add Site", systemImage: "plus")
            }
            .disabled(link.state == nil || link.state?.patchyReady == false)

            Menu {
                if sizeClass == .regular, store.links.count > 1 {
                    Picker("Mac", selection: Binding(get: { store.selectedMacID }, set: { store.selectedMacID = $0 })) {
                        ForEach(store.links, id: \.mac.macID) { other in
                            Text(verbatim: other.displayName).tag(Optional(other.mac.macID))
                        }
                    }
                    Divider()
                }
                Button { groupPrompt = .new(sites: []) } label: { Label("New Group…", systemImage: "folder.badge.plus") }
                    .disabled(link.state == nil || link.status != .connected)
                Divider()
                Button { openSheet(.pair) } label: { Label("Pair Another Mac…", systemImage: "plus.viewfinder") }
                Button(role: .destructive) { confirmForget = true } label: { Label("Forget This Mac…", systemImage: "minus.circle") }
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
        }
    }

    private func send(_ command: RemoteCommand, failure: String) {
        Task { await store.run(command, on: link, failureTitle: failure) }
    }
}

struct SiteRow: View {
    let site: RemoteSite

    var body: some View {
        HStack(spacing: 12) {
            HealthGlyph(site.health)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: site.address)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: site.statusText)
                    .font(.subheadline)
                    .foregroundStyle(site.health == .ok ? Color.secondary : (site.health == .error ? RemoteTheme.red : Color.primary))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if site.isShared {
                Image(systemName: "link")
                    .foregroundStyle(.tint)
                    .accessibilityLabel("Shared")
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The server line with its controls: Start when stopped; Restart, Stop and PHP when running.
struct ServerCard: View {
    @Environment(RemoteStore.self) private var store
    let link: any MacLink
    let state: RemoteState
    @Binding var confirmRefresh: Bool
    @State private var confirmStop = false

    private var waiting: Bool { state.busy != nil || store.isSending(to: link) || link.status != .connected }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if state.busy != nil {
                    ProgressView()
                } else {
                    HealthGlyph(kind: state.serverRunning ? .ok : .off, size: 18)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: state.busy ?? (state.serverText.isEmpty ? fallbackText : state.serverText))
                        .font(.headline)
                    Text(verbatim: siteCount(state.sites.count))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)

            HStack(spacing: 10) {
                if state.serverRunning {
                    Button {
                        send(.restartServer, failure: String(localized: "Couldn’t restart the server"))
                    } label: {
                        Label("Restart", systemImage: "arrow.clockwise").labelStyle(StackedLabelStyle())
                    }
                    Button {
                        confirmStop = true
                    } label: {
                        Label("Stop", systemImage: "stop.fill").labelStyle(StackedLabelStyle())
                    }
                } else {
                    Button {
                        send(.startServer, failure: String(localized: "Couldn’t start the server"))
                    } label: {
                        Label("Start Server", systemImage: "play.fill").labelStyle(StackedLabelStyle())
                    }
                    .buttonStyle(.borderedProminent)
                }
                Menu {
                    if state.installedPHP.count > 1 {
                        Picker("PHP version", selection: Binding(
                            get: { state.activePHP ?? "" },
                            set: { version in
                                guard version != state.activePHP else { return }
                                send(.switchPHP(version: version), failure: String(localized: "Couldn’t switch PHP"))
                            })) {
                            ForEach(state.installedPHP, id: \.self) { version in
                                Text(verbatim: "PHP \(version)").tag(version)
                            }
                        }
                        .pickerStyle(.inline)
                    }
                    Button { confirmRefresh = true } label: { Label("Refresh Certificates…", systemImage: "lock.rotation") }
                } label: {
                    Label(state.activePHP.map { "PHP \($0)" } ?? "PHP", systemImage: "chevron.up.chevron.down")
                        .labelStyle(StackedLabelStyle())
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(waiting || !state.patchyReady)
        }
        .confirmationDialog("Stop the server?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Stop Server", role: .destructive) { send(.stopServer, failure: String(localized: "Couldn’t stop the server")) }
        } message: {
            Text("Every site on this Mac stops answering, and shared links stop working, until you start it again.")
        }
    }

    private var fallbackText: String {
        state.serverRunning ? String(localized: "Running") : String(localized: "Stopped")
    }

    private func send(_ command: RemoteCommand, failure: String) {
        Task { await store.run(command, on: link, failureTitle: failure) }
    }
}

/// Icon over a one-line title, so three buttons fit side by side on the narrowest iPhone.
struct StackedLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 4) {
            configuration.icon.font(.body.weight(.semibold))
            configuration.title.font(.footnote.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, minHeight: 44)
    }
}

/// A calm line while the connection is down, above the last state the Mac sent.
struct ConnectionBanner: View {
    @Environment(RemoteStore.self) private var store
    let link: any MacLink

    var body: some View {
        switch link.status {
        case .connected:
            EmptyView()
        case .connecting, .idle:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(verbatim: String(localized: "Reconnecting to \(link.displayName)…"))
            }
            .textCase(nil)
            .font(.footnote)
            .padding(.bottom, 6)
        case .failed(let reason):
            VStack(alignment: .leading, spacing: 6) {
                Label { Text(verbatim: reason) } icon: { Image(systemName: "wifi.exclamationmark") }
                Button("Try Again") { store.reconnect(link) }
                    .font(.footnote.weight(.semibold))
            }
            .textCase(nil)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.bottom, 6)
        }
    }
}

/// Before the first state arrives.
struct ConnectingView: View {
    @Environment(RemoteStore.self) private var store
    let link: any MacLink

    var body: some View {
        switch link.status {
        case .failed(let reason):
            ContentUnavailableView {
                Label { Text(verbatim: String(localized: "Can’t reach \(link.displayName)")) } icon: { Image(systemName: "wifi.exclamationmark") }
            } description: {
                Text(verbatim: reason)
            } actions: {
                Button("Try Again") { store.reconnect(link) }
                    .buttonStyle(.borderedProminent)
            }
        default:
            VStack(spacing: 12) {
                ProgressView()
                Text(verbatim: String(localized: "Connecting to \(link.displayName)…"))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
