import AgentRoomCore
import SwiftUI

/// A Markdown block ready to draw.
enum RenderedBlock: Hashable {
    case text(AttributedString)
    case heading(Int, AttributedString)
    case listItem(String, Int, AttributedString)
    case quote(AttributedString)
    case code(String, String)
    case table(String)
    case rule
}

/// Markdown → attributed text, cached per message.
@MainActor
enum MarkdownRenderer {
    private static var cache: [String: [RenderedBlock]] = [:]

    /// `links` finds the room's files and pull requests; `linksKey` changes when they do.
    static func blocks(for message: RoomMessage, handles: [String], color: (String) -> Color,
                       links: CodeLinkDetector? = nil, linksKey: String = "") -> [RenderedBlock] {
        let key = message.id + "|" + handles.joined(separator: ",") + "|" + linksKey
        if let hit = cache[key] { return hit }
        func line(_ s: String) -> AttributedString { inline(s, handles: handles, color: color, links: links) }
        let blocks = MarkdownBlock.parse(message.text).map { block -> RenderedBlock in
            switch block {
            case .paragraph(let s): return .text(line(s))
            case .heading(let level, let s): return .heading(level, line(s))
            case .listItem(let marker, let indent, let s): return .listItem(marker, indent, line(s))
            case .quote(let s): return .quote(line(s))
            case .code(let lang, let s): return .code(lang, s)
            case .table(let s): return .table(s)
            case .rule: return .rule
            }
        }
        if cache.count > 4000 { cache.removeAll() }
        cache[key] = blocks
        return blocks
    }

    private static var systemCache: [String: AttributedString] = [:]

    /// A system line (activity from GitHub, notices) with its links clickable.
    static func systemText(for message: RoomMessage, links: CodeLinkDetector?, linksKey: String) -> AttributedString {
        let key = message.id + "|" + linksKey
        if let hit = systemCache[key] { return hit }
        let text = inline(message.text, handles: [], color: { _ in .secondary }, links: links)
        if systemCache.count > 4000 { systemCache.removeAll() }
        systemCache[key] = text
        return text
    }

    private static let urlPattern = try! NSRegularExpression(
        pattern: #"(?:https?|file)://[^\s<>"'`\]\)]+"#, options: [.caseInsensitive])

    /// Inline Markdown (bold, italics, `code`, links), plus @mentions in colour and bare URLs as links.
    static func inline(_ text: String, handles: [String], color: (String) -> Color,
                       links: CodeLinkDetector? = nil) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false, interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible)
        var a = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)

        for run in a.runs {
            if let intent = run.inlinePresentationIntent, intent.contains(.code) {
                a[run.range].font = .system(size: Theme.chatFontSize - 1, design: .monospaced)
                a[run.range].backgroundColor = Color.primary.opacity(0.07)
            }
        }

        let plain = String(a.characters)
        func range(_ r: Range<String.Index>) -> Range<AttributedString.Index>? {
            let lower = plain.distance(from: plain.startIndex, to: r.lowerBound)
            let length = plain.distance(from: r.lowerBound, to: r.upperBound)
            guard lower + length <= a.characters.count else { return nil }
            let l = a.characters.index(a.startIndex, offsetBy: lower)
            let u = a.characters.index(l, offsetBy: length)
            return l..<u
        }

        for m in Mentions.matches(in: plain, handles: handles) {
            guard let r = range(m.range) else { continue }
            a[r].foregroundColor = color(m.handle)
            a[r].inlinePresentationIntent = .stronglyEmphasized
        }

        let ns = plain as NSString
        for match in urlPattern.matches(in: plain, range: NSRange(location: 0, length: ns.length)) {
            var s = ns.substring(with: match.range)
            while let last = s.last, ".,;:!?".contains(last) { s.removeLast() }
            guard let url = URL(string: s),
                  let sr = Range(NSRange(location: match.range.location, length: (s as NSString).length), in: plain),
                  let r = range(sr)
            else { continue }
            if a[r].runs.allSatisfy({ $0.link == nil }) {
                a[r].link = url
            }
        }
        // The room's files and pull requests open in the chosen code app (a PR URL included).
        if let links {
            for found in links.detect(in: plain) {
                guard let sr = Range(found.range, in: plain), let r = range(sr) else { continue }
                a[r].link = CodeLinkURL.url(for: found.target)
            }
        }
        for run in a.runs where run.link != nil {
            a[run.range].underlineStyle = .single
        }
        return a
    }
}

struct MarkdownView: View {
    let blocks: [RenderedBlock]
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .font(.system(size: Theme.chatFontSize))
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func view(for block: RenderedBlock) -> some View {
        switch block {
        case .text(let a):
            Text(a).fixedSize(horizontal: false, vertical: true)
        case .heading(let level, let a):
            Text(a)
                .font(.system(size: level == 1 ? Theme.chatFontSize + 4 : level == 2 ? Theme.chatFontSize + 2 : Theme.chatFontSize + 0.5,
                              weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        case .listItem(let marker, let indent, let a):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(marker)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 12, alignment: .trailing)
                Text(a).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent) * 16)
        case .quote(let a):
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5).fill(accent.opacity(0.55)).frame(width: 3)
                Text(a).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        case .code(_, let code):
            CodeBlock(code: code)
        case .table(let s):
            CodeBlock(code: s)
        case .rule:
            Divider().padding(.vertical, 2)
        }
    }
}

struct CodeBlock: View {
    let code: String

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Text(code)
                .font(.system(size: Theme.chatFontSize - 1.5, design: .monospaced))
                .fixedSize(horizontal: true, vertical: true)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.06)))
        .overlay(alignment: .topTrailing) {
            Button {
                Finder.copy(code)
            } label: {
                Image(systemName: "doc.on.doc").font(.caption)
            }
            .buttonStyle(.borderless)
            .help("Copy code")
            .padding(6)
            .opacity(0.6)
        }
    }
}
