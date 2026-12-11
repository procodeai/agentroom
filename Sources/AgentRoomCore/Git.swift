import Foundation

public struct WorktreeInfo: Sendable, Hashable, Identifiable {
    public var id: String { path }
    public var path: String
    public var head: String?
    /// Short branch name (`main`), nil when detached or bare.
    public var branch: String?
    public var detached: Bool
    public var bare: Bool
    public var prunable: Bool
    /// Lines of `git status --porcelain`.
    public var dirty: Int?
    public var ahead: Int?
    public var behind: Int?

    public init(path: String, head: String? = nil, branch: String? = nil, detached: Bool = false,
                bare: Bool = false, prunable: Bool = false, dirty: Int? = nil, ahead: Int? = nil, behind: Int? = nil) {
        self.path = path; self.head = head; self.branch = branch; self.detached = detached; self.bare = bare
        self.prunable = prunable; self.dirty = dirty; self.ahead = ahead; self.behind = behind
    }

    public var branchLabel: String {
        if let branch { return branch }
        if bare { return "bare" }
        if let head { return "detached at \(head.prefix(7))" }
        return "detached"
    }
}

public struct FolderGitInfo: Sendable, Hashable, Identifiable {
    public var id: String { folder }
    public var folder: String
    public var exists: Bool
    /// The repository's top level, nil when the folder isn't in a git repository.
    public var repoRoot: String?
    public var worktrees: [WorktreeInfo]

    public var isRepo: Bool { repoRoot != nil }

    /// The worktree that contains the folder.
    public var current: WorktreeInfo? {
        worktrees.first { $0.path == repoRoot } ?? worktrees.first
    }
}

/// Read-only git queries. It never commits, pushes, fetches or switches branches, and it sets
/// GIT_OPTIONAL_LOCKS=0 so `git status` never takes the index lock from someone else's work.
public enum GitInspector {
    public static var gitPath: String {
        ["/usr/bin/git", "/opt/homebrew/bin/git", "/usr/local/bin/git"].first {
            FileManager.default.isExecutableFile(atPath: $0)
        } ?? "/usr/bin/git"
    }

    static func env() -> [String: String] {
        var e = ProcessRunner.environment()
        e["GIT_OPTIONAL_LOCKS"] = "0"
        e["GIT_TERMINAL_PROMPT"] = "0"
        e["LC_ALL"] = "C"
        return e
    }

    static func git(_ args: [String], in dir: String) -> (code: Int32, out: String) {
        ProcessRunner.capture(gitPath, ["-C", dir] + args, environment: env())
    }

    /// Folder → repo root → worktrees with dirty counts and ahead/behind. `withStatus` false skips
    /// the per-worktree status calls (for building agent arguments quickly).
    public static func inspect(folder: String, withStatus: Bool = true) -> FolderGitInfo {
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: folder, isDirectory: &isDir) && isDir.boolValue
        guard exists else { return FolderGitInfo(folder: folder, exists: false, repoRoot: nil, worktrees: []) }
        let top = git(["rev-parse", "--show-toplevel"], in: folder)
        guard top.code == 0 else { return FolderGitInfo(folder: folder, exists: true, repoRoot: nil, worktrees: []) }
        let root = top.out.trimmingCharacters(in: .whitespacesAndNewlines)
        let list = git(["worktree", "list", "--porcelain"], in: folder)
        var worktrees = list.code == 0 ? parseWorktrees(list.out) : []
        if worktrees.isEmpty { worktrees = [WorktreeInfo(path: root)] }
        if withStatus {
            let snapshot = worktrees
            let collector = StatusCollector(count: snapshot.count)
            DispatchQueue.concurrentPerform(iterations: snapshot.count) { i in
                let wt = snapshot[i]
                guard !wt.bare, !wt.prunable, FileManager.default.fileExists(atPath: wt.path) else { return }
                collector.set(i, status(of: wt.path))
            }
            for (i, s) in collector.values.enumerated() {
                guard let s else { continue }
                worktrees[i].dirty = s.dirty
                worktrees[i].ahead = s.ahead
                worktrees[i].behind = s.behind
            }
        }
        return FolderGitInfo(folder: folder, exists: true, repoRoot: root, worktrees: worktrees)
    }

    public static func status(of path: String) -> (dirty: Int?, ahead: Int?, behind: Int?) {
        let st = git(["status", "--porcelain"], in: path)
        let dirty = st.code == 0 ? st.out.split(separator: "\n").filter { !$0.isEmpty }.count : nil
        let ab = git(["rev-list", "--left-right", "--count", "@{upstream}...HEAD"], in: path)
        var ahead: Int?, behind: Int?
        if ab.code == 0 {
            let parts = ab.out.split(whereSeparator: { $0 == "\t" || $0 == " " || $0 == "\n" })
            if parts.count >= 2 { behind = Int(parts[0]); ahead = Int(parts[1]) }
        }
        return (dirty, ahead, behind)
    }

    /// Parses `git worktree list --porcelain`.
    public static func parseWorktrees(_ text: String) -> [WorktreeInfo] {
        var result: [WorktreeInfo] = []
        var current: WorktreeInfo?
        func flush() { if let c = current { result.append(c) }; current = nil }
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if line.isEmpty { flush(); continue }
            if line.hasPrefix("worktree ") {
                flush()
                current = WorktreeInfo(path: String(line.dropFirst("worktree ".count)))
            } else if line.hasPrefix("HEAD ") {
                current?.head = String(line.dropFirst(5))
            } else if line.hasPrefix("branch ") {
                var b = String(line.dropFirst(7))
                if b.hasPrefix("refs/heads/") { b.removeFirst("refs/heads/".count) }
                current?.branch = b
            } else if line == "detached" {
                current?.detached = true
            } else if line == "bare" {
                current?.bare = true
            } else if line.hasPrefix("prunable") {
                current?.prunable = true
            }
        }
        flush()
        return result
    }

    /// Room folders plus every worktree of the repositories they're in, for `--add-dir`.
    public static func agentDirectories(folders: [String], infos: [FolderGitInfo]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        func add(_ p: String) {
            let std = URL(fileURLWithPath: p).standardizedFileURL.path
            guard !seen.contains(std) else { return }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: std, isDirectory: &isDir), isDir.boolValue else { return }
            seen.insert(std); out.append(std)
        }
        for f in folders { add(f) }
        for info in infos {
            for wt in info.worktrees where !wt.bare && !wt.prunable { add(wt.path) }
        }
        return out
    }
}

private final class StatusCollector: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var values: [(dirty: Int?, ahead: Int?, behind: Int?)?]
    init(count: Int) { values = Array(repeating: nil, count: count) }
    func set(_ i: Int, _ v: (dirty: Int?, ahead: Int?, behind: Int?)) {
        lock.lock(); values[i] = v; lock.unlock()
    }
}
