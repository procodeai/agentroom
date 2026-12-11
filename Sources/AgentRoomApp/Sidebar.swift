import AgentRoomCore
import AppKit
import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selectedRoomID) {
            Section {
                ForEach(model.rooms) { room in
                    RoomRow(room: room)
                        .tag(room.id)
                        .contextMenu {
                            Button("Room Settings…") { model.editingRoom = room.config }
                            Button("Copy Room ID") { Finder.copy(room.id) }
                            Button("Show Chat File in Finder") { Finder.reveal(room.store.paths.messages.path) }
                        }
                        .dropDestination(for: URL.self) { urls, _ in
                            let folders = urls.filter { $0.hasDirectoryPath }
                            guard !folders.isEmpty else { return false }
                            model.addFolders(folders, to: room.id)
                            return true
                        }
                }
            } header: {
                HStack {
                    Text("Rooms")
                    Spacer()
                    Button { model.showNewRoom = true } label: { Image(systemName: "plus") }
                        .buttonStyle(.borderless)
                        .help("New room (⇧⌘N)")
                }
            }

            if let room = model.selectedRoom {
                Section("People") {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        VStack(alignment: .leading, spacing: 2) {
                            PersonRow(id: model.config.owner.id, room: room, now: context.date)
                            ForEach(room.config.participants(in: model.config)) { agent in
                                PersonRow(id: agent.id, room: room, now: context.date)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if model.rooms.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "bubble.left.and.bubble.right").font(.largeTitle).foregroundStyle(.tertiary)
                    Button("New Room") { model.showNewRoom = true }
                }
            }
        }
    }
}

struct RoomRow: View {
    let room: RoomModel
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "number")
                .foregroundStyle(.secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(room.config.name).lineLimit(1)
                if !room.config.folders.isEmpty {
                    Text(room.config.folders.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if !model.runner.thinkingAgents(in: room.id).isEmpty {
                ProgressView().controlSize(.mini)
            }
            if room.unread > 0 {
                Text("\(room.unread)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.accentColor))
            }
        }
        .padding(.vertical, 2)
    }
}

struct PersonRow: View {
    let id: String
    let room: RoomModel
    let now: Date
    @Environment(AppModel.self) private var model
    @State private var hovering = false

    var body: some View {
        let status = self.status
        Button {
            room.composer.insertMention(id)
        } label: {
            HStack(spacing: 9) {
                Avatar(name: model.name(for: id), color: model.color(for: id), size: 26)
                    .overlay(alignment: .bottomTrailing) {
                        Circle()
                            .fill(status.dot)
                            .frame(width: 9, height: 9)
                            .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                            .offset(x: 2, y: 2)
                    }
                VStack(alignment: .leading, spacing: 0) {
                    Text(model.name(for: id)).lineLimit(1)
                    HStack(spacing: 4) {
                        if status.busy { ProgressView().controlSize(.mini) }
                        Text(status.text).lineLimit(1)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if hovering && id != model.config.owner.id {
                    Text("@").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(id == model.config.owner.id ? "You" : "Mention @\(id)")
    }

    private var status: (text: String, dot: Color, busy: Bool) {
        if id == model.config.owner.id { return ("you", .green, false) }
        guard let agent = model.config.agent(id) else { return ("", .gray, false) }
        if room.config.mode(of: agent) == .cli {
            if model.runner.isThinking(room: room.id, agent: id) {
                let q = model.runner.queued(room: room.id, agent: id)
                return ("thinking…" + (q > 0 ? " +\(q)" : ""), .orange, true)
            }
            return ("idle · \(agent.role)", .green, false)
        }
        if Presence.isAway(agentID: id, messages: room.messages, handles: model.handles(in: room), now: now) {
            return ("away", .gray, false)
        }
        return ("idle · \(agent.role)", .green, false)
    }
}
