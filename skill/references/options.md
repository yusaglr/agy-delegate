# Rare options

- **`-Fix`**: in `edit` mode, runs a correction round in the same session on top of the uncommitted changes of the previous edit (not with `-NoSession`/`-NewSession`; repeat `-Power`/`-Plugins` if the edit used them). Refused if files changed after the edit, including untracked test output.
- **`-Model gemini-pro-orchestrator-neon`**: only if the user asks. For multi-file edits the default is `gemini-4-neon-medium`, hard work `gemini-4-neon-high`. The single orchestrator measurement used 72% of the 5-hour quota (may be inflated by concurrent jobs).
- **`-Plugins`**: uses the `*-plus` agent, which inherits the user's agy skills, rules and hooks. Fixed overhead grows from ~7K to ~13K tokens.
- **`-JsonSchema <file>`**: structured answer. Always pass a file path; inline JSON breaks on Windows.
- **`-Offline`**: also closes package registries and `github.com` download hosts in shell modes. Does **not** restrict workflow scripts or commands that leave the sandbox.
- **`-AddDir <folder>[,...]`**: extra read-only folders. Paths overlapping protected folders (parents included) and, in shell modes, paths under Temp are refused; secret files inside are blocked. Give one repo per entry: a token embedded in a nested repo's `.git/config` is not detected.
- **`-Mcp 'server/tool'[,...]`**: only the listed MCP tools. Never allow tools with outside effects such as build, submit or deploy. Not tested live.
- **`-CompactAt`**: auto-compaction threshold (default 80%; Neon/Helium window 512K). Effect on large sessions is unverified; summaries can lose facts, so `-NewSession -Handoff` is safer for critical context.
- **`-StallSec`** (180): time limit until the model takes its first step. After that only `-TimeoutSec` applies.

## `config.json`
Optional, at `~/.claude/agy-delegate/config.json`: `{"vaultDir": "C:\\Users\\you\\Notes"}`. This folder is never opened to Gemini; its notes (and files under `~/.claude/skills`) can only be passed explicitly with `-IncludeFiles`/`-Images`, while protected credential folders are refused for those too. If the file exists but the path is wrong, no job starts.

## `-Power` (review/edit/plan; runs the default agy agent with the same permissions)
Every worker uses quota: run `-QuotaInfo` first and limit the worker count in the task file. Cannot be combined with `-Compact`. `review -Power` cannot write to the project, not even test caches.

| Option | When |
|---|---|
| `boost` | Hard bug, race condition, work a single agent got stuck on |
| `goal` | Long job with a clear finish line ("all tests pass"); put the criterion in the task |
| `swarm` | Big job that splits cleanly by file or package |
| `workflow` | The same check over many files, collected in one table. **Forbidden in edit.** Its script and any shell command containing `agent(` can run outside the sandbox, so use it only on trusted repos. The wrapper saves the full script to `runs\<id>.workflow.py.txt` and warns if any shell command contained `agent(` or if the script has calls other than `agent()`/`parallel()`; inspect them and tell the user. |
| `teamwork` | Only if the user asks for it by name. The most expensive; uses `~/teamwork_projects`. |

## Not available headlessly, and out of scope
- `/diff`, `/btw`, `/fork`, `/context`, `/grill-me` are interactive. Use edit mode instead of `/generative`.
- Notebooks: have it write the `.ipynb` and run it with `jupyter nbconvert --execute`.
- Out of scope: browser subagent, `/schedule`, `/automation`, `/learn`, Remote Agents, Python SDK.
- If the image model returns 503 (capacity), retry later.
