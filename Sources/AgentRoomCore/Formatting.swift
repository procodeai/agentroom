import Foundation

/// Text formats of the `agentroom` CLI.
public enum RoomFormat {
    public static let watchTextLimit = 200

    /// `<room> | <id> | <from> | <first line of text, at most 200 characters>`
    public static func watchLine(room: String, _ m: RoomMessage) -> String {
        "\(room) | \(m.id) | \(m.from) | \(firstLine(m))"
    }

    /// The first non-blank line, cut to 200 characters. A message with only attachments shows them.
    public static func firstLine(_ m: RoomMessage) -> String {
        let line = m.text.split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        var text = line
        if text.isEmpty, !m.attachments.isEmpty {
            text = "[attachment] " + m.attachments.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
        }
        return String(text.prefix(watchTextLimit))
    }

    /// `HH:MM  name: text` (continuation lines indented), then any attachments.
    public static func tailLine(_ m: RoomMessage, timeZone: TimeZone = .current, showID: Bool = false) -> String {
        let prefix = "\(Timestamp.clock(m.ts, timeZone: timeZone))  "
        let indent = String(repeating: " ", count: prefix.count)
        let lines = m.text.components(separatedBy: "\n")
        var s = prefix + (showID ? "[\(m.id)] " : "") + "\(m.from): " + (lines.first ?? "")
        for l in lines.dropFirst() { s += "\n" + indent + l }
        for a in m.attachments { s += "\n" + indent + "[attachment] " + a }
        return s
    }
}

/// A small block-level Markdown splitter for chat bubbles: code fences, headings, lists, quotes,
/// tables and paragraphs. Inline styles are left to `AttributedString(markdown:)`.
public enum MarkdownBlock: Hashable, Sendable {
    case paragraph(String)
    case heading(level: Int, text: String)
    case listItem(marker: String, indent: Int, text: String)
    case quote(String)
    case code(language: String, text: String)
    case table(String)
    case rule

    public static func parse(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var quote: [String] = []
        var table: [String] = []
        var code: [String]? = nil
        var codeLang = ""

        func flushParagraph() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))); paragraph = [] }
        }
        func flushQuote() {
            if !quote.isEmpty { blocks.append(.quote(quote.joined(separator: "\n"))); quote = [] }
        }
        func flushTable() {
            if !table.isEmpty { blocks.append(.table(table.joined(separator: "\n"))); table = [] }
        }
        func flushAll() { flushParagraph(); flushQuote(); flushTable() }

        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine.replacingOccurrences(of: "\t", with: "    ")
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if var lines = code {
                if trimmed.hasPrefix("```") {
                    blocks.append(.code(language: codeLang, text: lines.joined(separator: "\n")))
                    code = nil
                } else {
                    lines.append(rawLine)
                    code = lines
                }
                continue
            }
            if trimmed.hasPrefix("```") {
                flushAll()
                codeLang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                code = []
                continue
            }
            if trimmed.isEmpty { flushAll(); continue }
            if trimmed.hasPrefix("|") {
                flushParagraph(); flushQuote()
                table.append(trimmed)
                continue
            } else { flushTable() }
            if trimmed.hasPrefix(">") {
                flushParagraph()
                quote.append(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces))
                continue
            } else { flushQuote() }
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                flushParagraph(); blocks.append(.rule); continue
            }
            if let h = heading(trimmed) {
                flushParagraph(); blocks.append(.heading(level: h.0, text: h.1)); continue
            }
            if let item = listItem(line) {
                flushParagraph(); blocks.append(item); continue
            }
            // A plain line right after a list item continues it.
            if paragraph.isEmpty, line.hasPrefix("  "), case let .listItem(marker, indent, text)? = blocks.last {
                blocks[blocks.count - 1] = .listItem(marker: marker, indent: indent, text: text + "\n" + trimmed)
                continue
            }
            paragraph.append(line)
        }
        if let lines = code { blocks.append(.code(language: codeLang, text: lines.joined(separator: "\n"))) }
        flushAll()
        return blocks
    }

    static func heading(_ s: String) -> (Int, String)? {
        var level = 0
        for ch in s { if ch == "#" { level += 1 } else { break } }
        guard (1...6).contains(level) else { return nil }
        let rest = s.dropFirst(level)
        guard rest.first == " " else { return nil }
        return (level, rest.trimmingCharacters(in: .whitespaces))
    }

    static func listItem(_ line: String) -> MarkdownBlock? {
        let leading = line.prefix { $0 == " " }.count
        let rest = line.dropFirst(leading)
        let indent = leading / 2
        for bullet in ["- ", "* ", "+ ", "• "] where rest.hasPrefix(bullet) {
            var text = String(rest.dropFirst(2))
            var marker = "•"
            if text.hasPrefix("[ ] ") { marker = "☐"; text.removeFirst(4) }
            else if text.lowercased().hasPrefix("[x] ") { marker = "☑"; text.removeFirst(4) }
            return .listItem(marker: marker, indent: indent, text: text)
        }
        let digits = rest.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count <= 3 {
            let after = rest.dropFirst(digits.count)
            if after.hasPrefix(". ") || after.hasPrefix(") ") {
                return .listItem(marker: "\(digits).", indent: indent, text: String(after.dropFirst(2)))
            }
        }
        return nil
    }
}
