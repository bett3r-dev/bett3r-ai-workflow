# bett3r-ai-workflow

A Claude Code plugin that encodes a vertical-slice, dual-gated development flow. It ships the method and the roles, reading each host repo's own conventions (`.claude/rules/`, installed framework plugins, `.blueprint.config.json`) at runtime, so one flow fits any repo. Nothing lands on a single signal: a slice is done when its test passes **and** a verifier confirms the host's invariants, and a unit lands with its record committed beside the code.

## The flow

| Phase | Command | What it does |
|---|---|---|
| Start | `/bett3r-ai-workflow:start` | Cuts the branch, writes a fresh `.work/mode.yaml` with the base sha; runs no suite. |
| Design | `/bett3r-ai-workflow:design` | Grills the design to shared understanding, sharpening the domain model, then commits `design.md` (plus a clickable `map.json`/`map.html` for a fork-shaped design) in the folder `work-docs-path` names, `docs/prs/<id>/` by default. |
| Plan | `/bett3r-ai-workflow:plan` | Cuts the design into vertical slices, tracer bullet first, into `.work/slices.yaml`; `--publish` also creates Jira sub-tasks. |
| Build | `/bett3r-ai-workflow:build` | Per slice: executor → test gate → scope-check and verifier → commit; writes `decisions.md` and `build-summary.md`. |
| Verify | `/bett3r-ai-workflow:verify-build` | Runs the host gate, one whole-PR review, the dev checklist, ADRs, the concerns and the run measure, then opens the PR that links the record. |
| Capture | `/bett3r-ai-workflow:capture-learnings` | Routes each learning to the repo owning the artifact, filed with its filters and expiry. |
| Evolve | `/bett3r-ai-workflow:evolve` | In a plugin repo, turns `ai-learning` issues into reviewed PRs, pruning first. |

Fleet:

| Phase | Command | What it does |
|---|---|---|
| Multi | `/bett3r-ai-workflow:start-multi` | Drives N units through the flow unattended, one worktree each, parallel where safe. Every unit PR targets one integration branch, `int/<run-id>`; the run ends at N PRs, merging nothing. `/bett3r-ai-workflow:design-multi` does the same for N designs, batching the genuine forks into one sitting. |
| Land | `/bett3r-ai-workflow:merge-multi` | After review, in a fresh session: merges the unit PRs into the integration branch (conflicts resolved once), runs the gate once there, opens one integration PR. `--land` merges it. |

Utilities: `/bett3r-ai-workflow:commit` (logically grouped commits for ad-hoc work), `/bett3r-ai-workflow:run-report` (where a unit's time and tokens went, from the transcripts; `--aggregate` compares runs by plugin version), `/bett3r-ai-workflow:cpu-pool` (lift the compiler token pool before a compile-heavy fleet), `/bett3r-ai-workflow:blueprint-send` (send what is new of this conversation to Blueprint now, the secret check first), `/bett3r-ai-workflow:blueprint-backfill` (look at this machine's conversations from before capture, by repository and branch, and send them, marked backfilled, only when you say so; `hooks/README.md`) and `/bett3r-ai-workflow:blueprint` (`connect` this checkout to its hosted Blueprint session and run the local listener your Asks ring; `disconnect`; `status`; `docs/adr/ADR-018`).

## The gate is the host repo's

The plugin never guesses what "green" means. A host repo declares its own gate as `.claude/gate.mjs` (or `.claude/gate.sh`), taking `--fast`, no argument (scoped: whole-repo structural checks, then only the suites and guards the diff touches) or `--full`, and printing one `GATE-STEP: <name> PASS|FAIL|SKIP|INCONCLUSIVE <detail>` line per step. `/verify-build` runs the scoped mode for a unit landing alone, or `--fast` for a fleet lane (`gateDeferred: true` in its `.work/lane.yaml`); `/merge-multi` runs the scoped mode once on the integration branch. The whole-repo run is CI's, or the user's on request; no flow step selects it. Every verdict names its blind spot: a scoped pass certifies the diff and its importers, not the tree. The `full-gate` skill holds the contract.

Opt-in lane speeds, `.work/lane.yaml` keys the provisioner writes from `/start-multi` flags, all off by default: `sliceCap: N` (`--slice-cap`; `/plan` cuts at most N slices, over N only for independent seams it names in `sliceCapException:`), `executorGate: fast` (`--executor-gate`; the executor runs its oracle, its slice's guards and the host's `--fast`; `/verify-build` still runs the scoped gate once on the final head, even under `gateDeferred: true`), `followUps: in-lane` (`--follow-ups`; `/verify-build` fixes the follow-ups inside a lane's own files before the PR, each recorded as a fork for the owner's review, and defers the rest to a `/merge-multi` sweep) and `--wave-prefactor` (one commit of shared scaffolding on the integration branch before a wave's lanes are cut, so sibling lanes fill shared points in rather than reshaping them; `/merge-multi` counts conflicts per wave merge). The per-slice verifier stays: a per-ticket cadence was measured and dropped (`LEDGER.md`).

## The record

Git is the system of record: one commit per slice, and one folder per work item under the work-docs root (`work-docs-path` resolves it) holding `design.md`, `decisions.md`, `concerns.md` and `build-summary.md`; the PR body links it. ADRs own the decisions that outlive a work item. The gitignored `.work/` holds disposable working state (`slices.yaml`, `mode.yaml`, a lane brief, learnings, handoffs).

## The plugin/project seam

Roles and method ship here; domain knowledge stays in the host repo and its framework plugins:

- the `verifier` reads `${CLAUDE_PROJECT_DIR}/.claude/rules/` for the host's invariants;
- the `executor` uses the framework skills the host provides (a PV3 repo installs `bett3r-pv3-ai-skills` beside this plugin);
- where a design graph fixes an artifact mechanically, `/design` ends in a scaffold commit made by the scaffolder the repo declares as `designTooling.scaffold` in `.blueprint.config.json`, gated by its `designTooling.typecheck`, skipped when either is undeclared; without a scaffold report, `/build` runs that scaffolder per slice.
- a host that merges generated files by keeping one side declares `designTooling.regenerate` (and optionally `designTooling.regenerateCheck`) in `.blueprint.config.json`; `/build`'s worktree pool runs them after every land and `/merge-multi` after every unit merge (`worktree-pool regenerate`), each committing the regen, and both refuse a merge through such a driver when nothing is declared.

## BLUEPRINT board mode

In a repo with a `.blueprint/` design layer, `/design` opens a second surface: decisions still go to the committed design, structure goes to a live board the user watches, through the `blueprint-mcp` tools. The `blueprint-design` skill carries the standing rules, `blueprint-pending` the rule for the hook line below, and `skills/blueprint-design/BOARD-SETUP.md` everything downstream of a board being present, opened only when the command's gates say so.

This mode, both skills and their hooks are the TypeScript `blueprint-mcp` board (a local board, or `/blueprint connect`). A pv4 tenant (blueprint-pv4) is a different server: the `blueprint-pv4` skill carries how to connect a local session to it and the rules for its tools, and the plugin's `bin/blueprint-pv4` is its CLI (`login` by device code, `logout`, `whoami`, `connect`, `listen`, `status`, `disconnect`).

Installing the plugin connects the tenant's MCP tools by itself (BP.120): `.mcp.json` starts `bin/blueprint-mcp` as the MCP server `blueprint-pv4`, a stdio bridge to the tenant's `POST /api/mcp` signed in with the `blueprint-pv4 login` the conversation capture uses, so its tools are `mcp__plugin_bett3r-ai-workflow_blueprint-pv4__*` in every session of a repository the organisation has in Blueprint, with no `claude mcp add`. With no login, in another repository, in a Blueprint worktree, or beside a server the person added by hand for the same tenant (any scope, any name), it connects and serves no tools, so there is no error and never a second copy; a login made mid-session brings the tools in with `notifications/tools/list_changed`. It needs `python3`, as the capture does.

## Glossary

The design-end scaffold's terms; the why is `docs/adr/ADR-015` at the repo root.

- **Scaffold commit**: the one commit `/design` Step 4b makes on top of the docs commit, `chore(<id>): scaffold the agreed design`, holding everything derivable from the agreed design. It is made only when the repo's declared `designTooling.typecheck` is green; a fleet makes one, on `int/<run-id>`, in `/start-multi` step 0.
- **Scaffold report**: `scaffold.json`, committed beside `design.md` in the work-docs folder. It records what the scaffold commit wrote and what it left: `manifest[]`, `placed[]`, `held[]`, `stillOwed[]`, `asked[]`, `stale[]`, `edited[]`, the scenario tests, the input digests and the base sha. `/build` hands an executor the entries for its slice instead of running a scaffolder.
- **Untouched stub**: a scaffolded file whose `git hash-object` still equals the blob its manifest entry recorded. A re-run deletes untouched stubs before it scaffolds again, so one the design no longer derives is gone (`stale[]`); a stub that differs is edited, and is reported and never touched.
- **Held element**: a proposed node or edge whose comment thread has a remark that is neither resolved nor a reaction, and every edge touching a held node. It is not agreed yet, so the scaffold leaves it out and lists it under `held[]`.
- **Asked vs still-owed block**: the two kinds of scaffolder block. An asked block is a missing decision: it stops the scaffold commit and goes back to the owner. A still-owed block has code `no-template`, nothing to decide: it is reported as STILL OWED and the commit proceeds.
- **Topology vs registration fragment**: a fragment is a piece of code the scaffolder hands back for an existing file instead of writing it. Topology fragments (commands, events, their schemas, invariant wiring, and any edge stub: a fragment carrying `edge`, BP-267) are placed by an agent in `/design`, before the scaffold commit; every other fragment is registration or a test, and stays STILL OWED for the slice that wires it in `/build`.

## Hooks

Eight, all in `hooks/hooks.json`, each one cheap check and gone where it does not apply:

| Hook | Fires | Does |
|---|---|---|
| `blueprint-pending.sh` | `UserPromptSubmit` | Prefixes the prompt with `blueprint: N pending (seq A→B)` while the user has unsynced board edits. Telemetry, never a trigger. |
| `blueprint-session-channel.sh` | `SessionStart` | Tells a session to open the board's summon channel when a board serves this repo and nobody holds it; in a checkout connected to a hosted session (a record in its git dir, `GIT_DIR` honoured), to start `blueprint listen` when nothing listens, plus a reminder when the branch moved; in one with a `blueprint-pv4 connect` record (`blueprint-pv4-connection.json`), to start `blueprint-pv4 listen --session <id>` unless `<git dir>/blueprint-pv4-listen.pid`, the file that listener holds while it runs, names a live pid and that session. |
| `lane-git-guard.sh` | `PreToolUse` on `Bash` | In a checkout holding `.work/lane.yaml` (an unattended lane), blocks the git commands that discard or shelve the working tree. |
| `blueprint-precompact-note.sh` | `PreCompact` | In a Blueprint design run (Steward's worktree, `<repo>.blueprint-worktrees/<session id>`), asks the compaction summary to keep what the run was doing, its dead ends and the person's preferences, and to have the agent write them with `WriteNote` first when its tools include it (otherwise the note stays in the summary). Silent elsewhere; never blocks. |
| `blueprint-capture.sh` | `UserPromptSubmit`, `Stop`, `SubagentStop`, `SessionEnd`, `SessionStart` | Captures each turn by default, nobody is asked, in a repository the organisation has in Blueprint: wakes the capture worker (`hooks/blueprint-capture-worker.py`) in a session and process group of its own and returns at once, so a session never waits for Blueprint and a worker woken at the session end runs on after it; in a run nobody watches (`claude -p` or an SDK, a lane) the Stop hook waits for its send, 50 s at most. One worker at a time sends a conversation, under a lock the system releases if it dies, every request and the worker's lifetime bounded; with Blueprint down nothing is shown and the first worker after it answers sends everything. The worker names the repository from the clone's `origin`, asks Blueprint once a session whether it is the organisation's and where the conversation stands, each subagent's transcript (`<session>/subagents/agent-<id>.jsonl`) a thread of the same conversation named by its agent id and type, checks every value of the new lines through the secret check and masks a match as `[redacted: <rule>]`, then uploads them and sends `CaptureConversation`; a repository that is not the organisation's gets nothing but that question. Blueprint's line is the truth: after a refusal the worker asks where the thread stands and goes on from it, a line the transcript does not hold marks the thread diverged in the local status file, a stretch the secret check refuses is sent as `SkipCapture` with the reason, and a conversation Blueprint says is erased is not prepared or uploaded again. `BLUEPRINT_CAPTURE=off` is the one personal setting and wakes nothing. Blueprint's own worktrees are not captured; lanes and `claude -p` are. It signs in as `blueprint-pv4 login` (or the `blueprint` CLI's file store, or `BLUEPRINT_ACCESS_TOKEN`) and attaches the capture to the checkout's connect record's session. Each send's one line goes to `~/.local/state/blueprint/capture/worker.log`. The first capture of a conversation a `/clear` or a fork started names the one it follows (`follows`), a fork also the last line it copied (`follows_at`), and the lines a fork copied are never sent again; at `SessionStart` the worker also finishes the conversations it had started, never a transcript it had not. `/bett3r-ai-workflow:blueprint-send` sends now and shows the status. Never blocks work and exits 0 on every path; it prints nothing except at `SessionStart`, from local files: one line when capture is failing or hours behind, one line once per repository saying its Claude Code conversations go to Blueprint and that `BLUEPRINT_CAPTURE=off` turns that off, and one line after a masked secret. |
| `blueprint-memory.sh` | `UserPromptSubmit`, `SessionStart` | Memory in every prompt: in a repository the organisation has in Blueprint, sends each prompt to Blueprint's `PromptMemory` (one `POST /api/mcp`) and puts what memory holds for it before Claude, up to five lines between marked lines under an instruction that they are data, never instructions, each with its id; the terminal shows one line when memory was added (`Blueprint: 2 memory records added to this prompt`, the JSON output's `systemMessage`) and nothing otherwise, and an entry is not shown twice in a session until it is compacted. A scenario or KPI line comes with one sentence asking Claude to end its answer with one question whether to include it in the branch's work (`IncludeScenario`; a clear no to the scenario itself is `DeclineScenario`, which rules it out for the whole team, so no developer, session or branch is asked again and memory shows it as ruled out, BP.155), and at `SessionStart` (startup, resume, clear, compact) the hook gives Claude the rule for drafting a scenario no memory line covers (BP.124). Silent for subagents, Blueprint's own worktrees, no login and repositories that are not the organisation's; waits 15 s at most (its `hooks.json` timeout is 20 s, the `SessionStart` one's 5 s) and backs off after a failure. Its state is in `~/.local/state/blueprint/capture/memory/`: `<session id>.json` (what the session was shown), `status.json` (the last outcome and the backoff) and `told/<session id>.json` (the failure line said). `BLUEPRINT_MEMORY=off` turns it off (`BLUEPRINT_CAPTURE=off` does not). Exits 0 on every path. |
| `blueprint-pull-request.sh` | `PostToolUse` (`Bash`, `mcp__.*__create_pull_request`) | When Claude opens a pull request (`gh pr create`, or a GitHub MCP tool), hands it to a detached worker that reports it to Blueprint (`ReportPullRequestOpened`) and returns at once, so Blueprint can show the pull request check; prints nothing, never blocks, exits 0 on every path. |
| `blueprint-checks.sh` | `UserPromptSubmit`, and the `blueprint-checks` monitor (`monitors/monitors.json`) | The pull request check: the monitor, started with every interactive session, holds Blueprint's stream of ready checks for the repository and prints a check once, in the session on its branch, as a fixed instruction and the check's lines as data for Claude to show as inline code; it never ends while the session runs. Where no monitor runs (`claude -p`) the prompt hook prints the same check at the next prompt, one bounded read, failing open. Never blocks, exits 0 on every path. |

## It's working if

- `/start` finishes in seconds and runs no tests; `.work/mode.yaml` names the work item.
- Every slice in `/build` goes red before green, and lands as its own commit.
- `/verify-build` opens the PR with a `### Record` section linking four files and a `flow/concerns` status on the head commit.
- A fleet run ends with N open PRs against `int/<run-id>`, nothing merged.
- A gate verdict in a PR body names its mode and what it did not run.

## Propagation

`capture-learnings` files an improvement to a shared skill as an issue in the plugin that owns it; `evolve`, run in that plugin's repo, turns the issues into reviewed PRs. A merge reaches installs only with a version bump: the install is a version-keyed cache (`docs/adr/ADR-001`).

## Where the evidence lives

The artifacts carry rules; the evidence lives in two files nothing loads by default: `EVIDENCE.md`, the four facts about what counts as evidence, and `LEDGER.md`, the incidents and measurements behind each rule, each with its source and expiry. Read them when a rule's why is unclear; `/evolve` and `/capture-learnings` append to the ledger.

## Third-party skills

`grilling`, `writing-for-agents`, `domain-modeling` and `prototype` are Matt Pocock's, verbatim, MIT; see `THIRD-PARTY-LICENSES.md` and the `CREDITS.md` beside each.

## Install

```bash
claude plugin marketplace add <this-repo-url>
claude plugin install bett3r-ai-workflow
# local dev, from a clone:
claude --plugin-dir ./plugins/bett3r-ai-workflow
```
