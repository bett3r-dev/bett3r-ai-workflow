# Decisions: 2026-12-05-blueprint-mcp-on-install (BP.120)

Append-only; ids are never reused. Each technical fork decided on the recommendation and checked against the owner's rulings in the developer-driven direction (memory developer-driven-blueprint-direction): Blueprint included by default, no developer discipline, no step the developer waits on.

## D1: a stdio bridge in the plugin, not an http entry
kind: fork · decidedBy: agent on recommendation
sources: [code.claude.com/docs/en/mcp "Use dynamic headers", "Scope hierarchy and precedence"; plugins-reference "User configuration"; measured on Claude Code 2.1.337]
rejected: http + `${user_config.host}` + headersHelper (a second configuration step, fails in every session without a login); `${BLUEPRINT_HOST_URL}` (an env var by hand); login runs `claude mcp add` (writes the person's config, token in .claude.json, stale after logout)
Only a process the plugin starts can learn the host from the login, which is per laptop. The bridge answers initialize itself, so no login or an unreachable tenant is a connected server with no tools, never a failure.

## D2: the tools only in an organisation repository
kind: fork · decidedBy: agent on recommendation
sources: [the capture's rule (CAH-1 F11): only the organisation's repositories are captured; the owner's bar names "every session of an organisation repository"]
rejected: every repository once signed in (94 tools' context in a personal repository; the organisation's memory is not that work's)
Asked of Blueprint once per session through CapturedRepositories, as the capture asks it. Raised as a product question in the report: whether a developer wants Blueprint's memory in a repository the organisation does not have.

## D3: dedup by reading the person's configuration, not by Claude Code's endpoint match
kind: fork · decidedBy: agent on recommendation
sources: [docs: plugins match configured servers by endpoint; a stdio command never equals an http URL]
rejected: give up dedup (two copies, against the bar); make the bridge's server http (D1)
The bridge reads user and local scope in `.claude.json` and the project's `.mcp.json`, read-only, and serves nothing when one names this host's MCP endpoint, under any name, either path spelling.

## D4: no login is quiet, with one instruction to Claude
kind: fork · decidedBy: agent on recommendation
sources: [the bar: a quiet, clear state; measured: a stdio server with no tools shows as connected]
rejected: a SessionStart line in every session (noise the person did not ask for); failing the server (an error in every session)
The MCP instructions tell Claude the login line, to give only when the person asks for Blueprint. A login made later brings the tools in within 30 s (list_changed, measured in claude -p).

## D5: the CLI and the bridge speak pv4's bare paths, no fallback to the old ones
kind: fix · decidedBy: agent (made in e35cccd by the BP.119 tracer, found here too; this branch builds on it)
sources: [pv4 CHANGELOG FD.396 "none of the old paths is served, aliased or redirected"; measured: login against master answered 403 on /_pv4/device/code]
rejected: try the new path then the old (keeps a dead protocol alive; the one older tenant, :8082, is to be updated by BP.134)
Root cause of a login that could not work against master, so the one step BP.120 rests on was broken. The test stub moved to the bare paths with it.

## D6: Blueprint worktrees get no tools from the plugin
kind: fork · decidedBy: agent on recommendation
sources: [hooks/blueprint-capture.py DESIGN_RUN, the capture's same exclusion]
A design run started by Steward brings its own Blueprint server; the plugin's would be a second copy whenever that one is configured where the duplicate check does not look (managed MCP, --mcp-config). Not verified against Steward's launch here.
