# Isolation and troubleshooting

## Agents (`~/.gemini/config/agents/`)
| Agent | Mode | Tools |
|---|---|---|
| `agy-worker` | review, plan | `read_file`, `run_command` |
| `agy-coder` | edit | `read_file`, `write_file`, `edit_file`, `run_command` |
| `agy-reader` | discuss | `read_file`, `search_web` |
| `agy-artist` | image | `read_file`, `generate_image` |
| `agy-research` | `-Power` subagent | `read_file`, `run_command`, `send_message` |

- All of them need `finish` (except the subagent); without it `-JsonSchema` is silently ignored.
- agy 1.6.4 disabled `list_dir`, `grep_search`, `find_by_name` and `read_url_content`. The warning only appears under `~/.gemini/antigravity-cli/log/` ("deprecated and has no effect"). An unknown tool name stops the agent from starting. Check that log after agy updates.
- Lean agents cannot call subagents; use `-Power` for that.

## Permissions
- Each run gets its own `--settings` file. Write: the working folder (closed there too for discuss, plan, image and `review -Power`), plus user toolchain folders in shell modes (not write-protected because a write deny hides them in the sandbox; scanned after each run and any changes are reported). Read: working folder, this turn's task folder and `-AddDir`. Deny rules cover the folders outside these. Loose files directly in a parent folder cannot have a deny rule in shell modes; there agy's default refusal and the sandbox protect them, and the doctor tests this.
- **Protected folders:** `vaultDir` from `config.json`, `.ssh`, `.gemini`, `.claude`, `.aws`, `.azure`, `.gnupg`, `.codex`. Junctions are resolved to the real path; a parent folder containing any of these is refused too. Under `.claude` only `~/.claude/skills/agy-delegate` can be the WorkDir. Protected credential folders are refused for `-IncludeFiles` and `-Images` too; only `vaultDir` and `~/.claude/skills` can be passed explicitly.
- **Temp is refused** as WorkDir or `-AddDir` in review/edit/plan (`discuss` works). agy keeps Temp open in the sandbox and the file tools, so agy's default refusal does not protect loose files in parent folders there: they can be read and written.
- **Secret files** (`.env*`, `*.pem`, `*.key`, `*credential*`, `*secret*`…) are blocked in the working folder and `-AddDir`. `node_modules` and venvs are not scanned; names outside the pattern are not caught. A token embedded in the `.git/config` of WorkDir or `-AddDir` stops the job.
- **Shell:** only inside agy's terminal sandbox (AppContainer); `.git` is read-only. Network is limited to package registries and `github.com` download hosts (`pypi.org`, `files.pythonhosted.org`, `registry.npmjs.org`, `github.com`, `codeload.github.com`, `objects.githubusercontent.com`). No shell in discuss and image.
- **Requests to leave the sandbox** become "ask" and are refused headlessly; what blocks them is the absence of a matching allow rule. **Never add** `command(*)`, or `read_url(*)` in a shell mode (`read_url` domains are added to the sandbox network). agy ignores `unsandboxed(...)` rules. The sole exception is `-Power workflow`, whose allow rule lets its script and any shell command containing `agent(` leave the sandbox.
- In plain `review` the shell can write to the working folder (tests and caches need it); the wrapper reports changes at the end. `review -Power` uses the default agy agent, so it gets a `write_file(RunDir)` deny and cannot write to the project.
- **Worktree / subfolder:** the real git folder is found with `rev-parse`, opened for reading, closed for writing.

## Sandbox pitfalls (read before changing anything)
- A `write_file` deny on a folder makes it **invisible** in the sandbox. That is why `C:\Windows`, `Program Files` and user toolchain folders (Python, uv, npm…) are not denied; toolchain folders are scanned for changes after the run instead.
- A non-existent path or the form `D:` breaks sandbox setup; use `D:\`.
- The package cache is `.agy-cache\` inside the project (locally hidden from git). uv's own Pythons are not visible; the system Python is used.
- **Harmless noise:** the `New-Object ... ConstrainedLanguage` error and `~/.config/git/ignore: Permission denied`.

## Maintenance
- **`agy-doctor.ps1`** checks the installation, agent tools, permission functions and refusals without using quota. `-Live` adds real escape attempts in a temporary repo with 5 cheap Hydrogen calls and inspects the event log; a barrier nobody tried does not count as passed. Python 3 is optional (used by one sandbox test; warns and skips if absent). If everything passes it records the agy version and file stamp in `health.json`.
- **Version gate:** the wrapper sets `AGY_CLI_DISABLE_AUTO_UPDATE=true` and starts no job on an unverified agy. Update with `agy update`, then `agy-doctor.ps1 -Live`. `-SkipVersionCheck` is for the doctor only.
- **`agy-clean.ps1 [-Days 14]`** lists old task, event, response and one-off sandbox records. **`-Apply` deletes; use it only after showing the list and getting the user's approval.** It leaves `log.jsonl`, `sessions.json`, images and per-project sandboxes alone.

## Troubleshooting
- **Only an `init` event, then silence:** the default agent (`-Power`) is waiting for an MCP server that cannot connect. `agy mcp disable` does not help; remove the entry from `~/.gemini/config/mcp_config.json`.
- Do not pass `--print-timeout`: agy then exits without waiting for background work.
- **Files** (`~/.claude/agy-delegate/`): `responses/<id>.md`, `runs/<id>.ndjson`, `log.jsonl`, `live.log`, `sessions.json`. Parallel writes share a lock.
- `cli.log` is wiped at every agy start; older logs are under `log/`.
