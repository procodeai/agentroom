import Foundation
import Testing
@testable import AgentRoomCore

func tempHome() -> AgentRoomHome {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("agentroom-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return AgentRoomHome(root: dir)
}

func msg(_ from: String, _ text: String, at seconds: TimeInterval = 0, id: String? = nil,
         handles: [String] = ["alex", "claude", "gemini", "all"]) -> RoomMessage {
    RoomMessage(id: id ?? ULID.make(), ts: Date(timeIntervalSince1970: 1_800_000_000 + seconds), from: from,
                text: text, mentions: from == "system" ? [] : Mentions.parse(text, handles: handles))
}

@Suite struct StoreTests {
    @Test func appendWritesOneParseableLineWithDocumentedKeys() throws {
        let store = RoomStore(paths: tempHome().paths(forRoom: "r"))
        let m = RoomMessage(id: "01TEST", ts: Date(timeIntervalSince1970: 1_800_000_000), from: "alex",
                            text: "line one\nline \"two\" @gemini", mentions: ["gemini"], replyTo: nil,
                            attachments: ["/tmp/a b.png"])
        try store.append(m)
        let raw = try String(contentsOf: store.paths.messages, encoding: .utf8)
        #expect(raw.hasSuffix("\n"))
        #expect(raw.filter { $0 == "\n" }.count == 1)
        #expect(raw.hasPrefix("{\"id\":\"01TEST\",\"ts\":\""))
        #expect(raw.contains("\"replyTo\":null"))
        #expect(raw.contains("\"attachments\":[\"/tmp/a b.png\"]"))
        let back = store.readAll()
        #expect(back.count == 1)
        #expect(back[0].text == m.text)
        #expect(back[0].mentions == ["gemini"])
        #expect(back[0].replyTo == nil)
        #expect(abs(back[0].ts.timeIntervalSince(m.ts)) < 0.001)
    }

    @Test func concurrentAppendsNeverInterleave() throws {
        let store = RoomStore(paths: tempHome().paths(forRoom: "r"))
        let big = String(repeating: "x", count: 20_000) // larger than one pipe buffer / page
        DispatchQueue.concurrentPerform(iterations: 200) { i in
            try? store.append(RoomMessage(from: i % 2 == 0 ? "claude" : "gemini", text: "\(i) \(big)", mentions: []))
        }
        let raw = try String(contentsOf: store.paths.messages, encoding: .utf8)
        let lines = raw.split(separator: "\n")
        #expect(lines.count == 200)
        #expect(lines.allSatisfy { RoomMessage.parse(line: $0) != nil })
        #expect(Set(store.readAll().map(\.id)).count == 200)
    }

    @Test func tailerWaitsForAHalfWrittenLastLine() throws {
        let store = RoomStore(paths: tempHome().paths(forRoom: "r"))
        try store.append([msg("alex", "one"), msg("claude", "two")])
        let third = msg("gemini", "three")
        let line = third.jsonLine()
        let cut = line.index(line.startIndex, offsetBy: 25)
        let handle = try FileHandle(forWritingTo: store.paths.messages)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(line[..<cut].utf8))

        let tailer = RoomTailer(url: store.paths.messages)
        let first = tailer.poll()
        #expect(first.messages.map(\.text) == ["one", "two"])
        #expect(first.skippedLines == 0)
        #expect(store.readAll().count == 2)

        try handle.write(contentsOf: Data((String(line[cut...]) + "\n").utf8))
        try handle.close()
        let second = tailer.poll()
        #expect(second.messages.map(\.text) == ["three"])
        #expect(!second.reset)
    }

    @Test func appendAfterACrashedPartialLineStaysParseable() throws {
        let store = RoomStore(paths: tempHome().paths(forRoom: "r"))
        try store.append(msg("alex", "before"))
        let handle = try FileHandle(forWritingTo: store.paths.messages)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"id\":\"broken\",\"ts\":\"20".utf8))
        try handle.close()
        try store.append(msg("claude", "after"))
        #expect(store.readAll().map(\.text) == ["before", "after"])
        let parsed = RoomMessage.parseLines(try Data(contentsOf: store.paths.messages))
        #expect(parsed.skipped == 1)
    }

    @Test func tailerStartsOverWhenTheFileIsReplaced() throws {
        let store = RoomStore(paths: tempHome().paths(forRoom: "r"))
        try store.append([msg("alex", "a"), msg("alex", "b")])
        let tailer = RoomTailer(url: store.paths.messages, startAtEnd: true)
        #expect(tailer.poll().messages.isEmpty)
        try store.append(msg("claude", "c"))
        #expect(tailer.poll().messages.map(\.text) == ["c"])
        let replacement = msg("gemini", "fresh").jsonLine() + "\n"
        try Data(replacement.utf8).write(to: store.paths.messages, options: .atomic)
        let batch = tailer.poll()
        #expect(batch.reset)
        #expect(batch.messages.map(\.text) == ["fresh"])
    }

    @Test func seedOnlyWritesIntoAnEmptyFile() throws {
        let store = RoomStore(paths: tempHome().paths(forRoom: "r"))
        #expect(try store.seedIfEmpty { [msg("system", "hello")] })
        #expect(try !store.seedIfEmpty { [msg("system", "again")] })
        #expect(store.readAll().map(\.text) == ["hello"])
    }

    @Test func attachmentsAreCopiedNextToTheChat() throws {
        let home = tempHome()
        let store = RoomStore(paths: home.paths(forRoom: "r"))
        let src = home.root.appendingPathComponent("shot.png")
        try Data([1, 2, 3]).write(to: src)
        let a = try store.copyAttachment(src, messageID: "01ID")
        let b = try store.copyAttachment(src, messageID: "01ID")
        #expect(a == home.paths(forRoom: "r").files.appendingPathComponent("01ID-shot.png").path)
        #expect(b.hasSuffix("01ID-shot-2.png"))
        #expect(FileManager.default.contentsEqual(atPath: a, andPath: src.path))
    }

    @Test func libraryCreatesRoomsWithAWelcomeAndFindsThemByName() throws {
        let lib = AgentRoomLibrary(home: tempHome())
        let config = lib.loadAgents()
        #expect(FileManager.default.fileExists(atPath: lib.home.agentsFile.path))
        let room = try lib.createRoom(name: "My Studio", folders: ["/tmp"], agents: config)
        let again = try lib.createRoom(name: "My Studio", folders: [], agents: config)
        #expect(room.id == "my-studio")
        #expect(again.id == "my-studio-2")
        #expect(lib.findRoom("my studio")?.id == "my-studio")
        let welcome = lib.store(for: room.id).readAll()
        #expect(welcome.count == 1)
        #expect(welcome[0].from == "system")
        #expect(welcome[0].text == "AgentRoom started. Mention @claude or @gemini to bring them in.")
        try lib.saveConversationID("conv-1", room: room.id, agent: "gemini")
        #expect(lib.conversationID(room: room.id, agent: "gemini") == "conv-1")
        #expect(lib.conversationID(room: again.id, agent: "gemini") == nil)
    }

    @Test func importedMarkdownLosesItsFileHeader() {
        let text = "# Context confirmed\nRe: something\nKind: spec\n\n**(a)** body\n\nmore"
        #expect(RoomSeed.importText(fromMarkdownFile: text) == "**Context confirmed**\n\n**(a)** body\n\nmore")
    }

    @Test func ulidsSortByTime() {
        let a = ULID.make(date: Date(timeIntervalSince1970: 1_000))
        let b = ULID.make(date: Date(timeIntervalSince1970: 2_000))
        #expect(a.count == 26)
        #expect(a < b)
    }
}
