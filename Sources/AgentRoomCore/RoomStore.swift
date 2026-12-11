import Foundation

public struct RoomStoreError: Error, CustomStringConvertible, Sendable {
    public var description: String
    public init(_ description: String) { self.description = description }
}

/// Reads and appends one room's `messages.jsonl`.
///
/// Appends are atomic across processes: each append opens the file with `O_APPEND`, takes an
/// exclusive `flock`, writes whole lines in one go and unlocks. If the file ends in a half-written
/// line (a writer crashed), the append first closes that line so the new one stays parseable.
public struct RoomStore: Sendable {
    public let paths: RoomPaths

    public init(paths: RoomPaths) { self.paths = paths }

    public func append(_ message: RoomMessage) throws {
        try append([message])
    }

    public func append(_ messages: [RoomMessage]) throws {
        guard !messages.isEmpty else { return }
        try withLockedFile { fd, size in
            var payload = messages.map { $0.jsonLine() + "\n" }.joined()
            if size > 0, try lastByte(fd: fd, size: size) != UInt8(ascii: "\n") {
                payload = "\n" + payload
            }
            try writeAll(fd: fd, Array(payload.utf8))
        }
    }

    /// Appends the messages `make()` returns only if the file is empty. Returns true if it wrote.
    @discardableResult
    public func seedIfEmpty(_ make: () -> [RoomMessage]) throws -> Bool {
        var wrote = false
        try withLockedFile { fd, size in
            guard size == 0 else { return }
            let messages = make()
            guard !messages.isEmpty else { return }
            try writeAll(fd: fd, Array(messages.map { $0.jsonLine() + "\n" }.joined().utf8))
            wrote = true
        }
        return wrote
    }

    /// Every message in the file, in file order (a half-written last line is ignored).
    public func readAll() -> [RoomMessage] {
        guard let data = try? Data(contentsOf: paths.messages) else { return [] }
        let complete: Data
        if let lastNL = data.lastIndex(of: UInt8(ascii: "\n")) {
            complete = data[data.startIndex...lastNL]
        } else {
            complete = Data()
        }
        return RoomMessage.parseLines(complete).messages
    }

    // MARK: Attachments

    /// Copies a file into `files/<message-id>-<name>` and returns the copy's absolute path.
    public func copyAttachment(_ source: URL, messageID: String) throws -> String {
        try ensureDir(paths.files)
        let dest = uniqueDestination(messageID: messageID, name: source.lastPathComponent)
        do {
            try FileManager.default.copyItem(at: source, to: dest)
        } catch {
            throw RoomStoreError("Could not copy \(source.path): \(error.localizedDescription)")
        }
        return dest.path
    }

    /// Writes data (a pasted image) into `files/<message-id>-<name>`.
    public func writeAttachment(_ data: Data, name: String, messageID: String) throws -> String {
        try ensureDir(paths.files)
        let dest = uniqueDestination(messageID: messageID, name: name)
        try data.write(to: dest, options: .atomic)
        return dest.path
    }

    private func uniqueDestination(messageID: String, name: String) -> URL {
        let safe = name.replacingOccurrences(of: "/", with: "-")
        var dest = paths.files.appendingPathComponent("\(messageID)-\(safe)")
        var n = 2
        while FileManager.default.fileExists(atPath: dest.path) {
            let ext = (safe as NSString).pathExtension
            let base = (safe as NSString).deletingPathExtension
            let candidate = ext.isEmpty ? "\(base)-\(n)" : "\(base)-\(n).\(ext)"
            dest = paths.files.appendingPathComponent("\(messageID)-\(candidate)")
            n += 1
        }
        return dest
    }

    // MARK: Low-level

    private func withLockedFile(_ body: (Int32, Int64) throws -> Void) throws {
        try ensureDir(paths.root)
        let fd = open(paths.messages.path, O_RDWR | O_APPEND | O_CREAT | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw RoomStoreError("open \(paths.messages.path): \(String(cString: strerror(errno)))") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw RoomStoreError("flock: \(String(cString: strerror(errno)))") }
        defer { flock(fd, LOCK_UN) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw RoomStoreError("fstat: \(String(cString: strerror(errno)))") }
        try body(fd, Int64(st.st_size))
    }

    private func lastByte(fd: Int32, size: Int64) throws -> UInt8 {
        var byte: UInt8 = 0
        let n = pread(fd, &byte, 1, off_t(size - 1))
        guard n == 1 else { throw RoomStoreError("pread: \(String(cString: strerror(errno)))") }
        return byte
    }

    private func writeAll(fd: Int32, _ bytes: [UInt8]) throws {
        var offset = 0
        while offset < bytes.count {
            let n = bytes[offset...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if n < 0 {
                if errno == EINTR { continue }
                throw RoomStoreError("write: \(String(cString: strerror(errno)))")
            }
            offset += n
        }
    }

    private func ensureDir(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
}

// MARK: - Library: agents.json and the rooms folder

public struct AgentRoomLibrary: Sendable {
    public let home: AgentRoomHome

    public init(home: AgentRoomHome = .resolve()) { self.home = home }

    /// Reads `agents.json`, writing the defaults first if it doesn't exist.
    public func loadAgents() -> AgentsConfig {
        let url = home.agentsFile
        if let data = try? Data(contentsOf: url),
           let config = try? JSONDecoder().decode(AgentsConfig.self, from: data) {
            return config
        }
        let defaults = AgentsConfig.defaults()
        if !FileManager.default.fileExists(atPath: url.path) {
            try? saveAgents(defaults)
        }
        return defaults
    }

    public func saveAgents(_ config: AgentsConfig) throws {
        try FileManager.default.createDirectory(at: home.root, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try enc.encode(config).write(to: home.agentsFile, options: .atomic)
    }

    /// Every room, oldest first.
    public func loadRooms() -> [RoomConfig] {
        let fm = FileManager.default
        guard let ids = try? fm.contentsOfDirectory(atPath: home.roomsDir.path) else { return [] }
        let dec = Self.decoder()
        return ids.compactMap { id -> RoomConfig? in
            let url = home.paths(forRoom: id).config
            guard let data = try? Data(contentsOf: url), var room = try? dec.decode(RoomConfig.self, from: data)
            else { return nil }
            room.id = id
            return room
        }
        .sorted { ($0.created, $0.id) < ($1.created, $1.id) }
    }

    public func saveRoom(_ room: RoomConfig) throws {
        let paths = home.paths(forRoom: room.id)
        try FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(room).write(to: paths.config, options: .atomic)
    }

    /// First run (no rooms folder yet): writes the default agents.json and makes one "Welcome"
    /// room whose only message explains mentions. Returns that room, or nil when not a first run.
    @discardableResult
    public func prepareFirstRun() -> RoomConfig? {
        guard !FileManager.default.fileExists(atPath: home.roomsDir.path) else { return nil }
        let config = loadAgents()
        let room = try? createRoom(name: "Welcome", folders: [], agents: config,
                                   welcome: { RoomSeed.firstRun(room: $0, config: config) })
        return room
    }

    /// Creates a room with a fresh id and seeds its chat with one system message.
    public func createRoom(name: String, folders: [String], agents config: AgentsConfig,
                           welcome: ((RoomConfig) -> RoomMessage)? = nil) throws -> RoomConfig {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw RoomStoreError("A room needs a name.") }
        let existing = Set(loadRooms().map(\.id))
        let base = RoomConfig.slug(trimmed)
        var id = base
        var n = 2
        while existing.contains(id) || FileManager.default.fileExists(atPath: home.roomDir(id).path) {
            id = "\(base)-\(n)"; n += 1
        }
        var settings: [String: RoomAgentSettings] = [:]
        for a in config.activeAgents { settings[a.id] = RoomAgentSettings(enabled: true, mode: nil) }
        let room = RoomConfig(id: id, name: trimmed, folders: folders.map(PathText.expand), agents: settings)
        try saveRoom(room)
        try store(for: room.id).seedIfEmpty { [welcome?(room) ?? RoomSeed.welcome(room: room, config: config)] }
        return room
    }

    public func store(for roomID: String) -> RoomStore { RoomStore(paths: home.paths(forRoom: roomID)) }

    /// Finds a room by id or (case-insensitive) name.
    public func findRoom(_ key: String) -> RoomConfig? {
        let rooms = loadRooms()
        return rooms.first { $0.id == key } ?? rooms.first { $0.name.lowercased() == key.lowercased() }
    }

    // MARK: Conversation ids

    public func conversationID(room: String, agent: String) -> String? {
        let url = home.paths(forRoom: room).conversationFile(agent: agent)
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return id.isEmpty ? nil : id
    }

    public func saveConversationID(_ id: String, room: String, agent: String) throws {
        let paths = home.paths(forRoom: room)
        try FileManager.default.createDirectory(at: paths.agentsDir, withIntermediateDirectories: true)
        try (id + "\n").write(to: paths.conversationFile(agent: agent), atomically: true, encoding: .utf8)
    }

    static func decoder() -> JSONDecoder {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .custom { d in
            let s = try d.singleValueContainer().decode(String.self)
            return Timestamp.parse(s) ?? Date()
        }
        return dec
    }
}

public enum RoomSeed {
    /// "AgentRoom started. Mention @claude or @gemini to bring them in."
    public static func welcome(room: RoomConfig, config: AgentsConfig) -> RoomMessage {
        RoomMessage(from: Sender.system, text: "AgentRoom started. Mention \(agentList(room, config)) to bring them in.",
                    mentions: [])
    }

    /// The first-run room's only message.
    public static func firstRun(room: RoomConfig, config: AgentsConfig) -> RoomMessage {
        let text = "Welcome to AgentRoom: one chat for you and your coding agents. "
            + "Type @ to mention someone: \(agentList(room, config)) brings that agent in, @all asks everyone. "
            + "Make a room per project (+ in the sidebar) and add its folders so agents can read them."
        return RoomMessage(from: Sender.system, text: text, mentions: [])
    }

    static func agentList(_ room: RoomConfig, _ config: AgentsConfig) -> String {
        let names = room.participants(in: config).map { "@\($0.id)" }
        switch names.count {
        case 0: return "an agent"
        case 1: return names[0]
        default: return names.dropLast().joined(separator: ", ") + " or " + names.last!
        }
    }

    /// Turns a Markdown message file (`# subject`, then `Re:`/`Kind:` header lines) into chat text.
    public static func importText(fromMarkdownFile text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        var out: [String] = []
        if let first = lines.first, first.hasPrefix("# ") {
            out.append("**" + first.dropFirst(2).trimmingCharacters(in: .whitespaces) + "**")
            lines.removeFirst()
        }
        var inHeader = true
        for line in lines {
            if inHeader {
                if line.hasPrefix("Re:") || line.hasPrefix("Kind:") { continue }
                if line.trimmingCharacters(in: .whitespaces).isEmpty { inHeader = false; out.append(""); continue }
                inHeader = false
            }
            out.append(line)
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
