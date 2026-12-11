import Foundation

/// Stops agents from talking to each other forever.
///
/// After `limit` agent-only messages in a row (no owner message between; system lines don't
/// count either way), runners pause and post one "Paused: waiting for <owner>" line. The owner's
/// next message clears it.
public enum LoopGuard {
    public static let limit = 3

    public static func pausedNotice(ownerName: String) -> String { "Paused: waiting for \(ownerName)" }

    public enum Decision: Equatable, Sendable {
        case run
        /// Paused. `postNotice` is false when the notice is already in the chat for this streak.
        case pause(postNotice: Bool)
    }

    /// Agent messages since the owner last wrote.
    public static func agentStreak(_ messages: some BidirectionalCollection<RoomMessage>,
                                   ownerID: String) -> Int {
        var count = 0
        for m in messages.reversed() {
            if m.from == ownerID { break }
            if m.isSystem { continue }
            count += 1
        }
        return count
    }

    /// `history` is the chat up to and including the message that would wake an agent.
    public static func decide(history: some BidirectionalCollection<RoomMessage>, ownerID: String,
                              ownerName: String) -> Decision {
        guard agentStreak(history, ownerID: ownerID) >= limit else { return .run }
        let notice = pausedNotice(ownerName: ownerName)
        for m in history.reversed() {
            if m.from == ownerID { break }
            if m.isSystem && m.text == notice { return .pause(postNotice: false) }
        }
        return .pause(postNotice: true)
    }
}

public enum AgentTriggers {
    /// Agents (by id) this message should wake: CLI-mode participants it mentions (or `@all`),
    /// never the sender itself and never for system lines.
    public static func agentsToWake(for message: RoomMessage, room: RoomConfig, config: AgentsConfig) -> [AgentDefinition] {
        guard !message.isSystem else { return [] }
        let handles = room.handles(in: config)
        let mentioned = message.effectiveMentions(handles: handles)
        return room.participants(in: config).filter { agent in
            agent.id != message.from
                && room.mode(of: agent) == .cli
                && (mentioned.contains(agent.id) || mentioned.contains(Mentions.everyone))
        }
    }
}

public enum Presence {
    /// A hint for external agents: "away" when someone mentioned the agent (or `@all`) and the agent
    /// hasn't written in `window` seconds since.
    public static func isAway(agentID: String, messages: [RoomMessage], handles: [String], now: Date,
                              window: TimeInterval = 30 * 60) -> Bool {
        for m in messages.reversed() {
            if m.from == agentID { return false }
            if m.isSystem { continue }
            if m.mentions(agentID, handles: handles) {
                return now.timeIntervalSince(m.ts) > window
            }
        }
        return false
    }
}

/// Consecutive messages from one sender, for the chat's bubbles.
public struct MessageGroup: Identifiable, Hashable, Sendable {
    public var id: String { messages.first?.id ?? "" }
    public var from: String
    public var messages: [RoomMessage]
    /// Set on the first group of a calendar day.
    public var dayHeader: Date?
}

public enum MessageGrouping {
    public static func groups(_ messages: [RoomMessage], gap: TimeInterval = 5 * 60,
                              calendar: Calendar = .current) -> [MessageGroup] {
        var groups: [MessageGroup] = []
        var lastDay: Date?
        for m in messages {
            let day = calendar.startOfDay(for: m.ts)
            let newDay = lastDay != day
            lastDay = day
            if !newDay, !m.isSystem, var last = groups.last, last.from == m.from, !(last.messages.last?.isSystem ?? true),
               let prev = last.messages.last, m.ts.timeIntervalSince(prev.ts) < gap {
                last.messages.append(m)
                groups[groups.count - 1] = last
            } else {
                groups.append(MessageGroup(from: m.from, messages: [m], dayHeader: newDay ? day : nil))
            }
        }
        return groups
    }
}
