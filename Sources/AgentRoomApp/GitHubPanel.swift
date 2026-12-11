import AgentRoomCore
import AppKit
import SwiftUI

enum InspectorTab: String, CaseIterable {
    case workspace, github
    var title: String { self == .workspace ? "Workspace" : "Issues & PRs" }
}

// MARK: - Model

/// Open issues and pull requests of a room's GitHub repositories, through the Mac's `gh` login.
@MainActor @Observable
final class GitHubModel {
    struct RepoState {
        var slug: String
        var path: String
        var items: [GHItem] = []
        var error: String?
    }

    private(set) var repos: [String: [RepoState]] = [:]   // by room id
    private(set) var loading: Set<String> = []
    private(set) var lastRefresh: [String: Date] = [:]
    private(set) var me: String?
    private(set) var noRepos: Set<String> = []
    @ObservationIgnored private var askedLogin = false

    func items(room: String) -> [GHItem] { repos[room]?.flatMap(\.items) ?? [] }
    func errors(room: String) -> [(String, String)] {
        repos[room]?.compactMap { r in r.error.map { (r.slug, $0) } } ?? []
    }

    /// Every label in the room's items, for the Labels filter.
    func labels(room: String) -> [String] {
        Array(Set(items(room: room).flatMap { $0.labels.map(\.name) })).sorted { $0.lowercased() < $1.lowercased() }
    }

    /// Runs gh off the main thread. A refresh within 20 s of the last is skipped unless forced.
    func refresh(room: RoomConfig, force: Bool = false) {
        let id = room.id
        guard !loading.contains(id) else { return }
        if !force, let last = lastRefresh[id], Date().timeIntervalSince(last) < 20 { return }
        loading.insert(id)
        let folders = room.expandedFolders
        let wantsLogin = !askedLogin
        askedLogin = true
        Task {
            async let login: String? = wantsLogin ? GitHubCLI.login() : nil
            let found = await Self.fetch(folders: folders)
            if let name = await login { me = name }
            repos[id] = found
            if found.isEmpty { noRepos.insert(id) } else { noRepos.remove(id) }
            lastRefresh[id] = Date()
            loading.remove(id)
        }
    }

    nonisolated private static func fetch(folders: [String]) async -> [RepoState] {
        // One state per GitHub repository (two folders on one repo count once).
        var targets: [(slug: String, path: String)] = []
        for folder in folders {
            let slug = await Task.detached(priority: .utility) { () -> String? in
                guard GitInspector.inspect(folder: folder, withStatus: false).isRepo else { return nil }
                return GitInspector.githubSlug(of: folder)
            }.value
            if let slug, !targets.contains(where: { $0.slug == slug }) { targets.append((slug, folder)) }
        }
        var out: [RepoState] = []
        for t in targets {
            var state = RepoState(slug: t.slug, path: t.path)
            do {
                async let issues = GitHubCLI.issues(repo: t.path)
                async let prs = GitHubCLI.pullRequests(repo: t.path)
                let (i, p) = try await (issues, prs)
                state.items = i.map { GHItem(issue: $0, slug: t.slug, repoPath: t.path) }
                    + p.map { GHItem(pullRequest: $0, slug: t.slug, repoPath: t.path) }
            } catch {
                state.error = "\(error)"
            }
            out.append(state)
        }
        return out
    }
}

/// GitHub comments into the chat as `system` lines, every 60 s per room repository.
@MainActor
final class ActivityPoller {
    private var running: Set<String> = []

    func poll(room: RoomConfig, store: RoomStore, posted: @escaping @MainActor () -> Void) {
        guard !running.contains(room.id) else { return }
        running.insert(room.id)
        let folders = room.expandedFolders
        let settings = room.activity
        let stateURL = store.paths.activity
        Task {
            let messages = await Self.run(folders: folders, settings: settings, stateURL: stateURL)
            if !messages.isEmpty {
                try? store.append(messages)
                posted()
            }
            running.remove(room.id)
        }
    }

    nonisolated private static func run(folders: [String], settings: ActivitySettings, stateURL: URL) async -> [RoomMessage] {
        let slugs: [String] = await Task.detached(priority: .utility) {
            var seen: [String] = []
            for f in folders {
                if let s = GitInspector.githubSlug(of: f), !seen.contains(s) { seen.append(s) }
            }
            return seen
        }.value
        guard !slugs.isEmpty else { return [] }
        var state = ActivityState.load(stateURL)
        var messages: [RoomMessage] = []
        for slug in slugs {
            let now = Date()
            let since = ActivityFeed.since(for: slug, state: state, now: now)
            guard let comments = try? await GitHubCLI.issueComments(slug: slug, since: since) else { continue }
            let result = ActivityFeed.process(comments, slug: slug, settings: settings, state: state, now: now)
            state = result.state
            messages += result.messages
        }
        try? state.save(stateURL)
        return messages
    }
}

// MARK: - Panel

struct GitHubPanel: View {
    let room: RoomModel
    @Environment(AppModel.self) private var model
    @State private var filter = GHFilter()

    var body: some View {
        let github = model.github
        let all = github.items(room: room.id)
        let shown = filter.apply(all, me: github.me)
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search", text: $filter.search).textFieldStyle(.plain)
                    if !filter.search.isEmpty {
                        Button { filter.search = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.06)))
                HStack(spacing: 6) {
                    Picker("", selection: $filter.kind) {
                        Text("All").tag(GHFilter.Kind.all)
                        Text("Issues").tag(GHFilter.Kind.issues)
                        Text("PRs").tag(GHFilter.Kind.pullRequests)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    Toggle("Mine", isOn: $filter.mineOnly)
                        .toggleStyle(.button)
                        .controlSize(.small)
                        .disabled(github.me == nil)
                        .help(github.me.map { "Only items by \($0)" } ?? "Signed-in GitHub user unknown")
                    labelsMenu(github.labels(room: room.id))
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            Divider()
            content(all: all, shown: shown)
        }
        .onAppear { model.refreshGitHubIfShown() }
    }

    private func labelsMenu(_ labels: [String]) -> some View {
        Menu {
            if labels.isEmpty { Text("No labels") }
            ForEach(labels, id: \.self) { name in
                Toggle(name, isOn: Binding(
                    get: { filter.labels.contains(name) },
                    set: { on in if on { filter.labels.insert(name) } else { filter.labels.remove(name) } }
                ))
            }
            if !filter.labels.isEmpty {
                Divider()
                Button("Clear Labels") { filter.labels = [] }
            }
        } label: {
            Text(filter.labels.isEmpty ? "Labels" : "Labels (\(filter.labels.count))")
        }
        .menuStyle(.borderlessButton)
        .controlSize(.small)
        .fixedSize()
    }

    @ViewBuilder
    private func content(all: [GHItem], shown: [GHItem]) -> some View {
        let github = model.github
        let errors = github.errors(room: room.id)
        if GitHubCLI.ghPath == nil {
            message("GitHub CLI not found", detail: "Install gh and run gh auth login in Terminal.")
        } else if github.noRepos.contains(room.id) {
            message("No GitHub repositories", detail: "None of this room's folders has a github.com origin.")
        } else if all.isEmpty && github.loading.contains(room.id) {
            HStack { ProgressView().controlSize(.small); Text("Asking GitHub…").foregroundStyle(.secondary) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(errors, id: \.0) { slug, error in
                    Label("\(slug): \(error)", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange).lineLimit(3)
                }
                if shown.isEmpty, github.lastRefresh[room.id] != nil {
                    Text(all.isEmpty ? "Nothing open" : "No matches").foregroundStyle(.secondary)
                }
                ForEach(shown) { item in
                    GitHubRow(item: item, showRepo: Set(all.map(\.slug)).count > 1)
                        .contentShape(Rectangle())
                        .onTapGesture { model.open(item) }
                        .contextMenu {
                            Button(item.kind == .pullRequest && model.codeOpening.usesCanoryn ? "Review in Canoryn" : "Open on GitHub") {
                                model.open(item)
                            }
                            if item.kind == .pullRequest && model.codeOpening.usesCanoryn {
                                Button("Open on GitHub") { NSWorkspace.shared.open(item.webURL) }
                            }
                            Divider()
                            Button("Copy Link") { Finder.copy(item.webURL.absoluteString) }
                            Button("Mention in Chat") { model.mention(item, in: room) }
                        }
                }
            }
            .listStyle(.sidebar)
        }
    }

    private func message(_ title: String, detail: String) -> some View {
        VStack(spacing: 6) {
            Text(title).foregroundStyle(.secondary)
            Text(detail).font(.caption).foregroundStyle(.tertiary).multilineTextAlignment(.center)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct GitHubRow: View {
    let item: GHItem
    let showRepo: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: icon).font(.caption).foregroundStyle(iconColor)
                Text("#\(item.number)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Text(item.title).font(.callout).lineLimit(2)
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                if item.kind == .pullRequest {
                    Circle().fill(checkColor).frame(width: 7, height: 7).help(checkHelp)
                    if let branch = item.branch, !branch.isEmpty {
                        Text(branch).font(.caption.monospaced()).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
                if showRepo {
                    Text(item.slug.split(separator: "/").last.map(String.init) ?? item.slug)
                        .font(.caption).foregroundStyle(.tertiary)
                }
                Spacer(minLength: 4)
                Text(item.updatedAt, format: .relative(presentation: .numeric, unitsStyle: .abbreviated))
                    .font(.caption).foregroundStyle(.tertiary)
            }
            if !item.labels.isEmpty {
                FlowLayout(spacing: 4) {
                    ForEach(item.labels, id: \.name) { label in
                        let color = Color(hex: label.color ?? "888888")
                        Text(label.name)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(color.opacity(0.22)))
                            .overlay(Capsule().strokeBorder(color.opacity(0.5), lineWidth: 0.5))
                    }
                }
            }
        }
        .padding(.vertical, 2)
        .help(item.webURL.absoluteString)
    }

    private var icon: String {
        switch item.kind {
        case .issue: "circle.circle"
        case .pullRequest: item.isDraft ? "arrow.triangle.pull" : "arrow.triangle.pull"
        }
    }

    private var iconColor: Color {
        if item.kind == .issue { return .green }
        return item.isDraft ? .secondary : .purple
    }

    private var checkColor: Color {
        switch item.checks {
        case .success: .green
        case .failure: .red
        case .pending: .yellow
        case .none: .secondary.opacity(0.4)
        }
    }

    private var checkHelp: String {
        switch item.checks {
        case .success: "Checks passed"
        case .failure: "Checks failed"
        case .pending: "Checks running"
        case .none: "No checks"
        }
    }
}

/// The Issues & PRs tab with its header (refresh, last update), like the Workspace tab's.
struct GitHubPanelContainer: View {
    let room: RoomModel
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Issues & PRs").font(.headline)
                Spacer()
                if model.github.loading.contains(room.id) {
                    ProgressView().controlSize(.small)
                } else if let last = model.github.lastRefresh[room.id] {
                    Text(last, format: .dateTime.hour().minute()).font(.caption).foregroundStyle(.tertiary)
                }
                Button { model.refreshGitHubIfShown(force: true) } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .help("Refresh from GitHub")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            GitHubPanel(room: room)
        }
    }
}

/// AgentRoom › Settings: where code opens.
struct AppSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let opening = model.codeOpening
        Form {
            Picker("Open code in", selection: Binding(
                get: { opening.opener },
                set: { opening.storedChoice = $0.rawValue }
            )) {
                ForEach(CodeOpener.allCases, id: \.self) { choice in
                    Text(choice == .canoryn && !opening.canorynInstalled ? "Canoryn (not installed)" : choice.title)
                        .tag(choice)
                }
            }
            Text("File paths in messages open here. With Canoryn, pull requests open in its Review window; otherwise on GitHub.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .onAppear { opening.refresh() }
    }
}
