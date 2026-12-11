import Foundation

/// One line of a room's `messages.jsonl`.
///
/// Wire format (one JSON object per line, keys in this order):
/// `{"id":"<ulid>","ts":"<ISO-8601>","from":"<who>","text":"…","mentions":["gemini"],"replyTo":"<id>"|null,"attachments":["<abs path>"]}`
public struct RoomMessage: Identifiable, Hashable, Sendable {
    public var id: String
    public var ts: Date
    public var from: String
    public var text: String
    public var mentions: [String]
    public var replyTo: String?
    public var attachments: [String]

    public init(
        id: String = ULID.make(),
        ts: Date = Date(),
        from: String,
        text: String,
        mentions: [String],
        replyTo: String? = nil,
        attachments: [String] = []
    ) {
        self.id = id
        self.ts = ts
        self.from = from
        self.text = text
        self.mentions = mentions
        self.replyTo = replyTo
        self.attachments = attachments
    }

    public var isSystem: Bool { from == Sender.system }

    /// Mentions written in the line plus any found in the text, so a hand-written line without
    /// the `mentions` field still reaches the people it names.
    public func effectiveMentions(handles: [String]) -> Set<String> {
        Set(mentions.map { $0.lowercased() }).union(Mentions.parse(text, handles: handles))
    }

    public func mentions(_ handle: String, handles: [String]) -> Bool {
        let all = effectiveMentions(handles: handles)
        return all.contains(handle) || all.contains(Mentions.everyone)
    }
}

public enum Sender {
    public static let system = "system"
}

// MARK: - JSON line encoding

extension RoomMessage {
    /// The message as one JSON line (no trailing newline). Keys keep the documented order.
    public func jsonLine() -> String {
        var s = "{"
        s += "\"id\":" + JSONText.quote(id)
        s += ",\"ts\":" + JSONText.quote(Timestamp.format(ts))
        s += ",\"from\":" + JSONText.quote(from)
        s += ",\"text\":" + JSONText.quote(text)
        s += ",\"mentions\":[" + mentions.map(JSONText.quote).joined(separator: ",") + "]"
        s += ",\"replyTo\":" + (replyTo.map(JSONText.quote) ?? "null")
        s += ",\"attachments\":[" + attachments.map(JSONText.quote).joined(separator: ",") + "]"
        s += "}"
        return s
    }

    /// Parses one line. Returns nil for blank, half-written or foreign lines.
    public static func parse(line: some StringProtocol) -> RoomMessage? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8) else { return nil }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        guard let id = obj["id"] as? String, !id.isEmpty,
              let from = obj["from"] as? String, !from.isEmpty
        else { return nil }
        let text = obj["text"] as? String ?? ""
        let ts = (obj["ts"] as? String).flatMap(Timestamp.parse) ?? Date()
        let mentions = (obj["mentions"] as? [Any])?.compactMap { $0 as? String } ?? []
        let replyTo = obj["replyTo"] as? String
        let attachments = (obj["attachments"] as? [Any])?.compactMap { $0 as? String } ?? []
        return RoomMessage(id: id, ts: ts, from: from.lowercased(), text: text, mentions: mentions,
                           replyTo: (replyTo?.isEmpty ?? true) ? nil : replyTo, attachments: attachments)
    }

    /// Parses every complete line in `data`. Lines that fail to parse are counted, not fatal.
    public static func parseLines(_ data: Data) -> (messages: [RoomMessage], skipped: Int) {
        var messages: [RoomMessage] = []
        var skipped = 0
        guard let text = String(data: data, encoding: .utf8) else { return ([], 0) }
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.allSatisfy({ $0.isWhitespace }) { continue }
            if let m = parse(line: line) { messages.append(m) } else { skipped += 1 }
        }
        return (messages, skipped)
    }
}

public enum JSONText {
    /// A JSON string literal. Non-ASCII stays UTF-8; control characters are escaped, so the
    /// result never contains a raw newline.
    public static func quote(_ s: String) -> String {
        var out = "\""
        out.reserveCapacity(s.utf8.count + 2)
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case "\u{2028}": out += "\\u2028"
            case "\u{2029}": out += "\\u2029"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
        return out
    }
}

public enum Timestamp {
    /// ISO-8601 with milliseconds and the local offset, e.g. `2026-12-11T15:25:03.120+05:30`.
    public static func format(_ date: Date, timeZone: TimeZone = .current) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: date)
        let ms = (c.nanosecond ?? 0) / 1_000_000
        let offset = timeZone.secondsFromGMT(for: date)
        let sign = offset < 0 ? "-" : "+"
        let oh = abs(offset) / 3600, om = (abs(offset) % 3600) / 60
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02d.%03d%@%02d:%02d",
                      c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0,
                      ms, sign, oh, om)
    }

    public static func parse(_ s: String) -> Date? {
        if let d = try? Date(s, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) { return d }
        if let d = try? Date(s, strategy: Date.ISO8601FormatStyle()) { return d }
        return nil
    }

    /// `HH:MM` in the given time zone.
    public static func clock(_ date: Date, timeZone: TimeZone = .current) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }
}

/// ULIDs: 48-bit millisecond time + 80 random bits, Crockford base32. Sortable by creation time.
public enum ULID {
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    public static func make(date: Date = Date()) -> String {
        var rng = SystemRandomNumberGenerator()
        return make(date: date, using: &rng)
    }

    public static func make(date: Date, using rng: inout some RandomNumberGenerator) -> String {
        var ms = UInt64(max(0, date.timeIntervalSince1970 * 1000))
        var time = [Character](repeating: "0", count: 10)
        for i in (0..<10).reversed() {
            time[i] = alphabet[Int(ms & 31)]
            ms >>= 5
        }
        var rand = [Character]()
        rand.reserveCapacity(16)
        for _ in 0..<16 { rand.append(alphabet[Int(rng.next() & 31)]) }
        return String(time) + String(rand)
    }
}
