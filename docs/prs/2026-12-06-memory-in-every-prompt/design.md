# Memory in every prompt, plugin half (BP.123, unit 4)

The design is blueprint-pv4's `docs/prs/2026-12-06-memory-in-every-prompt/` (design.md "The hook (plugin)" and "The contract", decisions D1-D24, slices P1-P6). This branch builds the plugin slices on 0.125.0 as 0.126.0; the server half (`PromptMemory`, slices S1-S7) is built in parallel against the same contract. L1, the live proof, needs a Blueprint instance with memory and a login, and waits.

- P1: `hooks/blueprint-memory.sh prompt` (UserPromptSubmit, timeout 20) posts one tools/call of PromptMemory to `/api/mcp` and prints the rows' lines as `additionalContext`, between `bpm-<hex>` marks under a fixed instruction.
- P2: silent where it must be: `BLUEPRINT_MEMORY=off`, `agent_id`, a design worktree, no origin, no host or token, a repository that is not the organisation's, no python3, an empty answer; `BLUEPRINT_CAPTURE=off` alone still gets memory (D1).
- P3: a 15 s deadline, then nothing; any failure writes `<state>/memory/status.json` and backs off 30 s doubling to 10 minutes.
- P4: the seen set per session, sent as `seen`, emptied by `blueprint-memory.sh start` at a compaction.
- P5: each line one line, cut at 700; the block under 6,000 characters; the tools named under the session's prefix, or none.
- P6: the capture's SessionStart says once per session when memory has failed for over 10 minutes; docs; 0.126.0.

Choices the design left open, taken here:

- An answer with no `hit` row (only a `more` row) prints nothing: the related count alone tells Claude nothing it could use (user story 2).
- Only the hits printed join the seen set; one dropped by the 6,000-character cap is not marked seen.
- A repository that is not the organisation's writes no status; a failed organisation question (Blueprint down, 401) counts as a failure and starts the backoff.
- The memory line at SessionStart is the capture's (D21), so it is printed only where capture runs: with `BLUEPRINT_CAPTURE=off` a failing memory is not announced, and only in a repository the capture has learned is the organisation's. Its words: "Blueprint: memory has not been reached since <last success> (<outcome>): Claude works without it; BLUEPRINT_MEMORY=off turns it off".
- `blueprint-checks.py`'s rule for the Blueprint MCP prefix moved to a module function, `tools_prefix`, which both hooks call.
