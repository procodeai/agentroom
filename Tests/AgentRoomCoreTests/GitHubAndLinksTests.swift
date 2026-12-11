import Foundation
import Testing
@testable import AgentRoomCore

private func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

private func date(_ s: String) -> Date { Timestamp.parse(s)! }

// MARK: - Links in messages

@Suite struct CodeLinkDetectorTests {
    let app = RoomRepo(path: "/code/app", worktrees: ["/code/app", "/code/app-wt/feature"], slug: "acme/app")
    let api = RoomRepo(path: "/code/api", worktrees: ["/code/api"], slug: "Acme/API")
    let files: Set<String> = ["/code/app/src/main.swift", "/code/app-wt/feature/src/main.swift",
                              "/code/api/Program.cs", "/notes/plan.md", "/elsewhere/x.swift"]

    func detector(_ repos: [RoomRepo], folders: [String] = []) -> CodeLinkDetector {
        let files = self.files
        return CodeLinkDetector(repos: repos, folders: folders, fileExists: { files.contains($0) })
    }

    func targets(_ text: String, _ d: CodeLinkDetector) -> [CodeTarget] { d.detect(in: text).map(\.target) }

    func linked(_ text: String, _ d: CodeLinkDetector) -> [String] {
        d.detect(in: text).map { (text as NSString).substring(with: $0.range) }
    }

    @Test func pathInsideARoomFolderLinksToThatFolder() {
        let d = detector([app])
        #expect(targets("see /code/app/src/main.swift please", d)
            == [.file(path: "/code/app/src/main.swift", line: nil, root: "/code/app")])
    }

    @Test func pathInAWorktreeLinksToTheWorktree() {
        let d = detector([app])
        #expect(targets("/code/app-wt/feature/src/main.swift:88", d)
            == [.file(path: "/code/app-wt/feature/src/main.swift", line: 88, root: "/code/app-wt/feature")])
    }

    @Test func lineAndColumnAndTrailingPunctuation() {
        let d = detector([app])
        #expect(targets("at `/code/app/src/main.swift:12:5`.", d)
            == [.file(path: "/code/app/src/main.swift", line: 12, root: "/code/app")])
        #expect(linked("fixed /code/app/src/main.swift.", d) == ["/code/app/src/main.swift"])
        #expect(linked("(/code/app/src/main.swift:7)", d) == ["/code/app/src/main.swift:7"])
    }

    @Test func pathsOutsideTheRoomOrMissingStayPlain() {
        let d = detector([app])
        #expect(targets("/elsewhere/x.swift and /code/app/src/gone.swift and /code/application/x", d).isEmpty)
        // A sibling whose name starts with the folder's is not inside it.
        #expect(targets("/code/app-other/src/main.swift", detector([RoomRepo(path: "/code/app", worktrees: ["/code/app"])])).isEmpty)
    }

    @Test func nonRepositoryFoldersHoldFilesToo() {
        let d = detector([app], folders: ["/notes"])
        #expect(targets("/notes/plan.md:3", d) == [.file(path: "/notes/plan.md", line: 3, root: "/notes")])
    }

    @Test func pathsInsideURLsAreNotFiles() {
        let d = detector([app])
        #expect(targets("https://example.com/code/app/src/main.swift", d).isEmpty)
    }

    @Test func pullRequestURLOfARoomRepo() {
        let d = detector([app, api])
        #expect(targets("look at https://github.com/acme/app/pull/611/files.", d)
            == [.pullRequest(repo: "/code/app", slug: "acme/app", number: 611)])
        #expect(linked("look at https://github.com/acme/app/pull/611/files.", d) == ["https://github.com/acme/app/pull/611/files"])
        #expect(targets("https://github.com/ACME/api/pull/7", d)
            == [.pullRequest(repo: "/code/api", slug: "acme/api", number: 7)])
    }

    @Test func otherWebLinksStayAsTheyAre() {
        let d = detector([app])
        #expect(targets("https://github.com/other/repo/pull/3 https://github.com/acme/app/issues/4 http://localhost:3000", d).isEmpty)
    }

    @Test func hashNumberWithExactlyOneGitHubRepo() {
        let one = detector([app, RoomRepo(path: "/code/local", worktrees: ["/code/local"], slug: nil)])
        #expect(targets("fixed in #1129, see #7.", one)
            == [.pullRequest(repo: "/code/app", slug: "acme/app", number: 1129),
                .pullRequest(repo: "/code/app", slug: "acme/app", number: 7)])
        // Not a reference: a fragment, an HTML entity, inside a word.
        #expect(targets("page#12 &#39; abc#4", one).isEmpty)
    }

    @Test func hashNumberWithTwoGitHubReposIsAmbiguous() {
        let two = detector([app, api])
        #expect(targets("fixed in #1129", two).isEmpty)
        // owner/repo#N still says which one.
        #expect(targets("acme/api#12", two) == [.pullRequest(repo: "/code/api", slug: "acme/api", number: 12)])
    }

    @Test func twoFoldersOnOneRepositoryCountOnce() {
        let again = RoomRepo(path: "/code/app-copy", worktrees: ["/code/app-copy"], slug: "acme/app")
        #expect(detector([app, again]).soleGitHubRepo?.path == "/code/app")
    }

    @Test func originURLsToSlugs() {
        #expect(GitHubRemote.slug(fromRemote: "git@github.com:procodeai/canoryn.git") == "procodeai/canoryn")
        #expect(GitHubRemote.slug(fromRemote: "https://github.com/acme/mobile-app.git\n") == "acme/mobile-app")
        #expect(GitHubRemote.slug(fromRemote: "ssh://git@github.com/a/b") == "a/b")
        #expect(GitHubRemote.slug(fromRemote: "https://gitlab.com/a/b.git") == nil)
    }

    @Test func canorynLinksEncodeEveryPath() {
        let url = CanorynLink.project(folder: "/Volumes/Work/Code Projects/A&B", file: "/Volumes/Work/Code Projects/A&B/x#y+z.swift", line: 9)
        #expect(url.absoluteString
            == "canoryn://project?path=/Volumes/Work/Code%20Projects/A%26B&file=/Volumes/Work/Code%20Projects/A%26B/x%23y%2Bz.swift&line=9")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.first { $0.name == "file" }?.value == "/Volumes/Work/Code Projects/A&B/x#y+z.swift")
        #expect(CanorynLink.review(path: "/code/app", pr: 611).absoluteString == "canoryn://review?path=/code/app&pr=611")
        #expect(CanorynLink.review(path: "/code/app").absoluteString == "canoryn://review?path=/code/app")
    }

    @Test func openCodeInDefaultsToCanorynWhenInstalled() {
        #expect(CodeOpener.effective(stored: nil, canorynInstalled: true) == .canoryn)
        #expect(CodeOpener.effective(stored: nil, canorynInstalled: false) == .finder)
        #expect(CodeOpener.effective(stored: "canoryn", canorynInstalled: false) == .finder)
        #expect(CodeOpener.effective(stored: "xcode", canorynInstalled: true) == .xcode)
    }
}

// MARK: - gh JSON

@Suite struct GitHubParsingTests {
    @Test func issueList() throws {
        let issues = try GHParse.issues(try fixture("gh-issue-list"))
        #expect(issues.map(\.number) == [1132, 1129])
        #expect(issues[0].labels.map(\.name) == ["design", "area:settings"])
        #expect(issues[0].labels[0].color == "B60205")
        #expect(issues[0].author?.login == "owner-one")
        #expect(issues[0].commentCount == 2)
        #expect(issues[0].updatedAt == date("2026-12-11T10:04:48Z"))
    }

    @Test func pullRequestListAndCheckStatus() throws {
        let prs = try GHParse.pullRequests(try fixture("gh-pr-list"))
        #expect(prs.map(\.number) == [1127, 1090, 1104, 1001])
        #expect(prs[0].headRefName == "claude/search-matching")
        #expect(prs[0].reviewDecision == nil)            // "" means none
        #expect(prs[1].isDraft)
        #expect(prs.map(\.checks) == [.success, .pending, .failure, .none])
    }

    @Test func issueComments() throws {
        let comments = try GHParse.comments(try fixture("gh-issue-comments"))
        #expect(comments.map(\.id) == [7605040550, 7605040551, 7605040552])
        #expect(comments.map(\.number) == [1101, 1129, 1129])
        #expect(comments[1].user?.login == "review-bot[bot]")
        #expect(comments[1].updatedAt == date("2026-12-11T10:25:00Z"))
    }

    @Test func filters() throws {
        let issues = try GHParse.issues(try fixture("gh-issue-list"))
        let prs = try GHParse.pullRequests(try fixture("gh-pr-list"))
        let items = issues.map { GHItem(issue: $0, slug: "acme/app", repoPath: "/code/app") }
            + prs.map { GHItem(pullRequest: $0, slug: "acme/app", repoPath: "/code/app") }
        #expect(GHFilter().apply(items, me: nil).map(\.number) == [1132, 1127, 1104, 1129, 1090, 1001])
        #expect(GHFilter(kind: .issues).apply(items, me: nil).map(\.number) == [1132, 1129])
        #expect(GHFilter(kind: .pullRequests, mineOnly: true).apply(items, me: "Owner-One").map(\.number) == [1127, 1104, 1001])
        #expect(GHFilter(labels: ["dependencies", "design"]).apply(items, me: nil).map(\.number) == [1132, 1090])
        #expect(GHFilter(search: "search").apply(items, me: nil).map(\.number) == [1127, 1129])
        #expect(GHFilter(search: "#1104").apply(items, me: nil).map(\.number) == [1104])
        #expect(GHFilter(mineOnly: true).apply(items, me: nil).isEmpty)
    }
}

// MARK: - Activity feed

@Suite struct ActivityFeedTests {
    let slug = "acme/app"
    let start = date("2026-12-11T10:00:00Z")

    func comments() throws -> [GHComment] { try GHParse.comments(try fixture("gh-issue-comments")) }

    @Test func firstCheckOnlySetsTheMark() throws {
        let result = ActivityFeed.process(try comments(), slug: slug, settings: ActivitySettings(enabled: true),
                                          state: ActivityState(), now: start)
        #expect(result.messages.isEmpty)
        #expect(result.state.repos[slug]?.startedAt == start)
        #expect(result.state.repos[slug]?.since == date("2026-12-11T10:30:00Z"))
    }

    @Test func newCommentsBecomeSystemLinesOnceEach() throws {
        let state = ActivityState(repos: [slug: .init(since: start, startedAt: start)])
        let first = ActivityFeed.process(try comments(), slug: slug, settings: ActivitySettings(enabled: true),
                                         state: state, now: date("2026-12-11T10:31:00Z"))
        #expect(first.messages.count == 3)
        #expect(first.messages.allSatisfy { $0.from == Sender.system && $0.mentions.isEmpty })
        #expect(first.messages[0].text == """
            #1101 · owner-one · Main merged in with a plain merge commit, no conflicts. Head **6287fdf16**.
            https://github.com/acme/app/pull/1101#issuecomment-7605040550
            """)
        #expect(first.messages[1].text.hasPrefix("#1129 · review-bot[bot] · Review: one High finding"))
        // The high-water mark moves to the newest updated_at.
        #expect(first.state.repos[slug]?.since == date("2026-12-11T10:30:00Z"))

        // GitHub's `since` is inclusive: the same comments come back, and an edit returns one.
        var again = try comments()
        again[1].updatedAt = date("2026-12-11T11:00:00Z")
        let second = ActivityFeed.process(again, slug: slug, settings: ActivitySettings(enabled: true),
                                          state: first.state, now: date("2026-12-11T11:01:00Z"))
        #expect(second.messages.isEmpty)
        #expect(second.state.repos[slug]?.since == date("2026-12-11T11:00:00Z"))
    }

    @Test func commentsFromBeforeTheFeedStartedAreHistory() throws {
        let state = ActivityState(repos: [slug: .init(since: start, startedAt: date("2026-12-11T10:25:00Z"))])
        let result = ActivityFeed.process(try comments(), slug: slug, settings: ActivitySettings(enabled: true),
                                          state: state, now: start)
        #expect(result.messages.map { $0.text.prefix(5) } == ["#1129"])
        #expect(result.state.repos[slug]?.seen.count == 3)
    }

    @Test func firstLineIsCappedAt140Characters() {
        let long = String(repeating: "x", count: 300)
        let c = GHComment(id: 1, htmlURL: "https://github.com/acme/app/issues/5#c", issueURL: "https://api.github.com/repos/acme/app/issues/5",
                          user: GHUser(login: "a"), body: "\(long)\nsecond line", createdAt: start)
        let line = ActivityFeed.messageText(c).split(separator: "\n")[0]
        #expect(line == "#5 · a · " + String(repeating: "x", count: 139) + "…")
    }

    @Test func prefixAndMuteFilters() throws {
        let all = try comments()
        let prefixes = ActivitySettings(enabled: true, prefixes: ["done:", " review"])
        #expect(all.filter(prefixes.shows).map(\.id) == [7605040551, 7605040552])
        let muted = ActivitySettings(enabled: true, mutedAuthors: ["Review-Bot[bot]"])
        #expect(all.filter(muted.shows).map(\.id) == [7605040550, 7605040552])
        #expect(all.filter(ActivitySettings(enabled: true, prefixes: ["  ", ""]).shows).count == 3)

        let state = ActivityState(repos: [slug: .init(since: start, startedAt: start)])
        let result = ActivityFeed.process(all, slug: slug, settings: ActivitySettings(enabled: true, prefixes: ["DONE"], mutedAuthors: ["Someone-Else"]),
                                          state: state, now: start)
        #expect(result.messages.isEmpty)
        // Filtered comments are still seen: turning a filter off later does not replay them.
        #expect(result.state.repos[slug]?.seen.count == 3)
    }

    @Test func stateRoundTripsThroughActivityJSON() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("activity-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = RoomPaths(root: dir)
        #expect(ActivityState.load(paths.activity) == ActivityState())
        let state = ActivityState(repos: [slug: .init(since: date("2026-12-11T10:30:00Z"), startedAt: start, seen: [1, 2, 3])])
        try state.save(paths.activity)
        #expect(paths.activity.lastPathComponent == "activity.json")
        #expect(ActivityState.load(paths.activity) == state)
    }

    @Test func activityNeverWakesAgentsOrCountsForTheLoopGuard() throws {
        let config = AgentsConfig.defaults(userName: "alex", fullName: "Alex Doe")
        var room = RoomConfig(id: "r", name: "R")
        room.agents["claude"] = RoomAgentSettings(enabled: true, mode: .cli)
        let state = ActivityState(repos: [slug: .init(since: start, startedAt: start)])
        let activity = ActivityFeed.process(try comments(), slug: slug, settings: ActivitySettings(enabled: true),
                                            state: state, now: start).messages
        // The bot's comment says "@claude please look": still no agent wakes.
        #expect(activity[1].text.contains("@claude"))
        for m in activity { #expect(AgentTriggers.agentsToWake(for: m, room: room, config: config).isEmpty) }

        let agent = { (text: String) in RoomMessage(from: "gemini", text: text, mentions: []) }
        let history = [agent("a"), agent("b")] + activity + [RoomMessage(from: "claude", text: "c", mentions: [])]
        #expect(LoopGuard.agentStreak(history, ownerID: "alex") == 3)
        let short = [agent("a"), agent("b")] + activity
        #expect(LoopGuard.decide(history: short, ownerID: "alex", ownerName: "Alex") == .run)
    }

    @Test func roomSettingsDecodeWithoutActivityAndRoundTrip() throws {
        let old = #"{"id":"r","name":"R","folders":[],"agentsMayEditFiles":false}"#
        let room = try JSONDecoder().decode(RoomConfig.self, from: Data(old.utf8))
        #expect(room.activity == ActivitySettings())
        var on = room
        on.activity = ActivitySettings(enabled: true, prefixes: ["DONE"], mutedAuthors: ["bot"])
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        #expect(try dec.decode(RoomConfig.self, from: enc.encode(on)).activity == on.activity)
    }
}
