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

## D7 — The session-start and masked-secret notices wait for slice 6
kind: deviation
step: build · slice: 2 · decidedBy: executor
sources: [design:"The hook (plugin)", .work/slices.yaml slice 6 oracle, concern C3]
rejected: print them from the worker at Stop — a hook prints nothing unless its slice says so, and slice 6's oracle names both lines at SessionStart
supersedes: —
Slice 2's scenarios "Ana joins acme/shop" and the Stripe key end in a line Ana sees. Both lines are SessionStart output, which slice 6 owns; slice 2 records the masked count and every failure in the worker log's `outcome` field, which slice 6's status file will read. Slice 2's "then" is therefore asserted for what is sent; the two lines are asserted in slice 6.

## D8 — The capture rules are loaded from bin/blueprint-pv4, and the repository vectors are the server's file
kind: silent-seam
step: build · slice: 2 · decidedBy: executor
sources: [code:repository_of, code:signed_in_host (plugins/bett3r-ai-workflow/bin/blueprint-pv4), /home/tomas/bp-pv4-3/modules/branch_overrides/domain/testdata/plain_repository.json]
rejected: copy the two functions into blueprint-capture.py — two copies of one rule drift
supersedes: —
blueprint-capture.py loads bin/blueprint-pv4 as a module (no bytecode written). scripts/fixtures/plain-repository/plain_repository.json is a byte copy of the server's shared vectors (sha256 c0261421…), pinned by the vectors test; .claude/gate.sh's hooks surface gains it and bin/blueprint-send. The capture body's fields are read from /home/tomas/bp-pv4-3/modules/conversations/module.yaml:221-241; the stub's repository and progress routes from module.yaml:713-730.

## D9 — Wire shapes chosen where the design is silent
kind: silent-seam
step: build · slice: 2 · decidedBy: executor
sources: [design:fork CAH-1-F10, code:capture (plugins/bett3r-ai-workflow/hooks/blueprint-capture.py)]
rejected: —
supersedes: —
Binary content: a `{"type":"base64","data":…}` source keeps its shape and `data` becomes `[binary: <n> bytes]`. A changed line is written back as compact JSON (ensure_ascii off, lone surrogates escaped); an unchanged line goes as Claude Code wrote it. `after`, `thread` and `branch` are left out of the body when blank (the server reads absent as ""). Lines are kept when they carry a uuid and the transcript's own sessionId. When Blueprint's last line is missing from the transcript nothing is sent and the outcome names it (slice 5 recovers). /blueprint-send ignores BLUEPRINT_CAPTURE=off, as the person's explicit command; it still applies the repository rule and the secret check, and exits 0 or 1 (3 is gone).

## D10 — The secret check's pieces and overlap stay pinned on the hook path
kind: silent-seam
step: build · slice: 2 · decidedBy: verifier
sources: [code:chunks, code:redact (plugins/bett3r-ai-workflow/hooks/blueprint-capture.py), concern C4]
rejected: drop the three over-1 MiB tests with the ask they lived beside — the code they pin survives
supersedes: —
The first pass removed the chunking tests with the old ask. The fix round restores them on the hook path: values past 900 KB go in at least two checks each under 1 MiB, a private key across the cut is masked (OVERLAP=0 turns it red), and overlapping spans mask to the furthest end (deleting the merge turns it red). Open follow-up (low): the private-key fixture mirrors the cut constant (109 × 8,192) instead of reading where the hook cut from the stub's log.

## D11 — A line written on a detached HEAD is sent on no branch; only a line naming none asks git
kind: silent-seam
step: build · slice: 3 · decidedBy: verifier
sources: [code:segments (plugins/bett3r-ai-workflow/hooks/blueprint-capture.py), map.json CAH-1-F12 option A walk "Ana works on a detached HEAD", option B rejection]
rejected: treat `gitBranch: "HEAD"` as naming none and ask git — git's branch at send time is not the one the line was written on (the reason F12 option B was rejected)
supersedes: —
Claude Code writes `"HEAD"` on a detached HEAD (local count, no text copied: 1,813 `"HEAD"` and no `""`). The first pass sent such a line to git's current branch; fix round 1 maps it to no branch, and only a missing key or `""` falls back to `git symbolic-ref` in the project. A failure partway now says which segments are captured ("the first N of M segments are captured, the rest are not").

## D12 — The size fit keeps a line's identity and never grows a value
kind: silent-seam
step: build · slice: 3 · decidedBy: verifier
sources: [code:fit, code:KEPT (plugins/bett3r-ai-workflow/hooks/blueprint-capture.py), design.md:149, design.md:237, /home/tomas/bp-pv4-3/modules/conversations/aggregates/segment/record_segment_text_handle.go:42]
rejected: replace every string value until under — replacing uuid, sessionId and gitBranch sent a made-up branch and a `last` the transcript never holds, so every later send of the conversation failed for good
supersedes: —
A line that would reach 1 MiB has its largest string values replaced, largest first, by `[too large: <n> bytes]` (n the value's UTF-8 bytes after masking), skipping uuid, parentUuid, sessionId, gitBranch, type and timestamp at any depth and any value no longer than its marker. A line still over after that is sent alone in a segment over 1 MiB: the bucket allows 50 MiB and the server marks such a segment not stored (SaidTextMax applies to the rendered text), so progress still advances. Secrets are checked before the fit. "Under 1 MiB" is strictly below 1,048,576 bytes.

## D13 — The cut lives in capture(), which the worker and /blueprint-send share
kind: deviation
step: build · slice: 3 · decidedBy: verifier
sources: [code:capture (plugins/bett3r-ai-workflow/hooks/blueprint-capture.py)]
rejected: put the cut in blueprint-capture-worker.py as the slice's touches named — the send has lived in capture() since slice 2, and /blueprint-send would then not cut
supersedes: —
The plan's `touches:` for slices 3-6 name blueprint-capture-worker.py; since slice 2 the worker only calls capture() in blueprint-capture.py. Later slices should expect their logic there.

## D14 — The 500 ms hook bound flaked once under the gate's load
kind: shipped-finding
step: build · slice: 3 · decidedBy: verifier
sources: [scripts/test-hooks.sh:2044-2048, D6]
rejected: —
supersedes: —
During slice 3's gate run, run [1] of the hooks step failed "UserPromptSubmit … exit 0 in 606 ms (expected 0 in under 500)"; runs [2] and [3] and two idle runs passed, and the verifier's idle gate passed. The assertion is slice 1's and untouched by slice 3. Second occurrence after D6: a recurring flake, owed a disposition through /capture-learnings (a load-independent bound, or a lighter launcher).

## D15 — The capture hook is judged by order and a stand-in control, not a 500 ms clock
kind: in-lane-fork
step: build · slice: 1 · decidedBy: orchestrator
sources: [scripts/test-hooks.sh capture section (cap-timed.py, cap-control.sh), concern C3, design:fork CAH-1-F6, D6, D14]
rejected: raise the bound — still a property of the machine · a bound tied to the stub's delay (1000 ms) — still a clock; the hook took 711-949 ms with the CPU starved · a lighter launcher — python3's start (~36 ms) and the worker's imports (~18 ms) are the hook; lazy imports save under 1 ms, `python3 -S` changes how the worker starts, a pure-sh launcher needs setsid (absent on macOS); none removes the load dependence · the same launcher with BLUEPRINT_CAPTURE=off as the control — a wait before the setting is read grows the control too (sleep 2 in the launcher or main() passed the suite)
supersedes: D6, D14
Root cause: the 500 ms bound measured how fast the machine starts python3, not whether the hook waits (hook 50-135 ms idle; 697-949 ms with 8 CPU burners pinned with the suite to one core). Fix (commit 9d0f807, test only, no hook code changed): the stub holds every answer until the test creates a release file, so a hook that waits for Blueprint or for its worker never exits by itself (cap-timed.py kills it: 124, or 125 with a pipe open at 5 s); and the median of the five hooks' times must stay within the median of ten runs of a stand-in control (python3 reading the payload with the worker's seven imports, none of the hook's code) plus max(250 ms, the control's time). Proven: the foreground probe fails 14; a 3 s, 1 s, 0.5 s or 0.3 s wait after starting the worker fails; sleep 2 in the launcher or in main() fails; the base passes idle, with 16 burners spread and with 8 burners pinned to one core (where the old bound failed all five). The control's own exit is checked. Accepted limit: a wait under about 250 ms idle (about 0.7 s CPU-starved) passes the clock check; any wait for Blueprint itself is caught by the order. Slice 1's oracle, probe and scenario in .work/slices.yaml are reworded to match. Fix rounds: 2 (oracle-wrong: a bounded wait passed; oracle-wrong: a wait before the setting check grew the control).

## D16 — Each subagent file is a thread sent by capture(), main thread first
kind: silent-seam
step: build · slice: 4 · decidedBy: executor
sources: [code:threads, code:send_thread (plugins/bett3r-ai-workflow/hooks/blueprint-capture.py), /home/tomas/bp-pv4-3/modules/conversations/module.yaml:231-232, :713-723, D5, D13]
rejected: a thread per SubagentStop only — every wake reads every subagent file, so a missed stop is caught up
supersedes: —
On every wake capture() sends the main thread, then each `<transcript>/subagents/agent-<id>.jsonl` in name order under the main thread's rules; each body carries `thread` (the agent id) and `agent_type` (`agentType` from `agent-<id>.meta.json`, on every segment; left out with no meta file). Subagent lines carry the parent's sessionId, so the line filter is unchanged (a local key count over 774 subagent files, no text copied: 99.5% carry the parent's id; the rest are a forked pair's copies, D4's class). A SubagentStop for a path that never exists (D5) adds nothing. /blueprint-send sends threads too and exits 1 when any thread failed. The `agent-` prefix half of the name filter is unpinned (unobservable).

## D17 — A refused thread does not stop the next; Blueprint unreachable stops the rest and says so
kind: silent-seam
step: build · slice: 4 · decidedBy: verifier
sources: [code:capture, code:captured (plugins/bett3r-ai-workflow/hooks/blueprint-capture.py), hooks/README.md step 4]
rejected: let Unreachable end the whole send with "nothing was sent" — false once the main thread was captured, and slice 6's status reads the line · try every remaining thread after Blueprint stopped answering — a 5 s timeout per thread for nothing
supersedes: —
A refusal, a failed secret check or a lost line on one thread fails that thread only. When Blueprint stops answering, the line keeps what was sent, names the thread it stopped at, what of it was captured ("the first N of M segments are captured"), and "the N thread(s) after it were not sent"; those go on the next wake from where each thread stands. This also corrects the older main-thread case where segment 2 or later failed (checked in-process). A main-thread failure now ends "nothing was captured" rather than "nothing was sent". Fix rounds: 2 (design-silent: the Unreachable path; oracle-wrong: the suffix and stop were unpinned).

## D18 — Blueprint is asked where each thread stands on every wake; the saved place is only where to start reading
kind: deviation
step: build · slice: 5 · decidedBy: verifier
sources: [design:"The hook (plugin)" ("Before preparing anything it asks … where each thread stands"), fork CAH-1-F14, fork CAH-1-F7, .work/slices.yaml slice 5]
rejected: ask only when the saved place is lost or after a refusal, as the slice text says — an erased conversation must stop before anything is uploaded (F14), which needs the read first, and slice 2 pins that order
supersedes: —
The saved place (`<state>/places/<conversation>.json`: per thread the last line Blueprint holds and its byte offsets, plus an erased mark) lets the read start after that line while the bytes there are still that line; otherwise the file is read from the start. So "saved place L14, Blueprint at L9" cannot cause a refusal alone; the test makes one with a progress answer that lags. After a refusal the worker asks once per thread per wake and continues from Blueprint's line; a line the file lacks marks the thread diverged in the status file. [doc] follow-up: slice 5's behaviour and scenario text in the plan should say this.

## D19 — One send per conversation under a lock the system frees; every request and send is bounded
kind: silent-seam
step: build · slice: 5 · decidedBy: verifier
sources: [code:wait_for, code:request, code:unwatched (plugins/bett3r-ai-workflow/hooks/blueprint-capture.py, blueprint-capture-worker.py), fork CAH-1-F6, hooks.json]
rejected: a lock file created and deleted per send — a killed worker would block its conversation for good (a test now proves flock is freed after kill -9) · hand the work to the running worker — the owner's walk says the second waits and sends only what the first did not
supersedes: —
`<state>/locks/<conversation>.lock` (flock; msvcrt on Windows, unpinned here) is taken before anything is read. A send's lifetime is 300 s including the lock wait (BLUEPRINT_CAPTURE_LIFETIME_S), each request 30 s in total on a daemon thread (BLUEPRINT_CAPTURE_REQUEST_S); a timeout reads the same reason whichever timer fires first (fix round 1). Stop waits for its send, up to 50 s (BLUEPRINT_CAPTURE_STOP_WAIT_S), only in a run nobody watches (sdk entrypoints, a lane); hooks.json gives Stop 60 s, the others 5 s. The status file `<state>/status/<slug(conversation)>.json` holds at, conversation, repository, failed, outcome and diverged (thread → Blueprint's line), written after every send that got the lock; slice 6 reads it. Fix rounds: 1 (oracle-wrong: the lock's release on death was unpinned).

## D20 — A stretch is skipped only when the secret check refuses its text
kind: shipped-finding
step: build · slice: 5 · decidedBy: verifier
sources: [code:send_thread (blueprint-capture.py), /home/tomas/bp-pv4-3/handroutes/secret_check_serve.go:33-35, /home/tomas/bp-pv4-3/handroutes/document_upload_grant_serve.go:56, /home/tomas/bp-pv4-3/modules/conversations/module.yaml:242-256]
rejected: —
supersedes: —
Text the check refuses (a 4xx other than 401, 403, 408, 429) is checked again line by line, three tries each, and a run it still refuses goes as SkipCapture with the check's answer. A 5xx, an unreachable Blueprint or a store refusal stays a failure the next wake retries. Open (medium): the real /secret-check rarely refuses (only non-JSON or over 1 MiB, which chunks() avoids), and a single line still over 50 MB after the size fit would be refused by the upload grant for good and block its thread. Deciding what "can never be prepared" covers is owed. Low: the lock-death test does not assert the held request arrived before the kill (the mutant shows it is not vacuous today).

## D21 — A line over the upload limit after the size fit is a skipped stretch
kind: in-lane-fork
step: build · slice: 5 · decidedBy: orchestrator
sources: [code:oversized, code:upload_bytes (plugins/bett3r-ai-workflow/hooks/blueprint-capture.py), /home/tomas/bp-pv4-3/handroutes/document_upload_grant_serve.go:56, /home/tomas/bp-pv4-3/modules/record/objectsign/objectsign.go:34, /home/tomas/bp-pv4-3/modules/conversations/module.yaml:242-256, D12, D20]
rejected: wait for the grant's refusal — the grant answers 400 for a bad sha, type or session too, so telling them apart means matching the server's wording · shrink further — D12 keeps a line's identity fields · split one line across uploads — a segment is whole lines
supersedes: D20 (its open 50 MB case)
Coordinator's decision, built in f221711: a line whose bytes after masking and the fit, newline included, exceed the grant's bound (objectsign.MaxSize, 52,428,800 bytes, inclusive) is sent as its own SkipCapture, reason "the line is N bytes, over the L bytes an upload may be", found before any grant is asked; skips chain like captures (ASkipFollowsItsThread), so the lines after it are captured and the thread never blocks. BLUEPRINT_CAPTURE_UPLOAD_BYTES lowers the bound for tests and is clamped to the real one. Tests: a mid-thread line with the lines after it arriving and a second wake finding nothing new; the exact edge (limit bytes captured, limit + 1 skipped), red against a newline-excluded and a >= mutant; the default and the clamp. Fix rounds: 1 (oracle-wrong: the edge and the clamp were unpinned). [doc] follow-up, older than this change: fit()'s docstring says it returns None when nothing was replaced and that a line still over is sent as written; it returns None only under the segment size and always re-serializes a line over it.

## D22 — Slice 5's plan text says what was built
kind: deviation
step: build · slice: 5 · decidedBy: orchestrator
sources: [.work/slices.yaml slice 5, D18]
rejected: —
supersedes: —
Per the coordinator, slice 5's behaviour and two scenarios in .work/slices.yaml now say the worker asks Blueprint where each thread stands on every wake, the saved place only says where to start reading, and a refusal is corrected by asking once more (D18's [doc] follow-up, closed).

## D23 — A fork is a new conversation from the fork on, linked by follows and follows_at
kind: false-premise
step: build · slice: 6 · decidedBy: human
sources: [human (owner ruling 2026-12-05, via the coordinator), D4, blueprint-pv4 modules/conversations/module.yaml:240 (follows), fork CAH-1-F9]
rejected: capture the fork's copied parent lines again — the parent's history would be stored twice · treat a fork as a resume of the parent — the fork's turns would land in the parent's history
supersedes: D4
The owner ruled: a forked conversation (`claude --resume <id> --fork-session`) is captured as a new conversation holding only what comes after the fork, linked to its parent with `follows` + `follows_at`; the copied parent lines (same uuid, the fork's sessionId) are never sent again. Reading the fork back stops the parent at `follows_at`, so turns the parent took after the fork never appear in the fork's history; Blueprint's page shows "forked from <conversation> at turn <n>". Shared contract (fixed name, both halves): CaptureConversation's optional `follows` gains an optional `follows_at`, the uuid of the last line of the followed conversation that the new one holds; empty means the whole followed conversation (the /clear case, unchanged). The server half is added in blueprint-pv4 in parallel; the plugin codes to the contract and its test stub accepts `follows_at`. Slice 6 in .work/slices.yaml carries it.

## D24 — How the hook tells a fork's copies apart
kind: design-silent
step: build · slice: 6 · decidedBy: orchestrator
sources: [D23, live run on Claude Code 2.1.337 (slice 6 fix round 1, scratch config, deleted), hooks/README.md "Measured again for slice 6's fix round"]
rejected: a boundary marker inside the fork's file — none exists (derived-from sits among the opening lines; copies keep their parent's timestamps and carry no mark) · send the fork whole when the parent is missing — breaks D23's "copies never sent"
supersedes: —
Measured: a fork copies every parent line with a uuid ahead of its own lines; its file is first written at the first Stop (absent at SessionStart and the first UserPromptSubmit); no subagents/ folder is copied. Rule: the parent's transcript is looked up beside the fork, then in <CLAUDE_CONFIG_DIR or ~/.claude>/projects/*/<id>.jsonl; the copies are exactly the uuids the fork shares with it, and follows_at is the last of them in file order. With the parent nowhere, the worker's record of the fork's SessionStart (<state>/forks/<session>.json) marks the copies: every line stamped before it, wherever it sits. With neither, nothing the first read holds is sent and follows_at is left out (the fork's first turn may be lost; a parent line is never sent twice). A fork's subagent thread leaves out uuids shared with the parent's file of the same agent (defensive; not copied in 2.1.337). The lineage is worked out once and kept in the saved place. Open, Low: <state>/forks/ files are never cleaned up.

## D25 — The clear link is read from derived-from, and kept until a capture is accepted
kind: deviation
step: build · slice: 6 · decidedBy: orchestrator
sources: [D5, slice 6 verifier F4, blueprint-pv4 conversation_captured_apply.go (follows kept from any capture)]
rejected: pair SessionEnd reason clear with SessionStart source clear — D5 could not establish their order · send follows only when after is empty — lost for good when the first stretch is a SkipCapture
supersedes: —
A clear's follows is the first via: clear entry of the new transcript's derived-from line whose transcript exists here (via: compact entries naming the session itself are ignored). follows (and follows_at for a fork) goes on the main thread's captures until one is accepted, which sets linked in the saved place. Slice 6's behaviour text was reworded to say so.

## D26 — SessionStart's lines come from a local repository record
kind: design-silent
step: build · slice: 6 · decidedBy: orchestrator
sources: [design.md user story 8, F6/D15 (no request at SessionStart), slice 6 verifier F5]
rejected: ask Blueprint at SessionStart — breaks F6 · a per-event latency bound on SessionStart — would sit within ~70 ms of its limit and flake under load
supersedes: —
<state>/repositories/<slug(repo)>.json (captured, failures in a row, failing_since, last_sent, outcome, masked), written under its own lock after every send. failing = 3 failed sends in a row; behind = sends failing for 2 h or more. Each line is prefixed "Blueprint: " and what was said is kept in <state>/notices/. SessionStart's stdout is asserted exactly in its own cases and excluded from the C3 "printed nothing" accumulator; its stderr is still checked. /blueprint-send prints its line, then "blueprint-send: status: …". finish_started captures a conversation at SessionStart only when its file holds a uuid line past where the last read reached (saved place read), so a trailing cost-state line does not re-capture it. Open, Low: SessionStart's own time is bounded only by the median timing check.

## D27 — The first-time line appears one session late (product question, open)
kind: deviation
step: build · slice: 6 · decidedBy: orchestrator
sources: [map.json CAH-1-F1 option A walk ("the first time in the repository she sees one line"), F6/D15]
rejected: (pending the owner) — (b) a hedged line at the first SessionStart in any clone with an origin, without asking Blueprint · (c) ask Blueprint at SessionStart with a short wait (breaks F6)
supersedes: —
As built (a): the "your conversations go to Blueprint" line prints at the first SessionStart after a send learned that Blueprint captures the repository, so Ana's first session is sent before any line tells her. Also unmeasured: whether a SessionStart line reaches the person or only Claude's context. Both go to the owner.

## D28 — SessionStart's own work has a hard 1 s bound
kind: design-silent
step: build · slice: 6 (follow-up) · decidedBy: orchestrator
sources: [coordinator 2026-12-05, concern C3, D15, D26]
rejected: a child process with a deadline — another python3 start on every SessionStart · SIGALRM — main thread only, absent on Windows · an env override with a clamp — tests set the module constant instead
supersedes: —
The module load, the fork-start write, the git call and the repository-record read run in a daemon thread; the hook waits for it at most START_S = 1.0 s, prints the lines only if ready, exits 0 with nothing on stderr. The told record is written only after the line is printed (a line may be said twice, never lost). Pinned by a FIFO record nobody writes, a git that sleeps 8 s, and an in-process check. Risk: on a starved CPU a normal SessionStart may miss 1 s and say its line a session later. Closes D26's open Low.

## D29 — A fork's start record is removed once used, or after 30 days
kind: design-silent
step: build · slice: 6 (follow-up) · decidedBy: orchestrator
sources: [coordinator 2026-12-05, D24]
rejected: copy the start time into the saved lineage first — needed only while Blueprint holds nothing of the main thread, so no test could pin it · sweep by the file's started field — a damaged file has none
supersedes: —
<state>/forks/<session>.json is removed after an accepted main-thread CaptureConversation (a SkipCapture does not count, as with linked); any worker wake removes files there last written over 30 days ago. Edge: if <state>/places is deleted after acceptance the lineage is worked out again without the start time. Closes D24's open Low.
