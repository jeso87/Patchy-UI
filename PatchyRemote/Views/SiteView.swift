import PatchyRemoteKit
import SwiftUI
import UIKit

/// One site: its status, its folder, sharing, and Remove.
struct SiteView: View {
    @Environment(RemoteStore.self) private var store
    @Environment(\.openRootSheet) private var openSheet
    @Environment(\.dismiss) private var dismiss
    let link: any MacLink
    let address: String
    /// The in-app browser is open.
    @State private var previewing = false
    @State private var confirmRemove = false
    @State private var copied: String?
    @State private var groupPrompt: GroupPrompt?
    @State private var confirmComposer = false
    @State private var confirmImages = false
    /// Which long change this screen started, so its row shows progress while the Mac is busy.
    @State private var running: String?
    @State private var openLog: RemoteLogKind?

    var body: some View {
        Group {
            if let state = link.state, let site = state.site(address) {
                content(site, state: state)
            } else if link.state != nil {
                ContentUnavailableView {
                    Label { Text(verbatim: String(localized: "\(address) isn’t on this Mac anymore")) } icon: { Image(systemName: "questionmark.folder") }
                }
            } else {
                ConnectingView(link: link)
            }
        }
        .navigationTitle(Text(verbatim: address))
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $previewing) {
            PreviewView(link: link, address: address)
        }
    }

    private var waiting: Bool {
        link.status != .connected || link.state?.busy != nil || store.isSending(to: link)
    }

    @ViewBuilder private func content(_ site: RemoteSite, state: RemoteState) -> some View {
        ScrollViewReader { proxy in
        List {
            Section {
                header(site)
                    .listRowInsets(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
                if state.previewPort != nil {
                    // Opens the site here, through the Mac, without sharing it.
                    Button { if store.mayChange() { previewing = true } } label: {
                        Label("Preview", systemImage: "safari").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.remoteProminent)
                    .controlSize(.large)
                    .disabled(!state.serverRunning || link.status != .connected)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 6, trailing: 16))
                    .listRowSeparator(.hidden)
                }
                HStack(spacing: 10) {
                    Button { copy(site.address.hasPrefix("http") ? site.address : "https://\(site.address)", key: "address") } label: {
                        Label(copied == "address" ? "Copied" : "Copy Address", systemImage: "doc.on.doc").frame(maxWidth: .infinity)
                    }
                    if state.canShare, site.share == nil {
                        shareButton(site, state: state)
                    }
                }
                .buttonStyle(.remoteBordered)
                .controlSize(.large)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 14, trailing: 16))
                .listRowSeparator(.hidden)
            } header: {
                ConnectionBanner(link: link)
            } footer: {
                if state.canShare, site.share == nil, !state.serverRunning {
                    Text("Start the server to share this site.")
                }
            }
.listRowBackground(RemoteTheme.row)

            if let share = site.share {
                Section("Shared") { shareCard(site, share: share) }
.listRowBackground(RemoteTheme.row)
            }

            if site.errorsToday != nil || site.visitsToday != nil {
                Section("Today") {
                    EmptyView().id("today")
                    if let errors = site.errorsToday {
                        NavigationLink { LogView(link: link, address: site.address, kind: .errors) } label: {
                            LabeledContent("Errors") {
                                Text(verbatim: TodayCopy.errors(errors))
                                    .foregroundStyle(errors > 0 ? RemoteTheme.redText : .secondary)
                                    .fontWeight(errors > 0 ? .medium : .regular)
                            }
                        }
                    }
                    if let visits = site.visitsToday {
                        NavigationLink { LogView(link: link, address: site.address, kind: .visits) } label: {
                            LabeledContent("Visits") { Text(verbatim: TodayCopy.visits(visits)) }
                        }
                    }
                }
.listRowBackground(RemoteTheme.row)
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Folder").font(.subheadline).foregroundStyle(RemoteTheme.secondaryText)
                    Text(verbatim: site.displayFolder)
                        .textSelection(.enabled)
                    if !site.folderExists {
                        Label {
                            Text("This folder isn’t there anymore. Put it back, or tap Change Folder… to point the site at the right folder.")
                        } icon: { HealthGlyph(kind: .error, size: 14) }
                            .font(.footnote)
                            .foregroundStyle(RemoteTheme.redText)
                            .padding(.top, 2)
                    }
                }
                .padding(.vertical, 2)
                Button("Change Folder…") { openSheet(.changeFolder(link.mac.macID, site.address)) }
                    .disabled(waiting)
            }
.listRowBackground(RemoteTheme.row)

            Section {
                Menu {
                    MoveToGroupItems(link: link, address: site.address, prompt: $groupPrompt)
                } label: {
                    LabeledContent("Group") {
                        HStack(spacing: 4) {
                            Text(verbatim: state.groups.first { $0.sites.contains(site.address) }?.name ?? String(localized: "None"))
                            Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(RemoteTheme.secondaryText)
                    }
                    .frame(minHeight: 44)
                }
                .tint(.primary)
                .disabled(link.status != .connected)
            }
.listRowBackground(RemoteTheme.row)

            if site.composerAction != nil || site.imagesText != nil {
                Section {
                    if let action = site.composerAction {
                        Button { confirmComposer = true } label: {
                            progressLabel(action, systemImage: "shippingbox", key: "composer", state: state)
                        }
                        .disabled(waiting)
                    }
                    if let images = site.imagesText {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Images").font(.subheadline).foregroundStyle(RemoteTheme.secondaryText)
                            Text(verbatim: images)
                            if site.offersFasterImages == true {
                                Text("With libvips, Total CMS resizes photos several times faster and can make JPEG XL images. Setting it up takes a minute and restarts the server.")
                                    .font(.footnote)
                                    .foregroundStyle(RemoteTheme.secondaryText)
                            }
                        }
                        .padding(.vertical, 2)
                        if site.offersFasterImages == true {
                            Button { confirmImages = true } label: {
                                progressLabel(String(localized: "Set Up Faster Images"), systemImage: "photo.stack", key: "images", state: state)
                            }
                            .disabled(waiting)
                        }
                    }
                }
.listRowBackground(RemoteTheme.row)
            }

            if site.isRealAddress {
                Section {
                    Label {
                        Text(verbatim: String(localized: "\(site.address) is a real web address. While the server runs, your Mac opens your local copy and can’t reach the live website. Stop the server to see the live site again."))
                            .font(.footnote)
                    } icon: { HealthGlyph(kind: .warning, size: 16) }
                }
.listRowBackground(RemoteTheme.row)
            }

            Section {
                Button("Remove Site…", role: .destructive) { confirmRemove = true }
                    .disabled(waiting)
            }
.listRowBackground(RemoteTheme.row)
        }
        .listStyle(.insetGrouped)
        .themedList()
        .task {
            guard store.isDemo, UserDefaults.standard.string(forKey: "PatchyRemoteDemoScreen") == "sitebottom" else { return }
            try? await Task.sleep(for: .milliseconds(400))
            proxy.scrollTo("today", anchor: .top)
        }
        }
        .groupPrompt($groupPrompt, link: link)
        .navigationDestination(item: $openLog) { kind in
            LogView(link: link, address: site.address, kind: kind)
        }
        .onAppear {
            guard store.isDemo, openLog == nil else { return }
            switch UserDefaults.standard.string(forKey: "PatchyRemoteDemoScreen") {
            case "errors": openLog = .errors
            case "visits": openLog = .visits
            case "sitegroup": groupPrompt = .new(sites: [site.address])
            default: break
            }
        }
        .confirmationDialog(Text(verbatim: site.composerAction.map { "\($0)?" } ?? ""), isPresented: $confirmComposer, titleVisibility: .visible) {
            Button(site.composerAction ?? "") {
                run(.updateComposer(address: site.address), key: "composer",
                    failure: String(localized: "Couldn’t update \(site.address)"))
            }
        } message: {
            Text(verbatim: String(localized: "Your Mac runs Composer for \(site.address) with the server’s PHP and updates its packages. This can take a few minutes."))
        }
        .confirmationDialog("Set up faster images?", isPresented: $confirmImages, titleVisibility: .visible) {
            Button("Set Up Faster Images") {
                run(.setUpFasterImages, key: "images", failure: String(localized: "Couldn’t set up faster images"))
            }
        } message: {
            Text("Setting it up takes a minute and restarts the server. Shared links keep working.")
        }
        .confirmationDialog(Text(verbatim: String(localized: "Remove \(site.address)?")), isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove Site", role: .destructive) {
                Task {
                    let removed = await store.run(.removeSite(address: site.address), on: link,
                                                  failureTitle: String(localized: "Couldn’t remove \(site.address)"))
                    if removed { dismiss() }
                }
            }
        } message: {
            Text(removeMessage(site))
        }
    }

    /// A button title that shows the Mac's progress text while this screen's change runs.
    @ViewBuilder private func progressLabel(_ title: String, systemImage: String, key: String, state: RemoteState) -> some View {
        if running == key {
            HStack(spacing: 10) {
                ProgressView()
                Text(verbatim: state.busy ?? title).foregroundStyle(RemoteTheme.secondaryText)
            }
        } else {
            Label { Text(verbatim: title) } icon: { Image(systemName: systemImage) }
        }
    }

    private func run(_ command: RemoteCommand, key: String, failure: String) {
        running = key
        Task {
            await store.run(command, on: link, failureTitle: failure)
            running = nil
        }
    }

    private func removeMessage(_ site: RemoteSite) -> String {
        var text = String(localized: "The address will stop working on this Mac. The folder and everything in it stay right where they are.")
        if site.isRealAddress { text += "\n\n" + String(localized: "\(site.address) will reach the live website again.") }
        return text
    }

    private func header(_ site: RemoteSite) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: site.address)
                .font(.title2.weight(.semibold))
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .textSelection(.enabled)
            if let www = site.wwwAlias {
                Text(verbatim: String(localized: "Also answers at \(www)"))
                    .font(.subheadline)
                    .foregroundStyle(RemoteTheme.secondaryText)
            }
            HStack(spacing: 8) {
                HealthGlyph(site.health)
                Text(verbatim: site.statusText)
                    .foregroundStyle(site.health == .error ? RemoteTheme.redText : .primary)
            }
            .padding(.top, 4)
            if site.isRealAddress {
                Text("Real web address")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .foregroundStyle(RemoteTheme.realTagText)
                    .background(RemoteTheme.realTagBackground, in: RoundedRectangle(cornerRadius: 5))
            }
        }
    }

    /// With a domain connected, Share is a menu of the Mac's choices; otherwise one button that makes
    /// an anonymous link.
    @ViewBuilder private func shareButton(_ site: RemoteSite, state: RemoteState) -> some View {
        let label = Label("Share", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
        let choices = RemoteShareCopy.choices(for: site, sharingDomain: state.sharingDomain)
        Group {
            if choices.isEmpty {
                Button { share(site, mode: .standard) } label: { label }
            } else {
                Menu {
                    ForEach(0..<3) { section in
                        Section {
                            ForEach(choices.filter { $0.section == section }, id: \.self) { choice in
                                Button(choice.title) {
                                    if let mode = choice.mode {
                                        share(site, mode: mode)
                                    } else {
                                        openSheet(.shareName(link.mac.macID, site.address))
                                    }
                                }
                            }
                        }
                    }
                } label: { label }
            }
        }
        .disabled(waiting || !state.serverRunning)
    }

    @ViewBuilder private func shareCard(_ site: RemoteSite, share: RemoteShare) -> some View {
        switch share.phase {
        case .starting:
            HStack(spacing: 10) {
                ProgressView()
                Text("Getting a public link…")
            }
        case .failed:
            Label {
                Text(verbatim: share.failure ?? String(localized: "Couldn’t share this site."))
            } icon: { HealthGlyph(kind: .error, size: 16) }
            Button("Try Again") { self.share(site, mode: share.mode) }
                .disabled(waiting)
            Button("Dismiss") { stopSharing(site) }
                .disabled(waiting)
        case .sharing:
            VStack(alignment: .leading, spacing: 10) {
                if let url = share.url {
                    Label {
                        Text(verbatim: url)
                            .fontWeight(.medium)
                            .textSelection(.enabled)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    } icon: { Image(systemName: "link").foregroundStyle(RemoteTheme.secondaryText) }
                }
                if let username = share.username, let password = share.password {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                        GridRow {
                            Text("Username").foregroundStyle(RemoteTheme.secondaryText)
                            Text(verbatim: username).monospaced().textSelection(.enabled)
                        }
                        GridRow {
                            Text("Password").foregroundStyle(RemoteTheme.secondaryText)
                            Text(verbatim: password).monospaced().textSelection(.enabled)
                        }
                    }
                    .font(.subheadline)
                    .environment(\.layoutDirection, .leftToRight)
                }
                Text(RemoteShareCopy.notice(for: share))
                    .font(.footnote)
                    .foregroundStyle(RemoteTheme.secondaryText)
                if share.isTemporary {
                    Text("Sites with a fixed web address, like WordPress, may send visitors to the local address instead.")
                        .font(.footnote)
                        .foregroundStyle(RemoteTheme.secondaryText)
                }
                Text("New links can take a few seconds to start working.")
                    .font(.footnote)
                    .foregroundStyle(RemoteTheme.secondaryText)
            }
            .padding(.vertical, 4)
            if let url = share.url {
                Button { copy(url, key: "link") } label: {
                    Label(copied == "link" ? "Copied" : "Copy Link", systemImage: "link")
                }
                if share.password != nil {
                    Button { copy(RemoteShareCopy.clientMessage(for: share), key: "all") } label: {
                        Label(copied == "all" ? "Copied" : "Copy Address and Password", systemImage: "key")
                    }
                }
                ShareLink(item: RemoteShareCopy.clientMessage(for: share)) {
                    Label("Share…", systemImage: "square.and.arrow.up")
                }
            }
            Button(role: .destructive) { stopSharing(site) } label: {
                Label("Stop Sharing", systemImage: "stop.circle")
            }
            .disabled(waiting)
        }
    }

    private func share(_ site: RemoteSite, mode: RemoteShareMode) {
        Task { await store.run(.share(address: site.address, mode: mode), on: link, failureTitle: String(localized: "Couldn’t share \(site.address)")) }
    }

    private func stopSharing(_ site: RemoteSite) {
        Task { await store.run(.stopSharing(address: site.address), on: link, failureTitle: String(localized: "Couldn’t stop sharing \(site.address)")) }
    }

    private func copy(_ text: String, key: String) {
        UIPasteboard.general.string = text
        copied = key
        Task {
            try? await Task.sleep(for: .milliseconds(1400))
            if copied == key { copied = nil }
        }
    }
}

/// Change Address…: the name before the domain, and whether visitors need a password.
struct ShareNameView: View {
    @Environment(RemoteStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let link: any MacLink
    let address: String
    @State private var name = ""
    @State private var password = false
    @State private var sending = false

    var body: some View {
        let domain = link.state?.sharingDomain ?? ""
        let cleaned = name.trimmingCharacters(in: .whitespaces).lowercased()
        let valid = RemoteShareCopy.isValidName(cleaned)
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 2) {
                        TextField("Name", text: $name)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                        Text(verbatim: ".\(domain)").foregroundStyle(RemoteTheme.secondaryText)
                    }
                } header: {
                    Text(verbatim: String(localized: "Change the shared address for \(address).") + " " + String(localized: "Choose the name before \(domain). Patchy remembers it, so this site is shared at the same address every time."))
                        .textCase(nil)
                } footer: {
                    if !cleaned.isEmpty, !valid {
                        Text("Use lowercase letters, numbers and hyphens, without a hyphen at the start or end.")
                            .foregroundStyle(RemoteTheme.redText)
                    }
                }
.listRowBackground(RemoteTheme.sheetRow)
                Section {
                    Toggle("Ask visitors for a password", isOn: $password)
                } footer: {
                    Text("A new password is made each time you share.")
                }
.listRowBackground(RemoteTheme.sheetRow)
            }
            .themedList(sheet: true)
            .navigationTitle("Change Address")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Share") {
                        sending = true
                        Task {
                            let ok = await store.run(.share(address: address, mode: .named(cleaned, password: password)), on: link,
                                                     failureTitle: String(localized: "Couldn’t share \(address)"))
                            sending = false
                            if ok { dismiss() }
                        }
                    }
                    .disabled(!valid || sending)
                }
            }
            .onAppear {
                guard name.isEmpty, let site = link.state?.site(address) else { return }
                name = site.shareName ?? defaultShareName(for: site.address)
            }
        }
    }
}
