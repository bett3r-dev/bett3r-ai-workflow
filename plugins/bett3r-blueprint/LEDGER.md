# LEDGER — the evidence behind the rules

This file is the evidence behind the rules in this plugin's hooks and skills, moved here with
them from `plugins/bett3r-ai-workflow/LEDGER.md` when the Blueprint client was split out of that
plugin (its 0.130.0). The entries are unchanged: grouped by the artifact each rule lived in at
commit `c75ba88`, every `evidence:` field quoted verbatim from that commit, and paths relative
to the plugin root (`plugins/bett3r-ai-workflow/` then, `plugins/bett3r-blueprint/` now, the
same relative paths). The first `hooks/README.md` entry is kept in both ledgers, since both
plugins declare hooks the same way.

No agent loads this file, and nothing under `commands/` or `skills/` links to it. Humans read
it; `/evolve` and `/capture-learnings` append to it. `scripts/check-needles.py` asserts presence
corpus-wide under `plugins/**/*.md`, so a needle may be satisfied by a sentence here once its
wording leaves an artifact. Each entry's `rule:` should have a live home in an artifact; an entry
whose rule has no home is a rule that died, and `expiry:` names the condition that retires it on
purpose.


## skills/blueprint-design/SKILL.md

### Read ids before referencing them: UNRESOLVED_EDGE_ENDPOINT and label casing
- rule: Extracted `ext` ids carry an `external-system-` segment a proposed node will not; label casing changes the derived id; propose nodes first and read the returned nodeIds before sending edges.
- source: skills/blueprint-design/SKILL.md:255-276 at c75ba88
- evidence:
  > **Read ids before referencing them — never guess a derived id.** No verb lists
  > node ids (`get_flow` *requires* a root command id you already have), so the
  > entry point is grepping `.blueprint/graph.json`. Ids read
  > `<subdomain>_<abbrev>_<kebab-label>` (`cmd`, `evt`, `rm`, `agg`, `pol`, `sys`,
  > `ext`, `ui`). Two things break the obvious guess:
  >
  > - **Extracted `ext` ids carry an extra `external-system-` segment a *proposed*
  >   node will not reproduce** — it comes from the extractor's artifact naming, not
  >   from `(subdomain, type, label)`, so an edge to
  >   `…_ext_external-system-foo-api` fails `UNRESOLVED_EDGE_ENDPOINT` against a
  >   node that landed as `…_ext_foo-api`.
  > - **Label casing is load-bearing.** `"MercadoLibre Messaging API"` does not kebab
  >   to `mercadolibre-messaging-api` (the caser splits internal capitals and
  >   acronyms); `"Mercalibre Messaging Api"` does. Same artifact, two ids, no
  >   warning — and it survives review because it is a correctly-spelled label.
  >   Prefer plain Title Case wherever the derived id will be referenced.
  >
  > So where a batch introduces a node later edges must point at and the id is not
  > certain, **propose the nodes first, read the returned `nodeIds`, then send the
  > edges** — a deliberate exception to *batch everything*, because `propose`
  > rejects the whole batch and the no-take-it-apart rule makes each miss a full
  > round-trip.
- recorded: 2026-09-04
- expiry: blueprint's id derivation changes

### No hook can wake the board session
- rule: `FileChanged` has no decision control and `Stop` fires before anything is answered; the session channel is a persistent `Monitor` and the SessionStart hook only nudges.
- source: skills/blueprint-design/SKILL.md:88-96 at c75ba88
- evidence:
  > `persistent: true` makes it **session-scoped rather than turn-scoped**, which is
  > the whole mechanism: a command-scoped channel dies at every session boundary and
  > only the user remembering to ask brings it back.
  >
  > **No hook can do this.** `FileChanged` has no decision control (side effects
  > only, cannot inject context); `Stop` fires the instant you finish posting, before
  > anything is answered. Ruled out at the mechanism level. This plugin's
  > `SessionStart` hook may *tell* you to open the channel — that is a nudge to run
  > the `Monitor` call, not a second wake mechanism.
- recorded: 2026-09-04
- expiry: Claude Code hooks gain a way to inject context on a file change

### Verified at blueprint @ de920db: --non-anchor serves a board with no extracted reality
- rule: A repo with no graph can still get a map; the owner launches `blueprint-session-server --non-anchor` from the launch line, and nothing in design-map spawns it.
- source: skills/blueprint-design/BOARD-SETUP.md:15 at c75ba88
- evidence:
  > Verified at blueprint @ de920db: `packages/blueprint-session-server/src/launcher.ts:261-262` parses `--non-anchor` into `args.nonAnchor = true`, and `:303` sets `anchored: !args.nonAnchor`.
- recorded: before 2026-09-19
- expiry: blueprint changes the launcher's --non-anchor handling

### The arming, not the transport, was what kept failing
- rule: The summon channel is one persistent Monitor call opened at SessionStart for every session in the repo, replacing a watcher armed by /design that died at every session boundary.
- source: skills/blueprint-design/BOARD-SETUP.md:70; hooks/README.md:88-93 at c75ba88
- evidence:
  > That replaces a watcher that had to be armed on exactly the right turn and re-armed after every one — the arming, not the transport, was what kept failing.
  >
  > **Why a hook exists at all** is the whole reason the mechanism was rewritten.
  > The channel it replaced was a shell watcher armed by the `/design` command, so
  > its arming died at every session boundary — a resume, a `/handon`, any other
  > session in the repo — and the recovery was the human remembering to ask.
  > `SessionStart` fires for **every** session in the repo, resumed ones included,
  > so the channel can go up at t=0 with nobody asked.
- recorded: 2026-08-13
- expiry: none known

### Never spawn the board unasked: an orphan squats :3727 for the next repo
- rule: The board is offered when the first batch of questions is ready and started only on a yes; the port is claimed strictly.
- source: skills/blueprint-design/BOARD-SETUP.md:60 at c75ba88
- evidence:
  > **Never spawn it unasked, and never at the preflight.** The port is the reason, and it is strict (below): a board nobody asked for squats :3727 for as long as it runs, and the repo that pays is the *next* one — its board will not bind, in a session that did nothing wrong and has no reason to suspect a board it never started. An orphan is also the hardest kind to find, which is what the `board: other-repo` row of the command's verdict table is for. Offering at the preflight makes that the ordinary outcome rather than the unlucky one: the preflight answers *capability*, and a checkout that can hold a board is not yet a design that needs one.
- recorded: 2026-08-08
- expiry: the board stops claiming its port strictly

### Do not set BLUEPRINT_REPO_PATH
- rule: .mcp.json is git-tracked and byte-identical in every worktree, so an absolute path would make every worktree design against one checkout.
- source: skills/blueprint-design/BOARD-SETUP.md:29 at c75ba88
- evidence:
  > **Do not set `BLUEPRINT_REPO_PATH`.** The server designs against its working directory, and Claude Code spawns a project server with the working directory set to the project root — including inside a worktree, where that is the worktree itself. `.mcp.json` is git-tracked, so the entry is byte-identical in every worktree of a fleet: pinning an absolute path there would make all of them design against the one checkout it names, which is exactly the split layer the main-checkout rule exists to prevent. Unpinned, a worktree answers `BLUEPRINT_DIR_MISSING`, which is the right answer there.
- recorded: 2026-08-08
- expiry: none known

## skills/blueprint-pending/SKILL.md

### The pending count is telemetry, never a trigger
- rule: Never act on, sync, or mention pending BLUEPRINT board changes unless the user asks; the only ask is a summon frame on the session channel.
- source: skills/blueprint-pending/SKILL.md:3; hooks/README.md:43; README.md:27; CONTEXT-PROVIDERS.md:14-24 at c75ba88
- evidence:
  > description: "STANDING RULE for the `blueprint: N pending (seq A→B)` line injected by this plugin's UserPromptSubmit hook: it is telemetry, never a trigger — never act on, sync, or even mention pending BLUEPRINT board changes unless the user asks. The one carve-out: a board summon — a frame arriving on the BLUEPRINT session channel (/api/blueprint/ws) that this session holds open — IS the user asking, and is synced; the count never is. Read this file only if unsure what the line means or whether to react to it."
  >
  > **telemetry, never a trigger**; the standing rule for reacting to it lives in
  >
  > Hook: **`UserPromptSubmit` → `blueprint: N pending (seq A→B)`** (`hooks/blueprint-pending.sh`). While the user has unsynced edits on the BLUEPRINT design board, the count goes in front of the next prompt so Claude knows its picture is stale — telemetry, never a trigger. Silent and free in every repo without a `.blueprint/` directory, and it always exits 0, because a `UserPromptSubmit` hook that doesn't would erase the user's prompt. The standing rule for reacting to it (never unsolicited) is the **`blueprint-pending`** skill. See `hooks/README.md`.
  >
  > The obvious alternative was tried in this repo and is rejected **on its own measured evidence**.
  > A hook that injects a count exists — `hooks/blueprint-pending.sh`, a `UserPromptSubmit` hook that runs
  > unconditionally on every prompt in every repo where the plugin is enabled — and the standing rule
  > in `skills/blueprint-pending/SKILL.md` that governs it says:
  >
  > > it is telemetry, never a trigger — never act on, sync, or even mention pending BLUEPRINT board
  > > changes unless the user asks.
  >
  > That is a surface this codebase built, found to be an interruption, and then suppressed by
  > standing rule. It arrives *beside* the reasoning, at a moment nobody chose, carrying no way to be
  > acted on — so the only safe rule was to ignore it. **Do not rebuild it.** There is also a hard limit, and it is the constraint that forced this seam into the base plugin
- recorded: 2026-08-13
- expiry: none known

## hooks/README.md

### hooks/hooks.json is loaded automatically: verified three ways on Claude Code 2.1.220
- rule: The manifest's `hooks` field is for additional hook files only; `${CLAUDE_PLUGIN_ROOT}` is substituted only for plugin hooks and `args` is the exec form.
- source: hooks/README.md:5-22; hooks/README.md:30-37 at c75ba88
- evidence:
  > `hooks/hooks.json` — **this exact path** — is loaded automatically for every
  > enabled plugin. Nothing in `plugin.json` needs to reference it; that manifest's
  > `hooks` field is for *additional* hook files only, and pointing it back here is
  > an error ("The standard hooks/hooks.json is loaded automatically, so
  > manifest.hooks should only reference additional hook files").
  >
  > Verified against Claude Code 2.1.220, three ways:
  >
  > 1. **The published schema** — `https://json.schemastore.org/claude-code-plugin-manifest.json`
  >    describes `plugin.json`'s `hooks` as "additional hooks (in addition to those
  >    in `hooks/hooks.json`, if it exists)".
  > 2. **`claude plugin validate <plugin> --strict`** reads this file — renaming the
  >    event to `UserPromptSubmitt` fails with
  >    `hooks.UserPromptSubmitt: Invalid key in record`.
  > 3. **A live run** — `claude -p … --plugin-dir <this plugin> --debug-file …`
  >    logged `Read hooks.json for plugin bett3r-ai-workflow`, then
  >    `Hook UserPromptSubmit success: blueprint: 2 pending (seq 1→4)`, and the line
  >    reached the model's context.
  >
  > `${CLAUDE_PLUGIN_ROOT}` is substituted in `command` **and** in each `args`
  > element, and is available *only* to plugin hooks — a `settings.json` hook that
  > references it is rejected. `${CLAUDE_PROJECT_DIR}` is both substitutable and
  > exported into the hook's environment, which is what `blueprint-pending.sh` reads.
  >
  > `args` is the exec form: the command is spawned directly, with no shell
  > re-parse, so a plugin path containing spaces cannot break the invocation. Keep
  > `command` a bare executable name when `args` is present.
- recorded: 2026-08-01
- expiry: Claude Code changes the plugin hook loading contract

### blueprint-pending.sh always exits 0 and is free without a board: below the noise floor
- rule: A UserPromptSubmit hook that exits 2 erases the user's prompt; the hook's own work does not register against an empty script, and it degrades silently.
- source: hooks/README.md:46-60 at c75ba88
- evidence:
  > Two properties are load-bearing, because this runs on **every prompt in every
  > repo** where the plugin is enabled (there is no per-directory matcher):
  >
  > - **It always exits 0.** A `UserPromptSubmit` hook that exits 2 blocks
  >   processing and erases the user's prompt. Every path here — corrupt cursor,
  >   unreadable feed, torn feed, binary garbage — exits 0.
  > - **It is free when there is no board.** Line 2 is
  >   `[ -f "${CLAUDE_PROJECT_DIR:-.}/.blueprint/ops.jsonl" ] || exit 0`. Measured
  >   against an empty script on the same machine, the difference is **below the
  >   noise floor** — the whole cost is the process spawn that every command hook
  >   pays, and the hook's own work does not register.
  >
  > It also degrades silently rather than loudly: with `wc` and `awk` — the only two
  > tools it still needs — absent (`PATH=/nonexistent`) it prints nothing, to
  > either stream, and exits 0.
- recorded: 2026-08-01
- expiry: none known

### The scan is linear in feed size: 4.6 s at 20,000 ops, at the timeout
- rule: Hitting the 5 s timeout is benign (no line, prompt proceeds); layout writes are excluded from the count, not the scan.
- source: hooks/README.md:62-75 at c75ba88
- evidence:
  > The declared `timeout` is 5 s. Scanning cost is linear in feed size, on the feed
  > the cursor has *not* bounded:
  >
  > | feed | scan |
  > |---|---|
  > | 1 MB / 2 000 ops | 0.47 s |
  > | 9.7 MB / 20 000 ops | 4.6 s — **at the timeout** |
  >
  > A design session's semantic feed does not approach that, but debounced
  > `class: layout` position writes are the plausible route: they are excluded from
  > the *count*, not from the *scan*. Hitting the timeout is benign — the hook is
  > killed, no line is injected, and the prompt proceeds untouched, because a
  > timed-out hook is not a non-zero exit. It costs one prompt's telemetry, never
  > the prompt.
- recorded: 2026-08-01
- expiry: the feed format or the hook's scan changes

### blueprint-session-channel.sh speaks in exactly one state
- rule: A board answering on the port, serving this checkout, with `sessions: 0`; everything else is silent, because `.blueprint/` existing is not sufficient.
- source: hooks/README.md:100-112 at c75ba88
- evidence:
  > **Silence is the behaviour under test.** It speaks in exactly one state: a board
  > answering `GET /api/blueprint/status` on `${BLUEPRINT_BOARD_PORT:-3727}`, serving **this**
  > checkout (`repoPath` matched in both JSON spellings and both the logical and
  > physical spelling of the project root), and reporting `sessions: 0`. Nothing on
  > the port, a board serving another checkout, `sessions >= 1`, and a board with no
  > `sessions` field at all (unknown, never zero) are **all silent** — `.blueprint/`
  > existing is deliberately *not* sufficient, or every unrelated session in a
  > designing repo would open a socket it will never use.
  >
  > What it does **not** cover: a board restarted later in the session, which
  > `SessionStart` has already run past. That is recovered by the
  > `blueprintSessionChannel` notice `blueprint-mcp` attaches to every tool result while the
  > channel is shut. This hook buys t=0 only.
- recorded: 2026-08-13
- expiry: none known

