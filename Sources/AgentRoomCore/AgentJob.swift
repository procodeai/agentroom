import Foundation

public protocol CommandExecutor: Sendable {
    func run(executable: String, arguments: [String], currentDirectory: String?, timeout: TimeInterval) async -> ProcessOutput
}

public struct SystemExecutor: CommandExecutor {
    public init() {}
    public func run(executable: String, arguments: [String], currentDirectory: String?, timeout: TimeInterval) async -> ProcessOutput {
        await ProcessRunner.run(executable: executable, arguments: arguments, currentDirectory: currentDirectory,
                                timeout: timeout)
    }
}

/// One turn of a CLI agent: build the prompt and arguments, run the command, turn its output into
/// chat messages (the caller appends them).
public struct AgentJob: Sendable {
    public var agent: AgentDefinition
    public var room: RoomConfig
    public var config: AgentsConfig
    public var history: [RoomMessage]
    public var trigger: RoomMessage

    public init(agent: AgentDefinition, room: RoomConfig, config: AgentsConfig, history: [RoomMessage],
                trigger: RoomMessage) {
        self.agent = agent; self.room = room; self.config = config; self.history = history; self.trigger = trigger
    }

    public struct Prepared: Sendable {
        public var executable: String
        public var arguments: [String]
        public var currentDirectory: String?
        public var prompt: String
        public var conversationID: String?
    }

    /// Everything needed to run the command. `gitInfos` defaults to a fresh look at the folders.
    public func prepare(library: AgentRoomLibrary, gitInfos: [FolderGitInfo]? = nil) throws -> Prepared {
        let folders = room.expandedFolders
        let infos = gitInfos ?? folders.map { GitInspector.inspect(folder: $0, withStatus: false) }
        let dirs = GitInspector.agentDirectories(folders: folders, infos: infos)
        let contexts = folders.map { f -> FolderContext in
            guard let info = infos.first(where: { $0.folder == f }), info.isRepo else { return FolderContext(path: f) }
            return FolderContext(path: f, branch: info.current?.branchLabel, worktrees: info.worktrees)
        }
        let others = room.participants(in: config).filter { $0.id != agent.id }
        let ctx = PromptContext(agent: agent, roomName: room.name, owner: config.owner, otherAgents: others,
                                folders: contexts, mayEditFiles: room.agentsMayEditFiles)
        let prompt = AgentPrompt.build(ctx, history: history, trigger: trigger, names: config.displayName)
        let conversation = library.conversationID(room: room.id, agent: agent.id)
        let args = try AgentInvocation.arguments(agent: agent, prompt: prompt, conversationID: conversation,
                                                 dirs: dirs, mayEditFiles: room.agentsMayEditFiles)
        guard let command = agent.command, !command.isEmpty else {
            throw AgentInvocationError(description: "\(agent.name) has no command in agents.json.")
        }
        return Prepared(executable: ProcessRunner.resolve(command), arguments: args,
                        currentDirectory: dirs.first ?? library.home.roomDir(room.id).path,
                        prompt: prompt, conversationID: conversation)
    }

    public func run(library: AgentRoomLibrary, executor: any CommandExecutor,
                    gitInfos: [FolderGitInfo]? = nil) async -> [RoomMessage] {
        let handles = room.handles(in: config)
        let prepared: Prepared
        do {
            prepared = try prepare(library: library, gitInfos: gitInfos)
        } catch {
            return AgentOutcome.messages(agent: agent, trigger: trigger, result: nil, failure: "\(error)", handles: handles)
        }
        guard FileManager.default.isExecutableFile(atPath: prepared.executable) else {
            return AgentOutcome.messages(agent: agent, trigger: trigger, result: nil,
                                         failure: "no command at \(prepared.executable).", handles: handles)
        }
        let timeout = agent.timeoutSeconds ?? 960
        let output = await executor.run(executable: prepared.executable, arguments: prepared.arguments,
                                        currentDirectory: prepared.currentDirectory, timeout: timeout)
        if output.timedOut {
            return AgentOutcome.messages(agent: agent, trigger: trigger, result: nil,
                                         failure: "no answer in \(Int(timeout / 60)) minutes.", handles: handles)
        }
        let result = AgentResult.parse(stdout: output.stdout, spec: agent.output)
        if let id = result?.conversationID, !id.isEmpty, id != prepared.conversationID {
            try? library.saveConversationID(id, room: room.id, agent: agent.id)
        }
        if result == nil || (result!.response.isEmpty && result!.denied.isEmpty && output.exitCode != 0) {
            let err = String(data: output.stderr, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let tail = err.isEmpty ? "" : ": " + String(err.suffix(300))
            return AgentOutcome.messages(agent: agent, trigger: trigger, result: nil,
                                         failure: "exit code \(output.exitCode)\(tail)", handles: handles)
        }
        return AgentOutcome.messages(agent: agent, trigger: trigger, result: result, failure: nil, handles: handles)
    }
}
