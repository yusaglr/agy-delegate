# agy-delegate

**English** | [Türkçe](README.tr.md)

A [Claude Code](https://code.claude.com/docs) skill that hands bulky coding work to Gemini through the official [Antigravity CLI](https://antigravity.google) (`agy`). Claude writes a short brief and checks the result; Gemini explores, edits and runs the tests inside a sandbox.

> Windows only (PowerShell 5.1). Personal project, not affiliated with Anthropic or Google.

## Why
Large mechanical jobs use up Claude's usage limits quickly. If you also have a Google AI plan, its Gemini quota can take that load. The aim is to spend Claude on decisions and verification.

## How it works
```
you → Claude Code → agy-delegate.ps1 → agy (headless) → Gemini
                          │
                          ├─ per-run permission file, secret files blocked
                          ├─ shell only in agy's terminal sandbox
                          └─ returns: report, diff stat, commands that really ran, lines to read first
```

| Mode | Purpose |
|---|---|
| `edit` | Writes code and runs tests on an `agy/<topic>` branch; `-Fix` adds a correction round |
| `review` | Report backed by commands it ran |
| `plan` | Investigates and writes a plan |
| `discuss` | Second opinion with web search, no shell |
| `image` | Creates or edits images |

Conversations continue per project, and every call shows how much Gemini quota it used.

## Install
You need Windows 10/11, Git, Claude Code, and Antigravity CLI signed in with your own account. Python 3 is optional (used by one sandbox test in the doctor).

```powershell
git clone https://github.com/yusaglr/agy-delegate.git
cd agy-delegate
powershell -ExecutionPolicy Bypass -File .\install.ps1
powershell -ExecutionPolicy Bypass -File "$env:USERPROFILE\.claude\skills\agy-delegate\agy-doctor.ps1" -Live
```

The last command tries to break out of the sandbox with 5 cheap Gemini calls. No job starts until it passes for your agy version. The latest verified version is 1.6.5.

If you keep private notes in a folder, protect it with `install.ps1 -VaultDir <folder>`.

## Use
Ask Claude Code in plain words:

- "Have Neon add type hints to `src/` and make mypy pass" (Neon is the default Gemini model)
- "Get a second opinion on this plan"
- "Review this branch with Gemini"

Or call the wrapper directly:

```powershell
& "$env:USERPROFILE\.claude\skills\agy-delegate\agy-delegate.ps1" -Mode review -WorkDir C:\code\my-repo -Task "Find race conditions in the queue code"
```

## Security
- Gemini can write to the project and, in shell modes, user toolchain folders (Python, uv, npm…), which are scanned after each run so any changes are reported. `.git` is read-only and the network is limited to package registries and `github.com` download hosts.
- `.ssh`, `.claude`, `.gemini`, cloud credential folders and your notes folder cannot be used as the project or as an extra folder. Protected credential folders are refused for `-IncludeFiles` and `-Images` too; only your notes folder and `~/.claude/skills` can be passed explicitly.
- `agy` auto-update is turned off for these runs, because an update can change permission behaviour. After `agy update`, run the doctor again.

**Limits**
- Project files Gemini reads are sent to Google. Do not use this on code you may not share.
- Secret files are found by name (`.env`, `*.pem`, `*secret*`…). A secret inside an ordinary file is not caught.
- `-Power workflow` runs its script **outside** the sandbox, and its allow rule lets any shell command containing `agent(` leave the sandbox too. Use it only on repos you trust.
- The sandbox belongs to `agy`; this project configures and tests it but cannot guarantee it.
- `-Mcp` has not been tested live.

Details: [security.md](skill/references/security.md) · [options.md](skill/references/options.md)

## Terms
This tool calls the unmodified `agy` with your own account. When read on 29 December 2026, the [Antigravity terms](https://antigravity.google/terms) and [FAQ](https://antigravity.google/docs/faq) allowed this. Check them yourself, since they can change. It does not proxy models, read tokens or share accounts.

## Layout
| Path | Content |
|---|---|
| `skill/SKILL.md` | Instructions Claude reads |
| `skill/agy-delegate.ps1` | The wrapper |
| `skill/agy-doctor.ps1` | Health and escape tests |
| `skill/agy-clean.ps1`, `skill/agy-watch.ps1` | Clean old records, follow the live log |
| `agents/` | Minimal agent definitions for `agy` |

## License
[MIT](LICENSE)
