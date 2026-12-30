import PatchyRemoteKit
import SwiftUI

/// Add Site, as on the Mac: a name (Patchy adds .test), a folder on the Mac, www, and Total CMS 3.
struct AddSiteView: View {
    @Environment(RemoteStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let link: any MacLink
    @State private var name = ""
    @State private var folder: RemoteFolderListing?
    @State private var includeWWW = true
    @State private var installTotalCMS = false
    @State private var groupID: UUID?
    @State private var confirmedReal = false
    @State private var adding = false
    @State private var browsing: [String] = []
    @FocusState private var nameFocused: Bool

    /// The Mac's Settings switch for offering Total CMS; nil (an older Mac) means on.
    private var offersTotalCMS: Bool { link.state?.offersTotalCMS ?? true }
    /// What's sent: the switch counts only while the Mac offers Total CMS.
    private var installsTotalCMS: Bool { offersTotalCMS && installTotalCMS }
    private var address: String { RemoteAddressRules.finalAddress(from: name) }
    private var existing: [String] { link.state?.sites.map(\.address) ?? [] }
    private var problem: String? { RemoteAddressRules.problem(with: name, existing: existing) }
    private var isReal: Bool { !address.isEmpty && RemoteAddressRules.isRealAddress(address) }
    private var folderProblem: String? {
        guard let folder else { return nil }
        if folder.parent == nil { return String(localized: "Choose a folder inside your home folder, not the home folder itself.") }
        if installsTotalCMS, !folder.entries.isEmpty { return String(localized: "Total CMS needs an empty folder. Choose an empty one, or make a new one.") }
        if !installsTotalCMS, let site = link.state?.sites.first(where: { $0.folder == folder.path }) {
            return String(localized: "\(site.address) already uses this folder.")
        }
        return nil
    }
    private var canSubmit: Bool {
        !address.isEmpty && problem == nil && folder != nil && folderProblem == nil && (!isReal || confirmedReal) && !adding
    }

    var body: some View {
        NavigationStack(path: $browsing) {
            form
                .navigationTitle("New Site")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(adding) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button { Task { await submit() } } label: {
                            // Readable while disabled: the toolbar's own disabled grey is too faint in dark mode.
                            Text("Add Site")
                                .fontWeight(.semibold)
                                .foregroundStyle(canSubmit ? RemoteTheme.link : RemoteTheme.secondaryText)
                        }
                        .disabled(!canSubmit)
                    }
                }
                .navigationDestination(for: String.self) { path in
                    FolderLevelView(link: link, path: path == "~" ? nil : path, chooseTitle: String(localized: "Use This Folder"),
                                    onChoose: { listing in folder = listing; browsing = [] },
                                    open: { browsing.append($0) })
                }
        }
        .interactiveDismissDisabled(adding)
        .onAppear {
            nameFocused = name.isEmpty
            if store.isDemo, UserDefaults.standard.string(forKey: "PatchyRemoteDemoScreen") == "folder" {
                name = "lakeside-books"
                browsing = ["~", "/Users/demo/Developer", "/Users/demo/Developer/Clients"]
            }
        }
    }

    private var form: some View {
        Form {
            Section {
                HStack(spacing: 0) {
                    TextField("mysite", text: $name)
                        .font(.title3)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .focused($nameFocused)
                        .submitLabel(.done)
                    if !name.isEmpty, !name.contains(".") {
                        Text(verbatim: ".test").font(.title3).foregroundStyle(RemoteTheme.secondaryText)
                    }
                }
            } footer: {
                if let problem {
                    Text(verbatim: problem).foregroundStyle(RemoteTheme.redText)
                } else {
                    Text("Type a name and Patchy adds .test. Or type a full address, like mysite.local.")
                }
            }
.listRowBackground(RemoteTheme.sheetRow)

            Section {
                NavigationLink(value: "~") {
                    VStack(alignment: .leading, spacing: 3) {
                        if let folder {
                            Text(verbatim: (folder.path as NSString).lastPathComponent).fontWeight(.semibold)
                            Text(verbatim: folder.displayPath)
                                .font(.footnote)
                                .foregroundStyle(RemoteTheme.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.head)
                        } else {
                            Text("No folder chosen yet").foregroundStyle(RemoteTheme.secondaryText)
                        }
                    }
                }
            } header: {
                Text("Files live in")
            } footer: {
                if let folderProblem {
                    Text(verbatim: folderProblem).foregroundStyle(RemoteTheme.redText)
                } else if folder == nil {
                    Text(installsTotalCMS ? "Choose an empty folder for the project, or make a new one." : "Choose the folder that holds this site’s files, or make a new one.")
                }
            }
.listRowBackground(RemoteTheme.sheetRow)

            Section {
                if RemoteAddressRules.offersWWW(address) {
                    Toggle(isOn: $includeWWW) {
                        Text(verbatim: String(localized: "Also answer at www.\(address)"))
                    }
                }
                if offersTotalCMS {
                    Toggle("Install Total CMS 3", isOn: $installTotalCMS)
                }
                if let groups = link.state?.groups, !groups.isEmpty {
                    Picker("Group", selection: $groupID) {
                        Text("No Group").tag(UUID?.none)
                        ForEach(groups) { group in
                            Text(verbatim: group.name).tag(Optional(group.id))
                        }
                    }
                }
            } footer: {
                if installsTotalCMS {
                    Text("Your Mac installs Total CMS 3 into the folder, then serves its public folder. Addresses ending in .test get every Total CMS Pro feature without a license.")
                }
            }
.listRowBackground(RemoteTheme.sheetRow)

            if isReal {
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: String(localized: "\(address) might be a real website.")).fontWeight(.semibold)
                            Text("While the server runs, your Mac shows your local copy and can’t reach the live site. Everyone else still sees the real one.")
                                .font(.footnote)
                        }
                    } icon: { HealthGlyph(kind: .warning) }
                    Toggle("I understand. Use this address.", isOn: $confirmedReal)
                }
.listRowBackground(RemoteTheme.sheetRow)
            }
        }
        .themedList(sheet: true)
        .disabled(adding)
        .overlay {
            if adding {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large)
                    Text(verbatim: link.state?.busy ?? String(localized: "Adding \(address)"))
                        .font(.headline)
                        .multilineTextAlignment(.center)
                    Text(installsTotalCMS ? "Installing Total CMS can take a minute." : "This takes a few seconds.")
                        .font(.subheadline)
                        .foregroundStyle(RemoteTheme.secondaryText)
                }
                .padding(28)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
    }

    private func submit() async {
        guard canSubmit, let folder else { return }
        adding = true
        let request = RemoteAddSite(name: name.trimmingCharacters(in: .whitespaces).lowercased(), folder: folder.path,
                                    includeWWW: RemoteAddressRules.offersWWW(address) && includeWWW,
                                    installTotalCMS: installsTotalCMS, groupID: groupID)
        let ok = await store.run(.addSite(request), on: link, failureTitle: String(localized: "Couldn’t add \(address)"))
        adding = false
        if ok { dismiss() }
    }
}
