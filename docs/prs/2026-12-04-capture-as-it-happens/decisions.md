# Decisions after the design — 2026-12-04-capture-as-it-happens (plugin half, /build)

The design lives in bett3r-dev/blueprint-pv4 at docs/prs/2026-12-04-capture-as-it-happens/design.md; this record holds the plugin half's build decisions.

## D1 — The plan is re-indented so worktree-pool reads it, and the slices run one at a time
kind: deviation
step: build · slice: — · decidedBy: orchestrator
sources: [code:parse_slices (bett3r-ai-workflow 0.119.0 scripts/worktree-pool.py), .work/slices.yaml]
rejected: stop blocked-on unreadable-plan — the plan is valid YAML; only its list indentation was outside the narrow reader's shape · run slices 3, 4 and 5 in three pool worktrees — all three rewrite blueprint-capture-worker.py and the capture section of scripts/test-hooks.sh, so landing them in parallel would conflict in the same functions
supersedes: —
`worktree-pool size` answered `outcome=error reason=unreadable-plan`: the plan wrote list items at the parent key's column (`- id:` at column 0, `depends_on:` items at the key's column), which the reader does not take. The plan was re-dumped with indented sequences; the parsed content is identical (yaml.safe_load equal). The pool then sized width=3 pool=3; the run passes `--max-parallel 1` (pool=0) for the reason above.

## D2 — The session-end send moves into the worker
kind: deviation
step: build · slice: 1 · decidedBy: executor
sources: [design:"The hook (plugin)", map.json CAH-1-F6 walk "Ana ends the session right after a turn"]
rejected: keep the old send in the hook beside the wake — the hook would still wait for Blueprint at SessionEnd, against the walk
supersedes: —
The worker runs the old `blueprint-capture.py hook` as a subprocess at SessionEnd, so ask/always keep working until slice 2 removes them. All five events get a 5 s timeout (Stop was 10 s, SessionEnd 30 s): the hook no longer waits for the send, and Claude Code gives plugin SessionEnd hooks 1.5 s whatever the timeout. Failures in the wake and worker are swallowed; a secret the send finds stays pending for the next session to raise.

## D3 — The detach is pinned by pipes and by session and group ids, not by timing alone
kind: silent-seam
step: build · slice: 1 · decidedBy: verifier
sources: [code:cap-timed.py, code:cap-detached.py (scripts/test-hooks.sh), code:hook (plugins/bett3r-ai-workflow/hooks/blueprint-capture-worker.py)]
rejected: the 500 ms timing alone — a worker that inherits the hook's stdout or session stays green against it
supersedes: —
The first pass gave the hook regular files and timed only its exit. The fix round runs the hook on pipes, as Claude Code does, and times until both reach end of file; a new check asserts the worker leads its own session and process group with fds 0-2 on /dev/null. Mutants: dropping the DEVNULLs fails 12; dropping start_new_session fails 5. The worker log in the tests is a FIFO, which proves the line is written after the hook returned.

## D4 — A forked transcript copies its parent's lines under the fork's session id
kind: false-premise
step: build · slice: 1 · decidedBy: orchestrator
sources: [live run, Claude Code 2.1.337, 2026-12-05; design:Risks "Fork and resume" (design.md:292); design.md:237]
rejected: work around it inside slices 2-5 — the slice's gate says a live fact against the design stops and is reported · filter copies by sessionId — the copies carry the fork's id, so the filter keeps them
supersedes: —
Measured: `claude --resume <id> --fork-session` writes a new transcript that copies every parent line with a uuid (29 of 29), each keeping its uuid with sessionId rewritten to the fork's. The fork's derived-from line lists the parent with `via: fork`. Under the design's rule ("whole lines that carry an id and whose session is the transcript's own") a fork would be captured twice, the outcome design.md:292 warned of. Resume keeps the session id and appends; no uuid repeats. Recommendation, taken as the build's technical default unless the owner rules otherwise: a fork is a new conversation that follows its parent, as a clear does (fork CAH-1-F9), and the lines it copied (uuids present in the parent transcript derived-from names) are not sent again. It belongs with slice 6, which already links a clear through derived-from. Owner question: does a forked conversation in Blueprint show the parent's history again, or only what happened after the fork, linked to the parent?

## D5 — SubagentStop also fires for Claude Code's own agents, whose transcripts never exist
kind: shipped-finding
step: build · slice: 1 · decidedBy: executor
sources: [live run, Claude Code 2.1.337; plugins/bett3r-ai-workflow/hooks/README.md]
rejected: —
supersedes: —
Measured: SubagentStop carries agent_transcript_path `<dir>/<session>/subagents/agent-<id>.jsonl`, present for a started subagent; it also fired for two agents Claude Code ran itself whose paths never exist, and a background subagent fired SubagentStop twice plus one UserPromptSubmit. Slice 4, which reads subagent files, must treat a missing file as nothing to send. /clear gave SessionEnd reason clear and SessionStart source clear with a new id and file; the new file's derived-from.sessions lists {type: claude_code_session, id, via: clear}. A worker started at SessionEnd ran on with parent pid 1 and sent 11.6 s after claude exited.

## D6 — The 500 ms bound is load-sensitive
kind: shipped-finding
step: build · slice: 1 · decidedBy: executor
sources: [scripts/test-hooks.sh capture section]
rejected: —
supersedes: —
Stop and SessionStart take about 200 ms (two Python starts, spikes to 410 ms); one gate run at load average ~8 failed under bash at 1129-1279 ms. It passes at normal load. The second Python start goes when slice 2 removes `blueprint-capture.py hook`.
