# Hooks

One hook: the lane git guard. The Blueprint client's hooks (the board's pending count and summon channel, the note before compaction, the conversation capture, memory in every prompt, the pull request check and its monitor) moved to the `bett3r-blueprint` plugin in this marketplace in 0.130.0, with `bin/blueprint-*`, `.mcp.json` and the `blueprint-*` skills and commands; install it beside this plugin to keep them.

## How this plugin declares a hook

`hooks/hooks.json` at this exact path is loaded automatically for every enabled plugin; `plugin.json`'s `hooks` field is for additional hook files only, and pointing it back here is an error. Shape:

```jsonc
{ "hooks": { "<Event>": [ { "matcher": "<tool>", "hooks": [ { "type": "command", "command": "sh", "args": ["${CLAUDE_PLUGIN_ROOT}/hooks/<file>"], "timeout": 5 } ] } ] } }
```

`${CLAUDE_PLUGIN_ROOT}` is substituted in `command` and in each `args` element, and only for plugin hooks; `${CLAUDE_PROJECT_DIR}` is exported into the hook's environment, which is what every script here reads. `args` is the exec form: no shell re-parse, so a plugin path with spaces cannot break the invocation. `matcher` selects on the tool name and nothing else; there is no per-directory matcher, so every hook here runs in every repo where the plugin is enabled, and the first thing each script does is one cheap check that exits 0 wherever the hook does not apply.

## lane-git-guard.sh (`PreToolUse`, matcher `Bash`)

In an unattended lane, blocks the git commands that discard or shelve the working tree. A lane is any checkout holding `.work/lane.yaml`, the brief the provisioner writes, and the checkout a command acts on is not always the project dir (a fleet lane is a subagent of the orchestrator's session and reaches its worktree through `cd` or `git -C`). So the hook reads the event JSON on stdin (line 2; a payload with no `git` in it exits there on a glob match), takes `tool_input.command` and `cwd` from it, tokenises the command with `;`, `|`, `&`, `(`, `)`, a backtick and a newline as separators, and looks for the brief in the cwd, in `CLAUDE_PROJECT_DIR`, and in every path after `cd`, `-C` or `--work-tree` (relative paths resolve against the cwd). When one of them holds the brief and the command carries `git stash` (except `create`, `list`, `show`), `git reset --hard`, `--merge` or `--keep`, `git checkout --`, `.`, `-f` or `--force`, `git switch -f`, `--force` or `--discard-changes`, `git restore` or `git clean -f`, it exits 2 with one line on stderr naming the command and the alternative, `git stash create` plus `git diff <object>`. Everything else exits 0, and nothing is ever written to stdout. The match is on the command's own tokens, so the words inside a quoted string or a description do not match; a heredoc body line starting with `git stash` does.

## Tests

`sh scripts/test-lane-git-guard.sh` at the repo root covers the guard against synthesized `PreToolUse` payloads, and its wiring in `hooks.json`.
