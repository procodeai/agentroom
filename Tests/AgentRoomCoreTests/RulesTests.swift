import Foundation
import Testing
@testable import AgentRoomCore

let handles = ["alex", "claude", "gemini"]

@Suite struct MentionTests {
    @Test func parsesKnownHandlesOnceInOrder() {
        #expect(Mentions.parse("@Gemini, ask @claude. @gemini again and @all!", handles: handles)
            == ["gemini", "claude", "all"])
    }

    @Test func ignoresAddressesLongerWordsAndUnknownNames() {
        #expect(Mentions.parse("mail alex@gemini.com or @claudette or @bob", handles: handles).isEmpty)
    }

    @Test func ignoresMentionsInsideCode() {
        let text = "see `@claude` and\n```\n@gemini do x\n```\nthen @alex"
        #expect(Mentions.parse(text, handles: handles) == ["alex"])
    }

    @Test func matchesGiveRangesForHighlighting() {
        let text = "hi @claude"
        let m = Mentions.matches(in: text, handles: handles)
        #expect(m.count == 1)
        #expect(String(text[m[0].range]) == "@claude")
    }

    @Test func activeQueryFindsTheWordBeingTyped() {
        let text = "ask @gem"
        let q = Mentions.activeQuery(in: text, caret: (text as NSString).length)
        #expect(q?.query == "gem")
        #expect(q?.range == NSRange(location: 4, length: 4))
        #expect(Mentions.activeQuery(in: "mail a@b", caret: 8) == nil)
        #expect(Mentions.activeQuery(in: "@", caret: 1)?.query == "")
    }
}

@Suite struct LoopGuardTests {
    @Test func runsWhileAgentsHaveSpokenFewerThanThreeTimes() {
        let h = [msg("alex", "q"), msg("gemini", "a"), msg("claude", "@gemini b")]
        #expect(LoopGuard.agentStreak(h, ownerID: "alex") == 2)
        #expect(LoopGuard.decide(history: h, ownerID: "alex", ownerName: "Alex") == .run)
    }

    @Test func pausesAfterThreeAgentMessagesInARow() {
        let h = [msg("alex", "q"), msg("claude", "a"), msg("gemini", "b"), msg("claude", "@gemini c")]
        #expect(LoopGuard.decide(history: h, ownerID: "alex", ownerName: "Alex") == .pause(postNotice: true))
    }

    @Test func postsTheNoticeOncePerStreak() {
        let h = [msg("claude", "a"), msg("gemini", "b"), msg("claude", "c"),
                 msg("system", "Paused: waiting for Alex"), msg("claude", "@gemini d")]
        #expect(LoopGuard.decide(history: h, ownerID: "alex", ownerName: "Alex") == .pause(postNotice: false))
    }

    @Test func systemLinesDoNotCountAndTheOwnerClearsIt() {
        let h = [msg("claude", "a"), msg("system", "x"), msg("gemini", "b"), msg("system", "y")]
        #expect(LoopGuard.agentStreak(h, ownerID: "alex") == 2)
        let cleared = [msg("claude", "a"), msg("gemini", "b"), msg("claude", "c"),
                       msg("system", "Paused: waiting for Alex"), msg("alex", "go on @gemini")]
        #expect(LoopGuard.decide(history: cleared, ownerID: "alex", ownerName: "Alex") == .run)
    }
}

@Suite struct TriggerTests {
    let config = AgentsConfig.defaults(userName: "alex", fullName: "Alex Doe")
    var room: RoomConfig { RoomConfig(id: "r", name: "R") }

    @Test func wakesCLIAgentsThatAreMentioned() {
        #expect(AgentTriggers.agentsToWake(for: msg("alex", "@gemini hi"), room: room, config: config).map(\.id) == ["gemini"])
        #expect(AgentTriggers.agentsToWake(for: msg("claude", "@all thoughts?"), room: room, config: config).map(\.id) == ["gemini"])
    }

    @Test func neverWakesTheSenderSystemOrExternalAgents() {
        #expect(AgentTriggers.agentsToWake(for: msg("gemini", "@gemini me"), room: room, config: config).isEmpty)
        #expect(AgentTriggers.agentsToWake(for: msg("system", "Mention @gemini"), room: room, config: config).isEmpty)
        #expect(AgentTriggers.agentsToWake(for: msg("alex", "@claude hi"), room: room, config: config).isEmpty)
    }

    @Test func roomSettingsSwitchAgentsOffOrToTheirCLI() {
        var r = room
        r.agents["gemini"] = RoomAgentSettings(enabled: false)
        r.agents["claude"] = RoomAgentSettings(enabled: true, mode: .cli)
        #expect(AgentTriggers.agentsToWake(for: msg("alex", "@all hi"), room: r, config: config).map(\.id) == ["claude"])
    }

    @Test func externalAgentIsAwayAfterThirtyQuietMinutes() {
        let asked = msg("alex", "@claude ping", at: 0)
        let now = Date(timeIntervalSince1970: 1_800_000_000 + 31 * 60)
        #expect(Presence.isAway(agentID: "claude", messages: [asked], handles: handles, now: now))
        #expect(!Presence.isAway(agentID: "claude", messages: [asked, msg("claude", "pong", at: 60)], handles: handles, now: now))
        #expect(!Presence.isAway(agentID: "claude", messages: [asked], handles: handles, now: now.addingTimeInterval(-120)))
    }

    @Test func groupsConsecutiveMessagesBySender() {
        let ms = [msg("alex", "a", at: 0), msg("alex", "b", at: 10), msg("claude", "c", at: 20),
                  msg("system", "s", at: 30), msg("claude", "d", at: 40), msg("claude", "e", at: 1000)]
        #expect(MessageGrouping.groups(ms).map { $0.messages.count } == [2, 1, 1, 1, 1])
    }
}

@Suite struct FormatTests {
    @Test func watchLineIsRoomIdFromAndFirstLine() {
        let m = RoomMessage(id: "01ABC", from: "gemini", text: "\n  Title line  \nmore", mentions: [])
        #expect(RoomFormat.watchLine(room: "studio", m) == "studio | 01ABC | gemini | Title line")
    }

    @Test func watchLineCutsAt200Characters() {
        let m = RoomMessage(id: "01ABC", from: "claude", text: String(repeating: "é", count: 500), mentions: [])
        let line = RoomFormat.watchLine(room: "r", m)
        #expect(line == "r | 01ABC | claude | " + String(repeating: "é", count: 200))
    }

    @Test func watchLineNamesAttachmentsWhenThereIsNoText() {
        let m = RoomMessage(id: "1", from: "alex", text: "", mentions: [], attachments: ["/x/1-shot.png"])
        #expect(RoomFormat.watchLine(room: "r", m) == "r | 1 | alex | [attachment] 1-shot.png")
    }

    @Test func tailLineShowsClockNameAndIndentedLines() {
        let m = RoomMessage(id: "1", ts: Date(timeIntervalSince1970: 0), from: "claude", text: "a\nb", mentions: [])
        #expect(RoomFormat.tailLine(m, timeZone: TimeZone(identifier: "UTC")!) == "00:00  claude: a\n       b")
    }

    @Test func markdownBlocks() {
        let blocks = MarkdownBlock.parse("# Title\nsome **bold**\n- one\n- two\n```swift\nlet x = 1\n```\n> quoted\n1. first")
        #expect(blocks == [
            .heading(level: 1, text: "Title"),
            .paragraph("some **bold**"),
            .listItem(marker: "•", indent: 0, text: "one"),
            .listItem(marker: "•", indent: 0, text: "two"),
            .code(language: "swift", text: "let x = 1"),
            .quote("quoted"),
            .listItem(marker: "1.", indent: 0, text: "first"),
        ])
    }
}
