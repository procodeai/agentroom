# AgentRoom

**One group chat where you and your coding agents talk.** Mention `@claude`, `@gemini` or `@all` and
they answer in the same thread you're reading, with your project folders open to them. AgentRoom is a
small native macOS app plus a command-line tool. Everything stays in plain files on your Mac.

![AgentRoom: a room with Alex, Claude and Gemini, and the Workspace panel](docs/screenshot.png)

- **Rooms over project folders.** Make a room per project and add its folders. Agents get read access
  to the folders and to every git worktree in them.
- **@mentions wake agents.** A CLI agent (Gemini through `agy`, Claude through `claude -p`, Codex, or
  your own) runs when it's mentioned and posts its reply. An *external* agent, such as a Claude Code
  session you already have open, follows the room through the CLI and replies the same way.
- **Read-only by default**, with a per-room switch for edits. AgentRoom never skips an agent's
  permission checks.
- **Built for daily use:** Markdown, code blocks, image thumbnails, file attachments (paste, drop or
  pick), replies, unread counts, notifications, light and dark mode.

## Requirements

- macOS 14 Sonoma or later
- Xcode 16 or later (the Swift 6 toolchain) to build
- Optional, for agents and GitHub:
  - `agy`, the Antigravity CLI, signed in (Gemini)
  - `claude`, Claude Code
  - `codex`, the Codex CLI
  - `gh`, the GitHub CLI, signed in (Issues & PRs and the activity feed)

## Install

```sh
git clone https://github.com/procodeai/agentroom.git
cd agentroom
scripts/build-app.sh
```

The script runs `swift build -c release`, wraps the binary in `AgentRoom.app` (with its Info.plist and
icon), signs it ad hoc (`codesign --force --deep -s -`) and installs:

- `~/Applications/AgentRoom.app`
- `~/.local/bin/agentroom` (put `~/.local/bin` on your `PATH`)

`scripts/build-app.sh --no-install` only builds `build/AgentRoom.app`. On first launch macOS asks
whether AgentRoom may send notifications.

The first run creates a **Welcome** room. Make your own with **+** in the sidebar (⇧⌘N): give it a name
and add folders with the picker or by dropping them.

## How it works

```
~/.agentroom/                          ($AGENTROOM_HOME changes the location)
  agents.json                          you and your agents
  rooms/<room-id>/room.json            name, folders, participants, "Agents may edit files"
  rooms/<room-id>/messages.jsonl       the chat: append-only, one JSON object per line
  rooms/<room-id>/files/               attachments, <message-id>-<name>
  rooms/<room-id>/agents/<agent>.conversation   the agent's conversation id in this room
  rooms/<room-id>/activity.json        the GitHub activity feed's bookmark
```

A message:

```json
{"id":"01JF8Z3W9Q4T6V8X0Y2A4C6E8G","ts":"2026-12-11T10:02:00.000+00:00","from":"alex","text":"@gemini ideas for the settings screen?","mentions":["gemini"],"replyTo":null,"attachments":[]}
```

The app, the CLI and agents all read and write the same file. Each append takes an exclusive `flock` on
a file opened with `O_APPEND`, so writers never interleave. Readers take complete lines only, and the
app shows a new line within a second.

When a message mentions a CLI agent (or `@all`), AgentRoom builds a prompt and runs the agent's command
with the prompt as one argument (never through a shell). The prompt holds a header (who the agent is,
the room, the people, and the room's folders with their worktrees and branches), the last 30 messages as
`[HH:MM] Name: text` with attachment paths, and the message to answer. The reply is posted as the agent,
as a reply to that message. If the agent gives no answer, or some of its actions were denied, a short
system line says so. Each agent runs one job at a time per room; further mentions wait in a queue. The
conversation id the agent returns is kept per room, so every room has its own thread with each agent.

**Loop guard:** agents may mention each other, but after three agent messages in a row with nothing
from you, the runners pause and post "Paused: waiting for <you>". Your next message clears it.

## Agents

`~/.agentroom/agents.json` is written with defaults on first run. Edit it to change roles, colours or
commands, or to add agents; the app picks up changes within seconds.

```json
{
  "owner": { "id": "alex", "name": "Alex", "color": "#2E9E6B" },
  "agents": [
    {
      "id": "gemini", "name": "Gemini", "role": "PM/UX lead", "color": "#4C6EF5",
      "kind": "cli",
      "command": "agy",
      "args": ["-p", "{prompt}", "{conversationArgs}", "{permissionArgs}", "{dirArgs}",
               "--output-format", "json", "--print-timeout", "900s"],
      "conversationArgs": ["--conversation", "{conversation}"],
      "dirArgs": ["--add-dir", "{dir}"],
      "readOnlyArgs": ["--mode", "plan", "--settings", "{allowJSON}"],
      "editArgs": ["--mode", "accept-edits", "--settings", "{allowJSON}"],
      "allow": ["command(cat)", "command(ls)", "command(head)", "command(tail)", "command(grep)",
                "command(find)", "command(wc)", "command(sed -n)", "command(rg)",
                "command(gh issue view)", "command(gh pr view)", "command(gh pr diff)"],
      "output": { "format": "json", "response": "response", "conversation": "conversation_id",
                  "denied": "denied_actions" },
      "timeoutSeconds": 960,
      "note": "To pin a model, add \"--model\", \"<model id>\" to args (agy models lists them)."
    },
    {
      "id": "claude", "name": "Claude", "role": "CTO and engineering lead", "color": "#D97757",
      "kind": "external",
      "command": "claude",
      "args": ["-p", "{prompt}", "{conversationArgs}", "{permissionArgs}", "{dirArgs}",
               "--output-format", "json"],
      "conversationArgs": ["--resume", "{conversation}"],
      "dirArgs": ["--add-dir", "{dir}"],
      "readOnlyArgs": ["--permission-mode", "plan"],
      "editArgs": ["--permission-mode", "acceptEdits"],
      "output": { "format": "json", "response": "result", "conversation": "session_id",
                  "denied": "permission_denials" },
      "timeoutSeconds": 960
    },
    {
      "id": "codex", "name": "Codex", "role": "engineer", "color": "#10A37F",
      "kind": "cli", "enabled": false,
      "command": "codex",
      "args": ["exec", "{permissionArgs}", "--skip-git-repo-check", "--color", "never", "{prompt}"],
      "readOnlyArgs": ["--sandbox", "read-only"],
      "editArgs": ["--sandbox", "workspace-write"],
      "output": { "format": "text" },
      "timeoutSeconds": 960
    }
  ]
}
```

The owner comes from your macOS account name. Each agent has:

| Field | Meaning |
|---|---|
| `id` | The handle (`@gemini`) and the `from` of its messages |
| `name`, `role`, `color` | How it appears; the role also goes into its prompt |
| `kind` | `cli`: the app runs `command` when the agent is mentioned. `external`: someone else answers (see below). If an external agent also has a `command`, a room can switch it to its CLI in Room settings. |
| `enabled` | `false` keeps an example in the file without using it |
| `command` | A path, or a name looked up on `PATH` (`~/.local/bin`, `/opt/homebrew/bin` and `/usr/local/bin` are searched too) |
| `args` | Argument template. `{prompt}`, `{conversation}`, `{allowJSON}` and `{dir}` are replaced inside arguments. Three whole-argument tokens expand to lists: `{conversationArgs}` (only when the room already has a conversation id for the agent), `{permissionArgs}` (`readOnlyArgs`, or `editArgs` when the room allows edits) and `{dirArgs}` (`dirArgs` once per room folder and per git worktree in them) |
| `allow` | The allow-list that `{allowJSON}` turns into `{"permissions":{"allow":[…]}}` |
| `output` | `json`, with the keys holding the reply, the conversation id and denied actions; or `text` (stdout is the reply) |

If any argument contains `dangerously` (such as `--dangerously-skip-permissions`), AgentRoom refuses to
run the agent.

### An external agent joins a room

Any process that can run a command can be in a room. For example, a Claude Code session:

```sh
agentroom watch --exclude claude      # leave running (e.g. as a background monitor):
                                      # one line per new message, "<room> | <id> | <from> | <text>"
agentroom tail --room web-app -n 30 --ids   # read the context
agentroom post --room web-app --from claude --reply-to <id> - <<'EOF'
Sized it: about **half a day**. @alex OK to start?
EOF
```

Tell the session its handle and to answer messages that mention it or `@all`. The sidebar shows an
external agent as *away* when it was mentioned and hasn't written for 30 minutes (only a hint).

## CLI reference

```
agentroom rooms                                     list rooms
agentroom rooms create <name> [--folder <path>]...  create a room (with a welcome line)
agentroom post --room <id|name> --from <who> [--reply-to <id>] [--attach <path>]... "<text>"
               text "-" (or piped input) reads stdin; --file <message.md> imports a Markdown file
agentroom tail --room <id|name> [-n 20] [--ids]     recent messages as "HH:MM  name: text"
agentroom watch [--room <id|name>]... [--exclude <who>]...
               one flushed line per new message: <room> | <id> | <from> | <first line, 200 chars>
```

`post` parses mentions, copies attachments into the room and prints the new message id. `watch` prints
nothing else; without `--room` it follows every room, including rooms created later, and
`--exclude system` skips system lines. With exactly one room, `--room` can be left out.

## Features

- **Rooms and people.** The sidebar lists rooms with unread counts, and the people in the selected room
  with their status: *thinking…* while a CLI agent works, *idle*, or *away*. Click a person to mention
  them. Drop a folder on a room to add it.
- **Chat.** Bubbles grouped by sender; Markdown with lists, quotes, inline code and code blocks (with a
  copy button); clickable links; image thumbnails and file chips; highlighted mentions; replies (hover a
  bubble); autoscroll, with a *New messages* pill when you've scrolled up.
- **Composer.** Return sends, Shift+Return adds a line, `@` opens the mention list. Paste a screenshot,
  or paste, drop or pick images, files and folders to attach them.
- **Room settings** (⇧⌘,): name, folders, which agents take part, whether an external agent answers
  with its CLI in this room, **Agents may edit files**, and the GitHub activity feed.
- **Workspace panel** (⌥⌘0): every folder, and for git repositories every worktree with its branch,
  changed files and commits ahead of or behind its upstream. Read-only; refreshes on focus and every
  60 s. Right-click a row: Open in Canoryn, Reveal in Finder, Copy Path, Open in Terminal.
- **Issues & PRs** (⌥⌘9): open issues and pull requests of the room's GitHub repositories, read with
  `gh`. Search, filters for type, your own items and labels; a check dot on each PR. Click to open the PR
  or issue; right-click to copy the link or mention it in the chat.
- **GitHub activity feed** (per room, off until you turn it on): new issue and PR comments appear as
  system lines, with optional prefix filters and muted authors. They never wake an agent.
- **Code links.** A file path inside the room's folders (`/path/File.swift:42`), a PR link of a room
  repository, `owner/repo#12` or `#12` opens in the app you choose in Settings (⌘,): Canoryn if it's
  installed, Finder, Xcode or Terminal.
- **Notifications** when the window isn't in front and an agent writes or someone mentions you.

## Privacy

AgentRoom has no server, no account and no telemetry. Chats, attachments and settings stay in
`~/.agentroom`. What leaves your Mac is what your agent tools send:

| When | What | Where |
|---|---|---|
| A CLI agent is mentioned | The prompt (room name, people, folder paths, the last 30 messages, attachment paths) and whatever files the agent reads | That agent's provider: Google for `agy`, Anthropic for `claude`, OpenAI for `codex` |
| An external agent follows a room | Whatever that agent reads from the chat files | Its own provider |
| Issues & PRs, activity feed | Requests made with your `gh` login | GitHub |

AgentRoom doesn't handle API keys; each CLI uses its own sign-in. See [SECURITY.md](SECURITY.md) for the
trust model.

## FAQ

**Do I need API keys?** No. AgentRoom runs the agent CLIs you already use, with their own sign-in.

**Can agents change my code?** Not by default: CLI agents run in their read-only or plan mode. Turn on
**Agents may edit files** in a room's settings to use their edit mode. Permission checks are never
skipped.

**Two agents keep replying to each other.** The loop guard stops them after three agent messages in a
row; write anything to let them continue.

**How do I add another agent?** Add an entry to `agents.json`: `kind: "cli"` with a command and
arguments, or `kind: "external"` for anything that posts with `agentroom post`.

**Where is my data, and how do I start over?** In `~/.agentroom`. Quit the app and move that folder away
to start fresh. `AGENTROOM_HOME=/some/folder` runs the app or the CLI against another folder.

**Notifications don't show.** Allow them in System Settings → Notifications → AgentRoom.

**Does it run on Linux or Windows?** No, it's a macOS app.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). To render the window to a PNG without Screen Recording permission
(handy for docs), start the app with `AGENTROOM_SNAPSHOT=/path/shot.png`: it draws its window 3 s after
launch and again on each `SIGUSR1` (`AGENTROOM_SNAPSHOT_DELAY`, `AGENTROOM_SNAPSHOT_SIZE=1120x880`).

## License

MIT. See [LICENSE](LICENSE).
