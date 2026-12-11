import Foundation
import Testing
@testable import AgentRoomCore

@Suite struct LinkPolicyTests {
    @Test func webAndMailLinksOpenOtherSchemesAreIgnored() {
        #expect(LinkPolicy.action(for: URL(string: "https://example.com/a")!) == .open)
        #expect(LinkPolicy.action(for: URL(string: "http://localhost:8765/mock.html")!) == .open)
        #expect(LinkPolicy.action(for: URL(string: "mailto:a@example.com")!) == .open)
        #expect(LinkPolicy.action(for: URL(string: "x-apple.systempreferences:com.apple.preference")!) == .block)
        #expect(LinkPolicy.action(for: URL(string: "javascript:alert(1)")!) == .block)
    }

    @Test func documentsOpenButAnythingRunnableIsOnlyRevealed() throws {
        let dir = tempHome().root
        let doc = dir.appendingPathComponent("notes.md")
        let script = dir.appendingPathComponent("run.command")
        let plain = dir.appendingPathComponent("tool")
        let app = dir.appendingPathComponent("Thing.app", isDirectory: true)
        try Data("# hi".utf8).write(to: doc)
        try Data("echo hi".utf8).write(to: script)
        try Data("#!/bin/sh".utf8).write(to: plain)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: plain.path)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        #expect(LinkPolicy.action(for: doc) == .open)
        #expect(LinkPolicy.action(for: script) == .reveal)
        #expect(LinkPolicy.action(for: plain) == .reveal)
        #expect(LinkPolicy.action(for: app) == .reveal)
        #expect(LinkPolicy.action(forPath: dir.appendingPathComponent("missing.txt").path) == .block)
    }

    @Test func codeLinksMustPointInsideTheRoom() {
        let d = CodeLinkDetector(repos: [RoomRepo(path: "/code/app", worktrees: ["/code/app", "/code/app-wt/x"], slug: "acme/app")],
                                 folders: ["/notes"], fileExists: { _ in true })
        #expect(d.allows(.file(path: "/code/app/src/main.swift", line: 3, root: "/code/app")))
        #expect(d.allows(.file(path: "/code/app-wt/x/README.md", line: nil, root: "/code/app-wt/x")))
        #expect(!d.allows(.file(path: "/etc/passwd", line: nil, root: "/")))
        #expect(!d.allows(.file(path: "/code/app/../../etc/passwd", line: nil, root: "/code/app")))
        #expect(!d.allows(.file(path: "/elsewhere/x.swift", line: nil, root: "/elsewhere")))
        #expect(d.allows(.pullRequest(repo: "/code/app", slug: "acme/app", number: 4)))
        #expect(!d.allows(.pullRequest(repo: "/tmp/evil", slug: "acme/app", number: 4)))
        #expect(!d.allows(.pullRequest(repo: "/code/app", slug: "evil/repo", number: 4)))
    }
}

@Suite struct DefaultsTests {
    @Test func firstRunMakesOneWelcomeRoomAndOnlyOnce() throws {
        let lib = AgentRoomLibrary(home: tempHome())
        let room = try #require(lib.prepareFirstRun())
        #expect(room.name == "Welcome")
        #expect(room.folders.isEmpty)
        let messages = lib.store(for: room.id).readAll()
        #expect(messages.count == 1)
        #expect(messages[0].from == "system")
        #expect(messages[0].text.contains("@all"))
        #expect(lib.prepareFirstRun() == nil)
        #expect(lib.loadRooms().count == 1)
        #expect(FileManager.default.fileExists(atPath: lib.home.agentsFile.path))
    }

    @Test func defaultsComeFromTheSystemUserAndTheCodexExampleIsOff() {
        let c = AgentsConfig.defaults(userName: "alex", fullName: "Alex Doe")
        #expect(c.owner.id == "alex")
        #expect(c.owner.name == "Alex")
        #expect(c.agents.map(\.id) == ["claude", "gemini", "codex"])
        #expect(c.activeAgents.map(\.id) == ["claude", "gemini"])
        let room = RoomConfig(id: "r", name: "R")
        #expect(room.participants(in: c).map(\.id) == ["claude", "gemini"])
        #expect(room.handles(in: c) == ["alex", "claude", "gemini", "all"])
        #expect(AgentTriggers.agentsToWake(for: msg("alex", "@all and @codex"), room: room, config: c).map(\.id) == ["gemini"])
    }

    @Test func codexExampleArgumentsStayReadOnlyAndSafe() throws {
        let codex = try #require(AgentsConfig.defaults(userName: "alex", fullName: "Alex").agent("codex"))
        let ro = try AgentInvocation.arguments(agent: codex, prompt: "P", conversationID: nil, dirs: ["/a"], mayEditFiles: false)
        #expect(ro == ["exec", "--sandbox", "read-only", "--skip-git-repo-check", "--color", "never", "P"])
        let rw = try AgentInvocation.arguments(agent: codex, prompt: "P", conversationID: nil, dirs: [], mayEditFiles: true)
        #expect(rw.contains("workspace-write"))
        #expect(!rw.contains { $0.contains("danger") })
    }

    @Test func bareCommandNamesAreFoundOnThePath() throws {
        let dir = tempHome().root
        let tool = dir.appendingPathComponent("mytool")
        try Data("#!/bin/sh\n".utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        #expect(ProcessRunner.resolve("mytool", environment: ["PATH": "/nonexistent:\(dir.path)"]) == tool.path)
        #expect(ProcessRunner.resolve("not-there", environment: ["PATH": dir.path]) == "not-there")
        #expect(ProcessRunner.resolve("/abs/tool") == "/abs/tool")
    }
}
