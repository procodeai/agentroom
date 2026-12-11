import Foundation

// MARK: - Issues and pull requests (`gh issue list`, `gh pr list`)

public struct GHLabel: Codable, Sendable, Hashable {
    public var name: String
    /// `RRGGBB`, no `#`.
    public var color: String?
    public init(name: String, color: String? = nil) { self.name = name; self.color = color }
}

public struct GHUser: Codable, Sendable, Hashable {
    public var login: String
    public init(login: String) { self.login = login }
}

/// One check of a pull request's `statusCheckRollup`: a CheckRun (`status`, `conclusion`) or a
/// StatusContext (`state`).
public struct GHCheck: Codable, Sendable, Hashable {
    public var status: String?
    public var conclusion: String?
    public var state: String?
    public init(status: String? = nil, conclusion: String? = nil, state: String? = nil) {
        self.status = status; self.conclusion = conclusion; self.state = state
    }
}

public enum GHCheckStatus: String, Sendable, Hashable {
    case none, pending, success, failure

    public static func rollup(_ checks: [GHCheck]) -> GHCheckStatus {
        guard !checks.isEmpty else { return .none }
        var pending = false
        for c in checks {
            let conclusion = (c.conclusion ?? "").uppercased()
            let state = (c.state ?? "").uppercased()
            let status = (c.status ?? "").uppercased()
            if ["FAILURE", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE"].contains(conclusion)
                || ["FAILURE", "ERROR"].contains(state) { return .failure }
            if (!status.isEmpty && status != "COMPLETED") || ["PENDING", "EXPECTED"].contains(state) { pending = true }
        }
        return pending ? .pending : .success
    }
}

public struct GHIssue: Codable, Sendable, Hashable, Identifiable {
    public var id: Int { number }
    public var number: Int
    public var title: String
    public var labels: [GHLabel]
    public var updatedAt: Date
    public var author: GHUser?
    public var commentCount: Int

    enum CodingKeys: String, CodingKey { case number, title, labels, updatedAt, author, comments }

    public init(number: Int, title: String, labels: [GHLabel] = [], updatedAt: Date, author: GHUser? = nil,
                commentCount: Int = 0) {
        self.number = number; self.title = title; self.labels = labels; self.updatedAt = updatedAt
        self.author = author; self.commentCount = commentCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        number = try c.decode(Int.self, forKey: .number)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        labels = try c.decodeIfPresent([GHLabel].self, forKey: .labels) ?? []
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        author = try c.decodeIfPresent(GHUser.self, forKey: .author)
        // `comments` is the list of comments in `gh issue list --json comments`, a count elsewhere.
        if let list = try? c.decodeIfPresent([IgnoredObject].self, forKey: .comments) {
            commentCount = list.count
        } else {
            commentCount = (try? c.decodeIfPresent(Int.self, forKey: .comments)) ?? 0
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(number, forKey: .number)
        try c.encode(title, forKey: .title)
        try c.encode(labels, forKey: .labels)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encodeIfPresent(author, forKey: .author)
        try c.encode(commentCount, forKey: .comments)
    }

    private struct IgnoredObject: Decodable {}
}

public struct GHPullRequest: Codable, Sendable, Hashable, Identifiable {
    public var id: Int { number }
    public var number: Int
    public var title: String
    public var headRefName: String
    public var isDraft: Bool
    public var reviewDecision: String?
    public var statusCheckRollup: [GHCheck]
    public var updatedAt: Date
    public var author: GHUser?
    public var labels: [GHLabel]

    public init(number: Int, title: String, headRefName: String = "", isDraft: Bool = false,
                reviewDecision: String? = nil, statusCheckRollup: [GHCheck] = [], updatedAt: Date,
                author: GHUser? = nil, labels: [GHLabel] = []) {
        self.number = number; self.title = title; self.headRefName = headRefName; self.isDraft = isDraft
        self.reviewDecision = reviewDecision; self.statusCheckRollup = statusCheckRollup
        self.updatedAt = updatedAt; self.author = author; self.labels = labels
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        number = try c.decode(Int.self, forKey: .number)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        headRefName = try c.decodeIfPresent(String.self, forKey: .headRefName) ?? ""
        isDraft = try c.decodeIfPresent(Bool.self, forKey: .isDraft) ?? false
        let decision = try c.decodeIfPresent(String.self, forKey: .reviewDecision)
        reviewDecision = (decision?.isEmpty ?? true) ? nil : decision
        statusCheckRollup = try c.decodeIfPresent([GHCheck].self, forKey: .statusCheckRollup) ?? []
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        author = try c.decodeIfPresent(GHUser.self, forKey: .author)
        labels = try c.decodeIfPresent([GHLabel].self, forKey: .labels) ?? []
    }

    public var checks: GHCheckStatus { GHCheckStatus.rollup(statusCheckRollup) }
}

/// An issue or a pull request of one repository, as the panel lists it.
public struct GHItem: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable { case issue, pullRequest }
    public var id: String { "\(slug)#\(number)" }
    public var kind: Kind
    public var slug: String
    public var repoPath: String
    public var number: Int
    public var title: String
    public var labels: [GHLabel]
    public var updatedAt: Date
    public var author: String?
    public var branch: String?
    public var isDraft: Bool
    public var checks: GHCheckStatus
    public var reviewDecision: String?
    public var commentCount: Int

    public var webURL: URL { GitHubRemote.webURL(slug: slug, number: number, pullRequest: kind == .pullRequest) }

    public init(issue: GHIssue, slug: String, repoPath: String) {
        kind = .issue; self.slug = slug; self.repoPath = repoPath; number = issue.number; title = issue.title
        labels = issue.labels; updatedAt = issue.updatedAt; author = issue.author?.login; branch = nil
        isDraft = false; checks = .none; reviewDecision = nil; commentCount = issue.commentCount
    }

    public init(pullRequest pr: GHPullRequest, slug: String, repoPath: String) {
        kind = .pullRequest; self.slug = slug; self.repoPath = repoPath; number = pr.number; title = pr.title
        labels = pr.labels; updatedAt = pr.updatedAt; author = pr.author?.login; branch = pr.headRefName
        isDraft = pr.isDraft; checks = pr.checks; reviewDecision = pr.reviewDecision; commentCount = 0
    }
}

public enum GHParse {
    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let s = try decoder.singleValueContainer().decode(String.self)
            if let date = Timestamp.parse(s) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "date \(s)"))
        }
        return d
    }

    public static func issues(_ data: Data) throws -> [GHIssue] { try decoder().decode([GHIssue].self, from: data) }
    public static func pullRequests(_ data: Data) throws -> [GHPullRequest] {
        try decoder().decode([GHPullRequest].self, from: data)
    }
    public static func comments(_ data: Data) throws -> [GHComment] { try decoder().decode([GHComment].self, from: data) }
}

// MARK: - The panel's filters

public struct GHFilter: Sendable, Hashable {
    public enum Kind: String, CaseIterable, Sendable { case all, issues, pullRequests }
    public var kind: Kind = .all
    public var mineOnly = false
    public var labels: Set<String> = []
    public var search = ""

    public init(kind: Kind = .all, mineOnly: Bool = false, labels: Set<String> = [], search: String = "") {
        self.kind = kind; self.mineOnly = mineOnly; self.labels = labels; self.search = search
    }

    /// Newest activity first.
    public func apply(_ items: [GHItem], me: String?) -> [GHItem] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        let numberQuery = Int(query.hasPrefix("#") ? String(query.dropFirst()) : query)
        return items.filter { item in
            switch kind {
            case .all: break
            case .issues: if item.kind != .issue { return false }
            case .pullRequests: if item.kind != .pullRequest { return false }
            }
            if mineOnly {
                guard let me, let author = item.author, author.lowercased() == me.lowercased() else { return false }
            }
            if !labels.isEmpty, !item.labels.contains(where: { labels.contains($0.name) }) { return false }
            if !query.isEmpty {
                if let numberQuery, item.number == numberQuery { return true }
                let haystack = ([item.title, item.branch ?? "", item.author ?? ""] + item.labels.map(\.name))
                    .joined(separator: " ").lowercased()
                return haystack.contains(query)
            }
            return true
        }
        .sorted { $0.updatedAt > $1.updatedAt }
    }
}

// MARK: - Running gh

/// The Mac's `gh`, signed in already. The app never asks for, reads or stores a token.
public enum GitHubCLI {
    public static var ghPath: String? {
        ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "\(NSHomeDirectory())/.local/bin/gh", "/usr/bin/gh"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public struct Failure: Error, CustomStringConvertible, Sendable {
        public var description: String
    }

    public static func run(_ args: [String], in dir: String?, timeout: TimeInterval = 45) async throws -> Data {
        guard let gh = ghPath else { throw Failure(description: "gh is not installed") }
        var env = ProcessRunner.environment()
        env["GH_PROMPT_DISABLED"] = "1"
        env["NO_COLOR"] = "1"
        let out = await ProcessRunner.run(executable: gh, arguments: args, currentDirectory: dir,
                                          environment: env, timeout: timeout)
        guard out.exitCode == 0, !out.timedOut else {
            let err = String(data: out.stderr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw Failure(description: out.timedOut ? "gh timed out" : (err.isEmpty ? "gh failed (\(out.exitCode))" : err))
        }
        return out.stdout
    }

    public static let issueFields = "number,title,labels,updatedAt,author,comments"
    public static let pullRequestFields = "number,title,headRefName,isDraft,reviewDecision,statusCheckRollup,updatedAt,author,labels"

    public static func issues(repo: String) async throws -> [GHIssue] {
        try GHParse.issues(try await run(["issue", "list", "--state", "open", "--limit", "50", "--json", issueFields], in: repo))
    }

    public static func pullRequests(repo: String) async throws -> [GHPullRequest] {
        try GHParse.pullRequests(try await run(["pr", "list", "--state", "open", "--limit", "50", "--json", pullRequestFields], in: repo))
    }

    /// The signed-in login, for "Mine".
    public static func login() async -> String? {
        guard let data = try? await run(["api", "user", "--jq", ".login"], in: nil, timeout: 20) else { return nil }
        let s = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return s.isEmpty ? nil : s
    }

    public static func issueComments(slug: String, since: Date) async throws -> [GHComment] {
        let iso = ISO8601DateFormatter().string(from: since)
        let path = "repos/\(slug)/issues/comments?since=\(iso)&per_page=100"
        return try GHParse.comments(try await run(["api", path], in: nil))
    }
}

/// `owner/repo` of a folder's `origin`, nil when it isn't GitHub.
extension GitInspector {
    public static func githubSlug(of folder: String) -> String? {
        let r = git(["remote", "get-url", "origin"], in: folder)
        guard r.code == 0 else { return nil }
        return GitHubRemote.slug(fromRemote: r.out)
    }
}
