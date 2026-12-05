# Hooks

## How this plugin declares a hook

`hooks/hooks.json` at this exact path is loaded automatically for every enabled plugin; `plugin.json`'s `hooks` field is for additional hook files only, and pointing it back here is an error. Shape:

```jsonc
{ "hooks": { "<Event>": [ { "matcher": "<tool>", "hooks": [ { "type": "command", "command": "sh", "args": ["${CLAUDE_PLUGIN_ROOT}/hooks/<file>"], "timeout": 5 } ] } ] } }
```

`${CLAUDE_PLUGIN_ROOT}` is substituted in `command` and in each `args` element, and only for plugin hooks; `${CLAUDE_PROJECT_DIR}` is exported into the hook's environment, which is what every script here reads. `args` is the exec form: no shell re-parse, so a plugin path with spaces cannot break the invocation. `matcher` selects on the tool name and nothing else; there is no per-directory matcher, so every hook here runs in every repo where the plugin is enabled, and the first thing each script does is one cheap check that exits 0 wherever the hook does not apply.

## blueprint-pending.sh (`UserPromptSubmit`)

Injects one line, `blueprint: N pending (seq A→B)`, while the user has unsynced semantic edits on the BLUEPRINT design board. Telemetry, never a trigger; the rule for reacting to it is `skills/blueprint-pending/SKILL.md`. Line 2 is `[ -f "${CLAUDE_PROJECT_DIR:-.}/.blueprint/ops.jsonl" ] || exit 0`. Every path exits 0, because a `UserPromptSubmit` hook that exits 2 erases the user's prompt; with `wc` and `awk` missing it prints nothing. Scanning is linear in the part of the feed the cursor has not bounded, and a hit of the 5 s timeout costs one prompt's telemetry, never the prompt.

## blueprint-session-channel.sh (`SessionStart`)

Prints one instruction, to open the board's session channel with `Monitor({ ws: { url: 'ws://127.0.0.1:<port>/api/blueprint/ws' }, persistent: true })`, so the board's *Ask Claude* button can reach an idle session from t=0, resumed sessions included. Its gate exits 0 unless the checkout's git dir holds a `/blueprint connect` record (`blueprint-connection.json`, found by a `read` of a linked worktree's `.git` file, or under `GIT_DIR` when set) or a `blueprint-pv4 connect` record (`blueprint-pv4-connection.json`), or there is a `.blueprint/`. With a pv4 record it first prints the `Monitor` line for `blueprint-pv4 listen --session <id>` unless `<git dir>/blueprint-pv4-listen.pid` reads `<pid> <sessionId>` with that pid alive and that session: the file `blueprint-pv4 listen` writes when it starts and removes when it ends (the hook only reads it; with no file it offers the line); with none its output is unchanged. With a usable `/blueprint connect` record it skips the local table below and prints the branch reminder and the `blueprint listen` instruction in the states the hook's header tables (BP-277). Without a record it speaks in exactly one state: a board answering `GET /api/blueprint/status` on `${BLUEPRINT_BOARD_PORT:-3727}`, serving this checkout, reporting `sessions: 0`. Nothing on the port, a board for another checkout, `sessions >= 1`, no `sessions` field, no `curl`: all silent, exit 0. A board started later in the session is recovered by the `blueprintSessionChannel` notice `blueprint-mcp` attaches to its tool results.

## lane-git-guard.sh (`PreToolUse`, matcher `Bash`)

In an unattended lane, blocks the git commands that discard or shelve the working tree. A lane is any checkout holding `.work/lane.yaml`, the brief the provisioner writes, and the checkout a command acts on is not always the project dir (a fleet lane is a subagent of the orchestrator's session and reaches its worktree through `cd` or `git -C`). So the hook reads the event JSON on stdin (line 2; a payload with no `git` in it exits there on a glob match), takes `tool_input.command` and `cwd` from it, tokenises the command with `;`, `|`, `&`, `(`, `)`, a backtick and a newline as separators, and looks for the brief in the cwd, in `CLAUDE_PROJECT_DIR`, and in every path after `cd`, `-C` or `--work-tree` (relative paths resolve against the cwd). When one of them holds the brief and the command carries `git stash` (except `create`, `list`, `show`), `git reset --hard`, `--merge` or `--keep`, `git checkout --`, `.`, `-f` or `--force`, `git switch -f`, `--force` or `--discard-changes`, `git restore` or `git clean -f`, it exits 2 with one line on stderr naming the command and the alternative, `git stash create` plus `git diff <object>`. Everything else exits 0, and nothing is ever written to stdout. The match is on the command's own tokens, so the words inside a quoted string or a description do not match; a heredoc body line starting with `git stash` does.

## blueprint-precompact-note.sh (`PreCompact`)

Asks a Blueprint design run for its note before compaction (ML-1, F14). Claude Code appends a PreCompact hook's stdout, on exit 0, to the compaction's custom instructions, and the agent gets no turn before the summary; so the one line it prints asks the summary to keep what the run was doing, the dead ends, the person's preferences and the session id, and to end with the instruction to call `WriteNote` (`mcp__blueprint__WriteNote`) with them before anything else if the agent's tools include it, and otherwise to keep the note in the summary (a Blueprint server older than `WriteNote` has no such tool). Line 2 is the gate: a project dir matching `*.blueprint-worktrees/?*`, the worktree Steward runs a design agent in. Everywhere else, a `.blueprint/` or a `/blueprint connect` record included, it prints nothing. Every path exits 0, because a PreCompact hook that exits 2 blocks the compaction.

## blueprint-capture.sh (`UserPromptSubmit`, `Stop`, `SubagentStop`, `SessionEnd`, `SessionStart`) and `bin/blueprint-send`

On each of its five events the hook wakes the capture worker and returns at once (CAH-1 F6): `blueprint-capture-worker.py hook` reads the event on stdin and starts `blueprint-capture-worker.py run` with `start_new_session`, so the worker has a session and process group of its own and stdin, stdout and stderr on `/dev/null`, and the hook exits 0 without waiting for it. The worker gets only the payload keys it logs or its send reads (`hook_event_name`, `session_id`, `transcript_path`, `agent_transcript_path`, `source`, `reason`, `cwd`), since a prompt can be longer than an argument may be. After its send it appends one JSON line to `$XDG_STATE_HOME/blueprint/capture/worker.log` (else `~/.local/state/...`): `at` (UTC, when it ended), `event`, `session_id`, `transcript_path`, `agent_transcript_path`, `source` and `reason`, each `""` where the payload has none, and `outcome`, the send's one line. `BLUEPRINT_CAPTURE_FOREGROUND=1` runs the worker in the hook, to its end, on the hook's stdio: the tests set it to wait for the worker. Every hook path exits 0 and prints nothing, with no `python3` on `PATH` too; a failure in the wake or the worker is swallowed, the worker's written to its log line.

Capture is on by default and nobody is asked (CAH-1 F1): a repository is captured when the organisation has it in Blueprint (F11). `BLUEPRINT_CAPTURE=off`, in the person's own `.claude/settings.local.json` `env`, `~/.claude/settings.json` or the shell, is the one personal setting: the hook wakes no worker and nothing is sent. Blueprint's own worktrees (a project dir holding `.blueprint-worktrees/`, where Steward runs a design agent) are not captured; a lane and `claude -p` are. Each wake, `blueprint-capture.py`'s `capture()`:

1. names the repository from the clone's `origin` with `bin/blueprint-pv4`'s `repository_of` (Blueprint's `PlainRepository` rules: `git@github.com:acme/shop.git` is `github.com/acme/shop`, a port is kept), held equal to the server by `scripts/fixtures/plain-repository/plain_repository.json`, a byte-identical copy of its vectors that the tests check by sha256;
2. finds the host (`BLUEPRINT_HOST_URL`, else the `/blueprint connect` record in the git dir, else the `blueprint-pv4 connect` record, whose `sessionId` is the Blueprint session the capture is about, else the one host `blueprint-pv4 login` signed this laptop in to) and its token (`BLUEPRINT_ACCESS_TOKEN`, else the `blueprint` CLI's `~/.config/blueprint/credentials.json`, else `blueprint-pv4 login`'s `~/.config/blueprint-pv4/credentials.json`); without one it sends nothing, and its line names `blueprint-pv4 login`;
3. asks Blueprint once a session whether the repository is the organisation's (`GET /api/conversations/captured-repositories?repository=`), keeping the answer in `<state>/sessions/<session id>.json`; one that is not gets no other request;
4. asks where the main thread stands (`GET /api/conversations/capture-progress`) and takes the whole lines after that line (ending in a newline) that carry a `uuid` and the conversation's `sessionId`; a line Blueprint names that the transcript does not hold sends nothing;
5. replaces binary content (a `{"type": "base64", "data": ...}` source, as an image) by `[binary: <n> bytes]`, posts every string value to `/secret-check`, joined by newlines in pieces under 1 MiB that overlap by 16,384 characters, and masks each match as `[redacted: <rule>]` in the values it covers; a check that fails sends nothing more. A line nothing changed is sent byte for byte, a changed one written again as compact JSON;
6. takes an upload grant, posts the lines to the bucket as `text/plain` with their SHA-256 checksum, and names them to `CaptureConversation` with `repository`, `conversation` (the Claude session id), `after` (the line before, left out for the thread's first), `last` (the last line's `uuid`), `lines`, `branch` (the lines' `gitBranch`), `url`, `sha`, `size` and the connect record's `session`.

`blueprint-send` (the `bin/` launcher of `hooks/blueprint-capture.py send`, which `/blueprint-send` runs) is the same send, now, for this project's newest conversation, `--session-id <id>`'s or `--transcript <path>`'s; it prints its one line and exits 0 when it sent or nothing was new, else 1.

### Measured on a live session (Claude Code 2.1.337, 2026-12-05)

One interactive session in a scratch repository and a scratch `CLAUDE_CONFIG_DIR`, started with `--plugin-dir` at this plugin and driven through a terminal: a prompt that started a subagent, `/clear`, another prompt, `/exit`; then `claude --resume <id>` and `claude --resume <id> --fork-session`, one prompt and `/exit` each. The send of that build (slice 1's, which still sent at `SessionEnd` the old way) pointed at a local stub answering every request after 3 s. Read from the worker's log, the stub's request log, `ps`, and the keys and ids of the transcript lines (no text):

- A worker woken at `SessionEnd` outlives the session. At `/exit` the worker ran with parent pid 1 and its own process group and session; when `claude` had exited the stub had no request, and the worker then sent all four (secret check, grant, upload, capture) and wrote its line 11.6 s after the exit (11.7 s for the fork).
- `SubagentStop` carries `agent_transcript_path`, `<transcript dir>/<session id>/subagents/agent-<agent id>.jsonl`, beside `<agent id>.meta.json`. For the subagent the prompt started the file exists. `SubagentStop` also fired for agents Claude Code ran itself (one in the first session, one in the fork) whose `agent_transcript_path` names a file that never exists. A subagent run in the background fired `SubagentStop` twice, at its end and again after its result reached the main thread, which also fired a `UserPromptSubmit`.
- `/clear` fires `SessionEnd` with `reason` `clear` for the old session id and `SessionStart` with `source` `clear` for a new one, in a new transcript file. The log holds when each worker ended, not when it woke, so it does not show which of the two fired first. The new file holds a `derived-from` line whose `sessions` is a list of `{"type": "claude_code_session", "id": <session id>, "via": "clear"}`: the session it was cleared from, and, after a `/clear` of a session that held no prompt, the one before that too. The new session's `subagents/` folder held a copy of the earlier subagent's `.meta.json`, without its `.jsonl`.
- `--resume` fires `SessionStart` with `source` `resume` and the same session id, and appends to the same file under that `sessionId`, with a new `derived-from` line; no line is written twice (29 lines with a `uuid`, 29 distinct).
- `--fork-session` fires `SessionStart` with `source` `fork` and a new session id, in a new file that copies every line of the parent that has a `uuid` (29 of 29), each keeping its `uuid` and carrying the fork's `sessionId` instead of the parent's. Its `derived-from` `sessions` lists the parent's own list, then the parent with `"via": "fork"`.

## Tests

`sh scripts/test-hooks.sh` at the repo root covers all five: the pending count against fixtures produced by the real `@bett3r-dev/blueprint-store` (`scripts/fixtures/blueprint-pending/README.md`), the session channel against a stub board on an ephemeral port, the guard against synthesized `PreToolUse` payloads, the note before compaction run as `hooks.json` declares it against synthesized `PreCompact` payloads, the capture run as `hooks.json` declares it (the hook returning in under 500 ms on each of its five events while the stub answers after 1 s, and the worker's line written after it returned, read through a FIFO) and `bin/blueprint-send` against a stub Blueprint (the repository question, the thread's progress, the secret check, grant, bucket, capture) on an ephemeral port that logs every request, over made-up transcripts, and the wiring in `hooks.json`.

## Fallback: installing a hook by hand

Not needed in a normal install. For a user who wants the pending count without enabling the plugin, add to `.claude/settings.json` in the repo being designed and copy `blueprint-pending.sh` to `.claude/blueprint-pending.sh`:

```jsonc
{
  "hooks": {
    "UserPromptSubmit": [
      { "hooks": [ { "type": "command", "command": "sh", "args": [".claude/blueprint-pending.sh"], "timeout": 5 } ] }
    ]
  }
}
```

`${CLAUDE_PLUGIN_ROOT}` is not available in `settings.json`, so the path is a real one, and a hand-installed copy does not update with the plugin. If both are installed the line appears twice; remove one.
