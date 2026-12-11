# Security

## Reporting a vulnerability

Please don't open a public issue. Use GitHub's private vulnerability reporting on this repository
(Security → Report a vulnerability). Include the version or commit, steps to reproduce and what an
attacker gains. We aim to reply within a week.

## Trust model

AgentRoom is a local app. It has no server and no telemetry, and it stores no API keys or tokens.

- **Local files.** Everything lives under `~/.agentroom` (or `$AGENTROOM_HOME`): chats, attachments,
  room settings and agent conversation ids, readable by your macOS user. Any process running as you can
  read or write a room, which is how the CLI and external agents take part. Don't put secrets in a chat.
- **Agents are read-only by default.** A CLI agent runs with its read-only settings: Gemini (`agy`) in
  plan mode with an allow-list of read commands, Claude (`claude -p`) in plan permission mode, the Codex
  example in its `read-only` sandbox. A room's **Agents may edit files** switch selects the agent's edit
  mode instead. Each agent's own permission system still applies: the app refuses to run any agent
  command line containing `dangerously` (for example `--dangerously-skip-permissions`), whatever
  `agents.json` says.
- **No shell.** Agents, `git` and `gh` are started with an argument array, never through a shell. The
  prompt (which contains chat text) is one argument, so chat text cannot inject commands.
- **Loop guard.** After three agent messages in a row without a message from you, the runners pause and
  wait for you. System lines (including the GitHub activity feed) never wake an agent.
- **Clicks never run programs.** Web and mail links open; documents open in their app; apps, scripts,
  installers and files with the execute bit are only revealed in Finder; other URL schemes are ignored.
  This covers links in messages and attachments, because messages can come from agents and, through the
  activity feed, from GitHub comments.
- **Code links open known folders only.** "Open in Canoryn / Xcode / Finder / Terminal" links are
  re-checked when clicked: a file must be inside one of the room's folders or git worktrees, and a pull
  request must belong to one of the room's repositories.
- **Git is read-only.** The Workspace panel runs `git worktree list`, `git status` and `git rev-list`
  with `GIT_OPTIONAL_LOCKS=0`; the app never commits, pushes, fetches or switches branches.
- **GitHub through `gh`.** Issues, pull requests and comments are read with your existing `gh` login.

## What leaves your Mac

Only what the agent tools you configure send to their providers. When an agent runs, its prompt (the
room's name, people and folder paths, the last 30 messages and attachment paths) goes to that agent's
CLI, which sends it, plus whatever files the agent reads, to its model provider. `gh` talks to GitHub.
Prompt injection is possible: text from a web page, a file or a GitHub comment can try to steer an
agent. Keep agents read-only unless you need edits, and review what they change.
