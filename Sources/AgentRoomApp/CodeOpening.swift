import AgentRoomCore
import AppKit
import SwiftUI

/// Whether Canoryn is on this Mac, and where code opens ("Open code in").
@MainActor @Observable
final class CodeOpening {
    static let storageKey = "openCodeIn"

    private(set) var canorynInstalled = false
    var storedChoice: String? = UserDefaults.standard.string(forKey: CodeOpening.storageKey) {
        didSet { UserDefaults.standard.set(storedChoice, forKey: Self.storageKey) }
    }

    init() { refresh() }

    /// Asks Launch Services which app opens `canoryn://` links.
    func refresh() {
        let installed = NSWorkspace.shared.urlForApplication(toOpen: CanorynLink.project(folder: "/")) != nil
        if installed != canorynInstalled { canorynInstalled = installed }
    }

    var opener: CodeOpener {
        CodeOpener.effective(stored: storedChoice, canorynInstalled: canorynInstalled)
    }

    /// Canoryn items show only when Canoryn is installed and code opens there.
    var usesCanoryn: Bool { opener == .canoryn && canorynInstalled }

    // MARK: Opening

    func openFolderInCanoryn(_ path: String) { NSWorkspace.shared.open(CanorynLink.project(folder: path)) }
    func reviewInCanoryn(_ path: String) { NSWorkspace.shared.open(CanorynLink.review(path: path)) }

    func open(_ target: CodeTarget) {
        switch target {
        case .file(let path, let line, let root):
            switch opener {
            case .canoryn where canorynInstalled:
                NSWorkspace.shared.open(CanorynLink.project(folder: root, file: path, line: line))
            case .canoryn, .finder:
                Finder.reveal(path)
            case .xcode:
                Self.openInXcode(path, line: line)
            case .terminal:
                Finder.openInTerminal((path as NSString).deletingLastPathComponent)
            }
        case .pullRequest(let repo, let slug, let number):
            if usesCanoryn {
                NSWorkspace.shared.open(CanorynLink.review(path: repo, pr: number))
            } else {
                NSWorkspace.shared.open(GitHubRemote.webURL(slug: slug, number: number, pullRequest: true))
            }
        }
    }

    private static func openInXcode(_ path: String, line: Int?) {
        if let line, FileManager.default.isExecutableFile(atPath: "/usr/bin/xed") {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/xed")
            p.arguments = ["--line", String(line), path]
            if (try? p.run()) != nil { return }
        }
        guard let xcode = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.dt.Xcode") else {
            Finder.open(path)
            return
        }
        NSWorkspace.shared.open([URL(fileURLWithPath: path)], withApplicationAt: xcode,
                                configuration: NSWorkspace.OpenConfiguration())
    }
}

/// Code links inside rendered messages use this scheme; the chat's `openURL` handler turns
/// them into the chosen app's action, so the Markdown cache never depends on the setting.
enum CodeLinkURL {
    static let scheme = "agentroom-code"

    static func url(for target: CodeTarget) -> URL {
        var c = URLComponents()
        c.scheme = scheme
        switch target {
        case .file(let path, let line, let root):
            c.host = "file"
            c.queryItems = [URLQueryItem(name: "path", value: path), URLQueryItem(name: "root", value: root)]
                + (line.map { [URLQueryItem(name: "line", value: String($0))] } ?? [])
        case .pullRequest(let repo, let slug, let number):
            c.host = "pr"
            c.queryItems = [URLQueryItem(name: "repo", value: repo), URLQueryItem(name: "slug", value: slug),
                            URLQueryItem(name: "n", value: String(number))]
        }
        return c.url!
    }

    static func target(from url: URL) -> CodeTarget? {
        guard url.scheme == scheme, let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        func v(_ n: String) -> String? { c.queryItems?.first { $0.name == n }?.value }
        switch c.host {
        case "file":
            guard let path = v("path"), let root = v("root") else { return nil }
            return .file(path: path, line: v("line").flatMap { Int($0) }, root: root)
        case "pr":
            guard let repo = v("repo"), let slug = v("slug"), let n = v("n").flatMap({ Int($0) }) else { return nil }
            return .pullRequest(repo: repo, slug: slug, number: n)
        default:
            return nil
        }
    }
}

/// The repositories behind a room's folders, for links. Rebuilt off the main thread when the
/// folders change and every few minutes (worktrees come and go).
@MainActor @Observable
final class RoomRepoIndex {
    private(set) var repos: [String: [RoomRepo]] = [:]
    private(set) var signatures: [String: String] = [:]
    @ObservationIgnored private var loading: Set<String> = []

    func detector(for room: RoomConfig) -> CodeLinkDetector {
        CodeLinkDetector(repos: repos[room.id] ?? [], folders: room.expandedFolders)
    }

    /// Changes when the room's link targets change; part of the Markdown cache key.
    func signature(for roomID: String) -> String { signatures[roomID] ?? "" }

    func refresh(_ room: RoomConfig) {
        guard !loading.contains(room.id) else { return }
        loading.insert(room.id)
        let folders = room.expandedFolders
        let id = room.id
        Task {
            let found = await Task.detached(priority: .utility) { Self.load(folders) }.value
            repos[id] = found
            signatures[id] = found.map { "\($0.path)|\($0.slug ?? "")|\($0.worktrees.joined(separator: ","))" }
                .joined(separator: ";")
            loading.remove(id)
        }
    }

    nonisolated static func load(_ folders: [String]) -> [RoomRepo] {
        folders.compactMap { folder in
            let info = GitInspector.inspect(folder: folder, withStatus: false)
            guard info.isRepo, let root = info.repoRoot else { return nil }
            let worktrees = info.worktrees.filter { !$0.bare && !$0.prunable }.map(\.path)
            return RoomRepo(path: folder, worktrees: [root] + worktrees, slug: GitInspector.githubSlug(of: folder))
        }
    }
}
