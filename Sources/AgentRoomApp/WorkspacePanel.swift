import AgentRoomCore
import AppKit
import SwiftUI

/// Read-only view of the room's folders and their git worktrees.
struct WorkspacePanel: View {
    let room: RoomModel
    @Environment(AppModel.self) private var model

    var body: some View {
        let workspace = model.workspace
        VStack(spacing: 0) {
            HStack {
                Text("Workspace").font(.headline)
                Spacer()
                if !workspace.refreshing.isEmpty {
                    ProgressView().controlSize(.small)
                } else if let last = workspace.lastRefresh {
                    Text(last, format: .dateTime.hour().minute()).font(.caption).foregroundStyle(.tertiary)
                }
                Button { model.refreshWorkspace() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .help("Refresh git status")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            Divider()
            if room.config.folders.isEmpty {
                VStack(spacing: 8) {
                    Text("No folders").foregroundStyle(.secondary)
                    Button("Room Settings…") { model.editingRoom = room.config }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(room.config.expandedFolders, id: \.self) { folder in
                        Section {
                            if let info = workspace.infos[folder] {
                                if !info.exists {
                                    Label("Folder not found", systemImage: "exclamationmark.triangle")
                                        .foregroundStyle(.orange)
                                } else if !info.isRepo {
                                    Text("Not a git repository").font(.callout).foregroundStyle(.secondary)
                                } else {
                                    ForEach(info.worktrees) { wt in
                                        WorktreeRow(worktree: wt, isFolder: wt.path == info.repoRoot)
                                    }
                                }
                            } else {
                                HStack { ProgressView().controlSize(.small); Text("Reading git…").foregroundStyle(.secondary) }
                            }
                        } header: {
                            FolderHeader(path: folder)
                        }
                    }
                }
                .listStyle(.sidebar)
            }
        }
        .onAppear { model.refreshWorkspace() }
    }
}

private struct FolderHeader: View {
    let path: String
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "folder.fill").foregroundStyle(.secondary)
            Text((path as NSString).lastPathComponent).font(.callout.weight(.semibold)).foregroundStyle(.primary)
            Spacer()
            OpenInCanorynButton(path: path, visible: hovering)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(path)
        .contextMenu { PathMenu(path: path) }
    }
}

/// The hover button on a folder or worktree row: "Open in Canoryn". Absent without Canoryn.
private struct OpenInCanorynButton: View {
    let path: String
    let visible: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.codeOpening.canorynInstalled {
            Button { model.codeOpening.openFolderInCanoryn(path) } label: {
                Image(systemName: "chevron.left.forwardslash.chevron.right").font(.caption)
            }
            .buttonStyle(.borderless)
            .help("Open in Canoryn")
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
        }
    }
}

private struct WorktreeRow: View {
    let worktree: WorktreeInfo
    let isFolder: Bool
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: worktree.branch == nil ? "smallcircle.filled.circle" : "arrow.triangle.branch")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(worktree.branchLabel)
                    .font(.callout.weight(isFolder ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if let dirty = worktree.dirty, dirty > 0 {
                    Text("\(dirty)")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.orange.opacity(0.15)))
                        .help("\(dirty) changed file\(dirty == 1 ? "" : "s")")
                }
                if let ahead = worktree.ahead, ahead > 0 {
                    Text("↑\(ahead)").font(.caption.monospacedDigit()).foregroundStyle(.green)
                        .help("\(ahead) commit\(ahead == 1 ? "" : "s") ahead of upstream")
                }
                if let behind = worktree.behind, behind > 0 {
                    Text("↓\(behind)").font(.caption.monospacedDigit()).foregroundStyle(.blue)
                        .help("\(behind) commit\(behind == 1 ? "" : "s") behind upstream")
                }
                if worktree.dirty == 0, (worktree.ahead ?? 0) == 0, (worktree.behind ?? 0) == 0 {
                    Image(systemName: "checkmark").font(.caption2).foregroundStyle(.tertiary)
                }
                OpenInCanorynButton(path: worktree.path, visible: hovering)
            }
            Text(PathText.abbreviate(worktree.path))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(worktree.path)
        .contextMenu { PathMenu(path: worktree.path) }
    }
}

private struct PathMenu: View {
    let path: String
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.codeOpening.canorynInstalled {
            Button("Open in Canoryn") { model.codeOpening.openFolderInCanoryn(path) }
            Button("Review Changes in Canoryn") { model.codeOpening.reviewInCanoryn(path) }
            Divider()
        }
        Button("Reveal in Finder") { Finder.reveal(path) }
        Button("Copy Path") { Finder.copy(path) }
        Button("Open in Terminal") { Finder.openInTerminal(path) }
    }
}
