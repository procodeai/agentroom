import AgentRoomCore
import AppKit
import SwiftUI

private struct BottomEdgeKey: PreferenceKey {
    static let defaultValue: CGFloat = .infinity
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct ChatView: View {
    let room: RoomModel
    @Environment(AppModel.self) private var model
    @State private var atBottom = true
    @State private var unseenBelow = false
    @State private var highlighted: String?
    @State private var dropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { outer in
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 0) {
                            LazyVStack(alignment: .leading, spacing: 12) {
                                ForEach(room.groups) { group in
                                    MessageGroupView(group: group, room: room, highlighted: highlighted) { target in
                                        jump(to: target, proxy: proxy)
                                    }
                                    .id(group.id)
                                }
                                ForEach(model.runner.thinkingAgents(in: room.id), id: \.self) { agent in
                                    ThinkingRow(agentID: agent, queued: model.runner.queued(room: room.id, agent: agent))
                                }
                            }
                            .padding(.horizontal, 18)
                            .padding(.top, 14)
                            .padding(.bottom, 6)
                            Color.clear
                                .frame(height: 1)
                                .id("bottom")
                                .background(GeometryReader { g in
                                    Color.clear.preference(key: BottomEdgeKey.self,
                                                           value: g.frame(in: .named("chat")).maxY)
                                })
                        }
                    }
                    .coordinateSpace(name: "chat")
                    .defaultScrollAnchor(.bottom)
                    .onPreferenceChange(BottomEdgeKey.self) { maxY in
                        let bottom = maxY <= outer.size.height + 48
                        Task { @MainActor in
                            if atBottom != bottom { atBottom = bottom }
                            if bottom, unseenBelow { unseenBelow = false }
                        }
                    }
                    .onAppear {
                        proxy.scrollTo("bottom", anchor: .bottom)
                        DispatchQueue.main.async { proxy.scrollTo("bottom", anchor: .bottom) }
                    }
                    .onChange(of: room.messages.last?.id) { _, _ in
                        let mine = room.messages.last?.from == model.config.owner.id
                        if atBottom || mine {
                            withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("bottom", anchor: .bottom) }
                        } else {
                            unseenBelow = true
                        }
                    }
                    .onChange(of: model.runner.thinkingAgents(in: room.id)) { _, _ in
                        if atBottom { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) } }
                    }
                    .overlay(alignment: .bottom) {
                        if unseenBelow && !atBottom {
                            Button {
                                withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo("bottom", anchor: .bottom) }
                                unseenBelow = false
                            } label: {
                                Label("New messages", systemImage: "arrow.down")
                                    .font(.callout.weight(.medium))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .background(.regularMaterial, in: Capsule())
                                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1)))
                                    .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
                            }
                            .buttonStyle(.plain)
                            .padding(.bottom, 12)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                    .animation(.easeOut(duration: 0.2), value: unseenBelow && !atBottom)
                }
            }
            .overlay {
                if dropTargeted {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6]))
                        .background(Color.accentColor.opacity(0.06))
                        .overlay(Label("Drop to attach", systemImage: "paperclip").font(.title3))
                        .padding(8)
                        .allowsHitTesting(false)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                let files = urls.filter(\.isFileURL)
                guard !files.isEmpty else { return false }
                room.composer.addFiles(files)
                room.composer.focus()
                return true
            } isTargeted: { dropTargeted = $0 }

            ComposerView(room: room)
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(0.35))
        .environment(\.openURL, OpenURLAction { url in
            if url.scheme == CodeLinkURL.scheme {
                guard let target = CodeLinkURL.target(from: url),
                      model.linkDetector(for: room).allows(target) else { return .discarded }
                model.codeOpening.open(target)
                return .handled
            }
            switch LinkPolicy.action(for: url) {
            case .open: return .systemAction
            case .reveal:
                Finder.reveal(url.path)
                return .handled
            case .block: return .discarded
            }
        })
    }

    private func jump(to messageID: String, proxy: ScrollViewProxy) {
        guard let group = room.groupOf[messageID] else { return }
        withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(group, anchor: .center) }
        highlighted = messageID
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            if highlighted == messageID { withAnimation { highlighted = nil } }
        }
    }
}

// MARK: - Groups and bubbles

struct MessageGroupView: View {
    let group: MessageGroup
    let room: RoomModel
    let highlighted: String?
    let onJump: (String) -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let day = group.dayHeader { DaySeparator(day: day) }
            if group.from == Sender.system {
                ForEach(group.messages) { SystemRow(message: $0, room: room) }
            } else if group.from == model.config.owner.id {
                ownGroup
            } else {
                otherGroup
            }
        }
    }

    private var ownGroup: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(Timestamp.clock(group.messages[0].ts))
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .padding(.trailing, 4)
            ForEach(group.messages) { m in
                Bubble(message: m, room: room, color: model.color(for: m.from), isOwn: true,
                       highlighted: highlighted == m.id, onJump: onJump)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 80)
    }

    private var otherGroup: some View {
        HStack(alignment: .top, spacing: 10) {
            Avatar(name: model.name(for: group.from), color: model.color(for: group.from), size: 30)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(model.name(for: group.from))
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(model.color(for: group.from))
                    if let role = model.config.agent(group.from)?.role {
                        Text(role).font(.caption).foregroundStyle(.tertiary)
                    }
                    Text(Timestamp.clock(group.messages[0].ts))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                ForEach(group.messages) { m in
                    Bubble(message: m, room: room, color: model.color(for: m.from), isOwn: false,
                           highlighted: highlighted == m.id, onJump: onJump)
                }
            }
            Spacer(minLength: 60)
        }
    }
}

struct Bubble: View {
    let message: RoomMessage
    let room: RoomModel
    let color: Color
    let isOwn: Bool
    let highlighted: Bool
    let onJump: (String) -> Void
    @Environment(AppModel.self) private var model
    @State private var hovering = false

    var body: some View {
        let handles = model.handles(in: room)
        VStack(alignment: .leading, spacing: 6) {
            if let replyID = message.replyTo, let target = room.byID[replyID] {
                ReplyQuote(target: target) { onJump(replyID) }
            }
            if !message.text.isEmpty {
                MarkdownView(blocks: MarkdownRenderer.blocks(for: message, handles: handles, color: model.color(for:),
                                                             links: model.linkDetector(for: room),
                                                             linksKey: model.linksKey(for: room)),
                             accent: color)
            }
            if !message.attachments.isEmpty {
                AttachmentsView(paths: message.attachments)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: Theme.bubbleRadius, style: .continuous)
                .fill(color.opacity(isOwn ? 0.20 : 0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.bubbleRadius, style: .continuous)
                .strokeBorder(highlighted ? color : color.opacity(0.16), lineWidth: highlighted ? 2 : 0.5)
        )
        .overlay(alignment: isOwn ? .topLeading : .topTrailing) {
            if hovering {
                Button {
                    room.composer.replyTo = message
                    room.composer.focus()
                } label: {
                    Image(systemName: "arrowshape.turn.up.left.fill")
                        .font(.caption)
                        .padding(6)
                        .background(.regularMaterial, in: Circle())
                }
                .buttonStyle(.plain)
                .help("Reply")
                .offset(x: isOwn ? -30 : 30, y: 0)
            }
        }
        .onHover { hovering = $0 }
        .frame(maxWidth: Theme.maxBubbleWidth, alignment: isOwn ? .trailing : .leading)
        .contextMenu {
            Button("Reply") { room.composer.replyTo = message; room.composer.focus() }
            Button("Copy Text") { Finder.copy(message.text) }
            Button("Copy Message ID") { Finder.copy(message.id) }
            if !message.attachments.isEmpty {
                Divider()
                ForEach(message.attachments, id: \.self) { path in
                    Button("Show \((path as NSString).lastPathComponent) in Finder") { Finder.reveal(path) }
                }
            }
        }
        .id(message.id)
    }
}

struct ReplyQuote: View {
    let target: RoomMessage
    let onTap: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 1.5).fill(model.color(for: target.from)).frame(width: 3, height: 16)
                Text(model.name(for: target.from)).font(.caption.weight(.semibold))
                    .foregroundStyle(model.color(for: target.from))
                Text(RoomFormat.firstLine(target)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .help("Show the message this replies to")
    }
}

struct SystemRow: View {
    let message: RoomMessage
    let room: RoomModel
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.caption2)
            Text(MarkdownRenderer.systemText(for: message, links: model.linkDetector(for: room),
                                             linksKey: model.linksKey(for: room)))
                .font(.caption)
            Text(Timestamp.clock(message.ts)).font(.caption2).foregroundStyle(.tertiary)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
        .frame(maxWidth: .infinity)
        .textSelection(.enabled)
        .id(message.id)
    }

    private var icon: String {
        if message.text.hasPrefix("Paused") { return "pause.circle" }
        if message.text.contains("://github.com/") { return "bubble.left.and.text.bubble.right" }
        if message.text.contains("couldn't") || message.text.contains("denied") || message.text.contains("no reply") {
            return "exclamationmark.triangle"
        }
        return "info.circle"
    }
}

struct DaySeparator: View {
    let day: Date

    var body: some View {
        HStack(spacing: 10) {
            line
            Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            line
        }
        .padding(.vertical, 4)
    }

    private var line: some View { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1) }

    private var label: String {
        let cal = Calendar.current
        if cal.isDateInToday(day) { return "Today" }
        if cal.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).day().month(.abbreviated))
    }
}

struct ThinkingRow: View {
    let agentID: String
    let queued: Int
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Avatar(name: model.name(for: agentID), color: model.color(for: agentID), size: 30)
            HStack(spacing: 8) {
                TypingDots(color: model.color(for: agentID))
                Text("\(model.name(for: agentID)) is thinking…" + (queued > 0 ? "  +\(queued) queued" : ""))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: Theme.bubbleRadius, style: .continuous)
                .fill(model.color(for: agentID).opacity(0.08)))
            Spacer()
        }
        .transition(.opacity)
    }
}

struct TypingDots: View {
    let color: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.12)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 4) {
                ForEach(0..<3) { i in
                    Circle()
                        .fill(color)
                        .frame(width: 6, height: 6)
                        .opacity(0.35 + 0.65 * max(0, sin(t * 4 - Double(i) * 0.8)))
                }
            }
        }
    }
}

// MARK: - Attachments

struct AttachmentsView: View {
    let paths: [String]

    var body: some View {
        let images = paths.filter(Finder.isImage)
        let files = paths.filter { !Finder.isImage($0) }
        VStack(alignment: .leading, spacing: 6) {
            if !images.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(images, id: \.self) { ThumbnailView(path: $0) }
                }
            }
            if !files.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(files, id: \.self) { FileChip(path: $0) }
                }
            }
        }
    }
}

struct ThumbnailView: View {
    let path: String
    @State private var image: NSImage?
    @State private var missing = false

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 280, maxHeight: 210)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
            } else if missing {
                FileChip(path: path)
            } else {
                RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06))
                    .frame(width: 160, height: 110)
                    .overlay(ProgressView().controlSize(.small))
            }
        }
        .onTapGesture { Finder.open(path) }
        .help((path as NSString).lastPathComponent)
        .contextMenu {
            Button("Open") { Finder.open(path) }
            Button("Show in Finder") { Finder.reveal(path) }
            Button("Copy Path") { Finder.copy(path) }
        }
        .task(id: path) {
            image = await Thumbnails.shared.load(path)
            missing = image == nil
        }
    }
}

struct FileChip: View {
    let path: String

    var body: some View {
        let exists = FileManager.default.fileExists(atPath: path)
        Button { Finder.open(path) } label: {
            HStack(spacing: 6) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                    .resizable()
                    .frame(width: 18, height: 18)
                Text(displayName)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .strikethrough(!exists)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.primary.opacity(0.07)))
        }
        .buttonStyle(.plain)
        .help(exists ? path : "Missing: \(path)")
        .contextMenu {
            Button("Open") { Finder.open(path) }
            Button("Show in Finder") { Finder.reveal(path) }
            Button("Copy Path") { Finder.copy(path) }
        }
    }

    /// Attachments are stored as `<message-id>-<name>`; show the name.
    private var displayName: String {
        let name = (path as NSString).lastPathComponent
        if name.count > 27, name.dropFirst(26).first == "-" { return String(name.dropFirst(27)) }
        return name
    }
}

@MainActor
final class Thumbnails {
    static let shared = Thumbnails()
    private var cache: [String: NSImage] = [:]

    private struct Box: @unchecked Sendable { let image: CGImage? }

    func load(_ path: String) async -> NSImage? {
        if let hit = cache[path] { return hit }
        let box = await Task.detached(priority: .utility) { () -> Box in
            let url = URL(fileURLWithPath: path) as CFURL
            guard let src = CGImageSourceCreateWithURL(url, nil) else { return Box(image: nil) }
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 640,
            ]
            return Box(image: CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary))
        }.value
        guard let cg = box.image else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / 2, height: CGFloat(cg.height) / 2))
        cache[path] = image
        return image
    }
}
