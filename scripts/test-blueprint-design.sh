#!/bin/sh
# Oracle for `/design` board-mode and the `blueprint-design` skill — plus the half of
# the `grill` skill that decides which forks a board is shown at all, and the
# half of `/design-multi` that puts its batched interview on the canvas. The
# `grill` half is deliberately not board-scoped: the decision tree `grill`
# opens with applies in every repo, board or no board. It is pinned here because
# it is the terminal half of a split whose other half lives on the canvas, and
# half a split is not worth guarding. `/design-multi` is board-scoped like the
# rest, and is pinned here rather than in a suite of its own because its Phase B
# is the same batch this file already guards in `/design`, run over N tickets —
# the rule that would drift is the one shared with the single-ticket flow. See
# the notes above both sections.
#
# Board mode is split across two files and the split is the thing to hold onto:
# **the trigger is inline, the response is a reference.** commands/design.md
# keeps everything that decides whether board mode applies at all — both gates,
# the preflight, and the verdict table that turns each printed key into a
# response — because a reference is only as good as the reference being
# followed, and a command that has to open a file to learn whether the file is
# relevant has not saved anybody anything. Everything downstream of a double yes
# — registering `blueprint-mcp` and the restart, seeding, the launch offer, what
# changes in Steps 2–3 — is skills/blueprint-design/BOARD-SETUP.md, loaded only after
# the command has printed a verdict that calls for it. So the needles below are
# split the same way, and each one is asserted against the file that now carries
# the sentence rather than against the command by habit.
#
# Both artifacts are text a model reads, so most of what they promise can only
# be reviewed. Two parts can be *executed*, and this suite executes them:
#
#   1. **The preflight.** `/design`'s board-mode detection is one fenced `sh`
#      block in commands/design.md, extracted here verbatim and run against
#      fixture host repos. The block under test is the block that ships — there
#      is no second copy to drift. It stays in the command for that reason among
#      others: moved to the reference it would need a copy here, and a copy is
#      a thing that drifts.
#   2. **The decision table.** Every `key: value` verdict the preflight can
#      print must have a row in the table below it, in commands/design.md. A
#      verdict with no documented response is a branch the model improvises,
#      which is the failure this whole slice exists to prevent. A row may point
#      at BOARD-SETUP.md for the detail; it may not go missing.
#
# The rest is presence assertions on the load-bearing sentences — the restart
# step, the four D5 gestures, the tools that do *not* exist yet. Those catch
# deletion and drift, not wrongness; wrongness is a review.
#
# Run locally:  sh scripts/test-blueprint-design.sh
# Exit code is non-zero if anything is broken, so CI fails the PR.
#
# PREFLIGHT_SH selects the interpreter the extracted block runs under. Claude
# Code hands a Bash tool call to bash, but the block is POSIX so it is asserted
# under dash too:
#     for s in sh dash bash; do PREFLIGHT_SH=$s sh scripts/test-blueprint-design.sh; done

ROOT=$( CDPATH= cd -- "$( dirname -- "$0" )/.." && pwd )
# /design, grill and /design-multi ship in bett3r-ai-workflow; the board half (the
# blueprint-* skills, hooks and commands) in bett3r-blueprint since the workflow's 0.130.0.
PLUGIN="$ROOT/plugins/bett3r-ai-workflow"
BP_PLUGIN="$ROOT/plugins/bett3r-blueprint"
COMMAND_MD="$PLUGIN/commands/design.md"
BOARD_MD="$BP_PLUGIN/skills/blueprint-design/BOARD-SETUP.md"
PREFLIGHT_MD="$BP_PLUGIN/skills/blueprint-design/PREFLIGHT.md"
SKILL_MD="$BP_PLUGIN/skills/blueprint-design/SKILL.md"
PENDING_MD="$BP_PLUGIN/skills/blueprint-pending/SKILL.md"
GRILL_MD="$PLUGIN/skills/grill/SKILL.md"
DESIGN_MULTI_MD="$PLUGIN/commands/design-multi.md"
LANE_MD="$PLUGIN/agents/design-lane.md"
FIXTURES="$ROOT/scripts/fixtures/blueprint-design"
STORE_FIXTURE="$ROOT/scripts/fixtures/blueprint-pending/pending/.blueprint"
PREFLIGHT_SH=${PREFLIGHT_SH:-sh}

# The preflight's first line reads which build of this plugin the session loaded
# off the version-keyed cache directory on `PATH`. That makes the ambient `PATH`
# an input to the report, and the one machine where a cache directory is always
# present is the machine of whoever is editing this plugin — so an unscrubbed
# run would print `plugin: loaded` on a laptop and `plugin: unknown` on CI, and
# every expectation below would be wrong in exactly one of the two places for no
# defect at all. Only the plugin-cache entries are dropped; `curl` and `python3`
# stay resolvable, because half these cases are about what the preflight does
# when it can reach the board. The `loaded` branch is then asserted once,
# deliberately, against a synthesized entry.
CLEAN_PATH=''
path_rest=$PATH
while [ -n "$path_rest" ]; do
  path_entry=${path_rest%%:*}
  case $path_rest in
    *:*) path_rest=${path_rest#*:} ;;
    *)   path_rest='' ;;
  esac
  case $path_entry in
    */plugins/cache/*) continue ;;
  esac
  CLEAN_PATH=${CLEAN_PATH:+$CLEAN_PATH:}$path_entry
done

# Canonicalised, because `$TMPDIR` ends in `/` on macOS and the doubled slash
# that produces is a spelling of a path no board would ever emit — an
# inequality invented by this suite is not one worth asserting.
TMP=$( mktemp -d "${TMPDIR:-/tmp}/blueprint-design-test.XXXXXX" ) || exit 1
TMP=$( CDPATH= cd -- "$TMP" && pwd ) || exit 1
BOARD_PID=''
cleanup(){ [ -n "$BOARD_PID" ] && kill "$BOARD_PID" 2>/dev/null; rm -rf "$TMP"; }
trap 'cleanup' EXIT INT TERM

passed=0
failed=0

fail(){
  failed=$(( failed + 1 ))
  printf '  \033[31m✗\033[0m %s\n' "$1"
  shift
  for line in "$@"; do printf '      %s\n' "$line"; done
}

pass(){
  passed=$(( passed + 1 ))
  printf '  \033[32m✓\033[0m %s\n' "$1"
}

# ── The preflight, extracted from the artifact that ships it ──────────────────
#
# Sentinel comments rather than "the first ```sh block", so re-ordering the
# document cannot silently point this suite at different code.
#
# The block used to live inline in commands/design.md and moved to
# skills/blueprint-design/PREFLIGHT.md in 1b0691f, when the corpus was split. This
# suite kept reading the old path and reported the block as MISSING for every
# commit since — 15 behavioural assertions below had no preflight to run, and
# said so in a voice indistinguishable from "the preflight is broken". Follow
# the split; do not re-inline the block to satisfy the oracle.

PREFLIGHT="$TMP/preflight.sh"

printf '\npreflight extraction\n'

if [ ! -f "$PREFLIGHT_MD" ]; then
  fail 'skills/blueprint-design/PREFLIGHT.md exists' "no file at $PREFLIGHT_MD"
else
  awk '/^# --- blueprint preflight ---/{on=1} on{print} /^# --- end blueprint preflight ---/{on=0}' \
    "$PREFLIGHT_MD" >"$PREFLIGHT"
  if [ ! -s "$PREFLIGHT" ]; then
    fail 'the preflight block is delimited by its sentinels in skills/blueprint-design/PREFLIGHT.md' \
      'expected a block between `# --- blueprint preflight ---` and `# --- end blueprint preflight ---`'
  elif ! grep -q '^# --- end blueprint preflight ---' "$PREFLIGHT"; then
    fail 'the preflight block is closed by its end sentinel' 'opening sentinel found, closing one missing'
  elif ! "$PREFLIGHT_SH" -n "$PREFLIGHT" 2>"$TMP/err"; then
    fail 'the shipped preflight block parses as POSIX sh' "$( cat "$TMP/err" )"
  else
    pass 'the preflight block extracts from skills/blueprint-design/PREFLIGHT.md and parses'
  fi
fi

# Runs the extracted preflight inside a fresh copy of a fixture repo.
# BLUEPRINT_BOARD_PORT points the board probe at whatever this suite is (or is not)
# serving, so no assertion depends on what happens to hold :3727 right now.
run_preflight(){
  work="$TMP/work"
  rm -rf "$work"
  mkdir -p "$work"
  cp -R "$FIXTURES/$1/." "$work/"
  ( cd "$work" && PATH="$CLEAN_PATH" BLUEPRINT_BOARD_PORT="${2:-1}" "$PREFLIGHT_SH" "$PREFLIGHT" ) \
    >"$TMP/out" 2>"$TMP/err"
  status=$?
}

# assert_report <fixture> <description> <expected-report>
# The report is compared whole: a line the preflight stops printing is as much
# a regression as a wrong one.
assert_report(){
  fixture=$1
  description=$2
  expected=$3
  port=${4:-1}

  run_preflight "$fixture" "$port"
  actual=$( cat "$TMP/out" )
  stderr=$( cat "$TMP/err" )

  if [ "$status" -ne 0 ]; then
    fail "$description" "exit status $status" "stderr: $stderr"
  elif [ -n "$stderr" ]; then
    fail "$description" "wrote to stderr — a preflight the user watches must be quiet" "stderr: $stderr"
  elif [ "$actual" != "$expected" ]; then
    fail "$description" "expected:" "$expected" "actual:" "$actual"
  else
    pass "$description"
  fi
}

printf '\nboard-mode detection (dry-run in fixture host repos)\n'

# No `.blueprint` is the fleet worktree and every repo that has never designed. The
# probing stops at the `blueprint_dir` line on purpose: nothing below it can matter,
# and a command that keeps probing teaches the model that board mode is
# negotiable. (The `plugin` line above it is not part of that stop — it is a
# fact about the session, not about this checkout's design layer, and it is
# true in a repo that will never have one.)
assert_report 'no-blueprint' \
  'a repo with no .blueprint/: board mode off, and nothing is probed below that verdict' \
  'plugin: unknown
blueprint_dir: absent'

assert_report 'no-graph' \
  '.blueprint/ without graph.json: the extractor has not run here' \
  'plugin: unknown
blueprint_dir: present
graph: absent
design: absent
ops: absent
mcp: registered
board_script: absent
  launch: node <blueprint checkout>/src/apps/sticky-notes-board/bin/blueprint-board.mjs .
board: off'

assert_report 'board-ready' \
  'extracted + registered + no design layer yet: the clean board-mode start' \
  'plugin: unknown
blueprint_dir: present
graph: present
design: absent
ops: absent
mcp: registered
board_script: present
  launch: yarn run blueprint:board
board: off'

assert_report 'unregistered' \
  'a .mcp.json without the blueprint entry reads as unregistered, not as absent' \
  'plugin: unknown
blueprint_dir: present
graph: present
design: absent
ops: absent
mcp: unregistered
board_script: absent
  launch: node <blueprint checkout>/src/apps/sticky-notes-board/bin/blueprint-board.mjs .
board: off'

assert_report 'no-mcp-json' \
  'no .mcp.json at all is its own verdict — the entry has to create the file' \
  'plugin: unknown
blueprint_dir: present
graph: present
design: absent
ops: absent
mcp: absent
board_script: absent
  launch: node <blueprint checkout>/src/apps/sticky-notes-board/bin/blueprint-board.mjs .
board: off'

# A design layer already on disk. The bytes are real store output, borrowed
# from the blueprint-pending fixtures rather than copied, so "present" here means
# what the store actually writes.
work_in_session="$TMP/in-session"
rm -rf "$work_in_session"
mkdir -p "$work_in_session"
cp -R "$FIXTURES/board-ready/." "$work_in_session/"
cp "$STORE_FIXTURE/design.json" "$STORE_FIXTURE/ops.jsonl" "$STORE_FIXTURE/.claude-cursor" \
  "$work_in_session/.blueprint/" 2>/dev/null
out=$( cd "$work_in_session" && PATH="$CLEAN_PATH" BLUEPRINT_BOARD_PORT=1 "$PREFLIGHT_SH" "$PREFLIGHT" 2>"$TMP/err" )
expected='plugin: unknown
blueprint_dir: present
graph: present
design: present
ops: present
mcp: registered
board_script: present
  launch: yarn run blueprint:board
board: off'
if [ "$out" != "$expected" ]; then
  fail 'a design.json + ops.jsonl already on disk are reported, not assumed fresh' \
    'expected:' "$expected" 'actual:' "$out"
elif [ -s "$TMP/err" ]; then
  fail 'a design layer already on disk is reported quietly' "stderr: $( cat "$TMP/err" )"
else
  pass 'a design.json + ops.jsonl already on disk are reported, not assumed fresh'
fi

# ── The board launch line ─────────────────────────────────────────────────────
#
# The board is user-launched, so what the preflight owes is the exact line to
# hand over, and that line depends on the host: its own `blueprint:board` script
# run through its own package manager (`packageManager`, else the lockfile, else
# npm), with `BLUEPRINT_CHECKOUT=<blueprint checkout>` in front when the script
# reads that variable (a `${BLUEPRINT_CHECKOUT:?}` aborts a background launch
# unread), and the blueprint checkout's own bin when there is no script. The
# checkout stays a placeholder: the agent resolves it, the preflight does not.
#
# The full-report cases pin the lines in place; the composed cases below them
# pin one precedence each and compare only the two board_script lines.

printf '\nthe board launch line (board_script)\n'

assert_report 'board-pnpm' \
  'a pnpm host whose script reads BLUEPRINT_CHECKOUT gets the pnpm line with the checkout in front' \
  'plugin: unknown
blueprint_dir: present
graph: present
design: absent
ops: absent
mcp: registered
board_script: present
  launch: BLUEPRINT_CHECKOUT=<blueprint checkout> pnpm run blueprint:board
board: off'

assert_report 'board-lockfile' \
  'no packageManager: the package manager is read off the lockfile' \
  'plugin: unknown
blueprint_dir: present
graph: present
design: absent
ops: absent
mcp: registered
board_script: present
  launch: pnpm run blueprint:board
board: off'

# assert_launch <fixture> <description> <expected board_script lines> <setup>
# Copies the fixture, runs <setup> inside the copy, and compares only the
# `board_script:` line and the `  launch:` line under it.
assert_launch(){
  work="$TMP/work"
  rm -rf "$work"; mkdir -p "$work"
  cp -R "$FIXTURES/$1/." "$work/"
  ( cd "$work" && eval "$4" )
  out=$( cd "$work" && PATH="$CLEAN_PATH" BLUEPRINT_BOARD_PORT=1 "$PREFLIGHT_SH" "$PREFLIGHT" 2>"$TMP/err" )
  actual=$( printf '%s\n' "$out" | grep -A1 '^board_script:' )
  if [ -s "$TMP/err" ]; then
    fail "$2" "stderr: $( cat "$TMP/err" )"
  elif [ "$actual" != "$3" ]; then
    fail "$2" 'expected:' "$3" 'actual:' "$actual"
  else
    pass "$2"
  fi
}

node_line='board_script: absent
  launch: node <blueprint checkout>/src/apps/sticky-notes-board/bin/blueprint-board.mjs .'

assert_launch 'no-mcp-json' 'no package.json at all counts as no script' \
  "$node_line" 'rm package.json'
assert_launch 'board-ready' 'packageManager wins over a lockfile that names another manager' \
  'board_script: present
  launch: yarn run blueprint:board' ': >pnpm-lock.yaml'
assert_launch 'board-lockfile' 'a yarn.lock alone means yarn' \
  'board_script: present
  launch: yarn run blueprint:board' 'rm pnpm-lock.yaml; : >yarn.lock'
assert_launch 'board-lockfile' 'a package-lock.json alone means npm' \
  'board_script: present
  launch: npm run blueprint:board' 'rm pnpm-lock.yaml; : >package-lock.json'
assert_launch 'board-lockfile' 'no packageManager and no lockfile: npm' \
  'board_script: present
  launch: npm run blueprint:board' 'rm pnpm-lock.yaml'
assert_launch 'board-lockfile' 'packageManager npm@ is npm, whatever the lockfile says' \
  'board_script: present
  launch: npm run blueprint:board' \
  'sed "s/\"private\": true,/\"private\": true, \"packageManager\": \"npm@10.9.0\",/" package.json >p.tmp && mv p.tmp package.json'
# `"blueprint"` is a key too, and a prefix of the one that matters: a matcher
# loose enough to read it as `blueprint:board` would launch the extractor.
assert_launch 'board-lockfile' 'a "blueprint" script alone is not a board script' \
  "$node_line" \
  'grep -v "blueprint:board" package.json | sed "s/blueprint\",/blueprint\"/" >p.tmp && mv p.tmp package.json'

# ── The plugin line ───────────────────────────────────────────────────────────
#
# Every case above answers `plugin: unknown`, because the suite scrubs the cache
# entries off `PATH` (see the top of this file). This is the other branch, and
# the only one that carries a number: a plugin reaches a session through a
# version-keyed cache directory, so the version in that path *is* the build the
# session is running — the one fact the source tree in front of you cannot
# report about itself.
#
# The entry is synthesized rather than borrowed from a real cache, so the
# assertion says the same thing on CI as on the machine that ships this plugin.
# The sibling entries are appended *after* it and are load-bearing: the marketplace
# directory is named `bett3r-ai-workflow`, so a pattern one `*` too loose reads
# `bett3r-pv3-ai-skills` (or the workflow plugin itself) as this plugin, and since
# the last match on `PATH` wins, that mistake shows up here as `8.8.8` or `7.7.7`.

printf '\nthe plugin line (which build of this plugin the session loaded)\n'

work="$TMP/work"
rm -rf "$work"; mkdir -p "$work"
cp -R "$FIXTURES/no-blueprint/." "$work/"
# The marketplace segment is spelled out rather than abbreviated, because the
# doubled name is the whole trap: `.claude-plugin/marketplace.json` is itself
# named `bett3r-ai-workflow` and the cache is keyed by that field, so
# `cache/bett3r-ai-workflow/bett3r-blueprint/<version>/bin` is the only shape
# this repo ever produces for its own users (the preflight ships in
# bett3r-blueprint since bett3r-ai-workflow 0.130.0). A fixture that abbreviates it to
# `mkt` cannot tell a correct pattern from a loose one, and this case passes
# either way — which is the same as not having it.
loaded_path="/tmp/x/plugins/cache/bett3r-ai-workflow/bett3r-blueprint/9.9.9/bin:/tmp/x/plugins/cache/bett3r-ai-workflow/bett3r-ai-workflow/7.7.7/bin:/tmp/x/plugins/cache/bett3r-ai-workflow/bett3r-pv3-ai-skills/8.8.8/bin"
out=$( cd "$work" && PATH="$loaded_path:$CLEAN_PATH" BLUEPRINT_BOARD_PORT=1 "$PREFLIGHT_SH" "$PREFLIGHT" 2>"$TMP/err" )
expected='plugin: loaded
  version: 9.9.9
blueprint_dir: absent'
if [ "$out" != "$expected" ]; then
  fail 'a version-keyed cache dir on PATH is reported as the loaded build' \
    'expected:' "$expected" 'actual:' "$out"
elif [ -s "$TMP/err" ]; then
  fail 'the plugin line is read off PATH quietly' "stderr: $( cat "$TMP/err" )"
else
  pass 'a version-keyed cache dir on PATH is reported as the loaded build'
fi

# ── The board probe ───────────────────────────────────────────────────────────
#
# `/api/blueprint/status` is served by the real board on :3727; here it is a stub on
# an ephemeral port, because the assertion is about how the preflight *reads*
# the answer, not about vite.

printf '\nthe board probe (GET /api/blueprint/status)\n'

# $1 = the repoPath to answer with, $2 = 'pretty' to space the JSON out,
# $3 = the `sessions` count (how many sessions hold `/api/blueprint/ws` open).
# The default separators match the board's `JSON.stringify(status)` byte for
# byte — a stub that merely looks like the real answer is how a reader passes
# its own tests and fails against the thing it reads. `sessions` is in the body
# for the same reason: the board grew the field with the session channel, and a
# stub still answering the old three-field status would let a reader that
# breaks on the fourth stay green here.
start_stub_board(){
  rm -f "$TMP/port"
  python3 -c '
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
separators = (", ", ": ") if len(sys.argv) > 2 and sys.argv[2] == "pretty" else (",", ":")
sessions = int(sys.argv[3]) if len(sys.argv) > 3 else 0
body = json.dumps({"repoPath": sys.argv[1], "gitSha": "deadbee", "lastSeq": 7,
                   "sessions": sessions},
                  separators=separators).encode()
class H(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/api/blueprint/status":
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        else:
            self.send_response(404)
            self.end_headers()
    def log_message(self, *a):
        pass
srv = HTTPServer(("127.0.0.1", 0), H)
sys.stdout.write("%d\n" % srv.server_port)
sys.stdout.flush()
srv.serve_forever()
' "$1" "${2:-compact}" "${3:-0}" >"$TMP/port" 2>/dev/null &
  BOARD_PID=$!
  i=0
  while [ ! -s "$TMP/port" ] && [ "$i" -lt 100 ]; do
    i=$(( i + 1 ))
    sleep 0.05 2>/dev/null || sleep 1
  done
  BOARD_PORT=$( tr -d ' \n' <"$TMP/port" 2>/dev/null )
}

stop_stub_board(){
  [ -n "$BOARD_PID" ] && kill "$BOARD_PID" 2>/dev/null
  wait "$BOARD_PID" 2>/dev/null
  BOARD_PID=''
}

if ! command -v python3 >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1; then
  fail 'the board probe cases need python3 and curl' 'one of them is missing on this machine'
else
  # Serving *this* checkout: the second screen is the one the session writes to.
  start_stub_board "$TMP/work"
  if [ -z "$BOARD_PORT" ]; then
    fail 'a stub board comes up' 'the stub never printed a port'
  else
    assert_report 'board-ready' \
      'a board serving this checkout reports `serving` plus the status body' \
      'plugin: unknown
blueprint_dir: present
graph: present
design: absent
ops: absent
mcp: registered
board_script: present
  launch: yarn run blueprint:board
board: serving
  status: {"repoPath":"'"$TMP/work"'","gitSha":"deadbee","lastSeq":7,"sessions":0}' \
      "$BOARD_PORT"
  fi
  stop_stub_board

  # Same repo, spaced JSON. Which checkout the board serves is not a question
  # about how it serialises the answer, and a false `other-repo` would send the
  # user hunting for a rival board that does not exist.
  start_stub_board "$TMP/work" pretty
  if [ -z "$BOARD_PORT" ]; then
    fail 'a pretty-printing stub board comes up' 'the stub never printed a port'
  else
    assert_report 'board-ready' \
      'a spaced status body from this checkout is still `serving`' \
      'plugin: unknown
blueprint_dir: present
graph: present
design: absent
ops: absent
mcp: registered
board_script: present
  launch: yarn run blueprint:board
board: serving
  status: {"repoPath": "'"$TMP/work"'", "gitSha": "deadbee", "lastSeq": 7, "sessions": 0}' \
      "$BOARD_PORT"
  fi
  stop_stub_board

  # A board on the port, serving somebody else — worse than no board, because
  # the user is watching a screen this session will never move.
  start_stub_board "/somewhere/else"
  if [ -z "$BOARD_PORT" ]; then
    fail 'a stub board serving another repo comes up' 'the stub never printed a port'
  else
    assert_report 'board-ready' \
      'a board serving a different checkout is `other-repo`, never `serving`' \
      'plugin: unknown
blueprint_dir: present
graph: present
design: absent
ops: absent
mcp: registered
board_script: present
  launch: yarn run blueprint:board
board: other-repo
  status: {"repoPath":"/somewhere/else","gitSha":"deadbee","lastSeq":7,"sessions":0}' \
      "$BOARD_PORT"
  fi
  stop_stub_board

  # Reached through a symlink: node's `process.cwd()` is the physical path, so
  # that is what a board launched in the checkout reports, while the shell that
  # walked in through the link keeps the logical one. Same directory, two
  # spellings, and only one of them is `$PWD`.
  physical_work=$( CDPATH= cd -- "$TMP/work" && pwd -P )
  start_stub_board "$physical_work"
  link="$TMP/link"
  rm -f "$link"
  if [ -z "$BOARD_PORT" ]; then
    fail 'a stub board comes up for the symlink case' 'the stub never printed a port'
  elif ! ln -s "$TMP/work" "$link" 2>/dev/null; then
    fail 'a symlinked checkout can be set up' 'ln -s failed'
  else
    rm -rf "$TMP/work"; mkdir -p "$TMP/work"
    cp -R "$FIXTURES/board-ready/." "$TMP/work/"
    out=$( cd "$link" && PATH="$CLEAN_PATH" BLUEPRINT_BOARD_PORT="$BOARD_PORT" "$PREFLIGHT_SH" "$PREFLIGHT" 2>"$TMP/err" )
    case $out in
      *'board: serving'*) pass 'a checkout reached through a symlink is still `serving`' ;;
      *) fail 'a checkout reached through a symlink is still `serving`' "actual: [$out]" ;;
    esac
  fi
  stop_stub_board

  # Nothing listening: the launch is user-owned, so this is the normal state
  # before the user runs the board — an answer, not a failure.
  start_stub_board "$TMP/work"
  dead_port=$BOARD_PORT
  stop_stub_board
  if [ -n "$dead_port" ]; then
    assert_report 'board-ready' \
      'nothing listening reads as `board: off` — not an error, the board is user-launched' \
      'plugin: unknown
blueprint_dir: present
graph: present
design: absent
ops: absent
mcp: registered
board_script: present
  launch: yarn run blueprint:board
board: off' \
      "$dead_port"
  fi
fi

# Without curl the board cannot be probed at all. The preflight must say so
# rather than report `off`, which would send the model to tell the user to
# launch a board that may already be running.
work="$TMP/work"
rm -rf "$work"; mkdir -p "$work"
cp -R "$FIXTURES/board-ready/." "$work/"
preflight_sh_abs=$( command -v "$PREFLIGHT_SH" )
out=$( cd "$work" && env -i PATH=/nonexistent PWD="$work" "$preflight_sh_abs" "$PREFLIGHT" 2>"$TMP/err" )
if [ -s "$TMP/err" ]; then
  fail 'a stripped PATH degrades quietly' "stderr: $( cat "$TMP/err" )"
else
  case $out in
    *'board: unknown'*) pass 'without curl the board is `unknown`, never assumed off' ;;
    *) fail 'without curl the board is `unknown`, never assumed off' "actual: [$out]" ;;
  esac
fi

# ── The ambient-shell contract ────────────────────────────────────────────────
#
# Every case above runs the block as a *child script*, where an `exit` is free
# and a leaked variable dies with the process. Production is the opposite: the
# model pastes this into a Bash tool call, which is a shell that outlives the
# command and holds the caller's state. So the property the block claims —
# ends nothing, renames nothing — is asserted the way it ships, dot-sourced,
# and statically on the text besides.

printf '\nthe ambient-shell contract\n'

# Comments are stripped first: the block *documents* having no `exit`, and a
# check that reads its own documentation as a violation is worse than none.
sed 's/[[:space:]]*#.*$//' "$PREFLIGHT" >"$TMP/code.sh"

if grep -qE '(^|[^_[:alnum:]])exit([^_[:alnum:]]|$)' "$TMP/code.sh"; then
  fail 'the block never exits — it runs in a shell it does not own' \
    "$( grep -nE '(^|[^_[:alnum:]])exit([^_[:alnum:]]|$)' "$TMP/code.sh" )"
else
  pass 'the block never exits — it runs in a shell it does not own'
fi

# `echo` is refuted for a different reason: the decision-table coverage check
# reads `printf` literals, so a verdict printed with `echo` would be the one
# way to add a branch nothing documents and still go green.
if grep -qE '(^|[^_[:alnum:]])echo([^_[:alnum:]]|$)' "$TMP/code.sh"; then
  fail 'verdicts are printed with printf, never echo (coverage reads printf)' \
    "$( grep -nE '(^|[^_[:alnum:]])echo([^_[:alnum:]]|$)' "$TMP/code.sh" )"
else
  pass 'verdicts are printed with printf, never echo (coverage reads printf)'
fi

# Every name the block binds must be `blueprint_`-prefixed. `IFS=` is the one
# exception and is not one in fact: it prefixes `read`, a regular builtin, so
# POSIX does not persist it — asserted below rather than argued.
stray=$(
  { grep -oE '(^|[[:space:]]|;)[A-Za-z_][A-Za-z0-9_]*=' "$TMP/code.sh" | tr -d ' ;='
    grep -oE '(^|[[:space:]])for[[:space:]]+[A-Za-z_][A-Za-z0-9_]*' "$TMP/code.sh" | awk '{print $NF}'
  } | sort -u | grep -v '^blueprint_' | grep -v '^IFS$'
)
if [ -n "$stray" ]; then
  fail 'every variable the block binds is blueprint_-prefixed' "unprefixed: $( printf '%s' "$stray" | tr '\n' ' ' )"
else
  pass 'every variable the block binds is blueprint_-prefixed'
fi

# The dot-sourced run: same shell, caller's variables in scope. An `exit`
# anywhere in the block and `survived` never prints — which is the half of this
# no static check can make.
#
# The names planted are the ones this block used *before* it was namespaced
# (`port`, `body`, `serving`, …) — the collisions a caller would actually
# suffer. `blueprint_*` names are excluded on purpose: the contract is that the
# block leaves only those behind, not that it binds nothing. `path` is planted
# with them and is the one a caller is likeliest to be holding, which is why the
# plugin line walks `PATH` through `blueprint_`-prefixed names of its own.
work="$TMP/work"
rm -rf "$work"; mkdir -p "$work"
cp -R "$FIXTURES/board-ready/." "$work/"
cat >"$TMP/ambient.sh" <<AMBIENT
cd "$work" || exit 1
blueprint_ifs_before=\$IFS
for blueprint_name in port body serving registered line path here spaced; do
  eval "\$blueprint_name=CALLER"
done
BLUEPRINT_BOARD_PORT=1
PATH="$CLEAN_PATH"
. "$PREFLIGHT"
printf 'survived\n'
[ "\$IFS" = "\$blueprint_ifs_before" ] && printf 'ifs-intact\n'
for blueprint_name in port body serving registered line path here spaced; do
  eval "blueprint_value=\\\$\$blueprint_name"
  [ "\$blueprint_value" = CALLER ] || printf 'clobbered:%s\n' "\$blueprint_name"
done
AMBIENT
ambient=$( "$PREFLIGHT_SH" "$TMP/ambient.sh" 2>"$TMP/err" )
case $ambient in
  *clobbered:*)
    fail 'dot-sourced, it leaves the caller'"'"'s variables alone' \
      "$( printf '%s\n' "$ambient" | grep clobbered: | tr '\n' ' ' )" ;;
  *survived*)
    if [ -s "$TMP/err" ]; then
      fail 'dot-sourced, it degrades quietly' "stderr: $( cat "$TMP/err" )"
    else
      case $ambient in
        *ifs-intact*) pass 'dot-sourced in a live shell: survives, and clobbers nothing' ;;
        *) fail 'dot-sourced, it restores IFS' 'IFS differed after the block ran' ;;
      esac
    fi ;;
  *)
    fail 'dot-sourced in a live shell: survives, and clobbers nothing' \
      'the sourcing shell did not reach the next statement — the block exits' \
      "output: [$ambient]" ;;
esac

# ── Every verdict has a documented response ───────────────────────────────────
#
# The assertion that keeps the two halves of board mode married: the preflight
# prints facts, the table below it decides. A verdict the table does not
# mention is a branch the model has to invent on the spot.

printf '\ndecision-table coverage\n'

if [ ! -s "$PREFLIGHT" ]; then
  fail 'every verdict the preflight can print has a row in the decision table' \
    'no preflight to read verdicts from'
else
  # Several verdicts share a line (`if ... then printf ...; else printf ...; fi`),
  # so this matches per occurrence, not per line. Getting that wrong is how the
  # first draft of this check silently covered 2 of 17.
  grep -o "printf '[a-z_]*: [a-z-]*" "$PREFLIGHT" | sed "s/^printf '//" | sort -u >"$TMP/verdicts"
  found=$( wc -l <"$TMP/verdicts" | tr -d ' ' )
  table=$( awk '/^# --- blueprint preflight ---/{on=1} /^# --- end blueprint preflight ---/{on=0;next} !on{print}' "$PREFLIGHT_MD" )
  missing=''
  while IFS= read -r literal; do
    [ -n "$literal" ] || continue
    case $table in
      *"\`$literal\`"*) ;;
      *) missing="$missing [$literal]" ;;
    esac
  done <"$TMP/verdicts"
  if [ "$found" -lt 10 ]; then
    fail 'the preflight prints its verdicts as `printf` literals this check can read' \
      "only $found found — has the printf shape changed?"
  elif [ -n "$missing" ]; then
    fail 'every verdict the preflight can print has a row in the decision table' \
      "undocumented:$missing"
  else
    pass "every verdict the preflight can print has a row in the decision table ($found of them)"
  fi
fi

# ── The command text ──────────────────────────────────────────────────────────

printf '\nskills/blueprint-design/BOARD-SETUP.md — registering, seeding, the launch\n'

# Failures name the file repo-relative, not by basename: two of the files pinned
# here are called `SKILL.md`, so a bare basename would report the needle as
# missing from a file it was never asserted against.
assert_md(){
  file=$1
  description=$2
  needle=$3
  if [ ! -f "$file" ]; then
    fail "$description" "no file at $file"
  elif grep -qF -- "$needle" "$file"; then
    pass "$description"
  else
    fail "$description" "not found in ${file#"$ROOT"/}: $needle"
  fi
}

refute_md(){
  file=$1
  description=$2
  needle=$3
  if [ ! -f "$file" ]; then
    fail "$description" "no file at $file"
  elif grep -qF -- "$needle" "$file"; then
    fail "$description" "found in ${file#"$ROOT"/}, and should not be: $needle"
  else
    pass "$description"
  fi
}

# Registration only takes effect at session start, so the one thing this
# command must never do is write the entry and carry on as though it worked.
assert_md "$BOARD_MD" 'it names the restart as its own step' 'RESTART REQUIRED'
assert_md "$BOARD_MD" 'it stops the command after writing the entry' \
  'Registration takes effect only at session start'
assert_md "$BOARD_MD" 'it forbids calling the blueprint tools in the session that registered them' \
  'Do not call any `mcp__blueprint__*` tool for the rest of this session'
assert_md "$BOARD_MD" 'it says what happens when the user does not restart' \
  'If the user does not restart'
assert_md "$BOARD_MD" 'the .mcp.json edit merges rather than replaces' \
  'Add the one key to `mcpServers`'

# The board is a projection. Its absence costs a second screen, not the design.
assert_md "$BOARD_MD" 'a board that is not running does not block the command' \
  'Never block the design on the board'

# The launch line is the preflight's (its `launch:` sub-line, under the
# `board_script:` verdict), so the doc defers to it rather than re-deriving it:
# a derivation rule in prose is one the agent re-runs every time and nothing
# tests. The refutes keep blueprint's pre-`src/` layout and the `link:` rule
# (which matches no consumer) from coming back.
assert_md "$BOARD_MD" 'it offers the launch line the preflight printed' 'launch line'
assert_md "$BOARD_MD" 'it names the script the launch line runs' 'run blueprint:board'
refute_md "$BOARD_MD" 'it carries no launch-line derivation rule of its own' 'packageManager'
# The old root is spliced in from a variable so these needles are not
# themselves hits for the stale-path census (BP-173 D8), which greps
# plugins/ and scripts/ for that layout's literal paths.
OLD_ROOT=packages
refute_md "$BOARD_MD" 'it names no board bin under the old packages/ layout' "$OLD_ROOT/sticky-notes-board"
refute_md "$BOARD_MD" 'it names no MCP bin under the old packages/ layout' "$OLD_ROOT/blueprint-mcp"
refute_md "$BOARD_MD" 'it does not resolve the checkout from a link: dependency' 'link:../blueprint'
assert_md "$BOARD_MD" 'the .mcp.json template points at the src/ layout bin' \
  '<abs path to the blueprint checkout>/src/services/blueprint-mcp/bin/blueprint-mcp.mjs'
assert_md "$BOARD_MD" 'checkout resolution consults $BLUEPRINT_CHECKOUT' '`$BLUEPRINT_CHECKOUT`'
assert_md "$BOARD_MD" 'checkout resolution tries the sibling checkout' 'sibling `../blueprint`'
assert_md "$BOARD_MD" 'checkout resolution takes the first candidate holding the MCP bin, starting with the path the repo already uses' \
  'the first of these that holds `src/services/blueprint-mcp/bin/blueprint-mcp.mjs`: the path the repo already uses'
assert_md "$BOARD_MD" 'checkout resolution tries $BLUEPRINT_CHECKOUT before the sibling, then asks' \
  '`$BLUEPRINT_CHECKOUT`; the sibling `../blueprint`. If none does, ask.'
assert_md "$BOARD_MD" 'the launch line resolves the checkout the same way registration does' \
  'with `<blueprint checkout>` resolved as in §2'
assert_md "$BOARD_MD" 'a launch with no board build is named by its exit' 'no board build at'
assert_md "$BOARD_MD" 'a board build with no index.html is named by its exit too' \
  '`the board build at … has no index.html`'
assert_md "$BOARD_MD" 'the board-build line is handed over' 'yarn workspace sticky-notes-board build'
assert_md "$BOARD_MD" 'the board build is never run unasked' 'never run it unasked'
assert_md "$BOARD_MD" 'the server is not pinned to one checkout' 'Do not set `BLUEPRINT_REPO_PATH`'

# These two are asserted on BOARD-SETUP.md rather than on the command *because*
# the command still contains both literals — the preflight probes
# `http://127.0.0.1:$blueprint_port/api/blueprint/status` and defaults `blueprint_port` to 3727
# — so left on COMMAND_MD they would go green off the shell block while the
# prose that says what the port and the endpoint *mean* was deleted. A needle
# satisfied by a different sentence than the one it was written for is a needle
# that has stopped working. The port keeps a second pin on the command, below,
# where it is one of the four cross-repo contracts.
assert_md "$BOARD_MD" 'it names the port the board claims strictly' '3727'
assert_md "$BOARD_MD" 'it names the endpoint that identifies a board' '/api/blueprint/status'

# design.json is the store's file. A hand-written one bypasses the lock, the
# ops feed and validation, and renders as a design nothing attributed.
#
# Two needles, because the rule is stated twice for two different readers and
# only one of them was pinned: the `Never create or edit …` phrasing lives in
# *Seeding*, so it kept matching after the registration-path rule beside it was
# deleted — the exact rule that stops a model with no server from writing the
# file itself.
assert_md "$BOARD_MD" 'it forbids hand-writing the design file' \
  'Never create or edit `.blueprint/design.json` by hand'
assert_md "$BOARD_MD" 'a session with no server is told not to do the store'"'"'s job itself' \
  'Never substitute for the missing server'
assert_md "$BOARD_MD" 'it says the first write is what seeds the file' \
  'The first `propose` seeds it'
assert_md "$BOARD_MD" 'it treats a pre-existing design layer as a question, not a given' \
  'whose session it is'
assert_md "$BOARD_MD" 'both surfaces feed /plan' '`design.json` (structure)'

# ── The relevance gate ────────────────────────────────────────────────────────
#
# Board mode has two gates and they answer different questions. The *capability*
# gate is the preflight above — is a board possible in this checkout. The
# *relevance* gate is a judgement on the drafted decision tree — is a board
# warranted by this design. Both must say yes, and they are pinned apart because
# collapsing them is the regression: with one gate, every design run in a repo
# that happens to have a `.blueprint/` opens with board talk, including the ones with
# no structure in them at all.
#
# Nothing below is derived from a preflight key, deliberately — a shell block
# cannot read a decision tree, and a key would have to be printed before there
# was anything to answer about. The coverage check above is the guard on that: if
# this gate ever grows a `key: value`, that check fails, and the fix is to take
# the key back out rather than to document it.

printf '\ncommands/design.md — the relevance gate\n'

assert_md "$COMMAND_MD" 'the gate is derived from the tree, not from a flag or a work kind' \
  'Classify by the tree in front of you, not the label on the ticket'
assert_md "$COMMAND_MD" 'it names the artifact kinds that arm it' \
  'commands, events, policies, read models, aggregates'
assert_md "$BOARD_MD" 'relevance and capability are kept apart, in those words' \
  'and **capability**, the preflight'"'"'s verdicts'
assert_md "$COMMAND_MD" 'the gate is answered before the preflight runs, never after' \
  'Relevance runs before the preflight'
assert_md "$COMMAND_MD" 'on a no there is no board output at all — not a quieter one' \
  'On a no, say nothing at all'
assert_md "$COMMAND_MD" 'a design that turns structural late is not locked out by its opening' \
  'turns structural at fork 4 arms then'

# Pinned on its own, and the load-bearing pin of this section: the gate asks for
# a judgement, and no suite here can tell a right call from a wrong one (design
# risk 4). The gate is accepted *only* because it fails safe, and it fails safe
# only while the text says which way it falls — so this needle is the whole
# mitigation, not a nicety. It is also the first sentence a well-meaning edit
# smooths away, because beside six rules that read like rules it reads like a
# hedge.
assert_md "$COMMAND_MD" 'unsure falls towards silence, stated as a rule' \
  'unsure means silent'

# ── The map gate and BOARD-GATE:v1 ────────────────────────────────────────────
#
# Board mode opens with two gates, in this order: the map gate (a design map
# needs no `.blueprint/`, so it must be asked before anything that exits on one), and
# the eventstorming gate above. Their combination is not prose — it is one
# fenced `sh` block after the `<!-- BOARD-GATE:v1 -->` marker, taking five
# judged numbers and printing one line. The judgement cannot be tested; the
# combination can, so it is executed here under dash. A missing block fails.

printf '\ncommands/design.md — the map gate and BOARD-GATE:v1\n'

BOARD_GATE="$TMP/board-gate.sh"
awk '/^<!-- BOARD-GATE:v1 -->$/{armed=1; next}
     armed && !on && /^```sh$/{on=1; next}
     on && /^```$/{exit}
     on{print}' "$COMMAND_MD" >"$BOARD_GATE"
if [ ! -s "$BOARD_GATE" ]; then
  fail 'the BOARD-GATE:v1 block exists after its marker in commands/design.md' \
    'no fenced sh block after a `<!-- BOARD-GATE:v1 -->` line'
else
  pass 'the BOARD-GATE:v1 block exists after its marker in commands/design.md'
fi
while IFS='|' read -r args want; do
  [ -n "$args" ] || continue
  if [ ! -s "$BOARD_GATE" ]; then
    fail "BOARD-GATE $args" 'no block to run'
    continue
  fi
  # shellcheck disable=SC2086
  got=$( cd "$TMP" && /bin/dash "$BOARD_GATE" $args 2>"$TMP/err" )
  if [ "$got" = "BOARD-GATE:v1 $want" ] && [ ! -s "$TMP/err" ]; then
    pass "BOARD-GATE $args -> $want"
  else
    fail "BOARD-GATE $args -> $want" "got [$got] stderr [$( cat "$TMP/err" )]"
  fi
done <<'TABLE'
4 0 0 0 0|map=yes shape=decision es=silent
1 0 0 1 1|map=no shape=- es=silent
2 1 1 0 1|map=yes shape=impact es=offer
0 0 0 0 1|map=no shape=- es=silent
0 2 0 0 1|map=no shape=- es=offer
3 3 0 0 0|map=yes shape=decision es=silent
TABLE

map_line=$( grep -n '^### The map gate' "$COMMAND_MD" | head -1 | cut -d: -f1 )
es_line=$( grep -n '^### The eventstorming gate' "$COMMAND_MD" | head -1 | cut -d: -f1 )
if [ -n "$map_line" ] && [ -n "$es_line" ] && [ "$map_line" -lt "$es_line" ]; then
  pass 'the map gate comes before the eventstorming gate'
else
  fail 'the map gate comes before the eventstorming gate' "map=[$map_line] eventstorming=[$es_line]"
fi

refute_md "$COMMAND_MD" 'no .blueprint/ no longer exits board mode before the map gate' \
  'skip this section entirely'
assert_md "$COMMAND_MD" 'no .blueprint/ is a silent no inside the eventstorming gate only' \
  'No `.blueprint/` in this repo is a no for this gate, and silent like every no'
assert_md "$COMMAND_MD" 'a lane (.work/lane.yaml) is a silent no for the map gate' \
  'If `.work/lane.yaml` exists, the run is unattended: the map gate is a silent no'
assert_md "$COMMAND_MD" 'say nothing on a no holds per gate' \
  'On a no, say nothing at all'
refute_md "$PREFLIGHT_MD" 'the combinator never becomes a preflight key' 'BOARD-GATE'
assert_md "$PLUGIN/skills/design-map/SKILL.md" 'design-map still refuses an ungrounded map (dependency)' \
  'not-grounded'
for word in verbFamilies start_map_session capabilities; do
  refute_md "$COMMAND_MD" "the gate never names $word" "$word"
done

# Putting the gate ahead of the preflight falsified a sentence in the restart
# copy, so the correction is pinned here, beside its cause, rather than up with
# the other restart pins — the two needles read BOARD-SETUP.md, which is where
# the restart copy lives, while the cause stays in the gate above. It was true
# while the preflight ran first: the stop landed before anything had been read
# or asked, so nothing *had* been spent. Ordered behind the decision tree it is
# false — the grounding pass is gone, and under the mid-interview fallback so
# are the forks the user already answered. Refute plus assert, the same shape
# used on any corrected claim here: an unpinned correction is one a later editor
# restores in good faith, because the old sentence is shorter and reads kinder.
# The refute follows the copy rather than staying on the command, where after
# the split it would be satisfied by a file that no longer says anything about
# restarts at all.
refute_md "$BOARD_MD" 'the restart copy no longer claims the stop costs nothing' \
  'Nothing is lost'
assert_md "$BOARD_MD" 'it names what the restart actually costs the user' \
  'the grounding pass, and any forks already answered'

# ── The launch offer ──────────────────────────────────────────────────────────
#
# The board is offered at the one moment it is worth looking at — when the first
# batch of questions is ready to post — and started only on a yes. Both halves
# are pinned, because this regresses in two opposite directions: moved back to
# the preflight it offers a board before the design has shown it needs one, and
# turned into an unasked spawn it takes a screen the user never asked for. The
# cost of either is the same and it is not paid here: `:3727` is claimed
# strictly, so an unwanted board squats the one port and the *next* repo's board
# is the one that will not come up.
#
# The reason this command used to give for not spawning — "a board started from a
# tool call dies with it" — is false. A `run_in_background` launch outlives the
# turn that armed it, demonstrated twice: the design's own spike, and again while
# verifying the summon watcher, where a detached watch outlived its turn and
# re-invoked an idle session. So it is deleted rather than softened, and the
# refute is what makes that stick — a rule kept alive by a reason known to be
# wrong is worse than no rule, because the next reader cannot tell which half to
# trust. Refute plus assert on the reason that replaces it, the same shape the
# restart correction above uses.

printf '\nthe launch offer (BOARD-SETUP.md) and the row that defers to it (design.md)\n'

refute_md "$BOARD_MD" 'the falsified reason for not spawning is gone, not softened' \
  'a board started from a tool call dies with it'
assert_md "$BOARD_MD" 'the offer lands when there is something to look at, not at the preflight' \
  'the first batch of questions is ready to post'
assert_md "$BOARD_MD" 'the launch is offered and waits for a yes — never taken unasked' \
  'never spawn it unasked'
assert_md "$BOARD_MD" 'the reason that replaced the falsified one is the port, not the process tree' \
  'squats :3727'

# Already pinned on the skill below, as one of the four cross-repo contracts.
# Pinned again here for a different reason: the offer is the moment the user is
# handed a URL, and an offer that hands them the bare board sends them to a
# canvas with their questions somewhere on it.
assert_md "$BOARD_MD" 'the offer carries the link to the open questions, not to the whole canvas' \
  '?openComments=1&author=ai'

# The last two stay on the command, because the row does: `board: other-repo` is
# a verdict the preflight prints, and the whole point of the split is that a
# verdict's response is reachable without opening anything. It is also the one
# row that is not a pointer — an orphan board is what the *offer* rules above
# exist to prevent, so the response has to be readable in the file that reports
# it.
#
# `repoPath` is already in the command — the preflight matches the probe's
# answer on it — so the field name alone would pass without the row saying
# anything. The needles carry the row's own words instead.
assert_md "$PREFLIGHT_MD" 'the other-repo verdict names which repo holds the port' \
  'Name the repo that holds it'
assert_md "$PREFLIGHT_MD" 'and says where that name is read from' \
  'the `repoPath` in the `status:` line'

printf '\nskills/blueprint-design — the D5 gestures\n'

# The frontmatter description is the only part of a skill that is resident
# without the file being opened, so the rules that fire on an utterance the
# model was not expecting have to live there.
if [ ! -f "$SKILL_MD" ]; then
  fail 'the blueprint-design skill exists' "no file at $SKILL_MD"
else
  pass 'the blueprint-design skill exists'
  description=$( awk 'NR>1 && /^---/{exit} NR>1{print}' "$SKILL_MD" | sed -n '/^description:/,$p' )
  assert_in_description(){
    if printf '%s' "$description" | grep -qF -- "$2"; then pass "$1"; else fail "$1" "not in the frontmatter description: $2"; fi
  }
  assert_in_description 'the sync trigger is resident in the frontmatter' 'look at the board'
  assert_in_description 'so is the order the gesture runs in' 'read_changes'
  assert_in_description 'so is mark_synced, which is the half that gets dropped' 'mark_synced'
  assert_in_description 'so is the do-not-assert rule (the slice gate)' 'sync first'
  assert_in_description 'so is the whole-batch retry after a refused write' 'CONFLICT_PENDING_SYNC'
  # The listing pays for every character of every description on every turn, so
  # the five triggers above have to fit inside the 200-char cap rather than earn
  # an exemption from it. Measured on the value alone (prefix and quotes off).
  desc_len=$( printf '%s\n' "$description" | head -n 1 \
    | sed 's/^description:[[:space:]]*//; s/^"//; s/"$//' \
    | { python3 -c 'import sys; print(len(sys.stdin.read().rstrip("\n")))' 2>/dev/null || wc -m | tr -d ' '; } )
  if [ -n "$desc_len" ] && [ "$desc_len" -le 200 ]; then
    pass "and the whole description stays within the 200-char listing cap ($desc_len)"
  else
    fail 'and the whole description stays within the 200-char listing cap' "length: ${desc_len:-unmeasured}"
  fi
fi

# The withdrawal gesture. Pinned needle by needle because the failure it exists
# to prevent was not "the model did not know how to delete" — it was the model
# knowing, being refused, and encoding the retraction in the sticky's own label
# instead of saying so. So the anti-pattern is asserted as literally as the
# gesture: a skill that describes `remove` and omits "do not rename it
# RETRACTED" has not covered this.
assert_md "$SKILL_MD" 'the body carries the withdrawal gesture' 'scrap that, I was wrong'
assert_md "$SKILL_MD" 'it says a proposal-only element is withdrawn, not flagged removed' 'withdrawn'
assert_md "$SKILL_MD" 'it names the label workaround as the thing not to do' 'RETRACTED'
assert_md "$SKILL_MD" 'it warns the comment thread dies with the withdrawn proposal' 'The thread goes with it'
assert_md "$SKILL_MD" 'it warns a withdrawal is not undo-able from the board' 'not undo-able'
assert_md "$SKILL_MD" 'it separates withdrawing from reclassifying' 'this was never right'
assert_md "$SKILL_MD" 'a stuck refusal is reported, never routed around with another verb' \
  'A refused verb is a fact to report'

# BP-270: a payload change is a data shape, not a note. The skill teaches
# `dataShape` on propose and `set.dataShape` on modify; the old note-only
# payload guidance must be gone from every skill under plugins/ (the note on an
# empty set survives for non-shape changes, so only the payload wording is the
# negative needle).
assert_md "$SKILL_MD" 'propose carries a dataShape for a designed payload' '`propose` a command, event, aggregate, read model or view, give it a `dataShape`'
assert_md "$SKILL_MD" 'modify changes a payload through set.dataShape' '`set.dataShape`'
assert_md "$SKILL_MD" 'set.dataShape replaces the whole shape' 'replaces the whole shape'
if grep -rqF -e 'adds `discountCode` to the payload' "$ROOT/plugins" --include=SKILL.md; then
  fail 'no skill under plugins/ tells the agent a payload change is an empty set with a note' \
    "still present: $( grep -rlF -e 'adds `discountCode` to the payload' "$ROOT/plugins" --include=SKILL.md | tr '\n' ' ' )"
else
  pass 'no skill under plugins/ tells the agent a payload change is an empty set with a note'
fi
SCAFFOLD_MD="$PLUGIN/../bett3r-pv3-ai-skills/skills/scaffold-from-design/SKILL.md"
assert_md "$SCAFFOLD_MD" 'scaffold-from-design renders a designed shape' 'A designed `dataShape` that lists fields is rendered'
# What stays a placeholder, as pv3's scaffold renders it (placeholder.ts
# renderPlaceholder/renderType, fragments.ts companionAlias): a `sameAs` shape
# keeps it too, and an unresolved `ref` or a `schema` field is `S.any()` like
# an untyped one. The earlier "only an absent shape or an untyped field" was false.
assert_md "$SCAFFOLD_MD" 'no shape and a sameAs shape both keep the placeholder' 'no shape, or a `sameAs` shape, keeps the placeholder'
assert_md "$SCAFFOLD_MD" 'a sameAs companion aliases only a proposed command or event declared before it' 'only when its target is a proposed command or event'
assert_md "$SCAFFOLD_MD" 'an untyped field, an unresolved ref or a schema field renders S.any() under a marker' 'a field with no type, a `ref` the scaffold does not resolve, or a `schema` field renders `S.any()` under its own `TODO(scaffold)` marker'
refute_md "$SCAFFOLD_MD" 'the false "only an absent shape or an untyped field" claim is gone' 'only an absent shape or an untyped field stays a placeholder'

assert_md "$SKILL_MD" 'the body carries the reclassify gesture' 'that rename is a correction'
assert_md "$SKILL_MD" 'it warns that a reclassify dirties a git-tracked file' '.blueprint.overrides.json'
assert_md "$SKILL_MD" 'it warns the diff may be reformatting, not content' 'whitespace'
assert_md "$SKILL_MD" 'it names the refusal a reclassify can hit' 'RECLASSIFY_WOULD_BE_STALE'
assert_md "$SKILL_MD" 'pulling blueprint mid-session means restarting the session and the board' \
  'Restart the session **and** the board'
assert_md "$SKILL_MD" 'the fleet rule: board collaboration is main-checkout-only' 'main checkout'
assert_md "$SKILL_MD" 'a worktree answers BLUEPRINT_DIR_MISSING and that is correct' 'BLUEPRINT_DIR_MISSING'
assert_md "$SKILL_MD" 'the refused batch is retried whole, never probed item by item' 'Never item by item'
assert_md "$SKILL_MD" 'it points at the sibling skill for the hook line' 'blueprint-pending'

# Scope guard, asserted rather than trusted: `comment` and `resolve` ship as
# of blueprint PR #1 (slice 6), so the skill must document them — an undocumented
# tool is one the model never reaches for. The command still names no tools:
# tool inventory is the skill's job, and the command defers to it.
#
# The guard is applied to BOARD-SETUP.md too. Splitting the setup prose out of
# the command created a second place the inventory can leak into, and a scope
# guard that covers only the file it was written against stops guarding a scope
# the moment that scope grows — silently, and while still reporting green.
assert_md "$SKILL_MD" 'it documents the comment tool, which now ships' '`comment`'
assert_md "$SKILL_MD" 'it documents the resolve tool, which now ships' '`resolve`'
assert_md "$SKILL_MD" 'it steers anchors away from couplings that draw no line' 'handled-by'
refute_md "$COMMAND_MD" 'the command does not promise comment/resolve either' '`comment`'
refute_md "$BOARD_MD" 'nor does the setup reference it split out from' '`comment`'

# ── The summon — how the board wakes an idle session ──────────────────────────
#
# The board asks a session to look *now* (blueprint ADR-014): the button broadcasts
# one frame on a WebSocket at `/api/blueprint/ws`, and a session holding that socket
# open with `Monitor` is re-invoked by its arrival.
#
# This replaced a `.blueprint/.summon` sentinel and a background shell watcher, and
# the replacement is the reason four of the six invariants below are *gone*
# rather than reworded: *delete the sentinel first*, *re-arm while forks are
# open*, *self-bound the watch* and *echo the exit reason* were all consequences
# of an **edge-triggered-once** wake. A persistent socket is level-triggered —
# no file to delete, no exit to re-arm after, no deadline to bound, no reason to
# echo. So the refutes below are load-bearing in the way the assertions are: a
# skill that still tells a model to poll for a file that nothing writes sends it
# to arm a watcher that can never fire, and everything else stays green.
#
# What survives is the two rules that were never about the transport. Each is
# pinned as its own needle, because a summary sentence survives a smoothed-away
# invariant and these do not.

printf '\nskills/blueprint-design — the summon gesture (the session channel)\n'

# The sentinel is gone from blueprint outright — no route writes it, and `raiseSummon`
# no longer exists — so any surviving mention here is an instruction to watch a
# file that will never appear.
refute_md "$SKILL_MD" 'the sentinel path is gone, not softened' '.blueprint/.summon'
refute_md "$SKILL_MD" 'and so is the shell watcher that polled for it' 'until [ -f'
refute_md "$SKILL_MD" 'no exit reason survives — a held socket has no exit' 'SUMMONED'
refute_md "$PENDING_MD" 'the sibling skill does not name the sentinel either' '.blueprint/.summon'
refute_md "$BOARD_MD" 'nor does the setup file' '.blueprint/.summon'
refute_md "$DESIGN_MULTI_MD" 'nor does design-multi' '.blueprint/.summon'

# The wake itself: the route, the tool call that holds it, and the flag that
# makes the holding session-scoped rather than turn-scoped.
assert_md "$SKILL_MD" 'the channel route, spelled as blueprint spells it' '/api/blueprint/ws'
assert_md "$SKILL_MD" 'the full ws URL the session dials' 'ws://127.0.0.1:3727/api/blueprint/ws'
assert_md "$SKILL_MD" 'the wake is held open with Monitor, not polled for' 'Monitor({ ws:'
assert_md "$SKILL_MD" 'and it is persistent, which is what makes it session-scoped' 'persistent: true'
assert_md "$SKILL_MD" 'the bare frame carries a type and a timestamp' \
  '{"type":"summon","at":<epoch ms>}'

# BP-171 (ADR-130): a press may carry the member's sentence. The frame gains two
# optional fields, spelled as blueprint-store's SummonFrame spells them, and the
# skill says what an instruction on the wake means: the pressing member's
# sentence, acted on after a whole sync, never instead of one. The refute is the
# negative half: the old "doorbell, not the sentence" would tell the model to
# drop the very sentence the frame now carries.
assert_md "$SKILL_MD" 'the frame may carry an optional instruction and by' \
  'optional `instruction` and `by`'
assert_md "$SKILL_MD" "an instruction on the wake is the pressing member's sentence" \
  "the pressing member's sentence for this wake"
assert_md "$SKILL_MD" 'and it is acted on after a whole sync, inside the gesture' \
  'sync whole, then act on it within the design gesture'
assert_md "$SKILL_MD" 'the cross-repo literals name the instruction field' \
  '`instruction` + `by` (the frame'

# Two invariants, and the count is stated so a later edit cannot quietly grow
# the list back without the prose disagreeing with itself.
assert_md "$SKILL_MD" 'the list is two long, and says so' '**Two invariants:**'
assert_md "$SKILL_MD" 'invariant 1: a wake with nothing new is a normal outcome' \
  'Tolerate an empty wake'
assert_md "$SKILL_MD" 'invariant 2: nothing is proposed off a half-answered fork' \
  'Never propose from partial answers'
# The cross-reference elsewhere in the file numbers this invariant, and a stale
# ordinal pointing into a two-item list is the exact defect this change exists
# to remove. Pinned on the pointer, not on the list.
assert_md "$SKILL_MD" 'the map/questions section points at the right ordinal' \
  "the summon's second"
refute_md "$SKILL_MD" 'and no stale ordinal survives from the six-item list' \
  "the summon's fourth"

# ── Self-healing: how a deaf session finds out it is deaf ─────────────────────
#
# `Monitor`'s watch ends when the socket closes and it has no auto-reconnect, so
# a board restart leaves a session deaf with nothing on either side saying so.
# The recovery is a notice `blueprint-mcp` attaches to every tool result while the
# channel is shut — a cross-repo contract copied verbatim from
# `blueprint-mcp/src/session-channel-notice.ts`, whose header states the three
# consumer rules pinned below. Each has a real failure behind it: branching on
# the prose breaks at the next rewording, rebuilding the URL reopens a channel
# to nothing on a moved board while reporting success, and reading silence as
# health acts on a state the notice never claims.

printf '\nskills/blueprint-design — reopening a closed channel\n'

assert_md "$SKILL_MD" 'the notice key, spelled as blueprint-mcp spells it' 'blueprintSessionChannel'
assert_md "$SKILL_MD" 'the one code to branch on' 'SESSION_CHANNEL_CLOSED'
assert_md "$SKILL_MD" 'the notice arrives as an extra content block on a tool result' \
  'carries an extra text block'
assert_md "$SKILL_MD" 'the channel is reopened unasked, not offered' \
  'then and there, unasked'
assert_md "$SKILL_MD" 'consumer rule: branch on the code, never the message' \
  'Branch on `code`, never on `message`'
assert_md "$SKILL_MD" 'consumer rule: dial the ws field, never rebuild the URL' \
  'do not reconstruct it'
assert_md "$SKILL_MD" 'consumer rule: a missing notice means nothing to do' \
  'A missing notice means nothing to do'
assert_md "$SKILL_MD" 'and the three silent states are named, so absence is never read as health' \
  'are **all silent**'

# The second refusal source, and the stronger one: the wake is delivered wrapped
# in a platform banner that declares itself NOT user input and not a response to
# any pending question. It is emitted by the runtime, cannot be suppressed, and
# arrives in the same turn as the wake — so a skill that only carves out
# `blueprint-pending`'s rule still deadlocks here. Pinned needle-per-invariant with
# the six above rather than folded into them, because it is the sentence a
# well-meaning edit smooths away first: it reads like a caveat and is load-
# bearing.
assert_md "$SKILL_MD" 'the not-user-input banner on the wake is not a refusal' \
  'the notification is the doorbell'
assert_md "$SKILL_MD" "and an instruction on the doorbell is the member's sentence" \
  "the notification is the doorbell; an instruction on it is the member's sentence, and everything else is in the feed"
refute_md "$SKILL_MD" 'and the doorbell no longer disowns the sentence it carries' \
  'the doorbell, not the sentence'

# The contradiction that would deadlock the whole gesture: `blueprint-pending` carries
# "never sync unless the user asks", and the summon arrives through a channel
# that rule has never heard of. Without this sentence the mechanism works and the
# behaviour refuses — so it is pinned in the file that carries the rule, not in
# the one that carries the gesture. The second needle keeps the carve-out narrow:
# a press is an ask, a count still is not.
assert_md "$PENDING_MD" 'the carve-out: a summon is the user asking' \
  'A summon is the user asking'
# BP-171: the sibling names the instruction the summon may carry, in the words
# blueprint-design uses, so the two skills cannot disagree on what it means.
assert_md "$PENDING_MD" 'blueprint-pending names the instruction a summon may carry' \
  'optional `instruction`'
assert_md "$PENDING_MD" "with blueprint-design's wording: the pressing member's sentence" \
  "the pressing member's sentence for this wake"
assert_md "$PENDING_MD" 'and the same order: sync whole, then act on it' \
  'sync whole, then act on it within the design gesture'
assert_md "$PENDING_MD" 'and it stays narrow — the pending count is still telemetry' \
  'it is telemetry, never a trigger'

# ── The map and the questions ─────────────────────────────────────────────────
#
# The design's third fork — "if a question is on the board, is it also asked in
# the terminal?" — is **dissolved** rather than answered: the terminal *names*
# each fork in one line of the decision tree, the board *holds* the fork itself.
# Neither surface is a copy of the other, so there is no duplication policy to
# enforce and nothing to keep in sync between two renderings of one question.
#
# The split that makes it work is which forks can go up at all: an independent
# fork is fully written before any answer arrives and batches; a dependent fork's
# *wording* does not exist until the previous answer lands, so posting it means
# posting a guess at what the user will say. That is the summon's fourth
# invariant — never propose from partial answers — applied to asking.

printf '\nskills/blueprint-design — the map and the questions\n'

assert_md "$SKILL_MD" 'the split itself, in the words the design gives it' \
  'terminal carries the tree, the board carries the questions'
assert_md "$SKILL_MD" 'independent forks batch to the canvas, dependent ones stay serial' \
  'Batch the independent forks to the board; serialize the dependent ones'
assert_md "$SKILL_MD" 'the duplication question is dissolved, not policed' \
  'Neither surface is a copy of the other'

# ── skills/grill — the map half, pinned here on purpose ───────────────────────
#
# `grill` is the third skill this suite reads, and the only one that is not a
# board artifact: the decision-tree opener applies in every repo, `.blueprint/` or no
# `.blueprint/`. It is pinned *here* because the tree is the terminal half of the
# board's question surface — pinning "the board holds the questions" in one file
# while leaving "the terminal holds the tree" unguarded in another would pin half
# a sentence. The suite header carries the same clause, so this is a stated
# scope rather than a quiet widening.
#
# The conditionality needle is the load-bearing one for every repo that will
# never have a board: the tree is unconditional, the map is not, and a reader
# with no `.blueprint/` must come away with today's flow exactly.

printf '\nskills/grill — the decision tree (not board-scoped; see note)\n'

assert_md "$GRILL_MD" 'the interview opens with the tree, before question one' \
  'Open with the decision tree, before the first question'
assert_md "$GRILL_MD" 'the tree is maintained as tracks resolve, not printed once' \
  'Keep the tree current'
refute_md "$GRILL_MD" 'the old terminal-list name is gone, not doubled' \
  'Keep the map current'
assert_md "$GRILL_MD" 'a map line names its fork — it is not the question again' \
  'one line per fork, never the question restated'
assert_md "$GRILL_MD" 'the tree is unconditional; the map is not' \
  'The tree is unconditional; the map is not'
refute_md "$GRILL_MD" 'and the old sentence, where map meant the terminal list, is gone' \
  'The map is unconditional'

# Green the moment it is written, and asserted anyway. The map is a numbered
# list, which is the exact shape that tempts a picker, and the standing
# preference has no carve-out — so the one edit that would quietly undo it is an
# edit that adds the map and reaches for `AskUserQuestion` to render it. The
# rule is stated as what to do (a numbered list the user answers free-form), so
# the pin is the tool's name plus the clause that rules it out, not a `Never`.
assert_md "$GRILL_MD" 'the standing rule survives the map: no picker, ever' \
  '`AskUserQuestion` has no place in this flow'

# ── skills/grill — where a map is live (ESAS-164 D4) ─────────────────────────
#
# A map is a separate surface from the tree. What grill itself decides is pinned
# here: the subsection exists, a dependent fork reaches the map as a title with
# what it waits on, and the tree stays unconditional with or without a map. What
# is posted and when (grounding first, the fold, `--final`) is the design-map
# skill's, so the subsection points at it by name and restates none of it — the
# pointer is the pin, and the rules are asserted in scripts/test-design-map.sh
# against their home, where `render` refusing an ungrounded map is executed
# rather than worded. grill keys off `outcome=ok` alone and never names the
# target selectors.

printf '\nskills/grill — where a map is live\n'

assert_md "$GRILL_MD" 'the subsection exists beside the board one' '### Where a map is live'
map_live=$( awk '/^### Where a map is live/{f=1; next} /^#/{f=0} f' "$GRILL_MD" )
assert_in_map_live(){
  if printf '%s' "$map_live" | grep -qF -- "$2"; then pass "$1"; else fail "$1" "not in grill's ### Where a map is live: $2"; fi
}
assert_in_map_live 'the subsection hands posting to design-map by name, as a Skill call' \
  'Call the Skill tool with "design-map"'
assert_in_map_live 'a dependent fork is a title with what it waits on, no card' \
  'title and what it waits on'
assert_in_map_live 'the tree is unconditional; the map is not — stated inside the subsection' \
  'The tree is unconditional; the map is not'
for word in verbFamilies start_map_session capabilities; do
  refute_md "$GRILL_MD" "grill never names $word" "$word"
done

# ── commands/design-multi — Phase B on the canvas ─────────────────────────────
#
# The fourth file this suite reads and the second command. Phase B is the
# longest numbered list anywhere in the flow — every open fork of every ticket
# in one sitting — which makes it the strongest case for a canvas the flow has,
# and simultaneously the one place a board write goes worst: `design.json` is
# scoped by ADR-001 to **one** unit of work and Phase B is holding N of them.
#
# So the pins come in four groups. The first four are the behaviour — comments
# only, one writer, a ticket-id prefix on every entry, a `resolve` on every fold.
# The next three are the boundaries that stop the behaviour from growing into
# the failure it is carved around: the reason the other verbs stay out, the
# words that say why a text prefix is doing a field's work, and the fork count
# above which the canvas stops helping. Then five on arming the summon — the
# batch turn posts and then waits, which makes it the one turn that has to end
# in a listener, and each of the five fails its own way (argued where they
# stand). Last, the two on the teardown nobody downstream will do.
#
# There is deliberately no `refute_md` on `propose` here, unlike the two
# corrections above. The rejection has to be *argued* in the file — a rule whose
# reason has been trimmed is the one the next edit undoes — so the rejected
# verbs are named in the prose that rules them out, and a refute would forbid
# the argument along with the act. The positive pin (the only verbs Phase B
# writes) is the guard; the ADR-001 pin is what keeps it from being re-litigated
# by someone who reads "comments only" as an arbitrary restriction.

printf '\ncommands/design-multi — Phase B on the canvas\n'

assert_md "$DESIGN_MULTI_MD" 'Phase B writes two verbs and no others' \
  '`comment` and `resolve` are the only verbs'
assert_md "$DESIGN_MULTI_MD" 'the other verbs are refused for ADR-001, not for taste' \
  'The design layer is scoped to one unit of work'
assert_md "$DESIGN_MULTI_MD" 'the orchestrator is the sole writer of the batch, as it is of run.yaml' \
  'no agent writes to the design layer'
assert_md "$DESIGN_MULTI_MD" 'every comment says which ticket it belongs to' \
  'Prefix every comment with its ticket id'
assert_md "$DESIGN_MULTI_MD" 'the prefix does a fields work because the store has no field' \
  'one flat list per anchor'
assert_md "$DESIGN_MULTI_MD" 'an answered fork is resolved in the pass that folds it back' \
  'Resolve each comment as its fork is answered'
assert_md "$DESIGN_MULTI_MD" 'the flat thread is a ceiling to fall back from, not one to design around' \
  'Above roughly fifteen open forks, keep the whole list in the terminal'

# Phase B posts N tickets' forks and then waits, which makes it the strongest
# case in the flow for the board's **Ask Claude** button having somebody on the
# other end. With the channel shut the press reaches nobody *and leaves nothing
# behind*, so the sitting ends in silence with the canvas still full of open
# questions. The timing rules that used to live here are deliberately gone
# rather than restated: they were properties of a watcher that had to be armed
# on the right turn and re-armed after every wake, and a socket held for the
# life of the session has neither. What is pinned is what still fails — the
# channel being open at all, the burst-answering the persistence buys, and this
# command's own rule that Phase A's N agents open nothing, for the same reason
# not one of them writes the batch.
assert_md "$DESIGN_MULTI_MD" 'the sitting holds the channel open, so the button has a listener' \
  'Hold the summon channel open across the sitting'
assert_md "$DESIGN_MULTI_MD" 'and it names the route it holds, as blueprint spells it' \
  'ws://127.0.0.1:3727/api/blueprint/ws'
assert_md "$DESIGN_MULTI_MD" 'a batch is answered in bursts, and one socket serves every press' \
  'Hold the summon channel open across the sitting'
assert_md "$DESIGN_MULTI_MD" 'the orchestrator opens it, as it posts the batch — never an agent' \
  'opened as you post'
refute_md "$DESIGN_MULTI_MD" 'no re-arming policy survives a persistent socket' \
  'Two quiet timeouts end the channel'

# Teardown is the one thing in this slice nothing downstream does for you.
# `/start-multi` branches into worktrees that have no `.blueprint/` at all, and the
# next `/design` in this repo meets `design: present` and asks whose session it
# is — about a run that ended days ago. Both halves are pinned, because the
# obvious over-correction is as bad as the omission: the layer is gitignored and
# it is the only copy of a session's intent, so it is *named* to the user and
# never removed for them.
assert_md "$DESIGN_MULTI_MD" 'the handoff names the layer the run leaves behind' \
  'delete `.blueprint/design.json`'
assert_md "$DESIGN_MULTI_MD" 'and it is the user who deletes it, never you' \
  'never delete the files yourself'

# ── The cross-repo contracts ──────────────────────────────────────────────────
#
# Every string below is spelled in blueprint@master and nothing links the two repos
# at build time, so a paraphrase on this side is a silent break with a full
# green suite on both. blueprint pins them there; this is the other half of the pin.
#
# The sentinel path that used to head this list is gone from both sides. What
# replaced it is the channel route, and the two keys of the notice that reopens
# it — `SESSION_CHANNEL_ROUTE` in the board's `session-channel.ts`, and
# `SESSION_CHANNEL_NOTICE_KEY`/`_CODE` in `blueprint-mcp/src/session-channel-notice.ts`.
# The port, the status route and the channel route now have **one** definition
# over there, in `blueprint-store/src/board-endpoints.ts`, which both the board and
# `blueprint-mcp` import rather than re-typing; the skill says so, and that sentence
# is pinned too, because "which file owns this string" is what a reader on this
# side has no way to check.
#
# Several of these are green the day they are written, which is the point rather
# than a gap: they guard drift rather than introduce behaviour. They are
# asserted together so the set is maintained as one contract instead of as
# coincidences.

printf '\nthe cross-repo contracts (spelled as blueprint@master spells them)\n'

assert_md "$SKILL_MD" 'the session channel the wake arrives on' '/api/blueprint/ws'
assert_md "$SKILL_MD" 'the press route the button POSTs to' '/api/blueprint/board/summon'
assert_md "$SKILL_MD" 'the handoff link that opens the board on the open questions' \
  '?openComments=1&author=ai'
assert_md "$SKILL_MD" 'the notice key an blueprint-mcp result carries while the channel is shut' \
  'blueprintSessionChannel'
assert_md "$SKILL_MD" 'the one code that notice carries' 'SESSION_CHANNEL_CLOSED'
assert_md "$SKILL_MD" 'the port, named beside the rest of the contract' '3727'
assert_md "$SKILL_MD" 'and where the port, the status route and the channel route are defined once' \
  'blueprint-store/src/board-endpoints.ts'
assert_md "$PREFLIGHT_MD" 'the port the board claims strictly' '3727'
assert_md "$BOARD_MD" 'the status field that says whether anybody would hear the button' \
  'sessions'

# ── The SessionStart hook ─────────────────────────────────────────────────────
#
# The other half of moving the arming from a command to a session. `/design`
# armed the old watcher, so it died at every session boundary and the recovery
# was the human remembering to ask; a `SessionStart` hook fires for every
# session in the repo, resumed ones included. Its behaviour is executed by
# scripts/test-hooks.sh — the cases where it must stay silent are the ones that
# matter, and they need a stub board. What is pinned *here* is that it exists
# and is wired, because a hook the runtime never loads fails silently and looks
# exactly like a hook that decided to say nothing.

printf '\nthe SessionStart hook (arming, at t=0, with no human in the loop)\n'

SESSION_HOOK="$BP_PLUGIN/hooks/blueprint-session-channel.sh"
HOOKS_JSON="$BP_PLUGIN/hooks/hooks.json"

if [ ! -f "$SESSION_HOOK" ]; then
  fail 'the SessionStart hook ships' "no file at $SESSION_HOOK"
else
  pass 'the SessionStart hook ships'
  assert_md "$SESSION_HOOK" 'it bails at its gate when there is no design layer here' \
    '[ -d "${CLAUDE_PROJECT_DIR:-.}/.blueprint" ] || exit 0'
  assert_md "$SESSION_HOOK" 'it probes the board rather than assuming one' '/api/blueprint/status'
  assert_md "$SESSION_HOOK" 'it emits the Monitor call, which is the whole instruction' \
    'persistent: true'
fi

if [ ! -f "$HOOKS_JSON" ]; then
  fail 'hooks/hooks.json exists' "no file at $HOOKS_JSON"
else
  if grep -q '"SessionStart"' "$HOOKS_JSON"; then
    pass 'hooks.json registers a SessionStart hook'
  else
    fail 'hooks.json registers a SessionStart hook' "no \"SessionStart\" key in $HOOKS_JSON"
  fi
  if grep -q 'CLAUDE_PLUGIN_ROOT}/hooks/blueprint-session-channel.sh' "$HOOKS_JSON"; then
    pass 'and points it at the shipped script via ${CLAUDE_PLUGIN_ROOT}'
  else
    fail 'and points it at the shipped script via ${CLAUDE_PLUGIN_ROOT}' \
      "not found in $HOOKS_JSON"
  fi
fi

# ── Hosted rows: a checkout connected to a hosted session (BP-277) ────────────
#
# `/blueprint connect` writes the checkout's connection record to
# `$(git rev-parse --git-dir)/blueprint-connection.json` (BP-277 D7), and from
# then on blueprint-mcp works on that hosted session (D8). The laptop hears its
# Asks only through `blueprint listen` running under a `Monitor` command
# (plugin ADR-018), so the SessionStart hook gains one state of its own: a
# record and no listener prints the listen instruction. No record is the state
# of every checkout that never connected, and there the hook's output must be
# today's to the byte; that half is pinned first, against the hook's
# pre-BP-277 output written out literally, not recomputed from the hook.
#
# The fixture owns everything ambient the hook reads: git config (scrubbed),
# the repos above `$TMP` (GIT_CEILING_DIRECTORIES), BLUEPRINT_HOST_URL (unset
# unless a case sets it), and which `blueprint` is on PATH (a stub, or none).

printf '\nthe SessionStart hook, hosted rows (BP-277: a connection record in the git dir)\n'

HOSTED_HOST='https://bp.example.test'
HOSTED_SESSION='ses-feat-1'
HOSTED_BIN="$TMP/hosted-bin"
HOSTED_LOG="$TMP/hosted-probe.log"
mkdir -p "$HOSTED_BIN"
cat >"$HOSTED_BIN/blueprint" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >>"$BLUEPRINT_STUB_LOG"
[ -z "$BLUEPRINT_STUB_SLEEP" ] || sleep "$BLUEPRINT_STUB_SLEEP"
exit "${BLUEPRINT_STUB_RC:-1}"
STUB
chmod +x "$HOSTED_BIN/blueprint"

# CLEAN_PATH without any directory holding a real `blueprint`, so "no CLI" is
# a state this suite makes, not one the machine happens to be in.
NO_CLI_PATH=''
path_rest=$CLEAN_PATH
while [ -n "$path_rest" ]; do
  path_entry=${path_rest%%:*}
  case $path_rest in
    *:*) path_rest=${path_rest#*:} ;;
    *)   path_rest='' ;;
  esac
  [ -x "$path_entry/blueprint" ] && continue
  NO_CLI_PATH=${NO_CLI_PATH:+$NO_CLI_PATH:}$path_entry
done
if ( PATH="$NO_CLI_PATH"; command -v blueprint >/dev/null 2>&1 ); then
  fail 'the no-CLI PATH has no blueprint on it (control)' "found: $( PATH="$NO_CLI_PATH" command -v blueprint )"
elif ! ( PATH="$HOSTED_BIN:$NO_CLI_PATH"; command -v blueprint >/dev/null 2>&1 && command -v git >/dev/null 2>&1 ); then
  fail 'the stub PATH resolves the stub blueprint and git (control)' 'one of them is missing'
else
  pass 'the fixture PATHs: one with no blueprint CLI, one with the stub (controls)'
fi

HOSTED_WORK="$TMP/hosted"
hosted_git(){
  GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_CEILING_DIRECTORIES="$TMP" \
    git -C "$HOSTED_WORK" -c user.name=suite -c user.email=suite@example.test "$@" >/dev/null 2>&1
}
# $1 = 'git' or 'plain', $2 = the branch HEAD names (git only).
hosted_checkout(){
  rm -rf "$HOSTED_WORK"; mkdir -p "$HOSTED_WORK/.blueprint"
  [ "$1" = git ] || return 0
  hosted_git init -q
  hosted_git symbolic-ref HEAD "refs/heads/$2"
}
# The record as blueprint-mcp writes it: `JSON.stringify(record, null, 2)`.
hosted_record(){
  printf '{\n  "host": "%s",\n  "sessionId": "%s",\n  "branchAtConnect": "%s",\n  "connectedAt": "2026-10-17T00:00:00.000Z"\n}\n' \
    "$HOSTED_HOST" "$HOSTED_SESSION" "$1" >"$HOSTED_WORK/.git/blueprint-connection.json"
}
# $1 = the board port, $2 = the PATH, $3 = the stub probe's exit code (default
# 1, no listener), $4 = seconds the stub probe hangs, $5 = a BLUEPRINT_HOST_URL
# to set. Positional, because an assignment prefixed to a function call may
# outlive it in some shells. Run from `/` so only CLAUDE_PROJECT_DIR names the
# checkout.
# $6 = a GIT_DIR to set.
run_hosted_hook(){
  rm -f "$HOSTED_LOG"
  ( cd / && env -u BLUEPRINT_HOST_URL -u GIT_DIR ${5:+BLUEPRINT_HOST_URL="$5"} ${6:+GIT_DIR="$6"} \
      CLAUDE_PROJECT_DIR="$HOSTED_WORK" BLUEPRINT_BOARD_PORT="$1" PATH="$2" \
      GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_CEILING_DIRECTORIES="$TMP" \
      BLUEPRINT_STUB_LOG="$HOSTED_LOG" BLUEPRINT_STUB_RC="${3:-1}" BLUEPRINT_STUB_SLEEP="${4:-}" \
      "$PREFLIGHT_SH" "$SESSION_HOOK" ) >"$TMP/hout" 2>"$TMP/herr" </dev/null
  hosted_status=$?
}
# assert_hook <description> <expected stdout, whole>
assert_hook(){
  hout=$( cat "$TMP/hout" )
  if [ "$hosted_status" -ne 0 ]; then
    fail "$1" "exit status $hosted_status, every path must exit 0" "stderr: $( cat "$TMP/herr" )"
  elif [ -s "$TMP/herr" ]; then
    fail "$1" "wrote to stderr at session start: $( cat "$TMP/herr" )"
  elif [ "$hout" != "$2" ]; then
    fail "$1" 'expected:' "[$2]" 'actual:' "[$hout]"
  else
    pass "$1"
  fi
}

# The hook's output before BP-277, written out: the notice for a board serving
# this checkout with sessions 0, and silence in every other state.
today_notice(){
  printf 'blueprint: the board is serving this repo and NO session is holding the summon channel open, so the "Ask Claude" button cannot reach anyone. Open it now, and let the turn end: Monitor({ ws: { url: "ws://127.0.0.1:%s/api/blueprint/ws" }, persistent: true })' "$1"
}
listen_notice(){
  printf 'blueprint: this checkout is connected to hosted session %s at %s, and no laptop connection of yours holds its summon socket, so your Asks go to the hosted agent instead of here. Start the listener now, and let the turn end: Monitor({ command: "blueprint listen --host %s --session %s", persistent: true }). If it ends NOT_SIGNED_IN or LISTEN_REFUSED, ask the user to run ! blueprint login --host %s; /blueprint status says more.' \
    "$HOSTED_SESSION" "$HOSTED_HOST" "$HOSTED_HOST" "$HOSTED_SESSION" "$HOSTED_HOST"
}
# connection.ts's reminder (blueprint-mcp, BP-277 F2), prefixed as the hook's lines are.
reminder_line(){
  printf "blueprint: This checkout is on %s, but Blueprint is connected to the session for branch %s; your Asks still ring here for %s. Run /blueprint connect to switch to %s." \
    "$1" "$2" "$2" "$3"
}

if [ ! -f "$SESSION_HOOK" ]; then
  fail 'the hosted rows need the SessionStart hook' "no file at $SESSION_HOOK"
elif ! command -v python3 >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1 || ! command -v git >/dev/null 2>&1; then
  fail 'the hosted cases need python3, curl and git' 'one of them is missing on this machine'
else
  # Scenario "No record is byte-identical": three checkouts with no record the
  # hook can use (not a git repo; a git repo with none; a git repo whose record
  # is not one, which blueprint-mcp also ignores) against the three board states.
  for hosted_shape in plain git unparsable; do
    case $hosted_shape in
      plain) hosted_checkout plain ;;
      git)   hosted_checkout git feat ;;
      unparsable) hosted_checkout git feat; printf '{ "host": "%s" }\n' "$HOSTED_HOST" >"$HOSTED_WORK/.git/blueprint-connection.json" ;;
    esac
    hosted_physical=$( CDPATH= cd -- "$HOSTED_WORK" && pwd -P )
    run_hosted_hook 1 "$HOSTED_BIN:$NO_CLI_PATH"
    assert_hook "no record ($hosted_shape), no board: silent, as today" ''
    start_stub_board "$hosted_physical" compact 0
    run_hosted_hook "$BOARD_PORT" "$HOSTED_BIN:$NO_CLI_PATH"
    assert_hook "no record ($hosted_shape), board serving with sessions 0: today's notice, byte for byte" "$( today_notice "$BOARD_PORT" )"
    stop_stub_board
    start_stub_board "$hosted_physical" compact 1
    run_hosted_hook "$BOARD_PORT" "$HOSTED_BIN:$NO_CLI_PATH"
    assert_hook "no record ($hosted_shape), board serving with sessions 1: silent, as today" ''
    stop_stub_board
    if [ -s "$HOSTED_LOG" ]; then
      fail "no record ($hosted_shape): the listener is never probed" "probe ran: $( cat "$HOSTED_LOG" )"
    else
      pass "no record ($hosted_shape): the listener is never probed"
    fi
  done

  # Scenario "Record without listener". A local board serving this checkout
  # with sessions 0 is up on purpose: the connection decides the target
  # (D8), so today's local notice is the negative half and must not print.
  hosted_checkout git feat
  hosted_record feat
  hosted_physical=$( CDPATH= cd -- "$HOSTED_WORK" && pwd -P )
  start_stub_board "$hosted_physical" compact 0
  run_hosted_hook "$BOARD_PORT" "$HOSTED_BIN:$NO_CLI_PATH" 1
  assert_hook 'a record and no listener: it prints the blueprint listen instruction, not the local channel notice' "$( listen_notice )"
  if [ "$( cat "$HOSTED_LOG" 2>/dev/null )" = "listen --probe --host $HOSTED_HOST --session $HOSTED_SESSION" ]; then
    pass 'and it asked the CLI with the record'"'"'s host and session'
  else
    fail 'and it asked the CLI with the record'"'"'s host and session' \
      "expected: [listen --probe --host $HOSTED_HOST --session $HOSTED_SESSION]" "actual: [$( cat "$HOSTED_LOG" 2>/dev/null )]"
  fi

  run_hosted_hook "$BOARD_PORT" "$HOSTED_BIN:$NO_CLI_PATH" 0
  assert_hook 'a record and a listener the host reports: silent (negative control)' ''

  run_hosted_hook "$BOARD_PORT" "$NO_CLI_PATH"
  assert_hook 'a record and no blueprint CLI at all: the listen instruction' "$( listen_notice )"

  run_hosted_hook "$BOARD_PORT" "$HOSTED_BIN:$NO_CLI_PATH" 0 30
  assert_hook 'a probe that hangs is cut short and reads as no listener' "$( listen_notice )"

  run_hosted_hook "$BOARD_PORT" "$HOSTED_BIN:$NO_CLI_PATH" 1 '' "$HOSTED_HOST"
  assert_hook 'BLUEPRINT_HOST_URL set: env vars override the record (D8), so today'"'"'s output' "$( today_notice "$BOARD_PORT" )"
  stop_stub_board

  # F2 = A: a branch switch keeps the connection and says so in one line.
  hosted_git symbolic-ref HEAD refs/heads/exp-1
  run_hosted_hook 1 "$HOSTED_BIN:$NO_CLI_PATH" 0
  assert_hook 'on another branch with a listener: the one-line reminder only' \
    "$( reminder_line 'branch exp-1' feat "exp-1's session" )"
  run_hosted_hook 1 "$HOSTED_BIN:$NO_CLI_PATH" 1
  assert_hook 'on another branch without a listener: the reminder, then the listen instruction' \
    "$( reminder_line 'branch exp-1' feat "exp-1's session" )
$( listen_notice )"
  hosted_git symbolic-ref HEAD refs/heads/feat
  hosted_git commit -q --allow-empty -m fixture
  hosted_git checkout -q --detach
  run_hosted_hook 1 "$HOSTED_BIN:$NO_CLI_PATH" 0
  assert_hook 'on a detached HEAD: the reminder names it and offers another session' \
    "$( reminder_line 'a detached HEAD' feat 'another session' )"

  # A linked worktree (every fleet lane) has no `.blueprint/`, which is
  # gitignored, but a git dir of its own, where `/blueprint connect` puts the
  # record (D7). The gate looks for the record before it gives up on the
  # missing `.blueprint/`; with no record that worktree stays as silent as before.
  hosted_main=$HOSTED_WORK
  hosted_git worktree add -q -b wt "$TMP/hosted-wt"
  HOSTED_WORK="$TMP/hosted-wt"
  hosted_wt_physical=$( CDPATH= cd -- "$HOSTED_WORK" && pwd -P )
  hosted_wt_gitdir=$( cd "$HOSTED_WORK" && GIT_CEILING_DIRECTORIES="$TMP" git rev-parse --absolute-git-dir 2>/dev/null )
  if [ -d "$HOSTED_WORK/.blueprint" ] || [ ! -f "$HOSTED_WORK/.git" ] || [ -z "$hosted_wt_gitdir" ]; then
    fail 'the linked-worktree fixture: a .git file, no .blueprint/' \
      "blueprint: $( ls -a "$HOSTED_WORK" | tr '\n' ' ' ) gitdir: [$hosted_wt_gitdir]"
  else
    pass 'the linked-worktree fixture: a .git file, no .blueprint/'
  fi
  start_stub_board "$hosted_wt_physical" compact 0
  run_hosted_hook "$BOARD_PORT" "$HOSTED_BIN:$NO_CLI_PATH" 1
  assert_hook 'a linked worktree, no .blueprint/, no record, a board serving it with sessions 0: silent, as today' ''
  if [ -f "$HOSTED_LOG" ]; then
    fail 'and the listener is never probed' "probe ran: $( cat "$HOSTED_LOG" )"
  else
    pass 'and the listener is never probed'
  fi
  printf '{ "host": "%s" }\n' "$HOSTED_HOST" >"$hosted_wt_gitdir/blueprint-connection.json"
  run_hosted_hook "$BOARD_PORT" "$HOSTED_BIN:$NO_CLI_PATH" 1
  assert_hook 'a linked worktree, no .blueprint/, an unusable record: silent, the local table needs a .blueprint/' ''
  printf '{\n  "host": "%s",\n  "sessionId": "%s",\n  "branchAtConnect": "wt",\n  "connectedAt": "2026-10-17T00:00:00.000Z"\n}\n' \
    "$HOSTED_HOST" "$HOSTED_SESSION" >"$hosted_wt_gitdir/blueprint-connection.json"
  run_hosted_hook "$BOARD_PORT" "$HOSTED_BIN:$NO_CLI_PATH" 1
  assert_hook 'a linked worktree, no .blueprint/, a record and no listener: the listen instruction' "$( listen_notice )"
  # A relative `gitdir:` line (git worktree --relative-paths) resolves against the checkout.
  printf 'gitdir: ../hosted/.git/worktrees/hosted-wt\n' >"$HOSTED_WORK/.git"
  run_hosted_hook "$BOARD_PORT" "$HOSTED_BIN:$NO_CLI_PATH" 1
  assert_hook 'a linked worktree whose .git names its git dir relatively: the listen instruction' "$( listen_notice )"
  stop_stub_board
  HOSTED_WORK=$hosted_main

  # GIT_DIR names the git dir, as it does for git itself: the record is looked
  # for there, not under the checkout's own `.git`. A checkout with no `.git`
  # and no `.blueprint/` (a plain directory, so only the gate's GIT_DIR read can
  # let the hook past line 9) is connected through it; a relative GIT_DIR
  # resolves against the checkout, as `git -C` resolves it.
  hosted_checkout git feat
  hosted_record feat
  hosted_ext="$TMP/hosted-ext"
  rm -rf "$hosted_ext"; mkdir -p "$hosted_ext"
  hosted_ext_physical=$( CDPATH= cd -- "$hosted_ext" && pwd -P )
  hosted_main=$HOSTED_WORK
  HOSTED_WORK=$hosted_ext
  start_stub_board "$hosted_ext_physical" compact 0
  run_hosted_hook "$BOARD_PORT" "$HOSTED_BIN:$NO_CLI_PATH" 1 '' '' "$hosted_main/.git"
  assert_hook 'GIT_DIR naming a git dir with a record, from a checkout with no .git: the listen instruction' "$( listen_notice )"
  run_hosted_hook "$BOARD_PORT" "$HOSTED_BIN:$NO_CLI_PATH" 1 '' '' "../hosted/.git"
  assert_hook 'a relative GIT_DIR resolves against the checkout: the listen instruction' "$( listen_notice )"
  mkdir -p "$hosted_ext/.blueprint"
  run_hosted_hook "$BOARD_PORT" "$HOSTED_BIN:$NO_CLI_PATH" 1
  assert_hook 'the same checkout without GIT_DIR has no record: today'"'"'s notice (control)' "$( today_notice "$BOARD_PORT" )"
  rm -f "$hosted_main/.git/blueprint-connection.json"
  run_hosted_hook "$BOARD_PORT" "$HOSTED_BIN:$NO_CLI_PATH" 1 '' '' "$hosted_main/.git"
  assert_hook 'GIT_DIR naming a git dir with no record: today'"'"'s notice' "$( today_notice "$BOARD_PORT" )"
  stop_stub_board
  HOSTED_WORK=$hosted_main
fi

# The preflight's hosted row: one `connection: hosted` verdict, printed only
# when the record exists, so every report above (none of them a git repo with
# a record) is unchanged.
printf '\nthe preflight, hosted row (BP-277)\n'

hosted_checkout git feat
cp -R "$FIXTURES/board-ready/." "$HOSTED_WORK/"
hosted_preflight(){
  ( cd "$HOSTED_WORK" && env -u BLUEPRINT_HOST_URL PATH="$CLEAN_PATH" BLUEPRINT_BOARD_PORT=1 \
      GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_CEILING_DIRECTORIES="$TMP" \
      "$PREFLIGHT_SH" "$PREFLIGHT" ) >"$TMP/hout" 2>"$TMP/herr" </dev/null
  hosted_status=$?
}
hosted_preflight
assert_hook 'a git checkout with no record: the report is unchanged' 'plugin: unknown
blueprint_dir: present
graph: present
design: absent
ops: absent
mcp: registered
board_script: present
  launch: yarn run blueprint:board
board: off'
hosted_record feat
hosted_preflight
assert_hook 'a connection record: `connection: hosted` with its host, session and branch' "plugin: unknown
blueprint_dir: present
graph: present
design: absent
ops: absent
mcp: registered
board_script: present
  launch: yarn run blueprint:board
board: off
connection: hosted
  host: $HOSTED_HOST
  session: $HOSTED_SESSION
  branch: feat"

# The command and the prose rows. Presence only: what they promise is a review.
printf '\ncommands/blueprint.md and the hosted prose rows (BP-277)\n'

BLUEPRINT_CMD_MD="$BP_PLUGIN/commands/blueprint.md"
ADR_018_MD="$ROOT/docs/adr/ADR-018-the-plugin-speaks-to-a-hosted-server-through-a-local-listener.md"

assert_md "$BLUEPRINT_CMD_MD" 'the command takes connect, disconnect and status' '| `connect '
assert_md "$BLUEPRINT_CMD_MD" 'and disconnect' '| `disconnect`'
assert_md "$BLUEPRINT_CMD_MD" 'and status' '| `status`'
assert_md "$BLUEPRINT_CMD_MD" 'sign-in is the user typing the CLI at the prompt' '! blueprint login'
refute_md "$BLUEPRINT_CMD_MD" 'and never a yarn script, which exists only inside the blueprint repo' 'yarn blueprint'
assert_md "$BLUEPRINT_CMD_MD" 'connect goes through the MCP tool' 'mcp__blueprint__connect'
assert_md "$BLUEPRINT_CMD_MD" 'disconnect goes through the MCP tool' 'mcp__blueprint__disconnect'
assert_md "$BLUEPRINT_CMD_MD" 'it arms Monitor in its command form on blueprint listen (D16)' 'Monitor({ command: "blueprint listen --host <h> --session <id>", persistent: true })'
assert_md "$BLUEPRINT_CMD_MD" 'it re-arms on a timeout_ms expiry' 'timeout_ms'
assert_md "$BLUEPRINT_CMD_MD" 'it decides on 2>&1 (D16)' 'No `2>&1`'
assert_md "$BLUEPRINT_CMD_MD" 'it reads the listener'"'"'s end reasons' 'LISTEN_CLOSED'
assert_md "$BLUEPRINT_CMD_MD" 'disconnect stops the running listener (D12, D21)' 'TaskStop'
assert_md "$BLUEPRINT_CMD_MD" 'it names the branch-switch reminder (F2)' 'Run /blueprint connect to switch'
refute_md "$BLUEPRINT_CMD_MD" 'it never dials a Monitor ws URL at the host (ADR-018)' 'ws: { url: "wss://'
assert_md "$SESSION_HOOK" 'the hook reads the record from the git dir' 'blueprint-connection.json'
assert_md "$SKILL_MD" 'the skill names the hosted wake' 'blueprint listen'
assert_md "$BOARD_MD" 'board setup routes a connected checkout to the command' '/blueprint connect'
assert_md "$PREFLIGHT_MD" 'the preflight table has the hosted row' '`connection: hosted`'
if [ -f "$ADR_018_MD" ] && head -n 1 "$ADR_018_MD" | grep -qF 'never a token-bearing Monitor URL'; then
  pass 'plugin ADR-018 records the local-listener rule under its reserved name'
else
  fail 'plugin ADR-018 records the local-listener rule under its reserved name' "no such title line in ${ADR_018_MD#"$ROOT"/}"
fi
assert_md "$ADR_018_MD" 'and it ends on a Status section' '## Status'

# ── design-lane — the map-posting tools are forbidden, not merely unmentioned ──
#
# The lane is unattended (D5): nothing reads its output before it lands, so a
# lane that could render or post a map would do so with no human watching.
# S1's map gate already keeps a lane silent at the gate; this pins the second
# half — the lane agent's own forbidden list names the tools that would let it
# act as if the gate had said yes anyway.

printf '\nagents/design-lane.md — the map-posting tools are forbidden\n'

assert_md "$LANE_MD" 'the forbidden list names the map_* tool family (get_map excepted)' \
  'map_*'
assert_md "$LANE_MD" 'and start_map_session by name' \
  'start_map_session'

printf '\n'
if [ "$failed" -gt 0 ]; then
  printf '\033[31m✗ %d failed\033[0m, %d passed\n\n' "$failed" "$passed"
  exit 1
fi
printf '\033[32m✓ %d passed\033[0m\n\n' "$passed"
