import Foundation

/// What a click on a link or attachment in the chat may do. Messages can come from agents (and,
/// through the activity feed, from GitHub comments), so a click never runs a program: web and mail
/// links open, documents open in their app, and anything executable (apps, scripts, installers,
/// files with the execute bit) is only revealed in Finder. Other URL schemes are ignored.
public enum LinkPolicy {
    public enum Action: Equatable, Sendable {
        case open
        case reveal
        case block
    }

    public static let openSchemes: Set<String> = ["http", "https", "mailto"]

    static let riskyExtensions: Set<String> = [
        "app", "command", "sh", "bash", "zsh", "csh", "ksh", "tool", "pkg", "mpkg", "dmg", "terminal",
        "workflow", "scpt", "scptd", "applescript", "osascript", "jar", "bundle", "plugin", "kext",
        "prefpane", "webloc", "inetloc", "fileloc", "url", "py", "rb", "pl", "js", "action",
        "shortcut", "saver", "qlgenerator", "mdimporter", "xpc", "framework", "dylib", "so", "exe",
    ]

    public static func action(for url: URL, fileManager: FileManager = .default) -> Action {
        let scheme = url.scheme?.lowercased() ?? ""
        if openSchemes.contains(scheme) { return .open }
        guard scheme == "file" else { return .block }
        return action(forPath: url.path, fileManager: fileManager)
    }

    public static func action(forPath path: String, fileManager: FileManager = .default) -> Action {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDir) else { return .block }
        if isDir.boolValue { return .reveal }
        let ext = (path as NSString).pathExtension.lowercased()
        if riskyExtensions.contains(ext) { return .reveal }
        if fileManager.isExecutableFile(atPath: path) { return .reveal }
        return .open
    }
}

extension CodeLinkDetector {
    /// True when a code link points into this room: a file inside one of its folders or
    /// worktrees, or a pull request of one of its repositories. Links are re-checked on click, so
    /// a crafted `agentroom-code:` link in a message can't open anything outside the room.
    public func allows(_ target: CodeTarget) -> Bool {
        switch target {
        case .file(let path, _, let root):
            let r = Self.standardize(root)
            let p = Self.standardize(path)
            guard roots.contains(r), p.hasPrefix(r == "/" ? "/" : r + "/") else { return false }
            return fileExists(p)
        case .pullRequest(let repo, let slug, _):
            let r = Self.standardize(repo)
            return repos.contains { Self.standardize($0.path) == r && $0.slug == slug.lowercased() }
        }
    }
}
