import AgentRoomCore
import AppKit
import SwiftUI

@main
struct AgentRoomApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("AgentRoom", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 760, minHeight: 480)
                .task { model.start() }
        }
        .defaultSize(width: 1120, height: 760)

        Settings {
            AppSettingsView()
                .environment(model)
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("New Room…") { model.showNewRoom = true }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Room Settings…") { model.editingRoom = model.selectedRoom?.config }
                    .keyboardShortcut(",", modifiers: [.command, .shift])
                    .disabled(model.selectedRoom == nil)
            }
            CommandGroup(after: .sidebar) {
                Button(model.showWorkspace && model.inspectorTab == .workspace ? "Hide Workspace" : "Show Workspace") {
                    model.toggleInspector(.workspace)
                }
                .keyboardShortcut("0", modifiers: [.command, .option])
                Button(model.showWorkspace && model.inspectorTab == .github ? "Hide Issues & PRs" : "Show Issues & PRs") {
                    model.toggleInspector(.github)
                }
                .keyboardShortcut("9", modifiers: [.command, .option])
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var snapshotSignal: DispatchSourceSignal?
    /// Set by the window; reopens it when the Dock icon is clicked after the window was closed.
    @MainActor static var openMainWindow: (() -> Void)?

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag, let open = AppDelegate.openMainWindow {
            open()
            return false
        }
        return true
    }

    /// Keep running with the window closed: agents still answer and notifications still come.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        setUpSnapshots()
    }

    /// `AGENTROOM_SNAPSHOT=<file.png>`: the app draws its own window into that file a few seconds
    /// after launch and again on each SIGUSR1. Screenshots without Screen Recording permission.
    private func setUpSnapshots() {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["AGENTROOM_SNAPSHOT"], !path.isEmpty else { return }
        let delay = Double(env["AGENTROOM_SNAPSHOT_DELAY"] ?? "") ?? 3
        // AGENTROOM_SNAPSHOT_SIZE=<width>x<height> sizes the window first (points).
        if let size = env["AGENTROOM_SNAPSHOT_SIZE"]?.split(separator: "x").compactMap({ Double($0) }), size.count == 2 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                NSApp.windows.filter { $0.isVisible && $0.frame.width > 300 }.first?
                    .setContentSize(NSSize(width: size[0], height: size[1]))
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { WindowSnapshot.write(to: path) }
        signal(SIGUSR1, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { WindowSnapshot.write(to: path) } }
        source.resume()
        snapshotSignal = source
    }
}

@MainActor
enum WindowSnapshot {
    static func write(to path: String) {
        guard let window = NSApp.windows.filter({ $0.isVisible && $0.frame.width > 300 })
                .max(by: { $0.frame.width < $1.frame.width }),
              let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
        } detail: {
            if let room = model.selectedRoom {
                ChatView(room: room)
                    .id(room.id)
                    .navigationTitle(room.config.name)
                    .navigationSubtitle(subtitle(room))
            } else {
                ContentUnavailableView {
                    Label("No room", systemImage: "bubble.left.and.bubble.right")
                } description: {
                    Text("A room is a group chat with your agents, over a set of folders.")
                } actions: {
                    Button("New Room") { model.showNewRoom = true }
                }
                .navigationTitle("AgentRoom")
            }
        }
        .inspector(isPresented: $model.showWorkspace) {
            VStack(spacing: 0) {
                Picker("", selection: $model.inspectorTab) {
                    ForEach(InspectorTab.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 12)
                .padding(.top, 10)
                if let room = model.selectedRoom {
                    switch model.inspectorTab {
                    case .workspace: WorkspacePanel(room: room)
                    case .github: GitHubPanelContainer(room: room)
                    }
                } else {
                    Text("No room").foregroundStyle(.secondary).frame(maxHeight: .infinity)
                }
            }
            .inspectorColumnWidth(min: 250, ideal: 320, max: 460)
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { model.editingRoom = model.selectedRoom?.config } label: {
                    Label("Room Settings", systemImage: "slider.horizontal.3")
                }
                .help("Room settings: folders, participants, permissions")
                .disabled(model.selectedRoom == nil)
                Button { model.toggleInspector(.workspace) } label: {
                    Label("Workspace", systemImage: "sidebar.right")
                }
                .help("Show the room's folders, worktrees and git status")
                Button { model.toggleInspector(.github) } label: {
                    Label("Issues & PRs", systemImage: "arrow.triangle.pull")
                }
                .help("Open issues and pull requests of the room's GitHub repositories")
            }
        }
        .onAppear { AppDelegate.openMainWindow = { openWindow(id: "main") } }
        .sheet(isPresented: $model.showNewRoom) { NewRoomSheet() }
        .sheet(item: $model.editingRoom) { RoomSettingsSheet(room: $0) }
    }

    private func subtitle(_ room: RoomModel) -> String {
        let thinking = model.runner.thinkingAgents(in: room.id).map(model.name(for:))
        if !thinking.isEmpty { return thinking.joined(separator: ", ") + " thinking…" }
        var parts = [room.config.participants(in: model.config).map(\.name).joined(separator: ", ")]
        if !room.config.folders.isEmpty {
            parts.append("\(room.config.folders.count) folder\(room.config.folders.count == 1 ? "" : "s")")
        }
        if room.config.agentsMayEditFiles { parts.append("agents may edit") }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
