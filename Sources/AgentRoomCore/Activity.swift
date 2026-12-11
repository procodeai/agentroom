import Foundation

// MARK: - A GitHub comment (`repos/<o>/<r>/issues/comments`)

public struct GHComment: Codable, Sendable, Hashable, Identifiable {
    public var id: Int
    public var htmlURL: String
    public var issueURL: String
    public var user: GHUser?
    public var body: String
    public var createdAt: Date
    public var updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case id, body, user
        case htmlURL = "html_url"
        case issueURL = "issue_url"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public init(id: Int, htmlURL: String, issueURL: String, user: GHUser?, body: String, createdAt: Date, updatedAt: Date? = nil) {
        self.id = id; self.htmlURL = htmlURL; self.issueURL = issueURL; self.user = user; self.body = body
        self.createdAt = createdAt; self.updatedAt = updatedAt ?? createdAt
    }

    /// The issue or pull request number, the last part of `issue_url`.
    public var number: Int? { issueURL.split(separator: "/").last.flatMap { Int($0) } }
}

// MARK: - Per-room settings (room.json "activity")

public struct ActivitySettings: Codable, Sendable, Hashable {
    /// "Show GitHub activity".
    public var enabled: Bool
    /// "Only comments starting with": empty means every comment.
    public var prefixes: [String]
    /// Logins whose comments never show.
    public var mutedAuthors: [String]

    public init(enabled: Bool = false, prefixes: [String] = [], mutedAuthors: [String] = []) {
        self.enabled = enabled; self.prefixes = prefixes; self.mutedAuthors = mutedAuthors
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        prefixes = try c.decodeIfPresent([String].self, forKey: .prefixes) ?? []
        mutedAuthors = try c.decodeIfPresent([String].self, forKey: .mutedAuthors) ?? []
    }

    /// Whether a comment passes the prefix and mute filters.
    public func shows(_ comment: GHComment) -> Bool {
        let author = comment.user?.login.lowercased() ?? ""
        if mutedAuthors.contains(where: { $0.trimmingCharacters(in: .whitespaces).lowercased() == author && !author.isEmpty }) {
            return false
        }
        let wanted = prefixes.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !wanted.isEmpty else { return true }
        let body = comment.body.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return wanted.contains { body.hasPrefix($0.lowercased()) }
    }
}

// MARK: - The feed's memory (rooms/<id>/activity.json)

/// Per repository: the high-water mark sent as `since`, and the comment ids already posted
/// (GitHub's `since` is inclusive and compares `updated_at`, so an edited comment comes back).
public struct ActivityState: Codable, Sendable, Hashable {
    public struct Repo: Codable, Sendable, Hashable {
        /// Newest `updated_at` seen; the next request's `since`.
        public var since: Date
        /// Comments created before this are history, never posted (set when the feed starts).
        public var startedAt: Date
        public var seen: [Int]

        public init(since: Date, startedAt: Date, seen: [Int] = []) {
            self.since = since; self.startedAt = startedAt; self.seen = seen
        }
    }

    public var repos: [String: Repo]
    public init(repos: [String: Repo] = [:]) { self.repos = repos }

    /// Seen ids kept per repository; old ones fall off (they are older than `since` by then).
    public static let seenCapacity = 2000

    public static func load(_ url: URL) -> ActivityState {
        guard let data = try? Data(contentsOf: url) else { return ActivityState() }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return (try? d.decode(ActivityState.self, from: data)) ?? ActivityState()
    }

    public func save(_ url: URL) throws {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try e.encode(self).write(to: url, options: .atomic)
    }
}

extension RoomPaths {
    public var activity: URL { root.appendingPathComponent("activity.json") }
}

public enum ActivityFeed {
    /// `#1129 · author · first line` (140 characters at most) and the comment's link.
    public static func messageText(_ c: GHComment) -> String {
        let first = c.body.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        let line = first.count > 140 ? String(first.prefix(139)) + "…" : first
        let number = c.number.map { "#\($0)" } ?? "#?"
        return "\(number) · \(c.user?.login ?? "someone") · \(line)\n\(c.htmlURL)"
    }

    /// The `since` to ask GitHub for: the stored mark, or now for a repository seen first.
    public static func since(for slug: String, state: ActivityState, now: Date) -> Date {
        state.repos[slug]?.since ?? now
    }

    /// New comments → system messages (oldest first) and the state to store. A repository's
    /// first check only sets the mark: nothing from before the feed started is posted.
    public static func process(_ comments: [GHComment], slug: String, settings: ActivitySettings,
                               state: ActivityState, now: Date) -> (messages: [RoomMessage], state: ActivityState) {
        var state = state
        guard var repo = state.repos[slug] else {
            let mark = comments.map(\.updatedAt).max().map { max($0, now) } ?? now
            state.repos[slug] = ActivityState.Repo(since: mark, startedAt: now, seen: comments.map(\.id).suffix(ActivityState.seenCapacity))
            return ([], state)
        }
        var seen = Set(repo.seen)
        var messages: [RoomMessage] = []
        for c in comments.sorted(by: { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }) {
            guard !seen.contains(c.id) else { continue }
            seen.insert(c.id)
            repo.seen.append(c.id)
            guard c.createdAt >= repo.startedAt, settings.shows(c) else { continue }
            messages.append(RoomMessage(ts: now, from: Sender.system, text: messageText(c), mentions: []))
        }
        if let newest = comments.map(\.updatedAt).max(), newest > repo.since { repo.since = newest }
        if repo.seen.count > ActivityState.seenCapacity { repo.seen.removeFirst(repo.seen.count - ActivityState.seenCapacity) }
        state.repos[slug] = repo
        return (messages, state)
    }
}
