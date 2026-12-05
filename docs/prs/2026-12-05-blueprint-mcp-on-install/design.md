# BP.120: installing the plugin connects Blueprint's MCP by itself

Work item 2026-12-05-blueprint-mcp-on-install, blueprint-pv4 ROADMAP row BP.120 (developer-driven Blueprint, brief `docs/designs/developer-driven-blueprint/README.md` in blueprint-pv4). Base: origin/master dd0a6f5 (0.123.0).

## The bar (owner)

Blueprint is included by default and never depends on the developer's discipline. Install the plugin, log in once (the step the capture hook already needs), and the MCP tools are there in every session of an organisation repository, with no `claude mcp add`. No login: a quiet, clear state, not an error in every session. A server added by hand: never two copies.

## What Claude Code gives a plugin (checked 2026-12-05, Claude Code 2.1.337, code.claude.com/docs/en/mcp and plugins-reference)

- A plugin ships MCP servers in `.mcp.json` at its root (or `mcpServers` in plugin.json); they start in every session where the plugin is enabled. Tools are `mcp__plugin_<plugin>_<server>__<tool>`, the server `plugin:<plugin>:<server>`.
- An http server's `url` and `headers` expand `${VAR}`, `${VAR:-default}` and `${user_config.KEY}`; nothing a helper prints can set the URL. `headersHelper` runs a command for the headers at each connect, without the person's credential-like environment variables, and cannot read `${user_config.*}`.
- A plugin server is a duplicate of a configured one when its endpoint (URL or command) is the same; the configured one wins. A stdio command never equals an http URL.
- A server whose connect fails shows `Failed to connect` in `/mcp` and `claude mcp list`; a 401 to a configured `Authorization` is reported as failed. A stdio server that connects and lists no tools is `connected`, silently.
- A stdio plugin server gets `CLAUDE_PROJECT_DIR` and the session's environment (measured: `BLUEPRINT_HOST_URL` and `BLUEPRINT_ACCESS_TOKEN` reached it). User and local scope live in `.claude.json` under `$CLAUDE_CONFIG_DIR`, else `~` (measured: `claude mcp add --scope user` wrote `$CLAUDE_CONFIG_DIR/.claude.json`).
- Measured in `claude -p`: a server's `notifications/tools/list_changed` mid-session brings its new tools in (ToolSearch found and called one that was absent at init).

## The server side

Nothing to change. pv4 serves MCP at `/api/mcp` (FD.396 made pv4's own paths bare; `/api/pv4/mcp` is gone) and takes a `pv4s_` device token as Bearer: blueprint-pv4 `e2e/app_device_mcp_test.go` lists laptop_agent's tools to a device session, CapturedConversation among them. Measured on a throwaway instance of blueprint-pv4 master d7891c8b2: 94 tools for a device session of an admin member.

## The design

`.mcp.json` declares one stdio server, `blueprint-pv4`: `python3 ${CLAUDE_PLUGIN_ROOT}/bin/blueprint-mcp`. It is a bridge: it answers `initialize` and `ping` itself and posts each `tools/list` and `tools/call` to the tenant's `/api/mcp` with the login as Bearer, the answer back under the client's id. Host and token are the capture's (`target`, `token_of` in `hooks/blueprint-capture.py`), so the tools come from where the capture sends. At `initialize` it decides, and never fails the connection:

1. a Blueprint worktree (`.blueprint-worktrees/`): off, the run brings its own server;
2. no origin remote: off;
3. no login: off, and its MCP instructions tell Claude the login line, to say only when the person asks for Blueprint;
4. a server added by hand for the same endpoint (user or local scope in `.claude.json`, or the project's `.mcp.json`; any name; origin equal, path `/api/mcp` or `/api/pv4/mcp`): off;
5. `CapturedRepositories` for the origin's repository: no row, off; no answer (5 s bound), a 401 or another status, off for now.

Off lists no tools and answers a call as an error naming why. While off for a reason that can change (3, or 5 without an answer) it decides again every 30 s and, once on, sends `notifications/tools/list_changed`.

Found on the way: `bin/blueprint-pv4` still spoke pv4's old paths (`/_pv4/device/code`, `/_pv4/device/token`, `/_pv4/session`, `/_pv4/sign-out`, `/pv4/live/...`), so `blueprint-pv4 login` answered `LOGIN_FAILED ... 403` against blueprint-pv4 master; the tests' stub served the old paths too. The BP.119 live tracer found the same and fixed it in e35cccd (0.123.1, branch fix/pv4-bare-paths); this branch is built on it.

## Alternatives rejected

- **http server in `.mcp.json` with `url: ${user_config.host}/api/mcp` and a `headersHelper` reading the login file.** Native dedup by URL, but the host is asked a second time at plugin enable (two places to configure), the server connects in every repository, and with no login the helper's empty header makes the server fail in every session: the error state the bar forbids.
- **`url: ${BLUEPRINT_HOST_URL}/api/mcp`.** Depends on an environment variable every developer sets by hand; unset, the URL stays literal and the server is misconfigured in every session.
- **`blueprint-pv4 login` runs `claude mcp add` for the person.** Writes the person's Claude Code configuration from a CLI, puts the token in `.claude.json` (or a helper path that moves with each plugin version), leaves a stale entry after logout or a token change, and is still not "installing the plugin connects".
- **The skill or a SessionStart hook tells Claude to run `/blueprint connect`.** Depends on Claude and the person acting each time; the owner ruled out discipline.
- **A server change so the tenant serves a fixed URL per organisation.** Does not remove the per-tenant host; nothing to gain over the bridge.

## Risks

- The tool names change from `mcp__blueprint-pv4__*` (hand-added) to `mcp__plugin_bett3r-ai-workflow_blueprint-pv4__*`. Hooks or permission rules naming the old prefix do not match the plugin's server. The skill names both.
- The duplicate check reads `.claude.json`'s layout (user `mcpServers`, local `projects[<dir>].mcpServers`) and the project `.mcp.json`; a server from managed MCP, `--mcp-config` or a claude.ai connector is not seen, and would show twice.
- `python3` missing: the server fails to connect in every session (the capture hook is silent without it). Every machine this plugin serves has it today.
- A tenant older than pv4 FD.396 (`/api/pv4/mcp`, `/_pv4/device/*`) no longer works with this CLI or bridge: FD.396 kept no alias. The :8082 instance must take master first (BP.134).
