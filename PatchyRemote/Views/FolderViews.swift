import PatchyRemoteKit
import SwiftUI

/// One level of the Mac's folders, pushed inside a sheet's NavigationStack. Folders open; files are
/// shown dimmed for context. The bottom bar has New Folder and the action that picks this folder.
struct FolderLevelView: View {
    @Environment(RemoteStore.self) private var store
    let link: any MacLink
    /// nil is the home folder.
    let path: String?
    let chooseTitle: String
    /// Whether a folder can be chosen; returns a reason to show instead when it can't.
    var problem: (RemoteFolderListing) -> String? = { _ in nil }
    let onChoose: (RemoteFolderListing) -> Void
    /// Pushes a folder onto the sheet's stack.
    let open: (String) -> Void

    @State private var listing: RemoteFolderListing?
    @State private var failure: String?
    @State private var askingName = false
    @State private var newName = ""

    var body: some View {
        Group {
            if let listing {
                list(listing)
            } else if let failure {
                ContentUnavailableView {
                    Label("Couldn’t open this folder", systemImage: "folder.badge.questionmark")
                } description: {
                    Text(verbatim: failure)
                } actions: {
                    Button("Try Again") { Task { await load() } }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(Text(verbatim: title))
        .navigationBarTitleDisplayMode(.inline)
        .task { if listing == nil { await load() } }
        .toolbar {
            ToolbarItemGroup(placement: .bottomBar) {
                Button { newName = ""; askingName = true } label: { Label("New Folder", systemImage: "folder.badge.plus") }
                    .labelStyle(.titleAndIcon)
                    .disabled(listing == nil)
                Spacer()
                Button(chooseTitle) { if let listing { onChoose(listing) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(listing == nil || listing.map(problem) != nil)
            }
        }
        .alert("New Folder", isPresented: $askingName) {
            TextField("Folder name", text: $newName)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Create") { Task { await create() } }
        } message: {
            Text(verbatim: String(localized: "Made inside \(listing?.displayPath ?? "~") on your Mac."))
        }
    }

    private var title: String {
        guard let listing else { return path.map { ($0 as NSString).lastPathComponent } ?? String(localized: "Home") }
        return listing.parent == nil ? String(localized: "Home") : (listing.path as NSString).lastPathComponent
    }

    private func list(_ listing: RemoteFolderListing) -> some View {
        List {
            Section {
                ForEach(listing.entries) { entry in
                    if entry.isFolder {
                        Button { open(entry.path) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "folder.fill").foregroundStyle(Color.accentColor)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(verbatim: entry.name).foregroundStyle(.primary)
                                    if let site = entry.siteAddress {
                                        Text(verbatim: String(localized: "Used by \(site)"))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Image(systemName: "chevron.forward")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .tint(.primary)
                    } else {
                        Label { Text(verbatim: entry.name) } icon: { Image(systemName: "doc") }
                            .foregroundStyle(.secondary)
                    }
                }
                if listing.entries.isEmpty {
                    Text("This folder is empty.").foregroundStyle(.secondary)
                }
            } header: {
                Text(verbatim: listing.displayPath)
                    .textCase(nil)
                    .lineLimit(1)
                    .truncationMode(.head)
            } footer: {
                if let reason = problem(listing) {
                    Text(verbatim: reason)
                }
            }
        }
        .refreshable { await load() }
    }

    private func load() async {
        do {
            listing = try await link.listFolder(path)
            failure = nil
        } catch {
            failure = RemoteStore.explanation(for: error)
        }
    }

    private func create() async {
        guard let listing else { return }
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        do {
            let created = try await link.createFolder(in: listing.path, named: name)
            self.listing = try await link.listFolder(listing.path)
            open(created.path)
        } catch {
            store.show(error, title: String(localized: "Couldn’t make the folder"))
        }
    }
}

/// Change Folder…: browse the Mac and point the site at another folder.
struct ChangeFolderView: View {
    @Environment(RemoteStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let link: any MacLink
    let address: String
    @State private var path: [String] = []
    @State private var start: String?
    @State private var ready = false

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if ready { level(start) }
            }
            .navigationDestination(for: String.self) { level($0) }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .onAppear {
            guard !ready else { return }
            // Start where the site's folder is, so the right one is a tap away.
            if let folder = link.state?.site(address)?.folder {
                let parent = (folder as NSString).deletingLastPathComponent
                start = parent.split(separator: "/").count > 2 ? parent : nil
            }
            ready = true
        }
    }

    private func level(_ folder: String?) -> some View {
        FolderLevelView(link: link, path: folder, chooseTitle: String(localized: "Use This Folder"), problem: problem,
                        onChoose: choose, open: { path.append($0) })
            .safeAreaInset(edge: .top) { if folder == start { explanation } }
            .toolbar {
                if folder == start, folder != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Up") {
                            start = (start! as NSString).deletingLastPathComponent
                            if start?.split(separator: "/").count ?? 0 <= 2 { start = nil }
                        }
                    }
                }
            }
            .id(folder ?? "~")
    }

    private var explanation: some View {
        Text(verbatim: String(localized: "Change folder for \(address). The address stays the same. Patchy serves files from the new folder instead. Nothing is moved or deleted."))
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.bar)
    }

    private func problem(_ listing: RemoteFolderListing) -> String? {
        if listing.parent == nil { return String(localized: "Choose a folder inside your home folder.") }
        if listing.path == link.state?.site(address)?.folder { return String(localized: "That’s the folder this site already uses.") }
        return nil
    }

    private func choose(_ listing: RemoteFolderListing) {
        Task {
            let ok = await store.run(.changeFolder(address: address, folder: listing.path), on: link,
                                     failureTitle: String(localized: "Couldn’t change the folder"))
            if ok { dismiss() }
        }
    }
}
