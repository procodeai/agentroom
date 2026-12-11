import Foundation

// MARK: - Prompt

/// A room folder as agents see it: the folder, and its git worktrees if it is a repository.
public struct FolderContext: Sendable, Hashable {
    public var path: String
    public var branch: String?
    public var worktrees: [WorktreeInfo]
    public init(path: String, branch: String? = nil, worktrees: [WorktreeInfo] = []) {
        self.path = path; self.branch = branch; self.worktrees = worktrees
    }
}

public struct PromptContext: Sendable {
    public var agent: AgentDefinition
    public var roomName: String
    public var owner: Person
    /// The other agents in the room.
    public var otherAgents: [AgentDefinition]
    public var folders: [FolderContext]
    public var mayEditFiles: Bool
    public var timeZone: TimeZone

    public init(agent: AgentDefinition, roomName: String, owner: Person, otherAgents: [AgentDefinition],
                folders: [FolderContext], mayEditFiles: Bool, timeZone: TimeZone = .current) {
        self.agent = agent; self.roomName = roomName; self.owner = owner; self.otherAgents = otherAgents
        self.folders = folders; self.mayEditFiles = mayEditFiles; self.timeZone = timeZone
    }
}

public enum AgentPrompt {
    public static let transcriptLimit = 30
    static let maxCharsPerMessage = 6000

    public static func header(_ ctx: PromptContext) -> String {
        var people = ["\(ctx.owner.name) (owner)"]
        people += ctx.otherAgents.map { "\($0.name) (\($0.role))" }
        let peopleText: String = people.count == 1
            ? people[0]
            : people.dropLast().joined(separator: ", ") + " and " + people.last!
        var s = "You are \(ctx.agent.name), \(ctx.agent.role), in the AgentRoom group chat '\(ctx.roomName)' with \(peopleText)."
        if ctx.folders.isEmpty {
            s += " The room has no folders."
        } else {
            s += " The room's folders:"
            for f in ctx.folders {
                s += "\n- \(f.path)" + (f.branch.map { " (git, branch \($0))" } ?? "")
                for wt in f.worktrees where wt.path != f.path {
                    s += "\n  - worktree \(wt.path) (\(wt.branchLabel))"
                }
            }
            s += "\n" + (ctx.mayEditFiles
                ? "You may edit files in these folders when the message asks for it."
                : "You can read these folders but must not change anything.")
            s += "\n"
        }
        let others = ([ctx.owner.id] + ctx.otherAgents.map(\.id)).map { "@\($0)" }
        let mentionText = others.count == 1
            ? others[0]
            : others.dropLast().joined(separator: ", ") + " or " + others.last!
        s += (ctx.folders.isEmpty ? " " : "")
        s += "Reply as one chat message, plain Markdown, at most ~250 words unless asked for more. Mention \(mentionText) when you need them."
        return s
    }

    /// Header, the last 30 messages before the trigger, then the trigger marked as the one to answer.
    public static func build(_ ctx: PromptContext, history: [RoomMessage], trigger: RoomMessage,
                             names: (String) -> String) -> String {
        let before: ArraySlice<RoomMessage>
        if let i = history.firstIndex(where: { $0.id == trigger.id }) {
            before = history[..<i]
        } else {
            before = history[...]
        }
        let recent = before.suffix(transcriptLimit)
        var s = header(ctx)
        s += "\n\nChat so far (oldest first):\n"
        if recent.isEmpty { s += "(nothing yet)\n" }
        for m in recent { s += line(m, ctx: ctx, names: names) + "\n" }
        s += "\nThe message to answer (id \(trigger.id)):\n"
        s += line(trigger, ctx: ctx, names: names) + "\n"
        return s
    }

    static func line(_ m: RoomMessage, ctx: PromptContext, names: (String) -> String) -> String {
        var text = m.text
        if text.count > maxCharsPerMessage { text = String(text.prefix(maxCharsPerMessage)) + " […]" }
        var s = "[\(Timestamp.clock(m.ts, timeZone: ctx.timeZone))] \(names(m.from)): \(text)"
        if !m.attachments.isEmpty {
            s += "\n  attachments: " + m.attachments.joined(separator: ", ")
        }
        return s
    }
}

// MARK: - Arguments

public struct AgentInvocationError: Error, CustomStringConvertible, Sendable {
    public var description: String
}

public enum AgentInvocation {
    /// Any argument containing this word is refused, whatever `agents.json` says
    /// (`--dangerously-skip-permissions` and friends).
    public static let forbiddenWord = "dangerously"

    public static func allowJSON(_ allow: [String]) -> String {
        "{\"permissions\":{\"allow\":[" + allow.map(JSONText.quote).joined(separator: ",") + "]}}"
    }

    /// The command's arguments from the agent's template. Throws if the result would contain a
    /// permission-skipping flag.
    public static func arguments(agent: AgentDefinition, prompt: String, conversationID: String?,
                                 dirs: [String], mayEditFiles: Bool) throws -> [String] {
        guard let template = agent.args else {
            throw AgentInvocationError(description: "\(agent.name) has no command arguments in agents.json.")
        }
        let allow = allowJSON(agent.allow ?? [])
        func fill(_ s: String, dir: String? = nil) -> String {
            var out = s.replacingOccurrences(of: "{allowJSON}", with: allow)
            out = out.replacingOccurrences(of: "{conversation}", with: conversationID ?? "")
            if let dir { out = out.replacingOccurrences(of: "{dir}", with: dir) }
            // {prompt} last, so text inside the prompt is never treated as a placeholder.
            out = out.replacingOccurrences(of: "{prompt}", with: prompt)
            return out
        }
        var args: [String] = []
        // What to check for the forbidden word: every argument, except that the prompt (free
        // text the people in the room wrote) is left out.
        var checked: [String] = []
        func add(_ item: String, dir: String? = nil) {
            args.append(fill(item, dir: dir))
            checked.append(fill(item.replacingOccurrences(of: "{prompt}", with: ""), dir: dir))
        }
        for item in template {
            switch item {
            case "{conversationArgs}":
                if let id = conversationID, !id.isEmpty { (agent.conversationArgs ?? []).forEach { add($0) } }
            case "{permissionArgs}":
                ((mayEditFiles ? agent.editArgs : agent.readOnlyArgs) ?? []).forEach { add($0) }
            case "{dirArgs}":
                for d in dirs { (agent.dirArgs ?? []).forEach { add($0, dir: d) } }
            default:
                add(item)
            }
        }
        for a in checked where a.lowercased().contains(forbiddenWord) {
            throw AgentInvocationError(description: "Refusing to run \(agent.name): argument \(a) skips permissions.")
        }
        if let cmd = agent.command, cmd.lowercased().contains(forbiddenWord) {
            throw AgentInvocationError(description: "Refusing to run \(agent.name): the command skips permissions.")
        }
        return args
    }
}

// MARK: - Output

public struct AgentResult: Sendable, Equatable {
    public var response: String
    public var conversationID: String?
    public var denied: [String]
    public var status: String?

    public init(response: String, conversationID: String? = nil, denied: [String] = [], status: String? = nil) {
        self.response = response; self.conversationID = conversationID; self.denied = denied; self.status = status
    }

    /// Reads the agent's stdout per its output spec. JSON output may have log lines around it.
    public static func parse(stdout: Data, spec: AgentOutputSpec?) -> AgentResult? {
        let spec = spec ?? AgentOutputSpec(format: "text")
        let text = String(data: stdout, encoding: .utf8) ?? ""
        if spec.format != "json" {
            return AgentResult(response: text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard let obj = jsonObject(in: text) else { return nil }
        let response = (spec.response.flatMap { obj[$0] as? String } ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let conversation = spec.conversation.flatMap { obj[$0] as? String }
        var denied: [String] = []
        if let key = spec.denied, let list = obj[key] as? [Any] {
            denied = list.map(describeDenied)
        }
        let status = (obj["status"] as? String) ?? (obj["subtype"] as? String)
        return AgentResult(response: response, conversationID: conversation, denied: denied, status: status)
    }

    static func jsonObject(in text: String) -> [String: Any]? {
        if let data = text.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { return obj }
        // Fall back to the last line that is a JSON object, then to the outermost braces.
        for line in text.split(separator: "\n").reversed() where line.hasPrefix("{") {
            if let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] { return obj }
        }
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8)) as? [String: Any]
    }

    static func describeDenied(_ item: Any) -> String {
        if let s = item as? String { return s }
        if let d = item as? [String: Any] {
            let action = (d["action"] as? String) ?? (d["tool_name"] as? String) ?? "action"
            if let name = d["display_name"] as? String { return "\(action) (\(name))" }
            return action
        }
        return "\(item)"
    }
}

/// What the runner posts after an agent's turn.
public enum AgentOutcome {
    public static func messages(agent: AgentDefinition, trigger: RoomMessage, result: AgentResult?,
                                failure: String?, handles: [String], now: Date = Date()) -> [RoomMessage] {
        var out: [RoomMessage] = []
        if let failure {
            out.append(RoomMessage(ts: now, from: Sender.system,
                                   text: "\(agent.name) couldn't answer: \(failure)", mentions: [],
                                   replyTo: trigger.id))
            return out
        }
        guard let result else {
            out.append(RoomMessage(ts: now, from: Sender.system,
                                   text: "\(agent.name) couldn't answer: its output wasn't readable.",
                                   mentions: [], replyTo: trigger.id))
            return out
        }
        if !result.response.isEmpty {
            out.append(RoomMessage(ts: now, from: agent.id, text: result.response,
                                   mentions: Mentions.parse(result.response, handles: handles),
                                   replyTo: trigger.id))
        }
        if result.response.isEmpty || !result.denied.isEmpty {
            var text = result.response.isEmpty ? "\(agent.name) gave no reply" : "\(agent.name) replied"
            if !result.denied.isEmpty {
                text += "; denied: " + result.denied.joined(separator: ", ")
                text += ". It runs with a read-only allow-list"
            }
            if result.response.isEmpty, let status = result.status, result.denied.isEmpty {
                text += " (status \(status))"
            }
            out.append(RoomMessage(ts: now.addingTimeInterval(0.001), from: Sender.system, text: text + ".",
                                   mentions: [], replyTo: trigger.id))
        }
        return out
    }
}

// MARK: - Processes

public struct ProcessOutput: Sendable {
    public var exitCode: Int32
    public var stdout: Data
    public var stderr: Data
    public var timedOut: Bool
}

public enum ProcessRunner {
    /// Search path for agents launched from Finder, which gives apps a bare PATH.
    public static func environment(base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        let home = NSHomeDirectory()
        let extra = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let current = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        env["PATH"] = (current + extra.filter { !current.contains($0) }).joined(separator: ":")
        env["HOME"] = env["HOME"] ?? home
        return env
    }

    /// A command from agents.json as an absolute path: `~/x` is expanded and a bare name
    /// (`agy`) is looked up on the agent PATH. Unknown names come back unchanged.
    public static func resolve(_ command: String, environment: [String: String]? = nil) -> String {
        let expanded = PathText.expand(command)
        guard !expanded.contains("/") else { return expanded }
        let path = (environment ?? Self.environment())["PATH"] ?? ""
        for dir in path.split(separator: ":") {
            let candidate = String(dir) + "/" + expanded
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return expanded
    }

    /// Runs a command to completion. Output goes through temp files (no pipe deadlocks).
    public static func run(executable: String, arguments: [String], currentDirectory: String?,
                           environment: [String: String]? = nil, timeout: TimeInterval) async -> ProcessOutput {
        let tmp = FileManager.default.temporaryDirectory
        let outURL = tmp.appendingPathComponent("agentroom-\(UUID().uuidString).out")
        let errURL = tmp.appendingPathComponent("agentroom-\(UUID().uuidString).err")
        FileManager.default.createFile(atPath: outURL.path, contents: nil)
        FileManager.default.createFile(atPath: errURL.path, contents: nil)
        defer {
            try? FileManager.default.removeItem(at: outURL)
            try? FileManager.default.removeItem(at: errURL)
        }
        guard let outHandle = try? FileHandle(forWritingTo: outURL),
              let errHandle = try? FileHandle(forWritingTo: errURL) else {
            return ProcessOutput(exitCode: -1, stdout: Data(), stderr: Data("temp files".utf8), timedOut: false)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let dir = currentDirectory { process.currentDirectoryURL = URL(fileURLWithPath: dir) }
        process.environment = environment ?? Self.environment()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outHandle
        process.standardError = errHandle

        let box = ProcessBox(process)
        let code: Int32 = await withCheckedContinuation { cont in
            process.terminationHandler = { p in cont.resume(returning: p.terminationStatus) }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                try? errHandle.write(contentsOf: Data("\(error.localizedDescription)".utf8))
                cont.resume(returning: -1)
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if box.process.isRunning {
                    box.timedOut = true
                    box.process.terminate()
                }
            }
        }
        try? outHandle.close()
        try? errHandle.close()
        let out = (try? Data(contentsOf: outURL)) ?? Data()
        let err = (try? Data(contentsOf: errURL)) ?? Data()
        return ProcessOutput(exitCode: code, stdout: out, stderr: err, timedOut: box.timedOut)
    }

    private final class ProcessBox: @unchecked Sendable {
        let process: Process
        var timedOut = false
        init(_ p: Process) { process = p }
    }

    /// Runs a short command synchronously and returns stdout, or nil on failure.
    public static func capture(_ executable: String, _ arguments: [String], in dir: String? = nil,
                               environment: [String: String]? = nil) -> (code: Int32, out: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let dir { process.currentDirectoryURL = URL(fileURLWithPath: dir) }
        if let environment { process.environment = environment }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }
}
