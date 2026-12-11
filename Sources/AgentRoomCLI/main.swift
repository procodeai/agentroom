import AgentRoomCore
import Foundation

// agentroom: the command-line side of AgentRoom. Agents (and scripts) read and write rooms with it.

let usage = """
usage:
  agentroom rooms                                   list rooms
  agentroom rooms create <name> [--folder <path>]...
  agentroom post --room <id|name> --from <who> [--reply-to <id>] [--attach <path>]... "<text>"
                 (text "-" or no text with piped input reads stdin; --file <message.md> imports a
                 Markdown message file: "# subject" becomes bold, Re:/Kind: header lines are dropped)
  agentroom tail --room <id|name> [-n 20] [--ids]
  agentroom watch [--room <id|name>]... [--exclude <who>]...
                 one line per new message: <room> | <id> | <from> | <text>

data: \(AgentRoomHome.resolve().root.path) (set AGENTROOM_HOME to use another)
"""

func fail(_ message: String, code: Int32 = 64) -> Never {
    FileHandle.standardError.write(Data(("agentroom: " + message + "\n").utf8))
    exit(code)
}

/// Splits `--name value` options from positional arguments. Repeated options keep every value.
struct Options {
    var values: [String: [String]] = [:]
    var flags: Set<String> = []
    var positional: [String] = []

    init(_ args: [String], valued: Set<String>, flags known: Set<String>) {
        var i = 0
        var onlyPositional = false
        while i < args.count {
            let a = args[i]
            if onlyPositional { positional.append(a); i += 1; continue }
            if a == "--" { onlyPositional = true; i += 1; continue }
            if valued.contains(a) {
                guard i + 1 < args.count else { fail("\(a) needs a value") }
                values[a, default: []].append(args[i + 1])
                i += 2
            } else if known.contains(a) {
                flags.insert(a); i += 1
            } else if a.hasPrefix("--"), a.count > 2 {
                fail("unknown option \(a)\n\n\(usage)")
            } else {
                positional.append(a); i += 1
            }
        }
    }

    func one(_ key: String) -> String? { values[key]?.last }
    func all(_ key: String) -> [String] { values[key] ?? [] }
}

func resolveRoom(_ library: AgentRoomLibrary, _ key: String?) -> RoomConfig {
    let rooms = library.loadRooms()
    if let key {
        guard let room = library.findRoom(key) else {
            fail("no room \"\(key)\". Rooms: " + (rooms.isEmpty ? "none" : rooms.map(\.id).joined(separator: ", ")), code: 66)
        }
        return room
    }
    if rooms.count == 1 { return rooms[0] }
    fail(rooms.isEmpty ? "no rooms yet: agentroom rooms create <name>" : "which room? --room " + rooms.map(\.id).joined(separator: "|"))
}

func readStdin() -> String {
    let data = FileHandle.standardInput.readDataToEndOfFile()
    return String(data: data, encoding: .utf8) ?? ""
}

// MARK: Commands

func rooms(_ library: AgentRoomLibrary, _ args: [String]) {
    if args.first == "create" {
        let o = Options(Array(args.dropFirst()), valued: ["--folder"], flags: [])
        let name = o.positional.joined(separator: " ")
        guard !name.isEmpty else { fail("usage: agentroom rooms create <name> [--folder <path>]...") }
        let folders = o.all("--folder").map { URL(fileURLWithPath: PathText.expand($0)).standardizedFileURL.path }
        for f in folders where !FileManager.default.fileExists(atPath: f) { fail("no folder \(f)", code: 66) }
        do {
            let room = try library.createRoom(name: name, folders: folders, agents: library.loadAgents())
            print(room.id)
        } catch {
            fail("\(error)", code: 73)
        }
        return
    }
    guard args.isEmpty else { fail(usage) }
    let config = library.loadAgents()
    for room in library.loadRooms() {
        let count = library.store(for: room.id).readAll().count
        let people = room.participants(in: config).map(\.id).joined(separator: ",")
        print("\(room.id)\t\(room.name)\t\(count) messages\tagents: \(people.isEmpty ? "none" : people)")
        for f in room.folders { print("\t\(f)") }
    }
}

func post(_ library: AgentRoomLibrary, _ args: [String]) {
    let o = Options(args, valued: ["--room", "--from", "--reply-to", "--attach", "--file"], flags: [])
    let room = resolveRoom(library, o.one("--room"))
    let config = library.loadAgents()
    guard let from = o.one("--from")?.lowercased() else { fail("--from is required (\(config.senders.joined(separator: "|")))") }
    guard config.senders.contains(from) else {
        fail("--from must be one of \(config.senders.joined(separator: ", "))")
    }
    var text = o.positional.joined(separator: " ")
    if let file = o.one("--file") {
        guard let raw = try? String(contentsOfFile: PathText.expand(file), encoding: .utf8) else { fail("can't read \(file)", code: 66) }
        text = RoomSeed.importText(fromMarkdownFile: raw)
    } else if text == "-" || (text.isEmpty && isatty(STDIN_FILENO) == 0) {
        text = readStdin()
    }
    text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let attachPaths = o.all("--attach").map { URL(fileURLWithPath: PathText.expand($0)).standardizedFileURL }
    guard !text.isEmpty || !attachPaths.isEmpty else { fail("nothing to post") }
    for p in attachPaths where !FileManager.default.fileExists(atPath: p.path) { fail("no file \(p.path)", code: 66) }

    let store = library.store(for: room.id)
    let id = ULID.make()
    var attachments: [String] = []
    do {
        for p in attachPaths { attachments.append(try store.copyAttachment(p, messageID: id)) }
        let mentions = from == Sender.system ? [] : Mentions.parse(text, handles: room.handles(in: config))
        let message = RoomMessage(id: id, from: from, text: text, mentions: mentions,
                                  replyTo: o.one("--reply-to"), attachments: attachments)
        try store.append(message)
    } catch {
        fail("\(error)", code: 73)
    }
    print(id)
}

func tail(_ library: AgentRoomLibrary, _ args: [String]) {
    let o = Options(args, valued: ["--room", "-n"], flags: ["--ids"])
    let room = resolveRoom(library, o.one("--room"))
    let n = Int(o.one("-n") ?? "20") ?? 20
    for m in library.store(for: room.id).readAll().suffix(max(0, n)) {
        print(RoomFormat.tailLine(m, showID: o.flags.contains("--ids")))
    }
}

private final class Followed {
    let tailer: RoomTailer
    let watcher: FileWatcher
    var seen: Set<String> = []
    init(tailer: RoomTailer, watcher: FileWatcher) { self.tailer = tailer; self.watcher = watcher }
}

/// Follows rooms and prints one flushed line per new message. Nothing else goes to stdout.
func watch(_ library: AgentRoomLibrary, _ args: [String]) -> Never {
    let o = Options(args, valued: ["--room", "--exclude"], flags: [])
    let excluded = Set(o.all("--exclude").flatMap { $0.split(separator: ",").map { String($0).lowercased() } })
    let fixedRooms = o.all("--room").map { resolveRoom(library, $0).id }
    let signal = DispatchSemaphore(value: 0)
    var followed: [String: Followed] = [:]

    func follow(_ roomID: String, existingAreOld: Bool) {
        let url = library.home.paths(forRoom: roomID).messages
        let tailer = RoomTailer(url: url)
        let watcher = FileWatcher(url: url, pollInterval: 1.0) { signal.signal() }
        let f = Followed(tailer: tailer, watcher: watcher)
        if existingAreOld { f.seen = Set(tailer.poll().messages.map(\.id)) }
        followed[roomID] = f
        watcher.start()
    }

    func currentRooms() -> [String] { fixedRooms.isEmpty ? library.loadRooms().map(\.id) : fixedRooms }

    for id in currentRooms() { follow(id, existingAreOld: true) }
    var lastScan = Date()
    while true {
        for id in followed.keys.sorted() {
            guard let f = followed[id] else { continue }
            for m in f.tailer.poll().messages where !f.seen.contains(m.id) {
                f.seen.insert(m.id)
                if excluded.contains(m.from) { continue }
                print(RoomFormat.watchLine(room: id, m))
                fflush(stdout)
            }
        }
        if fixedRooms.isEmpty, Date().timeIntervalSince(lastScan) > 3 {
            lastScan = Date()
            for id in currentRooms() where followed[id] == nil {
                follow(id, existingAreOld: false)
                signal.signal()
            }
        }
        _ = signal.wait(timeout: .now() + 2)
    }
}

// MARK: Main

setvbuf(stdout, nil, _IOLBF, 0)
let library = AgentRoomLibrary()
let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "rooms": rooms(library, Array(arguments.dropFirst()))
case "post": post(library, Array(arguments.dropFirst()))
case "tail": tail(library, Array(arguments.dropFirst()))
case "watch": watch(library, Array(arguments.dropFirst()))
case "-h", "--help", "help": print(usage)
default: fail(usage)
}
