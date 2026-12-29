---
name: agy-delegate
description: Delegates work to Gemini through the official Antigravity CLI (agy) to save Claude usage. Use when the user says "have Gemini/Neon do it", "delegate", "save my credits", "get a second opinion", "generate an image/icon/mockup" (Turkish - "Gemini'ye/Neon'a yaptır", "devret", "kredimi koru", "planlayalım/tartışalım", "görsel üret"), or when a bulky, test-verifiable coding or review job comes up. Private notes only on explicit request.
---

# agy-delegate (v5)

Wrapper: `~/.claude/skills/agy-delegate/agy-delegate.ps1` · rare options: `references/options.md` · isolation and troubleshooting: `references/security.md`

Reply to the user in their language; write task files in English.

## Before delegating: four gates
If any answer is no, do the work yourself:
1. **Bulky:** more than ~50 lines or a few files. Delegating small work costs more.
2. **Decided:** architecture and behaviour are settled. If not, use `discuss` first.
3. **Verifiable:** a command proves the result (test, build, type check).
4. **Bounded:** the area to touch is clear.

**Do not delegate:** debugging with an unknown root cause, auth/payment/security code, code the user is writing in order to learn, private notes (unless explicitly asked). Decisions always belong to the user.

## Full delegation (edit): the flow that saves Claude usage
Reading file after file to write a detailed spec means doing the job twice. Instead:
1. **Write a short brief without reading the code** (scratchpad, UTF-8 `.md`, ~15 lines): goal, acceptance criteria, what not to touch, verification command. Gemini does the exploration.
2. **Hand over the whole job at once.** Needs a clean git tree and an `agy/<topic>` branch or worktree.
3. **Read the output:** the wrapper prints `diff --stat`, the commands that really ran in the sandbox (with exit codes) and a READ FIRST list.
4. **Read the risky parts, then run the tests yourself.** Order matters: your tests run outside the sandbox. Read the listed lines, public API, data formats, unexpected files and the assertions of changed tests. Do not read the mechanical bulk line by line.
5. **If it is wrong,** send **one** correction round with the error, using `-Fix` in the same session (refused if files changed since the edit). If it still fails, do it yourself or `git restore .`.
6. Commit only with the user's approval.

## Modes
| Mode | What it does | Default model |
|---|---|---|
| `review` | Evidence-backed report from running commands; no file editing tools (`-Power` cannot write to the project). Clean git repo or `-IncludeFiles` | `gemini-4-neon-medium` |
| `edit` | Writes code, tests, fixes | Neon-medium; hard work Neon-high |
| `plan` | Investigates, writes a plan | Neon-medium |
| `discuss` | Second opinion. Reads files, searches the web; no shell | `gemini-4-neon-high` |
| `image` | Creates/edits images (`-Images`, `-OutDir`) | Hydrogen-medium |

- **discuss limits:** cannot list folders, search file contents or open URLs. The wrapper supplies the file list; read any needed page yourself and pass its text with `-IncludeFiles`. Present the answer side by side with your own view.
- **Other models:** simple work `gemini-4-hydrogen-low/medium`, hard work `gemini-4-neon-high/xhigh`. `gemini-pro-orchestrator-neon`, Carbon and `-Power teamwork` only if the user asks.

## Call
```powershell
& "$env:USERPROFILE\.claude\skills\agy-delegate\agy-delegate.ps1" -Mode edit -WorkDir <repo> -TaskFile <task.md>
```
- **Time:** in the foreground use `-TimeoutSec 540` with a 600000 ms tool timeout; use `run_in_background` for long jobs.
- **Session:** same folder + mode group (review/plan, edit, discuss) continues the same conversation; `-Power` and `-Plugins` runs have their own. New topic: `-NewSession` (with `-Handoff "<summary>"` if needed); large context: `-Compact "<focus>"`; parallel jobs: `-NoSession`.
- **Announce** every delegation in one line: `→ Delegated to Neon (edit, new session): <what>`. Do not ask permission for review, discuss, or edit on an `agy/` branch.
- **WorkDir limits:** review/edit/plan cannot run under Temp; under `.claude` only this skill's own folder is allowed.
- **Watching:** `agy-watch.ps1` in a terminal tab follows the live log.

## Result
- Any status other than `SUCCESS` (`NO_RESPONSE`, `BLOCKED`, `STALLED`, `TIMEOUT`, `CONV_LOST`) is a failure. On `CONV_LOST`, run the same command again.
- `denials > 0`: the result may be incomplete; check why.
- On `GIT CHANGED`, `TOOLCHAIN CHANGED` or `OUTSIDE SANDBOX`: stop, inspect, tell the user.
- **Version gate:** no job starts on an unverified agy version, and auto-update is off (`AGY_CLI_DISABLE_AUTO_UPDATE`). Update deliberately: `agy update`, then `agy-doctor.ps1 -Live` (5 cheap calls). On FAIL, stop delegating and tell the user. Also run it after changing the wrapper or the agents (`-SkipVersionCheck` is for the doctor only).
- Reports are claims; check quoted lines in the files.

## Quota
There is no hard threshold, only a forecast. Run `-QuotaInfo` before big jobs. If a job would not fit, split it, use a cheaper model or wait for the reset. If Gemini runs out (not for discuss), agy has a separate Claude pool: `claude-sonnet-5-5-medium`, hard work `claude-opus-5-5-high`; tell the user.

## Fixed rules
- Only the official `agy.exe`, always with an explicit `--mode`. Never `--mode auto` or `--dangerously-skip-permissions`. Never touch token files in `~/.gemini`.
- Never send secrets, personal data or application documents.
- The [terms](https://antigravity.google/terms) and [FAQ](https://antigravity.google/docs/faq) (read 29 December 2026) allow calling the unmodified agy headlessly from another tool. Raw model proxies, reusing its token and account sharing are forbidden.
