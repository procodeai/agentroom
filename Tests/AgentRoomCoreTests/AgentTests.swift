import Foundation
import Testing
@testable import AgentRoomCore

private let config = AgentsConfig.defaults(userName: "alex", fullName: "Alex Doe")
private var gemini: AgentDefinition { config.agent("gemini")! }
private var claude: AgentDefinition { config.agent("claude")! }
private let utc = TimeZone(identifier: "UTC")!

private func context(folders: [FolderContext] = [], mayEdit: Bool = false) -> PromptContext {
    PromptContext(agent: gemini, roomName: "Studio", owner: config.owner, otherAgents: [claude],
                  folders: folders, mayEditFiles: mayEdit, timeZone: utc)
}

@Suite struct PromptTests {
    @Test func headerIsGenericAndNamesTheRoomPeopleAndFolders() {
        let folders = [FolderContext(path: "/src/app", branch: "main",
                                     worktrees: [WorktreeInfo(path: "/src/app", branch: "main"),
                                                 WorktreeInfo(path: "/src/app-wt/x", branch: "feature/x")])]
        let h = AgentPrompt.header(context(folders: folders))
        #expect(h.hasPrefix("You are Gemini, PM/UX lead, in the AgentRoom group chat 'Studio' with Alex (owner) and Claude (CTO and engineering lead)."))
        #expect(h.contains("- /src/app (git, branch main)"))
        #expect(h.contains("  - worktree /src/app-wt/x (feature/x)"))
        #expect(h.contains("must not change anything"))
        #expect(h.contains("Reply as one chat message, plain Markdown, at most ~250 words unless asked for more."))
        #expect(h.contains("Mention @alex or @claude when you need them."))
    }

    @Test func promptHasTheLast30MessagesThenTheMarkedTrigger() {
        var history = (0..<40).map { msg($0 % 2 == 0 ? "alex" : "claude", "message \($0)", at: Double($0) * 60) }
        var trigger = msg("alex", "@gemini what next?", at: 40 * 60, id: "TRIGGER")
        trigger.attachments = ["/files/TRIGGER-shot.png"]
        history.append(trigger)
        let p = AgentPrompt.build(context(), history: history, trigger: trigger, names: config.displayName)
        #expect(!p.contains("message 9\n"))
        #expect(p.contains("] Alex: message 10\n"))
        #expect(p.contains("] Claude: message 39\n"))
        let marker = p.range(of: "The message to answer (id TRIGGER):")
        #expect(marker != nil)
        let tail = p[marker!.upperBound...]
        #expect(tail.contains("[08:40] Alex: @gemini what next?"))
        #expect(tail.contains("attachments: /files/TRIGGER-shot.png"))
        #expect(p.components(separatedBy: "@gemini what next?").count == 2) // the trigger appears once
    }
}

@Suite struct InvocationTests {
    @Test func geminiArgumentsMatchTheAgyCall() throws {
        let args = try AgentInvocation.arguments(agent: gemini, prompt: "PROMPT", conversationID: "conv-1",
                                                 dirs: ["/a", "/b"], mayEditFiles: false)
        let allow = AgentInvocation.allowJSON(AgentsConfig.readOnlyAllowList)
        #expect(args == ["-p", "PROMPT", "--conversation", "conv-1", "--mode", "plan", "--settings", allow,
                         "--add-dir", "/a", "--add-dir", "/b", "--output-format", "json", "--print-timeout", "900s"])
        let json = try JSONSerialization.jsonObject(with: Data(allow.utf8)) as? [String: [String: [String]]]
        #expect(json?["permissions"]?["allow"]?.contains("command(gh pr diff)") == true)
        #expect(!args.contains("--dangerously-skip-permissions"))
    }

    @Test func noConversationMeansNoConversationFlag() throws {
        let args = try AgentInvocation.arguments(agent: gemini, prompt: "P", conversationID: nil, dirs: [], mayEditFiles: false)
        #expect(!args.contains("--conversation"))
        #expect(args.first == "-p")
    }

    @Test func editModeSwapsThePermissionFlagsButKeepsTheAllowList() throws {
        let args = try AgentInvocation.arguments(agent: gemini, prompt: "P", conversationID: nil, dirs: [], mayEditFiles: true)
        #expect(args.contains("accept-edits"))
        #expect(!args.contains("plan"))
        #expect(args.contains(AgentInvocation.allowJSON(AgentsConfig.readOnlyAllowList)))
        let c = try AgentInvocation.arguments(agent: claude, prompt: "P", conversationID: "s1", dirs: ["/a"], mayEditFiles: false)
        #expect(c == ["-p", "P", "--resume", "s1", "--permission-mode", "plan", "--add-dir", "/a", "--output-format", "json"])
    }

    @Test func neverPassesDangerouslySkipPermissionsInAnyMode() throws {
        for agent in config.agents {
            for edit in [false, true] {
                for conv in [nil, "c"] as [String?] {
                    let args = try AgentInvocation.arguments(agent: agent, prompt: "hi", conversationID: conv,
                                                             dirs: ["/x"], mayEditFiles: edit)
                    #expect(!args.contains { $0.lowercased().contains("dangerously") })
                }
            }
        }
    }

    @Test func refusesAnAgentsJsonThatAddsTheFlag() {
        var bad = gemini
        bad.args = (bad.args ?? []) + ["--dangerously-skip-permissions"]
        #expect(throws: AgentInvocationError.self) {
            _ = try AgentInvocation.arguments(agent: bad, prompt: "p", conversationID: nil, dirs: [], mayEditFiles: false)
        }
        var sneaky = gemini
        sneaky.editArgs = ["--mode", "auto", "--dangerously-skip-permissions"]
        #expect(throws: AgentInvocationError.self) {
            _ = try AgentInvocation.arguments(agent: sneaky, prompt: "p", conversationID: nil, dirs: [], mayEditFiles: true)
        }
    }

    @Test func aPromptMayTalkAboutTheFlag() throws {
        let args = try AgentInvocation.arguments(agent: gemini, prompt: "why not --dangerously-skip-permissions?",
                                                 conversationID: nil, dirs: [], mayEditFiles: false)
        #expect(args[1] == "why not --dangerously-skip-permissions?")
    }
}

@Suite struct OutputTests {
    @Test func parsesAgyJSON() {
        let out = #"{"conversation_id":"c1","status":"SUCCESS","response":"Hi @claude","denied_actions":[]}"#
        let r = AgentResult.parse(stdout: Data(out.utf8), spec: gemini.output)
        #expect(r == AgentResult(response: "Hi @claude", conversationID: "c1", denied: [], status: "SUCCESS"))
    }

    @Test func emptyResponseWithDeniedActionsBecomesASystemLine() {
        let out = #"{"conversation_id":"c1","status":"SUCCESS","response":"","denied_actions":[{"action":"command","display_name":"Bash"}]}"#
        let r = AgentResult.parse(stdout: Data(out.utf8), spec: gemini.output)
        let trigger = msg("alex", "@gemini go", id: "T")
        let posts = AgentOutcome.messages(agent: gemini, trigger: trigger, result: r, failure: nil, handles: handles)
        #expect(posts.count == 1)
        #expect(posts[0].from == "system")
        #expect(posts[0].text.contains("Gemini gave no reply"))
        #expect(posts[0].text.contains("command (Bash)"))
        #expect(posts[0].replyTo == "T")
    }

    @Test func aReplyIsPostedAsTheAgentWithReplyTo() {
        let r = AgentResult(response: "Done. @alex please check", conversationID: "c")
        let posts = AgentOutcome.messages(agent: gemini, trigger: msg("alex", "q", id: "T"), result: r,
                                          failure: nil, handles: handles)
        #expect(posts.count == 1)
        #expect(posts[0].from == "gemini")
        #expect(posts[0].replyTo == "T")
        #expect(posts[0].mentions == ["alex"])
    }

    @Test func claudeJSONUsesResultAndSessionID() {
        let out = "warning: something\n" + #"{"type":"result","subtype":"success","result":"ok","session_id":"s9","permission_denials":[]}"#
        let r = AgentResult.parse(stdout: Data(out.utf8), spec: claude.output)
        #expect(r?.response == "ok")
        #expect(r?.conversationID == "s9")
    }
}

/// Records the call instead of running agy.
private final class FakeExecutor: CommandExecutor, @unchecked Sendable {
    var calls: [(String, [String], String?)] = []
    let stdout: String
    init(stdout: String) { self.stdout = stdout }
    func run(executable: String, arguments: [String], currentDirectory: String?, timeout: TimeInterval) async -> ProcessOutput {
        calls.append((executable, arguments, currentDirectory))
        return ProcessOutput(exitCode: 0, stdout: Data(stdout.utf8), stderr: Data(), timedOut: false)
    }
}

@Suite struct AgentJobTests {
    @Test func runsTheCommandAndSavesTheNewConversationPerRoom() async throws {
        let lib = AgentRoomLibrary(home: tempHome())
        // A stand-in executable so the "is the command there" check passes.
        let fakeAgy = lib.home.root.appendingPathComponent("agy")
        try Data("#!/bin/sh\n".utf8).write(to: fakeAgy)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeAgy.path)
        var cfg = config
        cfg.agents = cfg.agents.map { a in var a = a; if a.id == "gemini" { a.command = fakeAgy.path }; return a }
        let folder = lib.home.root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let room = try lib.createRoom(name: "Studio", folders: [folder.path], agents: cfg)
        let trigger = msg("alex", "@gemini hello", id: "T1")
        let exec = FakeExecutor(stdout: #"{"conversation_id":"new-conv","status":"SUCCESS","response":"Hello!"}"#)
        let job = AgentJob(agent: cfg.agent("gemini")!, room: room, config: cfg, history: [trigger], trigger: trigger)

        let posts = await job.run(library: lib, executor: exec, gitInfos: [])
        #expect(posts.map(\.text) == ["Hello!"])
        #expect(exec.calls.count == 1)
        let args = exec.calls[0].1
        #expect(!args.contains("--conversation"))
        #expect(args.contains("--add-dir"))
        #expect(args.contains(folder.standardizedFileURL.path))
        #expect(!args.contains("--dangerously-skip-permissions"))
        #expect(lib.conversationID(room: room.id, agent: "gemini") == "new-conv")

        let second = await job.run(library: lib, executor: exec, gitInfos: [])
        #expect(second.count == 1)
        let args2 = exec.calls[1].1
        let i = try #require(args2.firstIndex(of: "--conversation"))
        #expect(args2[i + 1] == "new-conv")
    }

    @Test func aMissingCommandPostsASystemLine() async throws {
        let lib = AgentRoomLibrary(home: tempHome())
        var cfg = config
        cfg.agents = cfg.agents.map { a in var a = a; a.command = "/nonexistent/agy"; return a }
        let room = try lib.createRoom(name: "R", folders: [], agents: cfg)
        let t = msg("alex", "@gemini hi")
        let posts = await AgentJob(agent: cfg.agent("gemini")!, room: room, config: cfg, history: [t], trigger: t)
            .run(library: lib, executor: FakeExecutor(stdout: ""), gitInfos: [])
        #expect(posts.count == 1)
        #expect(posts[0].from == "system")
        #expect(posts[0].text.contains("no command at /nonexistent/agy"))
    }
}

@Suite struct GitTests {
    @Test func parsesWorktreePorcelain() {
        let text = """
        worktree /src/app
        HEAD 1111111111
        branch refs/heads/main

        worktree /src/app-wt/a
        HEAD 2222222222
        branch refs/heads/claude/feature

        worktree /src/app-wt/b
        HEAD 3333333333
        detached
        prunable gitdir file points to non-existent location

        """
        let wts = GitInspector.parseWorktrees(text)
        #expect(wts.map(\.path) == ["/src/app", "/src/app-wt/a", "/src/app-wt/b"])
        #expect(wts.map(\.branchLabel) == ["main", "claude/feature", "detached at 3333333"])
        #expect(wts[2].prunable)
    }

    @Test func inspectsARealRepoWithAWorktreeDirtyFilesAndAheadCount() throws {
        let home = tempHome()
        let base = home.root.resolvingSymlinksInPath()
        let origin = base.appendingPathComponent("origin").path
        let clone = base.appendingPathComponent("clone").path
        let wt = base.appendingPathComponent("clone-wt").path
        func git(_ args: [String], _ dir: String) {
            let r = ProcessRunner.capture(GitInspector.gitPath,
                                          ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args,
                                          in: dir)
            #expect(r.code == 0, "git \(args) failed")
        }
        try FileManager.default.createDirectory(atPath: origin, withIntermediateDirectories: true)
        git(["init", "-q", "-b", "main"], origin)
        git(["commit", "-q", "--allow-empty", "-m", "one"], origin)
        git(["clone", "-q", origin, clone], base.path)
        git(["commit", "-q", "--allow-empty", "-m", "two"], clone)
        git(["worktree", "add", "-q", "-b", "side", wt], clone)
        try Data("x".utf8).write(to: URL(fileURLWithPath: clone).appendingPathComponent("new.txt"))

        let info = GitInspector.inspect(folder: clone)
        #expect(info.isRepo)
        #expect(info.worktrees.count == 2)
        let main = try #require(info.worktrees.first { $0.branch == "main" })
        #expect(main.dirty == 1)
        #expect(main.ahead == 1)
        #expect(main.behind == 0)
        let side = try #require(info.worktrees.first { $0.branch == "side" })
        #expect(side.dirty == 0)
        #expect(side.ahead == nil) // no upstream
        let dirs = GitInspector.agentDirectories(folders: [clone], infos: [info])
        #expect(dirs.count == 2)

        let notRepo = GitInspector.inspect(folder: base.path)
        #expect(!notRepo.isRepo)
    }
}
