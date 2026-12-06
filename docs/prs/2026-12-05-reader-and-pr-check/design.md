# The pull request check, plugin half (RPC-1, BP.121 and BP.122)

The design is blueprint-pv4's `docs/prs/2026-12-05-reader-and-pr-check/design.md` ("The plugin") with its plan's plugin slices P1-P4 (`plugin-slices.yaml` there). This branch builds them on `feat/blueprint-mcp-on-install` (BP.120, 0.124.0) as 0.125.0. L1, the live tracer that opens a real pull request, waits for the owner's go-ahead; W1 is the Steward's.

- P1: `hooks/blueprint-pull-request.sh` (PostToolUse) reports a pull request Claude opened, through a detached worker; `monitors/monitors.json` declares `blueprint-checks`.
- P2: the monitor prints a ready check once, in the session on its branch, from ChecksDue and its live stream.
- P3: the UserPromptSubmit hook prints it at the next prompt where no monitor runs.
- P4: the check names Blueprint's MCP tools, or says how to connect them; the `blueprint-pv4` skill says how to answer.

The server contract is assumed from the design, not built yet; `decisions.md` lists each point. The Claude Code facts the design rested on were measured on 2.1.337 and are in `plugins/bett3r-ai-workflow/hooks/README.md`.
