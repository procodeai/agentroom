import AgentRoomCore
import AppKit
import SwiftUI

/// Folders for a room: add with the open panel or by dropping folders, remove with the minus.
struct FolderListEditor: View {
    @Binding var folders: [String]
    @State private var targeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if folders.isEmpty {
                Text("No folders yet. Agents get read access to the folders and their git worktrees.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            ForEach(folders, id: \.self) { folder in
                HStack(spacing: 8) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: folder)).resizable().frame(width: 18, height: 18)
                    VStack(alignment: .leading, spacing: 0) {
                        Text((folder as NSString).lastPathComponent)
                        Text(PathText.abbreviate(folder)).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    Button { folders.removeAll { $0 == folder } } label: { Image(systemName: "minus.circle.fill") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Remove folder")
                }
            }
            HStack {
                Button("Add Folder…", action: pick)
                Text("or drop folders here").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 8).strokeBorder(targeted ? Color.accentColor : .clear, lineWidth: 2))
        .dropDestination(for: URL.self) { urls, _ in
            let dirs = urls.filter(\.hasDirectoryPath).map { $0.standardizedFileURL.path }
            for d in dirs where !folders.contains(d) { folders.append(d) }
            return !dirs.isEmpty
        } isTargeted: { targeted = $0 }
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            let p = url.standardizedFileURL.path
            if !folders.contains(p) { folders.append(p) }
        }
    }
}

struct NewRoomSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var folders: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text("e.g. Website redesign"))
                }
                Section("Folders") {
                    FolderListEditor(folders: $folders)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create Room") {
                    model.createRoom(name: name, folders: folders)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(16)
        }
        .frame(width: 480, height: 420)
        .navigationTitle("New Room")
    }
}

struct RoomSettingsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var room: RoomConfig
    @State private var prefixesText = ""
    @State private var mutedText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $room.name)
                    LabeledContent("Room ID") { Text(room.id).textSelection(.enabled).foregroundStyle(.secondary) }
                }
                Section("Folders") {
                    FolderListEditor(folders: $room.folders)
                }
                Section("Participants") {
                    ForEach(model.config.activeAgents) { agent in
                        VStack(alignment: .leading, spacing: 4) {
                            Toggle(isOn: enabled(agent)) {
                                HStack(spacing: 8) {
                                    Avatar(name: agent.name, color: Color(hex: agent.color), size: 22)
                                    VStack(alignment: .leading, spacing: 0) {
                                        Text(agent.name)
                                        Text(agent.role).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            if agent.kind == .external && agent.hasCLI && room.isEnabled(agent) {
                                Toggle("Answer with its CLI when no session is watching", isOn: usesCLI(agent))
                                    .font(.callout)
                                    .padding(.leading, 30)
                                    .help("Runs \((agent.command ?? "") as String) for each mention in this room")
                            }
                        }
                    }
                }
                Section {
                    Toggle("Show GitHub activity", isOn: $room.activity.enabled)
                    if room.activity.enabled {
                        TextField("Only comments starting with", text: $prefixesText, prompt: Text("all comments"))
                        TextField("Mute authors", text: $mutedText, prompt: Text("none"))
                    }
                } header: {
                    Text("GitHub activity")
                } footer: {
                    Text("New issue and PR comments in the room's GitHub repositories appear as system lines, checked every minute. Comma-separated lists. They never wake an agent.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section {
                    Toggle("Agents may edit files", isOn: $room.agentsMayEditFiles)
                } footer: {
                    Text(room.agentsMayEditFiles
                         ? "CLI agents run in their edit mode (for example agy --mode accept-edits), with the same allow-list. Permission checks are never skipped."
                         : "CLI agents run read-only (plan mode with a read-only allow-list).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            HStack {
                Button("Show Room Folder") { Finder.reveal(model.library.home.roomDir(room.id).path) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    room.name = room.name.trimmingCharacters(in: .whitespaces)
                    room.activity.prefixes = Self.items(prefixesText)
                    room.activity.mutedAuthors = Self.items(mutedText)
                    model.saveRoom(room)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(room.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(16)
        }
        .frame(width: 520, height: 680)
        .onAppear {
            prefixesText = room.activity.prefixes.joined(separator: ", ")
            mutedText = room.activity.mutedAuthors.joined(separator: ", ")
        }
    }

    /// A comma-separated field → its items.
    private static func items(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private func enabled(_ agent: AgentDefinition) -> Binding<Bool> {
        Binding(
            get: { room.isEnabled(agent) },
            set: { on in
                var s = room.agents[agent.id] ?? RoomAgentSettings(enabled: true)
                s.enabled = on
                room.agents[agent.id] = s
            }
        )
    }

    private func usesCLI(_ agent: AgentDefinition) -> Binding<Bool> {
        Binding(
            get: { room.mode(of: agent) == .cli },
            set: { on in
                var s = room.agents[agent.id] ?? RoomAgentSettings(enabled: true)
                s.mode = on ? .cli : nil
                room.agents[agent.id] = s
            }
        )
    }
}
