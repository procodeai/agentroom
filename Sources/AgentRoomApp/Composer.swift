import AgentRoomCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ComposerView: View {
    let room: RoomModel
    @Environment(AppModel.self) private var model

    private var composer: ComposerState { room.composer }

    var body: some View {
        let handles = model.handles(in: room)
        let candidates = composer.candidates(from: handles)
        VStack(alignment: .leading, spacing: 8) {
            if let reply = composer.replyTo {
                HStack(spacing: 8) {
                    Image(systemName: "arrowshape.turn.up.left").foregroundStyle(.secondary)
                    Text("Replying to").foregroundStyle(.secondary)
                    Text(model.name(for: reply.from)).fontWeight(.semibold).foregroundStyle(model.color(for: reply.from))
                    Text(RoomFormat.firstLine(reply)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Button { composer.replyTo = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                }
                .font(.callout)
            }
            if !composer.attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(composer.attachments) { a in
                            PendingChip(attachment: a) {
                                composer.attachments.removeAll { $0.id == a.id }
                            }
                        }
                    }
                }
            }
            if let error = model.errorMessage {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(error).font(.callout).lineLimit(2)
                    Spacer()
                    Button("Dismiss") { model.errorMessage = nil }.buttonStyle(.borderless)
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                Button(action: pickFiles) {
                    Image(systemName: "paperclip").font(.system(size: 15))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Attach files, images or folders (or paste / drop them)")
                .padding(.bottom, 7)

                ZStack(alignment: .topLeading) {
                    ComposerTextField(state: composer, handles: handles, onSubmit: { model.send(in: room) })
                        .frame(height: composer.height)
                    if composer.text.isEmpty {
                        Text("Message \(room.config.name)  ·  @ to mention")
                            .font(.system(size: Theme.chatFontSize))
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 5)
                            .padding(.top, 2)
                            .allowsHitTesting(false)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12)))

                Button { model.send(in: room) } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 24))
                        .symbolRenderingMode(.hierarchical)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(canSend ? Color.accentColor : Color.secondary)
                .disabled(!canSend)
                .help("Send (Return)")
                .padding(.bottom, 3)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .overlay(alignment: .topLeading) {
            if !candidates.isEmpty {
                MentionPopup(candidates: candidates, selected: min(composer.mentionIndex, candidates.count - 1)) { handle in
                    composer.insertMention(handle)
                }
                .alignmentGuide(.top) { d in d[.bottom] + 4 }
                .padding(.leading, 44)
            }
        }
    }

    private var canSend: Bool {
        !composer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !composer.attachments.isEmpty
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Attach"
        panel.message = "Files, images or folders. They are copied into the room."
        if panel.runModal() == .OK { composer.addFiles(panel.urls) }
        composer.focus()
    }
}

struct PendingChip: View {
    let attachment: PendingAttachment
    let onRemove: () -> Void
    @State private var thumb: NSImage?

    var body: some View {
        HStack(spacing: 6) {
            if let thumb {
                Image(nsImage: thumb).resizable().scaledToFill().frame(width: 26, height: 26)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            } else {
                Image(systemName: attachment.isFolder ? "folder" : attachment.isImage ? "photo" : "doc")
                    .foregroundStyle(.secondary)
            }
            Text(attachment.name).font(.callout).lineLimit(1).truncationMode(.middle).frame(maxWidth: 180)
            Button(action: onRemove) { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
        .task(id: attachment.id) {
            switch attachment.source {
            case .data(let data): thumb = NSImage(data: data)
            case .file(let url): if attachment.isImage { thumb = await Thumbnails.shared.load(url.path) }
            }
        }
    }
}

struct MentionPopup: View {
    let candidates: [String]
    let selected: Int
    let onPick: (String) -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(candidates.enumerated()), id: \.element) { i, handle in
                Button { onPick(handle) } label: {
                    HStack(spacing: 8) {
                        if handle == Mentions.everyone {
                            Image(systemName: "person.3.fill").frame(width: 20).foregroundStyle(Theme.everyoneColor)
                        } else {
                            Avatar(name: model.name(for: handle), color: model.color(for: handle), size: 20)
                        }
                        Text("@" + handle).font(.callout.weight(.medium))
                        Text(subtitle(handle)).font(.caption).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 6).fill(i == selected ? Color.accentColor.opacity(0.18) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(5)
        .frame(width: 260)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
    }

    private func subtitle(_ handle: String) -> String {
        if handle == Mentions.everyone { return "everyone in the room" }
        if handle == model.config.owner.id { return "owner" }
        return model.config.agent(handle)?.role ?? ""
    }
}

// MARK: - The text field

/// A multi-line NSTextView: Return sends, Shift+Return adds a line, `@` opens the mention list,
/// pasted or dropped files and images become attachments.
struct ComposerTextField: NSViewRepresentable {
    let state: ComposerState
    let handles: [String]
    let onSubmit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        let tv = ComposerNSTextView(usingTextLayoutManager: false)
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.font = .systemFont(ofSize: Theme.chatFontSize)
        tv.textColor = .labelColor
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 0, height: 2)
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isContinuousSpellCheckingEnabled = true
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.lineFragmentPadding = 5
        tv.string = state.text
        tv.onFiles = { [weak state] urls in state?.addFiles(urls) }
        tv.onImage = { [weak state] data in state?.addImage(data) }
        tv.postsFrameChangedNotifications = true
        scroll.documentView = tv
        state.textView = tv
        context.coordinator.observeFrame(of: tv)
        DispatchQueue.main.async {
            tv.window?.makeFirstResponder(tv)
            context.coordinator.recalcHeight(tv)
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? ComposerNSTextView else { return }
        if state.textView !== tv { state.textView = tv }
        if tv.string != state.text {
            tv.string = state.text
            context.coordinator.recalcHeight(tv)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextField
        private var frameObserver: NSObjectProtocol?

        init(_ parent: ComposerTextField) { self.parent = parent }

        func observeFrame(of tv: NSTextView) {
            frameObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification, object: tv, queue: .main
            ) { [weak self, weak tv] _ in
                MainActor.assumeIsolated {
                    guard let self, let tv else { return }
                    self.recalcHeight(tv)
                }
            }
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.state.text = tv.string
            parent.state.suppressMention = false
            updateMention(tv)
            recalcHeight(tv)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            updateMention(tv)
        }

        func updateMention(_ tv: NSTextView) {
            let state = parent.state
            let sel = tv.selectedRange()
            guard !state.suppressMention, sel.length == 0,
                  let q = Mentions.activeQuery(in: tv.string, caret: sel.location),
                  !parent.handles.filter({ q.query.isEmpty || $0.hasPrefix(q.query) }).isEmpty
            else {
                if state.mentionQuery != nil { state.mentionQuery = nil }
                return
            }
            if state.mentionQuery != q.query { state.mentionIndex = 0 }
            state.mentionQuery = q.query
            state.mentionRange = q.range
        }

        func recalcHeight(_ tv: NSTextView) {
            guard let lm = tv.layoutManager, let tc = tv.textContainer else { return }
            lm.ensureLayout(for: tc)
            let used = lm.usedRect(for: tc).height
            let line = (tv.font?.boundingRectForFont.height ?? 17)
            let h = ceil(max(used, line) + tv.textContainerInset.height * 2)
            let clamped = min(max(h, 20), 220)
            if abs(parent.state.height - clamped) > 0.5 { parent.state.height = clamped }
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            let state = parent.state
            let candidates = state.candidates(from: parent.handles)
            if !candidates.isEmpty {
                switch selector {
                case #selector(NSResponder.moveUp(_:)):
                    state.mentionIndex = (state.mentionIndex - 1 + candidates.count) % candidates.count
                    return true
                case #selector(NSResponder.moveDown(_:)):
                    state.mentionIndex = (state.mentionIndex + 1) % candidates.count
                    return true
                case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
                    state.insertMention(candidates[min(state.mentionIndex, candidates.count - 1)])
                    return true
                case #selector(NSResponder.cancelOperation(_:)):
                    state.mentionQuery = nil
                    state.suppressMention = true
                    return true
                default:
                    break
                }
            }
            if selector == #selector(NSResponder.insertNewline(_:)) {
                if textView.hasMarkedText() { return false }
                let flags = NSApp.currentEvent?.modifierFlags ?? []
                if flags.contains(.shift) || flags.contains(.option) {
                    textView.insertNewlineIgnoringFieldEditor(nil)
                    return true
                }
                parent.onSubmit()
                return true
            }
            if selector == #selector(NSResponder.cancelOperation(_:)), state.replyTo != nil {
                state.replyTo = nil
                return true
            }
            return false
        }
    }
}

final class ComposerNSTextView: NSTextView {
    var onFiles: (([URL]) -> Void)?
    var onImage: ((Data) -> Void)?

    override func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        if let urls = Self.fileURLs(pb), !urls.isEmpty {
            onFiles?(urls)
            return
        }
        if let data = Self.imageData(pb), !Self.prefersText(pb) {
            onImage?(data)
            return
        }
        pasteAsPlainText(sender)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if Self.hasAttachable(sender.draggingPasteboard) { return .copy }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if Self.hasAttachable(sender.draggingPasteboard) { return .copy }
        return super.draggingUpdated(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard
        if let urls = Self.fileURLs(pb), !urls.isEmpty {
            onFiles?(urls)
            return true
        }
        if let data = Self.imageData(pb) {
            onImage?(data)
            return true
        }
        return super.performDragOperation(sender)
    }

    static func fileURLs(_ pb: NSPasteboard) -> [URL]? {
        pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
    }

    static func hasAttachable(_ pb: NSPasteboard) -> Bool {
        if let urls = fileURLs(pb), !urls.isEmpty { return true }
        return pb.availableType(from: [.png, .tiff]) != nil
    }

    static func imageData(_ pb: NSPasteboard) -> Data? {
        if let png = pb.data(forType: .png) { return png }
        if let tiff = pb.data(forType: .tiff), let rep = NSBitmapImageRep(data: tiff) {
            return rep.representation(using: .png, properties: [:])
        }
        return nil
    }

    /// Copied text that also carries a picture (rich text from some apps) pastes as text; a
    /// lone URL next to an image (a copied web image) pastes as the image.
    static func prefersText(_ pb: NSPasteboard) -> Bool {
        guard let s = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else {
            return false
        }
        if s.contains(" ") || s.contains("\n") { return true }
        return !(s.hasPrefix("http://") || s.hasPrefix("https://") || s.hasPrefix("file://"))
    }
}
