# Contributing to AgentRoom

Thanks for helping. Issues and pull requests are welcome.

## Build and test

You need macOS 14 or later and Xcode 16 or later (Swift 6).

```sh
swift build                    # debug build of the library, the app binary and the CLI
swift test                     # unit tests (Swift Testing)
scripts/build-app.sh --no-install   # release build of build/AgentRoom.app, signed ad hoc
scripts/build-app.sh                # same, then installs ~/Applications/AgentRoom.app and ~/.local/bin/agentroom
```

You can also open `Package.swift` in Xcode.

To try the app without touching your own rooms, point it at a scratch data folder:

```sh
AGENTROOM_HOME=$(mktemp -d) build/AgentRoom.app/Contents/MacOS/AgentRoom
```

## Layout

| Path | What |
|---|---|
| `Sources/AgentRoomCore` | Everything testable: message format and store, tailing, mentions, rooms and agents config, agent runs, the loop guard, git and `gh` queries, link handling |
| `Sources/AgentRoomApp` | The SwiftUI app |
| `Sources/AgentRoomCLI` | The `agentroom` command |
| `Tests/AgentRoomCoreTests` | Unit tests; no network, no real agent CLI |

## Code style

- Swift 6 language mode with strict concurrency; no warnings.
- Logic goes in `AgentRoomCore` with a test; the app target stays thin.
- No third-party dependencies without a strong reason.
- Never build a shell string: run tools with `Process` and an argument array.
- Keep agents read-only by default, and never add a permission-skipping flag (the
  `AgentInvocation` check refuses any argument containing `dangerously`).
- Tests use neutral sample data (owner `alex`, repositories `acme/…`) and temporary folders.
- Comments say why, not what. Commit messages: a short subject, then the reason.

## Security

Please report vulnerabilities privately; see [SECURITY.md](SECURITY.md).
