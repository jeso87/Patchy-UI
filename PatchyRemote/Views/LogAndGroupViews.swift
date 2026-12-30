import PatchyRemoteKit
import SwiftUI

/// A site's error or visit log: the newest lines, newest at the bottom, like the Mac's tabs.
struct LogView: View {
    let link: any MacLink
    let address: String
    let kind: RemoteLogKind
    @State private var log: RemoteLog?
    @State private var failure: String?

    var body: some View {
        Group {
            if let log {
                if log.lines.isEmpty {
                    ContentUnavailableView {
                        Label { Text(verbatim: log.summary) } icon: {
                            Image(systemName: kind == .errors ? "checkmark.circle" : "person.2")
                        }
                    } description: {
                        Text(kind == .errors ? "New errors show up here." : "Visits show up here as people open the site.")
                    }
                    .refreshable { await load() }
                } else {
                    lines(log)
                }
            } else if let failure {
                ContentUnavailableView {
                    Label("Couldn’t read the log", systemImage: "doc.text.magnifyingglass")
                } description: {
                    Text(verbatim: failure)
                } actions: {
                    Button("Try Again") { Task { await load() } }
                        .buttonStyle(.remoteBordered)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(RemoteTheme.logBackground)
        .navigationTitle(kind == .errors ? Text("Errors") : Text("Visits"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func lines(_ log: RemoteLog) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: log.summary)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(RemoteTheme.secondaryText)
                        .padding(.bottom, 4)
                    ForEach(Array(log.lines.enumerated()), id: \.offset) { index, line in
                        Text(verbatim: line)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(index)
                    }
                }
                // Log lines read left to right in every language.
                .environment(\.layoutDirection, .leftToRight)
                .padding(16)
            }
            .defaultScrollAnchor(.bottom)
            .background(RemoteTheme.logBackground)
            .refreshable { await load() }
            .onChange(of: log.lines.count) { _, count in
                withAnimation { proxy.scrollTo(count - 1, anchor: .bottom) }
            }
        }
    }

    private func load() async {
        do {
            log = try await link.readLog(address, kind: kind)
            failure = nil
        } catch {
            if log == nil { failure = RemoteStore.explanation(for: error) }
        }
    }
}

/// Asking for a group's name, for New Group… and Rename….
enum GroupPrompt: Identifiable {
    /// A new group holding these sites (possibly none).
    case new(sites: [String])
    case rename(RemoteGroup)

    var id: String {
        switch self {
        case .new(let sites): "new:" + sites.joined(separator: ",")
        case .rename(let group): "rename:" + group.id.uuidString
        }
    }
}

private struct GroupPromptModifier: ViewModifier {
    @Environment(RemoteStore.self) private var store
    let link: any MacLink
    @Binding var prompt: GroupPrompt?
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .alert(isRename ? "Rename Group" : "New Group",
                   isPresented: Binding(get: { prompt != nil }, set: { if !$0 { prompt = nil } })) {
                TextField("Group name", text: $name)
                Button("Cancel", role: .cancel) { prompt = nil }
                Button(isRename ? "Rename" : "Create") { commit() }
            } message: {
                Text("A group keeps related sites together in the sidebar and the menu bar, such as one customer’s sites. It doesn’t change the sites themselves.")
            }
            .onChange(of: prompt?.id) { _, _ in
                if case .rename(let group) = prompt { name = group.name } else { name = "" }
            }
    }

    private var isRename: Bool {
        if case .rename = prompt { return true }
        return false
    }

    private func commit() {
        guard let current = prompt else { return }
        prompt = nil
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        Task {
            switch current {
            case .new(let sites):
                await store.run(.createGroup(name: trimmed, sites: sites), on: link, failureTitle: String(localized: "Couldn’t make the group"))
            case .rename(let group):
                await store.run(.renameGroup(id: group.id, name: trimmed), on: link, failureTitle: String(localized: "Couldn’t rename the group"))
            }
        }
    }
}

extension View {
    func groupPrompt(_ prompt: Binding<GroupPrompt?>, link: any MacLink) -> some View {
        modifier(GroupPromptModifier(link: link, prompt: prompt))
    }
}

/// Move to Group: the groups, No Group, and New Group…, for a site's menu.
struct MoveToGroupItems: View {
    @Environment(RemoteStore.self) private var store
    let link: any MacLink
    let address: String
    @Binding var prompt: GroupPrompt?

    var body: some View {
        let groups = link.state?.groups ?? []
        let current = groups.first { $0.sites.contains(address) }?.id
        ForEach(groups) { group in
            Button {
                move(to: group.id)
            } label: {
                if group.id == current { Label { Text(verbatim: group.name) } icon: { Image(systemName: "checkmark") } } else { Text(verbatim: group.name) }
            }
            .disabled(group.id == current)
        }
        if current != nil {
            Button("Remove from Group") { move(to: nil) }
        }
        Divider()
        Button { prompt = .new(sites: [address]) } label: { Label("New Group…", systemImage: "folder.badge.plus") }
    }

    private func move(to groupID: UUID?) {
        Task { await store.run(.moveSite(address: address, groupID: groupID), on: link, failureTitle: String(localized: "Couldn’t move the site")) }
    }
}

/// The Today rows' values, as the Mac's Today card says them: "None", "1 error", "196 visits".
enum TodayCopy {
    static func errors(_ count: Int) -> String {
        switch count {
        case 0: String(localized: "None")
        case 1: String(localized: "1 error")
        default: String(localized: "\(count) errors")
        }
    }

    static func visits(_ count: Int) -> String {
        switch count {
        case 0: String(localized: "None")
        case 1: String(localized: "1 visit")
        default: String(localized: "\(count) visits")
        }
    }
}
