import Foundation

/// `@handle` parsing. Handles are the room's people (owner + agents) plus `all`.
public enum Mentions {
    public static let everyone = "all"

    /// Handles mentioned in `text`, lowercased, in order of first appearance, without duplicates.
    /// Mentions inside code (fenced blocks or `inline code`) do not count, and neither do
    /// e-mail addresses or longer words (`@claudette`).
    public static func parse(_ text: String, handles: [String]) -> [String] {
        let cleaned = stripCode(text)
        var seen: [String] = []
        for match in matches(in: cleaned, handles: handles) where !seen.contains(match.handle) {
            seen.append(match.handle)
        }
        return seen
    }

    public struct Match: Equatable, Sendable {
        public var range: Range<String.Index>
        public var handle: String
    }

    /// Every `@handle` occurrence in `text` (code included), for highlighting.
    public static func matches(in text: String, handles: [String]) -> [Match] {
        let known = Set(handles.map { $0.lowercased() } + [everyone])
        var result: [Match] = []
        var i = text.startIndex
        while i < text.endIndex {
            guard text[i] == "@" else { i = text.index(after: i); continue }
            // The character before must not be part of a word or address.
            if i > text.startIndex {
                let prev = text[text.index(before: i)]
                if prev.isLetter || prev.isNumber || prev == "_" || prev == "." || prev == "@" || prev == "/" {
                    i = text.index(after: i); continue
                }
            }
            var j = text.index(after: i)
            while j < text.endIndex, text[j].isLetter || text[j].isNumber || text[j] == "_" || text[j] == "-" {
                j = text.index(after: j)
            }
            // Allow a trailing dash to be punctuation ("@gemini- what do you think").
            var end = j
            while end > text.index(after: i), text[text.index(before: end)] == "-" {
                end = text.index(before: end)
            }
            let word = text[text.index(after: i)..<end].lowercased()
            if known.contains(word) {
                result.append(Match(range: i..<end, handle: word))
            }
            i = j > i ? j : text.index(after: i)
        }
        return result
    }

    /// Replaces fenced code blocks and inline code spans with spaces.
    public static func stripCode(_ text: String) -> String {
        var out = ""
        var inFence = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                inFence.toggle()
                out += "\n"
                continue
            }
            if inFence { out += "\n"; continue }
            var inTick = false
            for ch in line {
                if ch == "`" { inTick.toggle(); out.append(" "); continue }
                out.append(inTick ? " " : ch)
            }
            out += "\n"
        }
        return out
    }

    /// The `@query` being typed just before `caret` (UTF-16 offset), if any: returns the query
    /// (without `@`) and the UTF-16 range of `@query`.
    public static func activeQuery(in text: String, caret: Int) -> (query: String, range: NSRange)? {
        let ns = text as NSString
        guard caret <= ns.length else { return nil }
        var i = caret - 1
        while i >= 0 {
            let c = ns.character(at: i)
            if c == 0x40 { // "@"
                if i > 0 {
                    let prev = ns.character(at: i - 1)
                    guard let scalar = UnicodeScalar(prev), CharacterSet.whitespacesAndNewlines.contains(scalar)
                            || "([{\"'".unicodeScalars.contains(scalar)
                    else { return nil }
                }
                let q = ns.substring(with: NSRange(location: i + 1, length: caret - i - 1))
                return (q.lowercased(), NSRange(location: i, length: caret - i))
            }
            guard let scalar = UnicodeScalar(c),
                  CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "-"
            else { return nil }
            if caret - i > 24 { return nil }
            i -= 1
        }
        return nil
    }
}
