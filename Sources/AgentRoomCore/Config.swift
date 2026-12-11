import Foundation

// MARK: - Paths

/// The data root, `~/.agentroom/` (or `$AGENTROOM_HOME`):
///
///     agents.json                       people and agents
///     rooms/<room-id>/room.json         name, folders, participants, permissions
///     rooms/<room-id>/messages.jsonl    the chat, append-only
///     rooms/<room-id>/files/            attachments, `<message-id>-<name>`
///     rooms/<room-id>/agents/<agent>.conversation   an agent's conversation id in this room
public struct AgentRoomHome: Sendable, Hashable {
    public let root: URL

    public init(root: URL) { self.root = root.standardizedFileURL }

    public static func resolve(environment: [String: String] = ProcessInfo.processInfo.environment) -> AgentRoomHome {
        if let custom = environment["AGENTROOM_HOME"], !custom.isEmpty {
            return AgentRoomHome(root: URL(fileURLWithPath: PathText.expand(custom), isDirectory: true))
        }
        return AgentRoomHome(root: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".agentroom", isDirectory: true))
    }

    public var agentsFile: URL { root.appendingPathComponent("agents.json") }
    public var roomsDir: URL { root.appendingPathComponent("rooms", isDirectory: true) }
    public func roomDir(_ id: String) -> URL { roomsDir.appendingPathComponent(id, isDirectory: true) }
    public func paths(forRoom id: String) -> RoomPaths { RoomPaths(root: roomDir(id)) }
}

public struct RoomPaths: Sendable, Hashable {
    public let root: URL
    public init(root: URL) { self.root = root }
    public var config: URL { root.appendingPathComponent("room.json") }
    public var messages: URL { root.appendingPathComponent("messages.jsonl") }
    public var files: URL { root.appendingPathComponent("files", isDirectory: true) }
    public var agentsDir: URL { root.appendingPathComponent("agents", isDirectory: true) }
    public func conversationFile(agent: String) -> URL {
        agentsDir.appendingPathComponent("\(agent).conversation")
    }
}

public enum PathText {
    public static func expand(_ path: String) -> String {
        if path == "~" { return NSHomeDirectory() }
        if path.hasPrefix("~/") { return NSHomeDirectory() + String(path.dropFirst(1)) }
        return path
    }

    /// `~/x` for paths under the home folder, for display.
    public static func abbreviate(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }
}

// MARK: - People and agents (agents.json)

public enum AgentKind: String, Codable, Sendable, CaseIterable {
    /// The app runs the agent's command for each mention.
    case cli
    /// Someone else (a watching session) answers through the `agentroom` CLI.
    case external
}

public struct Person: Codable, Sendable, Hashable {
    public var id: String
    public var name: String
    public var color: String
    public init(id: String, name: String, color: String) {
        self.id = id; self.name = name; self.color = color
    }
}

/// Where to find the reply in a CLI agent's JSON output.
public struct AgentOutputSpec: Codable, Sendable, Hashable {
    /// "json" or "text" (stdout is the reply).
    public var format: String
    public var response: String?
    public var conversation: String?
    public var denied: String?
    public init(format: String, response: String? = nil, conversation: String? = nil, denied: String? = nil) {
        self.format = format; self.response = response; self.conversation = conversation; self.denied = denied
    }
}

/// One agent in `agents.json`.
///
/// `args` is the command's argument template. Inside any argument, `{prompt}`, `{conversation}`,
/// `{allowJSON}` and `{dir}` are replaced. Three whole-argument tokens expand to lists:
/// `{conversationArgs}` (only when a conversation id is known), `{permissionArgs}`
/// (`readOnlyArgs`, or `editArgs` when the room lets agents edit files) and `{dirArgs}`
/// (`dirArgs` once per room folder and git worktree).
public struct AgentDefinition: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var role: String
    public var color: String
    public var kind: AgentKind
    public var command: String?
    public var args: [String]?
    public var conversationArgs: [String]?
    public var dirArgs: [String]?
    public var readOnlyArgs: [String]?
    public var editArgs: [String]?
    public var allow: [String]?
    public var output: AgentOutputSpec?
    public var timeoutSeconds: Double?
    /// false switches the agent off everywhere (an example kept in the file); nil means on.
    public var enabled: Bool?
    public var note: String?

    public init(id: String, name: String, role: String, color: String, kind: AgentKind,
                command: String? = nil, args: [String]? = nil, conversationArgs: [String]? = nil,
                dirArgs: [String]? = nil, readOnlyArgs: [String]? = nil, editArgs: [String]? = nil,
                allow: [String]? = nil, output: AgentOutputSpec? = nil, timeoutSeconds: Double? = nil,
                enabled: Bool? = nil, note: String? = nil) {
        self.id = id; self.name = name; self.role = role; self.color = color; self.kind = kind
        self.command = command; self.args = args; self.conversationArgs = conversationArgs
        self.dirArgs = dirArgs; self.readOnlyArgs = readOnlyArgs; self.editArgs = editArgs
        self.allow = allow; self.output = output; self.timeoutSeconds = timeoutSeconds
        self.enabled = enabled; self.note = note
    }

    /// True when the app can run this agent itself.
    public var hasCLI: Bool { !(command ?? "").isEmpty && args != nil }

    public var isActive: Bool { enabled ?? true }
}

public struct AgentsConfig: Codable, Sendable, Hashable {
    public var owner: Person
    public var agents: [AgentDefinition]

    public init(owner: Person, agents: [AgentDefinition]) {
        self.owner = owner; self.agents = agents
    }

    public func agent(_ id: String) -> AgentDefinition? { agents.first { $0.id == id } }

    /// Agents not switched off in agents.json.
    public var activeAgents: [AgentDefinition] { agents.filter(\.isActive) }

    /// Everyone who may appear in `from`, plus `system`.
    public var senders: [String] { [owner.id] + agents.map(\.id) + [Sender.system] }

    /// Mentionable handles: the owner and every agent (the room filters by participants).
    public var handles: [String] { [owner.id] + agents.map(\.id) }

    public func displayName(_ id: String) -> String {
        if id == owner.id { return owner.name }
        if let a = agent(id) { return a.name }
        if id == Sender.system { return "System" }
        return id.prefix(1).uppercased() + id.dropFirst()
    }

    public static let readOnlyAllowList = [
        "command(cat)", "command(ls)", "command(head)", "command(tail)", "command(grep)", "command(find)",
        "command(wc)", "command(sed -n)", "command(rg)", "command(gh issue view)", "command(gh pr view)",
        "command(gh pr diff)",
    ]

    /// The defaults written to `agents.json` on first run.
    public static func defaults(userName: String = NSUserName(), fullName: String = NSFullUserName()) -> AgentsConfig {
        let ownerID = userName.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        let first = fullName.split(separator: " ").first.map(String.init) ?? userName
        let owner = Person(id: ownerID.isEmpty ? "owner" : ownerID,
                           name: first.isEmpty ? "Owner" : first.prefix(1).uppercased() + first.dropFirst(),
                           color: "#2E9E6B")
        let gemini = AgentDefinition(
            id: "gemini", name: "Gemini", role: "PM/UX lead", color: "#4C6EF5", kind: .cli,
            command: "agy",
            args: ["-p", "{prompt}", "{conversationArgs}", "{permissionArgs}", "{dirArgs}",
                   "--output-format", "json", "--print-timeout", "900s"],
            conversationArgs: ["--conversation", "{conversation}"],
            dirArgs: ["--add-dir", "{dir}"],
            readOnlyArgs: ["--mode", "plan", "--settings", "{allowJSON}"],
            editArgs: ["--mode", "accept-edits", "--settings", "{allowJSON}"],
            allow: readOnlyAllowList,
            output: AgentOutputSpec(format: "json", response: "response", conversation: "conversation_id",
                                    denied: "denied_actions"),
            timeoutSeconds: 960,
            note: "Antigravity CLI (agy), signed in. To pin a model, add \"--model\", \"<model id>\" to args "
                + "(agy models lists them). Never add --dangerously-skip-permissions: the app refuses to run it."
        )
        let claude = AgentDefinition(
            id: "claude", name: "Claude", role: "CTO and engineering lead", color: "#D97757", kind: .external,
            command: "claude",
            args: ["-p", "{prompt}", "{conversationArgs}", "{permissionArgs}", "{dirArgs}",
                   "--output-format", "json"],
            conversationArgs: ["--resume", "{conversation}"],
            dirArgs: ["--add-dir", "{dir}"],
            readOnlyArgs: ["--permission-mode", "plan"],
            editArgs: ["--permission-mode", "acceptEdits"],
            allow: nil,
            output: AgentOutputSpec(format: "json", response: "result", conversation: "session_id",
                                    denied: "permission_denials"),
            timeoutSeconds: 960,
            note: "External by default: a watching Claude Code session replies with `agentroom post`. "
                + "A room can switch on this CLI runner (claude -p) in its settings."
        )
        let codex = AgentDefinition(
            id: "codex", name: "Codex", role: "engineer", color: "#10A37F", kind: .cli,
            command: "codex",
            args: ["exec", "{permissionArgs}", "--skip-git-repo-check", "--color", "never", "{prompt}"],
            readOnlyArgs: ["--sandbox", "read-only"],
            editArgs: ["--sandbox", "workspace-write"],
            output: AgentOutputSpec(format: "text"),
            timeoutSeconds: 960,
            enabled: false,
            note: "Example, off: set enabled to true to use it. OpenAI Codex CLI in non-interactive mode "
                + "(codex exec); it runs in the room's first folder and its final message is the reply."
        )
        return AgentsConfig(owner: owner, agents: [claude, gemini, codex])
    }
}

// MARK: - Rooms (room.json)

public struct RoomAgentSettings: Codable, Sendable, Hashable {
    public var enabled: Bool
    /// nil means the agent's own `kind`.
    public var mode: AgentKind?
    public init(enabled: Bool, mode: AgentKind? = nil) { self.enabled = enabled; self.mode = mode }
}

public struct RoomConfig: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var folders: [String]
    public var agents: [String: RoomAgentSettings]
    public var agentsMayEditFiles: Bool
    public var created: Date
    /// GitHub comments posted into the chat as system lines (off unless the room turns it on).
    public var activity: ActivitySettings

    public init(id: String, name: String, folders: [String] = [], agents: [String: RoomAgentSettings] = [:],
                agentsMayEditFiles: Bool = false, created: Date = Date(), activity: ActivitySettings = ActivitySettings()) {
        self.id = id; self.name = name; self.folders = folders; self.agents = agents
        self.agentsMayEditFiles = agentsMayEditFiles; self.created = created; self.activity = activity
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        folders = try c.decodeIfPresent([String].self, forKey: .folders) ?? []
        agents = try c.decodeIfPresent([String: RoomAgentSettings].self, forKey: .agents) ?? [:]
        agentsMayEditFiles = try c.decodeIfPresent(Bool.self, forKey: .agentsMayEditFiles) ?? false
        created = try c.decodeIfPresent(Date.self, forKey: .created) ?? Date()
        activity = try c.decodeIfPresent(ActivitySettings.self, forKey: .activity) ?? ActivitySettings()
    }

    /// Agents not listed in the room are on, in their default mode.
    public func isEnabled(_ agent: AgentDefinition) -> Bool { agent.isActive && (agents[agent.id]?.enabled ?? true) }

    public func mode(of agent: AgentDefinition) -> AgentKind {
        let m = agents[agent.id]?.mode ?? agent.kind
        return (m == .cli && !agent.hasCLI) ? .external : m
    }

    public func participants(in config: AgentsConfig) -> [AgentDefinition] {
        config.agents.filter { isEnabled($0) }
    }

    /// Handles people can mention in this room: owner, enabled agents, `all`.
    public func handles(in config: AgentsConfig) -> [String] {
        [config.owner.id] + participants(in: config).map(\.id) + [Mentions.everyone]
    }

    public var expandedFolders: [String] { folders.map(PathText.expand) }

    /// A file-system-safe id from a name: `Website redesign` -> `website-redesign`.
    public static func slug(_ name: String) -> String {
        let lowered = name.lowercased()
        var out = ""
        var lastDash = false
        for ch in lowered {
            if ch.isASCII && (ch.isLetter || ch.isNumber) {
                out.append(ch); lastDash = false
            } else if !lastDash && !out.isEmpty {
                out.append("-"); lastDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "room" : String(out.prefix(40))
    }
}
