import AgentRoomCore
import AppKit
import Observation
import SwiftUI
import UserNotifications

/// Everything the window shows: rooms, people, the agent runner and the workspace panel.
@MainActor @Observable
final class AppModel {
    let library = AgentRoomLibrary()
    private(set) var config: AgentsConfig
    private(set) var rooms: [RoomModel] = []
    var selectedRoomID: String? = UserDefaults.standard.string(forKey: "selectedRoom") {
        didSet {
            guard oldValue != selectedRoomID else { return }
            UserDefaults.standard.set(selectedRoomID, forKey: "selectedRoom")
            selectedRoomChanged()
        }
    }
    var showWorkspace = UserDefaults.standard.bool(forKey: "showWorkspace") {
        didSet {
            UserDefaults.standard.set(showWorkspace, forKey: "showWorkspace")
            if showWorkspace { refreshWorkspace(); refreshGitHubIfShown() }
        }
    }
    /// The inspector's tab: the folders' git state, or the repositories' issues and PRs.
    var inspectorTab = InspectorTab(rawValue: UserDefaults.standard.string(forKey: "inspectorTab") ?? "") ?? .workspace {
        didSet {
            UserDefaults.standard.set(inspectorTab.rawValue, forKey: "inspectorTab")
            refreshGitHubIfShown()
        }
    }
    var showNewRoom = false
    var editingRoom: RoomConfig?
    var errorMessage: String?

    let runner = AgentRunner()
    let workspace = WorkspaceModel()
    let codeOpening = CodeOpening()
    let repoIndex = RoomRepoIndex()
    let github = GitHubModel()
    @ObservationIgnored let activity = ActivityPoller()
    @ObservationIgnored let notifier = Notifier()
    @ObservationIgnored private var started = false
    @ObservationIgnored private var timers: [Timer] = []

    init() {
        library.prepareFirstRun()
        config = library.loadAgents()
    }

    var selectedRoom: RoomModel? { rooms.first { $0.id == selectedRoomID } }

    func start() {
        guard !started else { return }
        started = true
        runner.app = self
        reloadRooms()
        if selectedRoomID == nil { selectedRoomID = rooms.first?.id }
        notifier.onOpenRoom = { [weak self] id in
            self?.selectedRoomID = id
            NSApp.activate(ignoringOtherApps: true)
        }
        notifier.requestAuthorization()

        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.didBecomeActive() }
        }
        center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.clearUnreadForSelected() }
        }
        timers.append(Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshWorkspace()
                self?.pollActivity()
            }
        })
        // Issues and PRs while the panel is open.
        timers.append(Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshGitHubIfShown() }
        })
        // Worktrees come and go; links follow them.
        timers.append(Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.rooms.forEach { self?.repoIndex.refresh($0.config) } }
        })
        pollActivity()
        // Rooms made with the CLI, and edits to agents.json.
        timers.append(Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reloadRooms() }
        })
    }

    // MARK: Rooms

    func reloadRooms() {
        config = library.loadAgents()
        let configs = library.loadRooms()
        var next: [RoomModel] = []
        for c in configs {
            if let existing = rooms.first(where: { $0.id == c.id }) {
                if existing.config != c {
                    if existing.config.folders != c.folders { repoIndex.refresh(c) }
                    existing.config = c
                }
                next.append(existing)
            } else {
                let room = RoomModel(config: c, store: library.store(for: c.id))
                room.onNew = { [weak self, weak room] messages in
                    guard let self, let room else { return }
                    self.handleIncoming(messages, in: room)
                }
                room.start()
                repoIndex.refresh(c)
                next.append(room)
            }
        }
        for gone in rooms where !next.contains(where: { $0.id == gone.id }) { gone.stop() }
        rooms = next
        if let id = selectedRoomID, !rooms.contains(where: { $0.id == id }) { selectedRoomID = rooms.first?.id }
    }

    func createRoom(name: String, folders: [String]) {
        do {
            let room = try library.createRoom(name: name, folders: folders, agents: config)
            reloadRooms()
            selectedRoomID = room.id
        } catch {
            errorMessage = "\(error)"
        }
    }

    func saveRoom(_ room: RoomConfig) {
        do {
            try library.saveRoom(room)
            reloadRooms()
            refreshWorkspace()
        } catch {
            errorMessage = "\(error)"
        }
    }

    func addFolders(_ urls: [URL], to roomID: String) {
        guard var room = rooms.first(where: { $0.id == roomID })?.config else { return }
        for url in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let path = url.standardizedFileURL.path
            if !room.folders.contains(path) { room.folders.append(path) }
        }
        saveRoom(room)
    }

    private func selectedRoomChanged() {
        clearUnreadForSelected()
        refreshWorkspace()
        refreshGitHubIfShown()
    }

    private func didBecomeActive() {
        reloadRooms()
        clearUnreadForSelected()
        refreshWorkspace()
        codeOpening.refresh()
    }

    // MARK: Code links, GitHub

    /// The toolbar buttons: show the inspector on this tab, or hide it when it already shows it.
    func toggleInspector(_ tab: InspectorTab) {
        if showWorkspace && inspectorTab == tab {
            showWorkspace = false
        } else {
            inspectorTab = tab
            showWorkspace = true
        }
    }

    func linkDetector(for room: RoomModel) -> CodeLinkDetector { repoIndex.detector(for: room.config) }

    func linksKey(for room: RoomModel) -> String { repoIndex.signature(for: room.id) }

    func refreshGitHubIfShown(force: Bool = false) {
        guard showWorkspace, inspectorTab == .github, let room = selectedRoom else { return }
        github.refresh(room: room.config, force: force)
    }

    /// "Mention in chat": `#N` when the room has one GitHub repository, `owner/repo#N` otherwise.
    func mention(_ item: GHItem, in room: RoomModel) {
        let single = repoIndex.detector(for: room.config).soleGitHubRepo?.slug == item.slug
        room.composer.insertText(single ? "#\(item.number)" : "\(item.slug)#\(item.number)")
    }

    func open(_ item: GHItem) {
        if item.kind == .pullRequest {
            codeOpening.open(.pullRequest(repo: item.repoPath, slug: item.slug, number: item.number))
        } else {
            NSWorkspace.shared.open(item.webURL)
        }
    }

    private func pollActivity() {
        for room in rooms where room.config.activity.enabled {
            activity.poll(room: room.config, store: room.store) { [weak room] in room?.poll() }
        }
    }

    func refreshWorkspace() {
        guard showWorkspace, let room = selectedRoom else { return }
        workspace.refresh(folders: room.config.expandedFolders)
    }

    // MARK: People

    func color(for id: String) -> Color {
        if id == config.owner.id { return Color(hex: config.owner.color) }
        if let a = config.agent(id) { return Color(hex: a.color) }
        if id == Mentions.everyone { return Theme.everyoneColor }
        return Theme.systemColor
    }

    func name(for id: String) -> String { config.displayName(id) }

    func handles(in room: RoomModel) -> [String] { room.config.handles(in: config) }

    // MARK: Sending

    func send(in room: RoomModel) {
        let composer = room.composer
        let text = composer.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !composer.attachments.isEmpty else { return }
        let attachments = composer.attachments
        let replyTo = composer.replyTo?.id
        let handles = handles(in: room)
        let from = config.owner.id
        let store = room.store
        let draft = composer.text
        composer.reset()
        Task {
            let failure: String? = await Task.detached {
                do {
                    let id = ULID.make()
                    var paths: [String] = []
                    for a in attachments {
                        switch a.source {
                        case .file(let url): paths.append(try store.copyAttachment(url, messageID: id))
                        case .data(let data): paths.append(try store.writeAttachment(data, name: a.name, messageID: id))
                        }
                    }
                    try store.append(RoomMessage(id: id, from: from, text: text,
                                                 mentions: Mentions.parse(text, handles: handles),
                                                 replyTo: replyTo, attachments: paths))
                    return nil
                } catch {
                    return "\(error)"
                }
            }.value
            if let failure {
                errorMessage = "Not sent: \(failure)"
                composer.text = draft
                composer.attachments = attachments
            }
            room.poll()
        }
    }

    // MARK: Incoming

    private var windowFocused: Bool { NSApp.isActive && (NSApp.keyWindow?.isVisible ?? false) }

    private func handleIncoming(_ messages: [RoomMessage], in room: RoomModel) {
        let owner = config.owner.id
        let handles = handles(in: room)
        let looking = windowFocused && selectedRoomID == room.id
        for m in messages {
            if m.from != owner && !m.isSystem {
                if !looking { room.unread += 1 }
                let fromAgent = config.agent(m.from) != nil
                let mentionsOwner = m.effectiveMentions(handles: handles).contains(owner)
                if !looking && (fromAgent || mentionsOwner) {
                    notifier.post(title: "\(name(for: m.from)) · \(room.config.name)",
                                  body: RoomFormat.firstLine(m), roomID: room.id, messageID: m.id)
                }
            }
            wakeAgents(for: m, in: room)
        }
        updateDockBadge()
    }

    private func wakeAgents(for message: RoomMessage, in room: RoomModel) {
        let agents = AgentTriggers.agentsToWake(for: message, room: room.config, config: config)
        guard !agents.isEmpty else { return }
        let history = room.history(through: message.id)
        switch LoopGuard.decide(history: history, ownerID: config.owner.id, ownerName: config.owner.name) {
        case .run:
            for agent in agents { runner.enqueue(agentID: agent.id, roomID: room.id, trigger: message) }
        case .pause(let postNotice):
            guard postNotice else { return }
            let notice = RoomMessage(from: Sender.system, text: LoopGuard.pausedNotice(ownerName: config.owner.name),
                                     mentions: [])
            try? room.store.append(notice)
            room.poll()
        }
    }

    func clearUnreadForSelected() {
        if windowFocused, let room = selectedRoom { room.unread = 0 }
        updateDockBadge()
    }

    private func updateDockBadge() {
        let total = rooms.reduce(0) { $0 + $1.unread }
        NSApp.dockTile.badgeLabel = total > 0 ? "\(total)" : nil
    }

    func room(_ id: String) -> RoomModel? { rooms.first { $0.id == id } }
}

// MARK: - One room

@MainActor @Observable
final class RoomModel: Identifiable {
    let id: String
    var config: RoomConfig
    let store: RoomStore
    let composer = ComposerState()
    private(set) var messages: [RoomMessage] = []
    private(set) var groups: [MessageGroup] = []
    private(set) var byID: [String: RoomMessage] = [:]
    private(set) var groupOf: [String: String] = [:]
    var unread = 0

    @ObservationIgnored var onNew: (([RoomMessage]) -> Void)?
    @ObservationIgnored private let tailer: RoomTailer
    @ObservationIgnored private var watcher: FileWatcher?
    @ObservationIgnored private var loaded = false

    init(config: RoomConfig, store: RoomStore) {
        self.id = config.id
        self.config = config
        self.store = store
        self.tailer = RoomTailer(url: store.paths.messages)
    }

    func start() {
        poll()
        let w = FileWatcher(url: store.paths.messages, pollInterval: 1.0) { [weak self] in
            Task { @MainActor in self?.poll() }
        }
        w.start()
        watcher = w
    }

    func stop() { watcher?.stop(); watcher = nil }

    func poll() {
        let batch = tailer.poll()
        guard batch.reset || !batch.messages.isEmpty else {
            if !loaded { loaded = true }
            return
        }
        let fresh = batch.messages.filter { byID[$0.id] == nil }
        if batch.reset {
            var seen = Set<String>()
            messages = batch.messages.filter { seen.insert($0.id).inserted }
        } else {
            var seen = Set<String>()
            messages.append(contentsOf: fresh.filter { seen.insert($0.id).inserted })
        }
        byID = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        groups = MessageGrouping.groups(messages)
        var map: [String: String] = [:]
        for g in groups { for m in g.messages { map[m.id] = g.id } }
        groupOf = map
        if loaded, !fresh.isEmpty { onNew?(fresh) }
        loaded = true
    }

    /// The chat up to and including `id`.
    func history(through id: String) -> [RoomMessage] {
        guard let i = messages.firstIndex(where: { $0.id == id }) else { return messages }
        return Array(messages[...i])
    }
}

// MARK: - Agent runner

/// Runs CLI agents: one job at a time per agent and room, the rest queued.
@MainActor @Observable
final class AgentRunner {
    struct Key: Hashable { var room: String; var agent: String }

    private(set) var running: Set<Key> = []
    private(set) var queues: [Key: [RoomMessage]] = [:]
    @ObservationIgnored weak var app: AppModel?

    func isThinking(room: String, agent: String) -> Bool { running.contains(Key(room: room, agent: agent)) }
    func queued(room: String, agent: String) -> Int { queues[Key(room: room, agent: agent)]?.count ?? 0 }

    func thinkingAgents(in room: String) -> [String] {
        running.filter { $0.room == room }.map(\.agent).sorted()
    }

    func enqueue(agentID: String, roomID: String, trigger: RoomMessage) {
        let key = Key(room: roomID, agent: agentID)
        queues[key, default: []].append(trigger)
        startNext(key)
    }

    private func startNext(_ key: Key) {
        guard !running.contains(key), var queue = queues[key], !queue.isEmpty else { return }
        let trigger = queue.removeFirst()
        queues[key] = queue.isEmpty ? nil : queue
        guard let app, let room = app.room(key.room), let agent = app.config.agent(key.agent),
              room.config.isEnabled(agent), room.config.mode(of: agent) == .cli
        else { startNext(key); return }

        running.insert(key)
        let job = AgentJob(agent: agent, room: room.config, config: app.config,
                           history: room.history(through: trigger.id), trigger: trigger)
        let library = app.library
        let store = room.store
        Task {
            let posts = await Task.detached { await job.run(library: library, executor: SystemExecutor()) }.value
            do {
                try store.append(posts)
            } catch {
                app.errorMessage = "Couldn't save \(agent.name)'s reply: \(error)"
            }
            room.poll()
            running.remove(key)
            startNext(key)
        }
    }
}

// MARK: - Workspace (git) panel

@MainActor @Observable
final class WorkspaceModel {
    private(set) var infos: [String: FolderGitInfo] = [:]
    private(set) var refreshing: Set<String> = []
    private(set) var lastRefresh: Date?

    func refresh(folders: [String]) {
        for folder in folders where !refreshing.contains(folder) {
            refreshing.insert(folder)
            Task {
                let info = await Task.detached { GitInspector.inspect(folder: folder) }.value
                infos[folder] = info
                refreshing.remove(folder)
                lastRefresh = Date()
            }
        }
    }
}

// MARK: - Composer state

struct PendingAttachment: Identifiable, Sendable {
    enum Source: Sendable { case file(URL), data(Data) }
    let id = UUID()
    var source: Source
    var name: String
    var isImage: Bool { Finder.isImage(name) }
    var isFolder: Bool {
        if case .file(let url) = source { return url.hasDirectoryPath }
        return false
    }

    var previewPath: String? {
        if case .file(let url) = source { return url.path }
        return nil
    }
}

@MainActor @Observable
final class ComposerState {
    var text = ""
    var attachments: [PendingAttachment] = []
    var replyTo: RoomMessage?
    var mentionQuery: String?
    var mentionRange = NSRange(location: NSNotFound, length: 0)
    var mentionIndex = 0
    var height: CGFloat = 20
    @ObservationIgnored weak var textView: NSTextView?
    @ObservationIgnored var suppressMention = false

    func reset() {
        text = ""
        attachments = []
        replyTo = nil
        mentionQuery = nil
    }

    func candidates(from handles: [String]) -> [String] {
        guard let q = mentionQuery else { return [] }
        return handles.filter { q.isEmpty || $0.hasPrefix(q) }
    }

    /// Replaces the `@query` being typed (or inserts at the caret) with `@handle `.
    func insertMention(_ handle: String) {
        guard let tv = textView else {
            text += (text.isEmpty || text.hasSuffix(" ") ? "" : " ") + "@\(handle) "
            return
        }
        if mentionQuery != nil, mentionRange.location != NSNotFound {
            tv.insertText("@\(handle) ", replacementRange: mentionRange)
        } else {
            let sel = tv.selectedRange()
            let ns = tv.string as NSString
            var prefix = ""
            if sel.location > 0, sel.location <= ns.length {
                let prev = ns.character(at: sel.location - 1)
                if let s = UnicodeScalar(prev), !CharacterSet.whitespacesAndNewlines.contains(s) { prefix = " " }
            }
            tv.insertText("\(prefix)@\(handle) ", replacementRange: sel)
        }
        mentionQuery = nil
        focus()
    }

    /// Inserts `text` at the caret (with a space before it when it would touch a word).
    func insertText(_ text: String) {
        guard let tv = textView else {
            self.text += (self.text.isEmpty || self.text.hasSuffix(" ") ? "" : " ") + text + " "
            return
        }
        let sel = tv.selectedRange()
        let ns = tv.string as NSString
        var prefix = ""
        if sel.location > 0, sel.location <= ns.length,
           let s = UnicodeScalar(ns.character(at: sel.location - 1)),
           !CharacterSet.whitespacesAndNewlines.contains(s) { prefix = " " }
        tv.insertText("\(prefix)\(text) ", replacementRange: sel)
        focus()
    }

    func addFiles(_ urls: [URL]) {
        for url in urls where url.isFileURL {
            attachments.append(PendingAttachment(source: .file(url), name: url.lastPathComponent))
        }
    }

    func addImage(_ png: Data) {
        let stamp = Timestamp.format(Date()).prefix(19).replacingOccurrences(of: ":", with: "")
        attachments.append(PendingAttachment(source: .data(png), name: "pasted-\(stamp).png"))
    }

    func focus() {
        guard let tv = textView else { return }
        tv.window?.makeFirstResponder(tv)
    }
}

// MARK: - Notifications

@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    var onOpenRoom: ((String) -> Void)?

    /// UNUserNotificationCenter needs a real app bundle; `swift run` has none.
    private var available: Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundlePath.hasSuffix(".app")
    }

    func requestAuthorization() {
        guard available else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func post(title: String, body: String, roomID: String, messageID: String) {
        guard available else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.threadIdentifier = roomID
        content.userInfo = ["room": roomID]
        let request = UNNotificationRequest(identifier: messageID, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let room = response.notification.request.content.userInfo["room"] as? String
        await MainActor.run {
            if let room { self.onOpenRoom?(room) }
        }
    }
}
