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
        // In the iPad sidebar a large title sits under the buttons instead of crowding them.
        .navigationBarTitleDisplayMode(.large)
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
        // No List selection on iPad: a selected cell holds keyboard focus, and iPadOS rings it with a square
        // outline that overhangs the rounded card. Rows are buttons that set the selection instead.
        List {
            if store.isSample {
                Section {
                    SampleBanner()
                }
.listRowBackground(RemoteTheme.accentSoft)
            } else if TrialBanner.shows(store.entitlement.state) {
                Section {
                    TrialBanner()
                }
.listRowBackground(RemoteTheme.accentSoft)
            }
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
.listRowBackground(RemoteTheme.row)

            if state.sites.isEmpty {
                Section {
                    Text("No sites yet. Tap Add Site to make the first one.")
                        .foregroundStyle(RemoteTheme.secondaryText)
                }
.listRowBackground(RemoteTheme.row)
            } else if sections.isEmpty {
                Section {
                    Text(verbatim: String(localized: "No sites match “\(search)”."))
                        .foregroundStyle(RemoteTheme.secondaryText)
                }
.listRowBackground(RemoteTheme.row)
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
.listRowBackground(RemoteTheme.row)
            }
        }
        // The iPad sidebar would default to the square sidebar style; rounded cards as on iPhone, like Settings.
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(selection == nil ? RemoteTheme.background : RemoteTheme.sidebar)
        // In the sidebar the groups sit closer together, as in the Mac's sidebar.
        .listSectionSpacing(selection == nil ? .default : .compact)
        .searchable(text: $search, prompt: Text("Search sites"))
        .refreshable { _ = try? await link.send(.getState) }
    }

    @ViewBuilder private func row(_ site: RemoteSite) -> some View {
        Group {
            if let selection {
                Button { selection.wrappedValue = site.address } label: {
                    SiteRow(site: site).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection.wrappedValue == site.address ? .isSelected : [])
            } else {
                NavigationLink(value: Route.site(link.mac.macID, site.address)) { SiteRow(site: site) }
            }
        }
        // Cards in the iPad sidebar too, as in Settings: the selected row fills with the Mac's soft amber
        // inside its card, so the search field, the server card and the groups share one width.
        // The selected row fills its whole width with the Mac's soft amber, as in Settings; the card's
        // rounded corners round it at the top and bottom of a group.
        .listRowBackground(selection.map { $0.wrappedValue == site.address ? RemoteTheme.accentSoft : RemoteTheme.row } ?? RemoteTheme.row)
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
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            // The 44-point target overhangs the header instead of making it taller than its text.
            .padding(.vertical, -10)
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
                Button { confirmRefresh = true } label: { Label("Refresh Certificates…", systemImage: "lock.rotation") }
                    .disabled(link.state == nil || link.status != .connected || link.state?.patchyReady == false || link.state?.busy != nil)
                Divider()
                if store.isSample {
                    Button { store.endSample() } label: { Label("Leave Sample Mac", systemImage: "xmark.circle") }
                } else {
                    Button { store.entitlement.isPresentingUnlock = true } label: {
                        Label(store.entitlement.state == .unlocked ? "Purchases…" : "Unlock Patchy Remote…", systemImage: "lock.open")
                    }
                    Button { if store.mayChange() { openSheet(.pair) } } label: { Label("Pair Another Mac…", systemImage: "plus.viewfinder") }
                    Button(role: .destructive) { confirmForget = true } label: { Label("Forget This Mac…", systemImage: "minus.circle") }
                }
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
                    // Explicit, so a selected iPad sidebar row keeps dark text on the soft amber
                    // instead of the system's white, which is meant for a strong selection colour.
                    .foregroundStyle(RemoteTheme.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: site.statusText)
                    .font(.subheadline)
                    .foregroundStyle(site.health == .ok ? RemoteTheme.secondaryText : (site.health == .error ? RemoteTheme.redText : RemoteTheme.primaryText))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if site.isShared {
                Image(systemName: "link")
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
            }
        }
        // One plain label for the row: "northwind.test, Secure · 233 days left, Shared".
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: site.isShared
            ? "\(site.address), \(site.statusText), \(String(localized: "Shared"))"
            : "\(site.address), \(site.statusText)"))
    }
}

/// Shown on the sample Mac: what it is, and the way back to pairing a real one.
struct SampleBanner: View {
    @Environment(RemoteStore.self) private var store

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Sample Mac").font(.headline).foregroundStyle(RemoteTheme.primaryText)
                Text("These sites are made up, and nothing you do here leaves this device.")
                    .font(.subheadline)
                    .foregroundStyle(RemoteTheme.primaryText.opacity(0.8))
            }
            Spacer(minLength: 8)
            Button("Leave") { store.endSample() }
                .buttonStyle(.remoteBordered)
                .accessibilityLabel("Leave Sample Mac")
        }
        .padding(.vertical, 2)
    }
}

/// During the trial and after it: how long is left (or that it ended), with the way to unlock.
/// Without it, buying during the trial would only be reachable from the ⋯ menu.
struct TrialBanner: View {
    @Environment(RemoteStore.self) private var store

    static func shows(_ state: AccessState) -> Bool {
        switch state {
        case .trial, .expired: true
        case .notStarted, .unlocked: false
        }
    }

    var body: some View {
        let state = store.entitlement.state
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title(state)).font(.headline).foregroundStyle(RemoteTheme.primaryText)
                Text(detail(state))
                    .font(.subheadline)
                    .foregroundStyle(RemoteTheme.primaryText.opacity(0.8))
            }
            Spacer(minLength: 8)
            Button("Unlock") { store.entitlement.isPresentingUnlock = true }
                .buttonStyle(.remoteProminent)
                .accessibilityLabel("Unlock Patchy Remote")
        }
        .padding(.vertical, 2)
    }

    private func title(_ state: AccessState) -> String {
        if let days = state.daysLeft(now: .now) {
            return days == 1 ? String(localized: "Free trial · 1 day left") : String(localized: "Free trial · \(days) days left")
        }
        return String(localized: "Your free trial has ended")
    }

    private func detail(_ state: AccessState) -> String {
        let price = store.entitlement.unlockProduct?.displayPrice
        if case .expired = state {
            return price.map { String(localized: "Unlock once for \($0) to pair and make changes again.") }
                ?? String(localized: "Unlock once to pair and make changes again.")
        }
        return price.map { String(localized: "Unlock once for \($0) to keep everything. No subscription.") }
            ?? String(localized: "Unlock once to keep everything. No subscription.")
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
                        .foregroundStyle(RemoteTheme.secondaryText)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(state.busy ?? (state.serverText.isEmpty ? fallbackText : state.serverText)), \(siteCount(state.sites.count))"))

            HStack(spacing: 10) {
                if state.serverRunning {
                    Button {
                        send(.restartServer, failure: String(localized: "Couldn’t restart the server"))
                    } label: {
                        Label("Restart", systemImage: "arrow.clockwise").labelStyle(StackedLabelStyle())
                            .serverTile()
                    }
                    Button {
                        confirmStop = true
                    } label: {
                        Label("Stop", systemImage: "stop.fill").labelStyle(StackedLabelStyle())
                            .serverTile()
                    }
                } else {
                    Button {
                        send(.startServer, failure: String(localized: "Couldn’t start the server"))
                    } label: {
                        Label("Start Server", systemImage: "play.fill").labelStyle(StackedLabelStyle())
                            .serverTile(prominent: true)
                    }
                }
                // Only PHP versions here; Refresh Certificates is in the ⋯ menu (it has nothing to do with PHP,
                // and its long name wrapped mid-word in this narrow menu).
                Menu {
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
                } label: {
                    Label(state.activePHP.map { "PHP \($0)" } ?? "PHP", systemImage: "chevron.up.chevron.down")
                        .labelStyle(StackedLabelStyle())
                        .serverTile()
                }
            }
            .buttonStyle(.plain)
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
        VStack(spacing: 5) {
            // Every icon gets the same box, so the titles line up whatever the symbol's shape.
            configuration.icon
                .font(.system(size: 17, weight: .semibold))
                .imageScale(.medium)
                .frame(width: 28, height: 22)
            configuration.title
                .font(.footnote.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity)
    }
}

/// A server control: a rounded tile of equal width and at least 56 points high, so the three
/// read as buttons in the iPhone card and the narrow iPad sidebar alike.
private struct ServerTile: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    var prominent: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        content
            .foregroundStyle(!isEnabled ? RemoteTheme.secondaryText : (prominent ? RemoteTheme.onAccent : RemoteTheme.link))
            .padding(.vertical, 8)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(prominent && isEnabled ? RemoteTheme.accent : RemoteTheme.control, in: shape)
            .overlay(shape.strokeBorder(RemoteTheme.controlBorder, lineWidth: prominent && isEnabled ? 0 : 0.5))
            .contentShape(shape)
    }
}

extension View {
    func serverTile(prominent: Bool = false) -> some View { modifier(ServerTile(prominent: prominent)) }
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
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .textCase(nil)
            .font(.footnote)
            .foregroundStyle(RemoteTheme.secondaryText)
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
                    .buttonStyle(.remoteProminent)
            }
            .background(RemoteTheme.background)
        default:
            VStack(spacing: 12) {
                ProgressView()
                Text(verbatim: String(localized: "Connecting to \(link.displayName)…"))
                    .foregroundStyle(RemoteTheme.secondaryText)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RemoteTheme.background)
        }
    }
}
