import Foundation

// MARK: - Canoryn deep links

/// Links into Canoryn's code windows (`canoryn://project`, `canoryn://review`).
public enum CanorynLink {
    public static let scheme = "canoryn"

    /// `canoryn://project?path=<folder>[&file=<file>][&line=<n>]`
    public static func project(folder: String, file: String? = nil, line: Int? = nil) -> URL {
        var items = [("path", folder)]
        if let file { items.append(("file", file)) }
        if let file, let line, line > 0, !file.isEmpty { items.append(("line", String(line))) }
        return make(host: "project", items)
    }

    /// `canoryn://review?path=<repo>[&pr=<n>]`
    public static func review(path: String, pr: Int? = nil) -> URL {
        var items = [("path", path)]
        if let pr { items.append(("pr", String(pr))) }
        return make(host: "review", items)
    }

    /// Every value percent-encoded except unreserved characters and `/`, so `&`, `=`, `+`,
    /// `#`, spaces and non-ASCII in a path survive the round trip.
    static func make(host: String, _ items: [(String, String)]) -> URL {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/")
        let query = items.map { name, value in
            "\(name)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }.joined(separator: "&")
        return URL(string: "\(scheme)://\(host)?\(query)")!
    }
}

// MARK: - The room's repositories

/// A room folder as links see it: the folder, the git worktrees it belongs to, and the GitHub
/// repository its `origin` points at.
public struct RoomRepo: Sendable, Hashable {
    /// The room folder (or the repository's top level).
    public var path: String
    /// Every worktree of the repository, the main one included.
    public var worktrees: [String]
    /// `owner/repo`, lowercased; nil when `origin` is not on github.com.
    public var slug: String?

    public init(path: String, worktrees: [String] = [], slug: String? = nil) {
        self.path = path; self.worktrees = worktrees; self.slug = slug?.lowercased()
    }
}

public enum GitHubRemote {
    /// `owner/repo` from an origin URL: `git@github.com:o/r.git`, `https://github.com/o/r`,
    /// `ssh://git@github.com/o/r.git`. Nil for other hosts.
    public static func slug(fromRemote remote: String) -> String? {
        var s = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixes = ["git@github.com:", "ssh://git@github.com/", "https://github.com/", "http://github.com/",
                        "git://github.com/", "https://www.github.com/"]
        guard let prefix = prefixes.first(where: { s.lowercased().hasPrefix($0) }) else { return nil }
        s.removeFirst(prefix.count)
        if s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix(".git") { s.removeLast(4) }
        let parts = s.split(separator: "/")
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return "\(parts[0])/\(parts[1])".lowercased()
    }

    public static func webURL(slug: String, number: Int, pullRequest: Bool) -> URL {
        URL(string: "https://github.com/\(slug)/\(pullRequest ? "pull" : "issues")/\(number)")!
    }
}

// MARK: - Links in messages

/// What a piece of a message points at.
public enum CodeTarget: Sendable, Hashable {
    /// A file inside one of the room's folders or worktrees. `root` is the deepest one holding it.
    case file(path: String, line: Int?, root: String)
    /// A pull request of one of the room's repositories. `repo` is its folder, `slug` its
    /// `owner/repo`.
    case pullRequest(repo: String, slug: String, number: Int)
}

public struct DetectedLink: Sendable, Hashable {
    /// UTF-16 range in the text, for `NSString`/`AttributedString` mapping.
    public var range: NSRange
    public var target: CodeTarget
}

/// Finds file paths, pull request URLs and `#N` references in a message that belong to the
/// room. Everything else (web links, paths elsewhere on disk) is left alone.
public struct CodeLinkDetector: Sendable {
    public var repos: [RoomRepo]
    /// Room folders that are not repositories still hold files.
    public var folders: [String]
    /// Whether a path is an existing file; injected so tests need no disk.
    public var fileExists: @Sendable (String) -> Bool

    public init(repos: [RoomRepo], folders: [String] = [],
                fileExists: @escaping @Sendable (String) -> Bool = CodeLinkDetector.isFile) {
        self.repos = repos; self.folders = folders; self.fileExists = fileExists
    }

    public static let isFile: @Sendable (String) -> Bool = { path in
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && !isDir.boolValue
    }

    /// The single GitHub repository `#N` can refer to; nil with none or several.
    public var soleGitHubRepo: RoomRepo? {
        var bySlug: [String: RoomRepo] = [:]
        for repo in repos { if let slug = repo.slug, bySlug[slug] == nil { bySlug[slug] = repo } }
        return bySlug.count == 1 ? bySlug.values.first : nil
    }

    /// Roots a file can live in, deepest first.
    var roots: [String] {
        var seen = Set<String>()
        var out: [String] = []
        for p in folders + repos.flatMap({ [$0.path] + $0.worktrees }) {
            let std = Self.standardize(p)
            if seen.insert(std).inserted { out.append(std) }
        }
        return out.sorted { $0.count > $1.count }
    }

    static func standardize(_ path: String) -> String {
        var p = URL(fileURLWithPath: path).standardizedFileURL.path
        if p.count > 1, p.hasSuffix("/") { p.removeLast() }
        return p
    }

    // `/abs/path[:line[:col]]`, not preceded by a word character, `/`, `:` or `.` (so URLs and
    // `./x` are skipped). Paths stop at whitespace, quotes, brackets and backticks.
    private static let pathPattern = try! NSRegularExpression(
        pattern: #"(?<![\w/:.~@#-])(/[^\s:<>"'`()\[\]{}|,;]+)(?::(\d+))?(?::\d+)?"#)
    private static let prURLPattern = try! NSRegularExpression(
        pattern: #"https?://(?:www\.)?github\.com/([\w.-]+/[\w.-]+)/pull/(\d+)[^\s<>"'`\])]*"#,
        options: [.caseInsensitive])
    private static let slugRefPattern = try! NSRegularExpression(
        pattern: #"(?<![\w/.-])([\w.-]+/[\w.-]+)#(\d+)\b"#)
    private static let hashRefPattern = try! NSRegularExpression(
        pattern: #"(?<![\w/&#])#(\d{1,7})\b"#)

    public func detect(in text: String) -> [DetectedLink] {
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        var links: [DetectedLink] = []
        var taken = IndexSet()
        func claim(_ r: NSRange) -> Bool {
            let span = IndexSet(integersIn: r.location..<(r.location + r.length))
            guard !span.isEmpty, taken.intersection(span).isEmpty else { return false }
            taken.formUnion(span)
            return true
        }

        // Web URLs first: a PR of a room repo is a link here; any other URL is claimed so the
        // path and #N scans don't look inside it.
        for m in Self.webURLPattern.matches(in: text, range: all) {
            var r = m.range
            while r.length > 0, let last = ns.substring(with: NSRange(location: r.location + r.length - 1, length: 1)).first,
                  ".,;:!?".contains(last) { r.length -= 1 }
            let urlText = ns.substring(with: r)
            _ = claim(r)
            if let pr = Self.prURLPattern.firstMatch(in: urlText, range: NSRange(location: 0, length: (urlText as NSString).length)),
               let slug = Self.group(pr, 1, in: urlText)?.lowercased(),
               let number = Self.group(pr, 2, in: urlText).flatMap({ Int($0) }),
               let repo = repo(forSlug: slug) {
                links.append(DetectedLink(range: r, target: .pullRequest(repo: repo.path, slug: slug, number: number)))
            }
        }

        for m in Self.pathPattern.matches(in: text, range: all) {
            guard var path = Self.group(m, 1, in: text) else { continue }
            var range = m.range
            var line = Self.group(m, 2, in: text).flatMap { Int($0) }
            // "see /a/b.swift." — the sentence's full stop is not part of the path.
            if line == nil {
                while let last = path.last, ".!?".contains(last) {
                    path.removeLast(); range.length -= 1
                }
            }
            if line == 0 { line = nil }
            let std = Self.standardize(path)
            guard let root = roots.first(where: { std.hasPrefix($0 == "/" ? "/" : $0 + "/") }),
                  fileExists(std), claim(range) else { continue }
            links.append(DetectedLink(range: range, target: .file(path: std, line: line, root: root)))
        }

        for m in Self.slugRefPattern.matches(in: text, range: all) {
            guard let slug = Self.group(m, 1, in: text)?.lowercased(),
                  let number = Self.group(m, 2, in: text).flatMap({ Int($0) }),
                  let repo = repo(forSlug: slug), claim(m.range) else { continue }
            links.append(DetectedLink(range: m.range, target: .pullRequest(repo: repo.path, slug: slug, number: number)))
        }

        if let repo = soleGitHubRepo, let slug = repo.slug {
            for m in Self.hashRefPattern.matches(in: text, range: all) {
                guard let number = Self.group(m, 1, in: text).flatMap({ Int($0) }), number > 0,
                      claim(m.range) else { continue }
                links.append(DetectedLink(range: m.range, target: .pullRequest(repo: repo.path, slug: slug, number: number)))
            }
        }
        return links.sorted { $0.range.location < $1.range.location }
    }

    private func repo(forSlug slug: String) -> RoomRepo? {
        repos.first { $0.slug == slug.lowercased() }
    }

    static let webURLPattern = try! NSRegularExpression(
        pattern: #"(?:https?|file)://[^\s<>"'`\]\)]+"#, options: [.caseInsensitive])

    private static func group(_ m: NSTextCheckingResult, _ i: Int, in text: String) -> String? {
        let r = m.range(at: i)
        guard r.location != NSNotFound else { return nil }
        return (text as NSString).substring(with: r)
    }
}

// MARK: - Where code opens

/// The "Open code in" setting.
public enum CodeOpener: String, CaseIterable, Sendable, Codable {
    case canoryn, finder, xcode, terminal

    public var title: String {
        switch self {
        case .canoryn: "Canoryn"
        case .finder: "Finder"
        case .xcode: "Xcode"
        case .terminal: "Terminal"
        }
    }

    /// The stored choice, or Canoryn when it is installed and nothing was chosen. A stored
    /// Canoryn on a Mac without it falls back to Finder.
    public static func effective(stored: String?, canorynInstalled: Bool) -> CodeOpener {
        let fallback: CodeOpener = canorynInstalled ? .canoryn : .finder
        guard let stored, let choice = CodeOpener(rawValue: stored) else { return fallback }
        return choice == .canoryn && !canorynInstalled ? .finder : choice
    }
}
