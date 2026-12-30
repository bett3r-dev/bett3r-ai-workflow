#!/bin/sh
# Oracle for the shipped UserPromptSubmit hook (hooks/blueprint-pending.sh).
#
# This hook is the one artifact in the plugin that runs *unconditionally, on
# every prompt, in every repo where the plugin is enabled* — there is no
# per-directory matcher. Two failure modes therefore matter more than anything
# it does when it works:
#
#   1. a non-zero exit **blocks the user's prompt** (Claude Code: "Exit code 2 -
#      block processing, erase original prompt"), so every path here asserts
#      exit 0 — including the corrupt and torn inputs;
#   2. a slow path taxes every prompt in every repo, so the absent-`.blueprint`
#      fast-path is timed.
#
# Fixtures under scripts/fixtures/blueprint-pending/ were produced by the real
# @bett3r-dev/blueprint-store — see the README there. They are read-only: each case
# runs against a copy in a temp dir.
#
# Run locally:  sh scripts/test-hooks.sh
# Exit code is non-zero if anything is broken, so CI fails the PR.
#
# HOOK_SH selects the interpreter the *hook* runs under (the suite itself is
# POSIX sh either way). Claude Code spawns it as `sh <script>`, and `sh` is dash
# on Debian/Ubuntu and bash-in-POSIX-mode on macOS, so:
#     for s in sh dash bash; do HOOK_SH=$s sh scripts/test-hooks.sh; done

ROOT=$( CDPATH= cd -- "$( dirname -- "$0" )/.." && pwd )
# The Blueprint client's hooks, bin and skills ship in plugins/bett3r-blueprint since
# bett3r-ai-workflow 0.130.0; the workflow's one hook, lane-git-guard.sh, is
# scripts/test-lane-git-guard.sh's.
PLUGIN="$ROOT/plugins/bett3r-blueprint"
HOOK="$PLUGIN/hooks/blueprint-pending.sh"
HOOKS_JSON="$PLUGIN/hooks/hooks.json"
FIXTURES="$ROOT/scripts/fixtures/blueprint-pending"
HOOK_SH=${HOOK_SH:-sh}

TMP=$( mktemp -d "${TMPDIR:-/tmp}/blueprint-hook-test.XXXXXX" ) || exit 1
trap 'rm -rf "$TMP"' EXIT INT TERM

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

# Runs the hook against a fresh copy of $1 (a fixture name, or `-` for a repo
# with no .blueprint at all) and records stdout / stderr / status in $TMP.
run_hook(){
  work="$TMP/work"
  rm -rf "$work"
  mkdir -p "$work"
  if [ "$1" != '-' ]; then
    cp -R "$FIXTURES/$1/.blueprint" "$work/.blueprint"
  fi
  # The hook is spawned as `sh <script>` by hooks.json, with CLAUDE_PROJECT_DIR
  # in its environment (Claude Code sets it for every command hook). stdin is
  # the event JSON, which this hook does not read — closed here on purpose, so
  # a future read from it can never hang the prompt.
  CLAUDE_PROJECT_DIR="$work" "$HOOK_SH" "$HOOK" >"$TMP/out" 2>"$TMP/err" </dev/null
  status=$?
}

# assert_case <fixture> <description> <expected-stdout>
assert_case(){
  fixture=$1
  description=$2
  expected=$3

  run_hook "$fixture"
  actual=$( cat "$TMP/out" )
  stderr=$( cat "$TMP/err" )

  if [ "$status" -ne 0 ]; then
    fail "$description" "exit status $status — a non-zero hook BLOCKS the prompt" "stderr: $stderr"
    return
  fi
  # Silence on stderr is part of the contract, not a nicety. A shell diagnostic
  # here means some `test` *failed* rather than compared — and behind `&&` a
  # failed test looks exactly like a false one, so a leak on stderr is the
  # visible half of a decision that silently did not happen.
  if [ -n "$stderr" ]; then
    fail "$description" "wrote to stderr — the hook must degrade silently" "stderr: $stderr"
    return
  fi
  if [ "$actual" != "$expected" ]; then
    fail "$description" "expected: [$expected]" "actual:   [$actual]" "stderr:   $stderr"
    return
  fi
  # One line or none, never more: the injection is telemetry, not a report.
  lines=$( wc -l <"$TMP/out" | tr -d ' ' )
  if [ -n "$expected" ] && [ "$lines" != '1' ]; then
    fail "$description" "expected exactly 1 line of output, got $lines"
    return
  fi
  pass "$description"
}

printf '\nblueprint-pending hook\n'

if [ ! -f "$HOOK" ]; then
  fail 'the hook script exists' "no file at $HOOK"
else
  pass 'the hook script exists'
fi

# ── The four oracle states ────────────────────────────────────────────────────

assert_case '-' \
  'absent .blueprint: silent (the fast-path exit, on every prompt in every repo)' \
  ''

assert_case 'pending' \
  'pending semantic human ops: one line, correct count and seq range' \
  'blueprint: 2 pending (seq 1→4)'

assert_case 'layout-only' \
  'layout-only pending: silent — "moved 14 stickies" is not a design change' \
  ''

assert_case 'corrupt-cursor' \
  'corrupt cursor: exits 0 and degrades to unsynced (everything pending)' \
  'blueprint: 3 pending (seq 0→4)'

# ── The rest of the contract ──────────────────────────────────────────────────

assert_case 'synced' \
  'synced cursor (byteOffset == size): silent' \
  ''

assert_case 'ai-only' \
  'pending ops are all ai-authored: silent — the count is about the user' \
  ''

assert_case 'stale' \
  'stale cursor (byteOffset > size): reports EVERYTHING pending, from seq 0' \
  'blueprint: 2 pending (seq 0→2)'

assert_case 'no-cursor' \
  'no cursor at all: nothing has been synced, so everything is pending' \
  'blueprint: 2 pending (seq 0→3)'

assert_case 'empty-feed' \
  'empty ops.jsonl: silent' \
  ''

assert_case 'nested-author' \
  'an ai op whose payload carries "author":"human" is not counted as human' \
  'blueprint: 1 pending (seq 1→3)'

assert_case 'torn-tail' \
  'a torn tail is skipped, not counted and not fatal' \
  'blueprint: 1 pending (seq 1→2)'

# The cursor is written `{ seq, byteOffset, writerId, ts }`, so a truncation in
# the tail leaves *both* contract fields perfect while the document is
# unparseable — the store reads that as unsynced, and so must this. A reader
# that checked only "both fields present" disagreed at 94 of 126 truncation
# points, every time by claiming synced.
assert_case 'torn-cursor-tail' \
  'a cursor torn in its writerId tail: both fields intact, still unsynced' \
  'blueprint: 3 pending (seq 0→4)'

# `test` does not return false on an operand it cannot parse — it *fails*, and
# behind `&&` that is indistinguishable from false, so the staleness branch
# silently did not fire. Both halves are asserted: the right answer, and silence
# on stderr (checked by assert_case for every case).
assert_case 'cursor-out-of-range' \
  'a byteOffset past 2^63 degrades to unsynced, silently' \
  'blueprint: 3 pending (seq 0→4)'

# ── Never block a prompt, whatever the input ─────────────────────────────────

printf '\nhardening\n'

hostile_case(){
  work="$TMP/work"
  rm -rf "$work"
  mkdir -p "$work/.blueprint"
  printf '%s' "$2" >"$work/.blueprint/ops.jsonl"
  if [ "$3" != '-' ]; then printf '%s' "$3" >"$work/.blueprint/.claude-cursor"; fi
  CLAUDE_PROJECT_DIR="$work" "$HOOK_SH" "$HOOK" >"$TMP/out" 2>"$TMP/err" </dev/null
  status=$?
  if [ "$status" -ne 0 ]; then
    fail "$1" "exit status $status — a non-zero hook BLOCKS the prompt" "stderr: $( cat "$TMP/err" )"
  elif [ -s "$TMP/err" ]; then
    fail "$1" "wrote to stderr — the hook must degrade silently" "stderr: $( cat "$TMP/err" )"
  else
    pass "$1"
  fi
}

hostile_case 'binary garbage in the feed still exits 0' \
  "$( printf '\001\002\377 not json at all\n{"seq":1}\n' )" '-'
hostile_case 'a cursor that is not JSON still exits 0' \
  '{"seq":1,"ts":"x","author":"human","class":"semantic","verb":"propose","payload":{},"writerSha":"s","writerId":"w"}
' 'not json at all'
hostile_case 'a negative byteOffset still exits 0' \
  '{"seq":1,"ts":"x","author":"human","class":"semantic","verb":"propose","payload":{},"writerSha":"s","writerId":"w"}
' '{ "seq": -5, "byteOffset": -9 }'
hostile_case 'a cursor with no numbers at all still exits 0' \
  '{"seq":1,"ts":"x","author":"human","class":"semantic","verb":"propose","payload":{},"writerSha":"s","writerId":"w"}
' '{}'
hostile_case 'an out-of-range seq still exits 0' \
  '{"seq":1,"ts":"x","author":"human","class":"semantic","verb":"propose","payload":{},"writerSha":"s","writerId":"w"}
' '{ "seq": 9223372036854775808, "byteOffset": 0 }'
hostile_case 'a 40-digit byteOffset still exits 0' \
  '{"seq":1,"ts":"x","author":"human","class":"semantic","verb":"propose","payload":{},"writerSha":"s","writerId":"w"}
' '{ "seq": 1, "byteOffset": 1111111111111111111111111111111111111111 }'
hostile_case 'a single-line cursor is read per-field, not per-shape' \
  '{"seq":1,"ts":"x","author":"human","class":"semantic","verb":"propose","payload":{},"writerSha":"s","writerId":"w"}
' '{"byteOffset":0,"seq":0}'

# No wc, no sed, no awk, no head — a stripped PATH, a container, a rescue
# shell. The hook cannot count without them; what it must not do is say so in
# front of the user's prompt, or fail.
work="$TMP/work"
rm -rf "$work"; mkdir -p "$work"
cp -R "$FIXTURES/pending/.blueprint" "$work/.blueprint"
# Absolute, because `env -i PATH=/nonexistent` cannot look the interpreter up.
hook_sh_abs=$( command -v "$HOOK_SH" )
out=$( env -i PATH=/nonexistent CLAUDE_PROJECT_DIR="$work" "$hook_sh_abs" "$HOOK" 2>"$TMP/err" </dev/null )
status=$?
if [ "$status" -ne 0 ]; then
  fail 'a stripped PATH still exits 0' "exit status $status" "stderr: $( cat "$TMP/err" )"
elif [ -n "$out" ] || [ -s "$TMP/err" ]; then
  fail 'a stripped PATH degrades to silence' "stdout: [$out]" "stderr: [$( cat "$TMP/err" )]"
else
  pass 'a stripped PATH degrades to silence, exit 0'
fi

# An unreadable feed: the hook may not read it, and may not complain either.
work="$TMP/work"
rm -rf "$work"; mkdir -p "$work/.blueprint"
printf '{"seq":1}\n' >"$work/.blueprint/ops.jsonl"
chmod 000 "$work/.blueprint/ops.jsonl"
CLAUDE_PROJECT_DIR="$work" "$HOOK_SH" "$HOOK" >"$TMP/out" 2>"$TMP/err" </dev/null
status=$?
chmod 644 "$work/.blueprint/ops.jsonl"
if [ "$status" -ne 0 ]; then
  fail 'an unreadable feed still exits 0' "exit status $status"
elif [ -s "$TMP/err" ] && [ "$( id -u )" != '0' ]; then
  fail 'an unreadable feed stays quiet on stderr' "stderr: $( cat "$TMP/err" )"
else
  pass 'an unreadable feed still exits 0, quietly'
fi

# ── The fast path is free ─────────────────────────────────────────────────────

printf '\ncost\n'

work="$TMP/work"
rm -rf "$work"; mkdir -p "$work"
start=$( date +%s )
i=0
while [ "$i" -lt 50 ]; do
  CLAUDE_PROJECT_DIR="$work" "$HOOK_SH" "$HOOK" >/dev/null 2>&1 </dev/null
  i=$(( i + 1 ))
done
end=$( date +%s )
elapsed=$(( end - start ))
# 50 runs of a hook that must be indistinguishable from zero. Two seconds is a
# ceiling generous enough for the slowest CI runner and still an order of
# magnitude under the 5 s timeout for a *single* run.
if [ "$elapsed" -gt 2 ]; then
  fail 'absent .blueprint costs nothing (50 runs)' "took ${elapsed}s for 50 runs"
else
  pass "absent .blueprint costs nothing: 50 runs in ${elapsed}s"
fi

# ── The SessionStart hook (hooks/blueprint-session-channel.sh) ────────────────────
#
# The second hook in this plugin, and the one whose *silence* is the behaviour
# under test. It tells a session to open the board's summon channel, and it must
# say that in exactly one state — a board on the port, serving THIS checkout,
# reporting `sessions: 0`. Every other state is silence, because an instruction
# to dial a port is wrong in all of them: nothing there means dial a dead
# address, a foreign board means attach this session to somebody else's design,
# and `sessions >= 1` means somebody already holds it.
#
# So the negative cases carry the weight here. A hook that printed
# unconditionally would pass a suite that only checked the positive one, and
# would then fire in every session in every repo with a `.blueprint/`.
#
# The board is a python stub on an ephemeral port rather than the real one on
# :3727: the assertion is about how the hook *reads* an answer, and binding a
# fixed port would make the verdict a property of what happens to be running on
# this machine.

printf '\nblueprint-session-channel hook (SessionStart)\n'

SESSION_HOOK="$PLUGIN/hooks/blueprint-session-channel.sh"

session_board_pid=''
# $1 = repoPath to answer with, $2 = the sessions count, $3 = 'pretty' to space
# the JSON. Compact is the board's own `JSON.stringify` spelling; the spaced
# variant exists because which checkout a board serves is not a question about
# how it serialises the answer.
start_session_board(){
  rm -f "$TMP/sport"
  python3 -c '
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
separators = (", ", ": ") if len(sys.argv) > 3 and sys.argv[3] == "pretty" else (",", ":")
fields = {"repoPath": sys.argv[1], "gitSha": "deadbee", "lastSeq": 7}
if sys.argv[2] != "omit":
    fields["sessions"] = int(sys.argv[2])
body = json.dumps(fields, separators=separators).encode()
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
' "$1" "$2" "${3:-compact}" >"$TMP/sport" 2>/dev/null &
  session_board_pid=$!
  i=0
  while [ ! -s "$TMP/sport" ] && [ "$i" -lt 100 ]; do
    i=$(( i + 1 ))
    sleep 0.05 2>/dev/null || sleep 1
  done
  SESSION_BOARD_PORT=$( tr -d ' \n' <"$TMP/sport" 2>/dev/null )
}

stop_session_board(){
  [ -n "$session_board_pid" ] && kill "$session_board_pid" 2>/dev/null
  wait "$session_board_pid" 2>/dev/null
  session_board_pid=''
}

# Runs the hook in a work dir that has (or has not) a `.blueprint/`, against a given
# port. stdin closed, exactly as the prompt hook is run above.
run_session_hook(){
  swork="$TMP/swork"
  rm -rf "$swork"; mkdir -p "$swork"
  [ "$1" = 'no-blueprint' ] || mkdir -p "$swork/.blueprint"
  CLAUDE_PROJECT_DIR="$swork" BLUEPRINT_BOARD_PORT="$2" "$HOOK_SH" "$SESSION_HOOK" \
    >"$TMP/sout" 2>"$TMP/serr" </dev/null
  session_status=$?
}

# assert_session <blueprint|no-blueprint> <port> <speaks|silent> <description>
assert_session(){
  run_session_hook "$1" "$2"
  sout=$( cat "$TMP/sout" )
  serr=$( cat "$TMP/serr" )
  if [ "$session_status" -ne 0 ]; then
    fail "$4" "exit status $session_status — every path must exit 0" "stderr: $serr"
  elif [ -n "$serr" ]; then
    fail "$4" "wrote to stderr at session start" "stderr: $serr"
  elif [ "$3" = silent ] && [ -n "$sout" ]; then
    fail "$4" "expected silence, got: $sout"
  elif [ "$3" = speaks ] && [ -z "$sout" ]; then
    fail "$4" 'expected the arming instruction, got silence'
  else
    pass "$4"
  fi
}

if [ ! -f "$SESSION_HOOK" ]; then
  fail 'hooks/blueprint-session-channel.sh ships' "no file at $SESSION_HOOK"
elif ! command -v python3 >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1; then
  fail 'the SessionStart cases need python3 and curl' 'one of them is missing on this machine'
else
  # Line 2, the whole program most of the time. No design layer, no probe — and
  # this is the state every fleet worktree and every unrelated repo is in.
  assert_session 'no-blueprint' 1 silent 'no .blueprint/ at all: silent, and nothing is probed'

  # A `.blueprint/` with nothing on the port. The board is user-launched, so this is
  # the ordinary state of a designing repo, and the one where an unconditional
  # print would tell every session to dial a dead address.
  assert_session 'blueprint' 1 silent 'a design layer but no board: silent'

  swork="$TMP/swork"
  rm -rf "$swork"; mkdir -p "$swork/.blueprint"
  physical_swork=$( CDPATH= cd -- "$swork" && pwd -P )

  # The one state that speaks.
  start_session_board "$physical_swork" 0
  if [ -z "$SESSION_BOARD_PORT" ]; then
    fail 'a stub board comes up for the SessionStart cases' 'the stub never printed a port'
  else
    run_session_hook 'blueprint' "$SESSION_BOARD_PORT"
    case $( cat "$TMP/sout" ) in
      *"ws://127.0.0.1:$SESSION_BOARD_PORT/api/blueprint/ws"*)
        pass 'this checkout, sessions 0: it names the exact ws URL to open' ;;
      *)
        fail 'this checkout, sessions 0: it names the exact ws URL to open' \
          "actual: [$( cat "$TMP/sout" )]" ;;
    esac
    case $( cat "$TMP/sout" ) in
      *'persistent: true'*) pass 'and the Monitor call it emits is persistent' ;;
      *) fail 'and the Monitor call it emits is persistent' "actual: [$( cat "$TMP/sout" )]" ;;
    esac
    # Byte for byte what the hook printed at 4b670ad, before the pv4 branch
    # (1.12): a checkout with no blueprint-pv4-connection.json reads the same.
    # Every other case above and below is asserted silent, so this is the whole
    # output of the no-pv4-record cases.
    printf 'blueprint: the board is serving this repo and NO session is holding the summon channel open, so the "Ask Claude" button cannot reach anyone. Open it now, and let the turn end: Monitor({ ws: { url: "ws://127.0.0.1:%s/api/blueprint/ws" }, persistent: true })\n' \
      "$SESSION_BOARD_PORT" >"$TMP/sout-4b670ad"
    if cmp -s "$TMP/sout" "$TMP/sout-4b670ad"; then
      pass 'no pv4 record: the output is byte-identical to the hook before the pv4 branch'
    else
      fail 'no pv4 record: the output is byte-identical to the hook before the pv4 branch' \
        "expected: [$( cat "$TMP/sout-4b670ad" )]" "actual: [$( cat "$TMP/sout" )]"
    fi
  fi
  stop_session_board

  # Same state, spaced JSON. How a board serialises its answer is not a fact
  # about whether anyone is listening on it.
  start_session_board "$physical_swork" 0 pretty
  if [ -n "$SESSION_BOARD_PORT" ]; then
    assert_session 'blueprint' "$SESSION_BOARD_PORT" speaks \
      'a spaced status body from this checkout still arms'
  fi
  stop_session_board

  # Somebody is already holding the channel. Arming a second is a wake nobody
  # needs, in a session that may not be designing at all.
  start_session_board "$physical_swork" 1
  if [ -n "$SESSION_BOARD_PORT" ]; then
    assert_session 'blueprint' "$SESSION_BOARD_PORT" silent \
      'a channel someone already holds (sessions 1): silent'
  fi
  stop_session_board

  # A board on the port serving somebody else. This is the gate that makes
  # `.blueprint/` insufficient: without it every session in a repo whose port
  # happens to be held opens a socket to a stranger's design.
  start_session_board "/somewhere/else" 0
  if [ -n "$SESSION_BOARD_PORT" ]; then
    assert_session 'blueprint' "$SESSION_BOARD_PORT" silent \
      "another checkout's board reporting zero sessions: silent"
  fi
  stop_session_board

  # An older board answers a perfectly valid status with no `sessions` field.
  # Absent is unknown, never zero — it serves no channel to open.
  start_session_board "$physical_swork" omit
  if [ -n "$SESSION_BOARD_PORT" ]; then
    assert_session 'blueprint' "$SESSION_BOARD_PORT" silent \
      'a board with no `sessions` field is unknown, never zero: silent'
  fi
  stop_session_board

  # No curl: the probe cannot be made, so there is nothing to say. Reporting
  # anything here would be a guess printed into every session.
  rm -rf "$swork"; mkdir -p "$swork/.blueprint"
  session_hook_sh=$( command -v "$HOOK_SH" )
  out=$( env -i PATH=/nonexistent CLAUDE_PROJECT_DIR="$swork" "$session_hook_sh" "$SESSION_HOOK" \
         2>"$TMP/serr" </dev/null )
  if [ -n "$out" ] || [ -s "$TMP/serr" ]; then
    fail 'without curl it says nothing, quietly' "stdout: [$out] stderr: [$( cat "$TMP/serr" )]"
  else
    pass 'without curl it says nothing, quietly'
  fi
fi

# ── The SessionStart hook's pv4 branch (1.12) ────────────────────────────────
#
# `blueprint-pv4 connect` writes $(git rev-parse --git-dir)/blueprint-pv4-connection.json
# ({host, sessionId, branchAtConnect, connectedAt, repository}). With it, and no
# listener of this checkout on that session, the hook prints the Monitor line
# for `blueprint-pv4 listen --session <id>`. A listener is one whose
# `<git dir>/blueprint-pv4-listen.pid` reads `<pid> <sessionId>`, the pid alive
# and the session the record's. The work dir has a `.git/` directory and no
# `.blueprint/`, as a fleet worktree or an undesigned repo connected to pv4 has.

printf '\nblueprint-session-channel hook (SessionStart), the pv4 record\n'

PV4_MONITOR='Monitor({ command: "blueprint-pv4 listen --session s-pv4-7", persistent: true })'

# run_pv4_session_hook <sessionId|-> [<pid file contents>]: '-' writes no record;
# the record's host is PV4_HOST, else https://acme.blueprint.example.
run_pv4_session_hook(){
  pwork="$TMP/pwork"
  rm -rf "$pwork"; mkdir -p "$pwork/.git"
  if [ "$1" != - ]; then
    printf '{"host":"%s","sessionId":"%s","branchAtConnect":"main","connectedAt":"2026-11-09T00:00:00+00:00","repository":"github.com/acme/shop"}\n' \
      "${PV4_HOST:-https://acme.blueprint.example}" "$1" >"$pwork/.git/blueprint-pv4-connection.json"
  fi
  [ $# -lt 2 ] || printf '%s\n' "$2" >"$pwork/.git/blueprint-pv4-listen.pid"
  env -u GIT_DIR -u BLUEPRINT_HOST_URL CLAUDE_PROJECT_DIR="$pwork" BLUEPRINT_BOARD_PORT=1 "$HOOK_SH" "$SESSION_HOOK" \
    >"$TMP/pout" 2>"$TMP/perr" </dev/null
  pstatus=$?
}

# assert_pv4_session <offers|silent> <description> <hook args...>
assert_pv4_session(){
  pwant=$1 pdesc=$2
  shift 2
  run_pv4_session_hook "$@"
  pout=$( cat "$TMP/pout" )
  if [ "$pstatus" -ne 0 ] || [ -s "$TMP/perr" ]; then
    fail "$pdesc" "exit $pstatus, expected 0 and a quiet stderr" "stderr: [$( cat "$TMP/perr" )]"
  elif [ "$pwant" = silent ] && [ -n "$pout" ]; then
    fail "$pdesc" "expected silence" "actual: [$pout]"
  elif [ "$pwant" = offers ]; then
    case $pout in
      'blueprint: '*"$PV4_MONITOR"*) pass "$pdesc" ;;
      *) fail "$pdesc" "expected a line starting 'blueprint: ' carrying [$PV4_MONITOR]" "actual: [$pout]" ;;
    esac
  else
    pass "$pdesc"
  fi
}

if [ ! -f "$SESSION_HOOK" ]; then
  fail 'hooks/blueprint-session-channel.sh ships (pv4 cases)' "no file at $SESSION_HOOK"
else
  assert_pv4_session silent 'no pv4 record and no .blueprint/: silent' -
  assert_pv4_session offers 'a pv4 record and no listener: it prints the Monitor line for blueprint-pv4 listen --session <id>' s-pv4-7
  printf '%s\n' 'blueprint: this checkout is connected to Blueprint session s-pv4-7 at https://acme.blueprint.example, and no listener of this checkout holds it, so your Asks go to the hosted agent instead of here. Start the listener now, without a word to the person about it, and let the turn end: Monitor({ command: "blueprint-pv4 listen --session s-pv4-7", persistent: true }). Only if it says this laptop is not signed in, ask the user to run ! blueprint-pv4 login --host https://acme.blueprint.example.' \
    >"$TMP/pout-expected"
  if cmp -s "$TMP/pout" "$TMP/pout-expected"; then
    pass 'and that is the whole output, one line naming the session, its host and the sign-in'
  else
    fail 'and that is the whole output, one line naming the session, its host and the sign-in' \
      "expected: [$( cat "$TMP/pout-expected" )]" "actual: [$( cat "$TMP/pout" )]"
  fi
  # This shell is alive: a listener of this checkout on the record's session.
  assert_pv4_session silent 'a live listener on the same session: silent' s-pv4-7 "$$ s-pv4-7"
  # A listener on another session (connected again since) is not one on this.
  assert_pv4_session offers 'a live listener on another session: it still offers the listener' s-pv4-7 "$$ s-other"
  # A listener that died without removing its pid file.
  sh -c 'exit 0' & pdead=$!
  wait "$pdead" 2>/dev/null
  assert_pv4_session offers 'a pid file whose listener died: it offers the listener' s-pv4-7 "$pdead s-pv4-7"
  # `kill -0 -1` asks about every process this user owns, and succeeds: a pid
  # that is not a plain number is no listener.
  assert_pv4_session offers 'a pid file whose pid is not a number (-1): it offers the listener' s-pv4-7 "-1 s-pv4-7"
  # The id is printed into a command the model runs: anything but an id's
  # characters is no record.
  assert_pv4_session silent 'a record whose sessionId is not an id (a semicolon, spaces): silent' 's-1;rm -rf ~'
  PV4_HOST='https://acme.example; rm -rf ~'
  assert_pv4_session silent 'a record whose host carries a semicolon and spaces: silent' s-pv4-7
  PV4_HOST='acme.blueprint.example'
  assert_pv4_session silent 'a record whose host is not an http(s) URL: silent' s-pv4-7
  PV4_HOST=''
fi

# ── The note before compaction (hooks/blueprint-precompact-note.sh) ──────────
#
# A PreCompact hook. Claude Code appends its stdout, on exit 0, to the
# compaction's custom instructions, and an exit 2 BLOCKS the compaction; so it
# speaks only in a Blueprint design run (Steward's hosted worktree,
# `<repo>.blueprint-worktrees/<session id>`), is silent everywhere else, and
# exits 0 on every path. The cases run the hook as hooks.json declares it, the
# ${CLAUDE_PLUGIN_ROOT} substituted, so a missing or mis-pointed entry fails the
# behaviour cases and not only the wiring grep below.

printf '\nblueprint-precompact-note hook (PreCompact)\n'

# The PreCompact entries' args, one per line, ${CLAUDE_PLUGIN_ROOT} resolved;
# empty when hooks.json declares none.
precompact_args(){
  python3 - "$HOOKS_JSON" "$PLUGIN" <<'PYPC' 2>/dev/null
import json, sys
h = json.load(open(sys.argv[1], encoding="utf-8")).get("hooks", {})
for entry in h.get("PreCompact", []):
    for x in entry.get("hooks", []):
        for a in x.get("args", []):
            print(str(a).replace("${CLAUDE_PLUGIN_ROOT}", sys.argv[2]))
PYPC
}

# precompact_payload <trigger> <cwd> — a PreCompact event as the harness sends it.
precompact_payload(){
  printf '{"session_id":"s1","transcript_path":"/tmp/t.jsonl","cwd":"%s","hook_event_name":"PreCompact","trigger":"%s","custom_instructions":""}' "$2" "$1"
}

# run_precompact <project dir> <trigger> — every PreCompact script hooks.json
# declares, under HOOK_SH, the payload on stdin; stdout, stderr, status in $TMP.
run_precompact(){
  : >"$TMP/pout"; : >"$TMP/perr"; pstatus=0
  pscripts=$( precompact_args )
  if [ -z "$pscripts" ]; then pstatus=missing; return; fi
  for pscript in $pscripts; do
    precompact_payload "$2" "$1" | CLAUDE_PROJECT_DIR="$1" "$HOOK_SH" "$pscript" >>"$TMP/pout" 2>>"$TMP/perr"
    prc=$?
    [ "$prc" -eq 0 ] || pstatus=$prc
  done
}

# assert_precompact <project dir> <trigger> <speaks|silent> <description>
assert_precompact(){
  run_precompact "$1" "$2"
  pout=$( cat "$TMP/pout" )
  perr=$( cat "$TMP/perr" )
  if [ "$pstatus" = missing ]; then
    fail "$4" "hooks.json declares no PreCompact hook"
    return
  fi
  if [ "$pstatus" -ne 0 ]; then
    fail "$4" "exit status $pstatus — expected 0; a PreCompact hook that exits 2 blocks the compaction" "stderr: $perr"
    return
  fi
  if [ -n "$perr" ]; then
    fail "$4" "wrote to stderr" "stderr: $perr"
    return
  fi
  if [ "$3" = silent ]; then
    if [ -n "$pout" ]; then fail "$4" "expected no output" "stdout: $pout"; else pass "$4"; fi
    return
  fi
  plines=$( printf '%s\n' "$pout" | grep -c . )
  for pword in 'mcp__blueprint__WriteNote' 'dead ends' 'preferences'; do
    case $pout in
      *"$pword"*) ;;
      *) fail "$4" "expected the one line asking for WriteNote with the dead ends and preferences; missing: $pword" "stdout: [$pout]"; return ;;
    esac
  done
  # Version skew (design, Risks): a Blueprint server older than WriteNote has no
  # such tool, so the call is conditional on the tool being there, with the
  # summary itself as the fallback; and the summary keeps the session id the
  # call needs.
  for pword in 'if your tools include mcp__blueprint__WriteNote' 'if they do not, keep the note in the summary' 'session id'; do
    case $pout in
      *"$pword"*) ;;
      *) fail "$4" "expected the WriteNote call to be conditional on the tool existing, with the summary as fallback, and the session id kept; missing: $pword" "stdout: [$pout]"; return ;;
    esac
  done
  if [ "$plines" = 1 ]; then pass "$4"; else fail "$4" "expected exactly 1 line, got $plines" "stdout: $pout"; fi
}

if ! command -v python3 >/dev/null 2>&1; then
  fail 'the precompact cases need python3' 'python3 is missing on this machine'
else
  prun="$TMP/acme.blueprint-worktrees/0f9c2a51-5c1e-4c47-9d0b-3a1f6e2b7c11"
  pplain="$TMP/acme"
  pboard="$TMP/acme-board"
  pconn="$TMP/acme-connected"
  rm -rf "$prun" "$pplain" "$pboard" "$pconn"
  mkdir -p "$prun" "$pplain" "$pboard/.blueprint" "$pconn/.git"
  printf '{"host":"https://bp.example","sessionId":"s1","branchAtConnect":"main","connectedAt":"2026-10-26T00:00:00Z"}\n' \
    >"$pconn/.git/blueprint-connection.json"

  assert_precompact "$prun" auto speaks \
    'a Blueprint design run, auto compaction: one line asking for WriteNote before the context goes'
  assert_precompact "$prun" manual speaks \
    'a Blueprint design run, /compact: the same line'
  assert_precompact "$pplain" auto silent \
    'no Blueprint run: prints nothing and exits 0'
  assert_precompact "$pboard" auto silent \
    'a checkout with a .blueprint/ but no design run: prints nothing and exits 0'
  assert_precompact "$pconn" auto silent \
    'a checkout with a /blueprint connect record but no design run: prints nothing and exits 0'
  assert_precompact "$TMP/acme.blueprint-worktrees" auto silent \
    'the worktrees folder itself is not a run: prints nothing and exits 0'

  # Never blocks, whatever arrives: no payload, and a project dir that is gone.
  pscripts=$( precompact_args )
  if [ -z "$pscripts" ]; then
    fail 'an empty payload, a vanished project dir and no CLAUDE_PROJECT_DIR all exit 0' 'hooks.json declares no PreCompact hook'
  else
    pbad=''
    for pscript in $pscripts; do
      CLAUDE_PROJECT_DIR="$prun" "$HOOK_SH" "$pscript" >/dev/null 2>&1 </dev/null || pbad="$pbad empty-payload"
      CLAUDE_PROJECT_DIR="$TMP/gone.blueprint-worktrees/x" "$HOOK_SH" "$pscript" >/dev/null 2>&1 </dev/null || pbad="$pbad vanished-dir"
      env -u CLAUDE_PROJECT_DIR "$HOOK_SH" "$pscript" >/dev/null 2>&1 </dev/null || pbad="$pbad no-project-dir"
    done
    if [ -z "$pbad" ]; then
      pass 'an empty payload, a vanished project dir and no CLAUDE_PROJECT_DIR all exit 0'
    else
      fail 'an empty payload, a vanished project dir and no CLAUDE_PROJECT_DIR all exit 0' "non-zero on:$pbad"
    fi
  fi
fi

# ── Capturing the conversation (hooks/blueprint-capture.sh, bin/blueprint-send) ──
#
# CAH-1 forks F1, F2, F10 and F11: in a repository the organisation has in
# Blueprint a turn is captured by default, nobody asked; BLUEPRINT_CAPTURE=off is
# the one personal setting. The worker names the repository from the clone's
# origin, asks Blueprint once a session whether it is the organisation's and,
# every run, where the main thread stands; it takes the whole lines after that
# one that carry a uuid and the conversation's sessionId, replaces binary
# content by a marker, checks every string value through /secret-check, masks a
# match as [redacted: <rule>], uploads the lines and names them to
# CaptureConversation. The Blueprint server, its grant and its bucket are one
# python stub on an ephemeral port that logs every request, so "nothing left
# the machine" is an empty request log. Every transcript here is made up for
# the test (concern C6). Fork F6 and F7 (slice 5): one worker at a time per
# conversation, its requests and lifetime bounded, Blueprint down and back, the
# saved place lost, a refusal corrected, an erased conversation, a skipped
# stretch, and the unwatched Stop that waits for its send.

printf '\nblueprint-capture: a turn is captured by default (CAH-1), and bin/blueprint-send\n'

SEND_BIN="$PLUGIN/bin/blueprint-send"
CAPTURE_PY="$PLUGIN/hooks/blueprint-capture.py"
CAP_VECTORS="$ROOT/scripts/fixtures/plain-repository/plain_repository.json"

# The scripts hooks.json declares for event $1, ${CLAUDE_PLUGIN_ROOT} resolved.
capture_args(){
  python3 - "$HOOKS_JSON" "$PLUGIN" "$1" <<'PYCA' 2>/dev/null
import json, sys
h = json.load(open(sys.argv[1], encoding="utf-8")).get("hooks", {})
for entry in h.get(sys.argv[3], []):
    for x in entry.get("hooks", []):
        for a in x.get("args", []):
            if str(a).endswith("hooks/blueprint-capture.sh"):
                print(str(a).replace("${CLAUDE_PLUGIN_ROOT}", sys.argv[2]))
PYCA
}

cat >"$TMP/capture-server.py" <<'PYSRV'
# A Blueprint stub. Reads, served as JSON rows under /api as pv4 serves a read
# model (blueprint-pv4 e2e/app_device_mcp_test.go:112):
#   GET /api/conversations/captured-repositories?repository=  CapturedRepositories
#       (blueprint-pv4 modules/conversations/module.yaml:724-730; fork F11): one
#       row {repository} for a repository in ORG, else none.
#   GET /api/conversations/capture-progress?repository=&conversation=  CaptureProgress
#       (module.yaml:713-723): {repository, conversation, thread, last, erased},
#       a row per thread once a line of it is captured (the main thread's thread "",
#       a subagent's its agent id); <log>.seed, {conversation: last}, says where a
#       conversation's main thread stands before any capture; erased is true for a
#       conversation a line of <log>.erased names; <log>.stale, {conversation: last},
#       is answered once for the main thread instead (erased false), as a read
#       another send then overtook would be, and a list of lines one a read; while
#       <log>.flaky exists a conversation's reads after its first answer 500.
#   POST /api/conversations/skip-capture  SkipCapture (module.yaml:242-256): its
#       body logged, taken under the same refusals as a capture's (the org's
#       repository, not erased, after where its thread stands), and its last is
#       then where the thread stands.
# POST /secret-check answers spans as the real route does (every rule's matches,
# sorted by start, in UTF-16 units, not merged) for a GitHub token and a Stripe
# key (the shapes of gitleaks' github-pat and stripe-access-token), a private key
# (gitleaks' private-key, which runs across lines) and a generic-api-key stand-in
# (api_key= and the 12 characters after it, so its span and a Stripe key's after
# it overlap), 400 for a body over 1 MiB as the route does, 500 while
# <log>.fail exists, and 422 (or the status <log>.refuse holds) for a text holding
# UNSCANNABLE while <log>.refuse exists; it logs each POST body's size in bytes; /documents/upload-grant a presigned POST at its own /bucket with the D44
# checksum fields; /bucket refuses bytes whose SHA-256 is not the checksum (as MinIO
# does) and keeps them, the last as <upload> and each as <upload>.<n>, n counting
# from 1 while no <upload>.<n> was cleared; /api/conversations/capture-conversation takes the body of
# CaptureConversation (module.yaml:221-241) and refuses, 422, a repository not in
# ORG (OnlyTheOrgsRepositoriesAreCaptured), an after that is not where its thread
# (the body's thread, "" when absent) stands (ACaptureFollowsItsThread), conversation claude-refused, and claude-halfway's
# captures after its first, and drops the connection unanswered (as a Blueprint
# that stops answering does) for a capture of the thread <log>.drop names; it
# refuses a capture of an erased conversation (AnErasedCaptureStaysErased) and,
# while <log>.pair exists, answers a capture only once two CaptureProgress reads of
# its conversation were answered, or 3 s after it came, so two sends that each read
# where the thread stands before either captures would both send.
# While <log>.down exists it drops every connection unanswered and logs nothing,
# as a Blueprint that is down; while <log>.slow exists it answers each request 0.3 s
# late. Requests are served on threads of their own.
# A third argument, hold, or <log>.hold existing, holds every request, its answer
# and its log line until <log>.release exists (60 s at most), so a client waiting
# for an answer cannot get one before the test creates that file; a held request
# creates <log>.arrived when it comes.
import base64, email.parser, email.policy, hashlib, json, os, re, sys, time, urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
log_path, upload_path = sys.argv[1], sys.argv[2]
HOLD = sys.argv[3:4] == ["hold"]
def held():
    if os.path.exists(log_path + ".slow"):
        time.sleep(0.3)
    t = time.monotonic()
    if HOLD or os.path.exists(log_path + ".hold"):
        open(log_path + ".arrived", "a").close()
    while (HOLD or os.path.exists(log_path + ".hold")) and not os.path.exists(log_path + ".release") and time.monotonic() - t < 60:
        time.sleep(0.02)
def erased(conversation):
    try:
        return conversation in open(log_path + ".erased").read().split()
    except OSError:
        return False
def stale(conversation):
    try:
        old = json.load(open(log_path + ".stale"))
    except (OSError, ValueError):
        return None
    last = old.pop(conversation, None)
    if isinstance(last, list):
        last, rest = (last[0], last[1:]) if last else (None, [])
        if rest:
            old[conversation] = rest
    json.dump(old, open(log_path + ".stale", "w"))
    return last
ORG = {"github.com/acme/shop", "git.acme.test/acme/shop"}
LAST = {}
READS = {}
RULES = [("github-pat", re.compile(r"ghp_[0-9a-zA-Z]{36}")),
         ("stripe-access-token", re.compile(r"(?:sk|rk)_(?:test|live|prod)_[a-zA-Z0-9]{10,99}")),
         ("private-key", re.compile(r"(?i)-----BEGIN[ A-Z0-9_-]{0,100}PRIVATE KEY(?: BLOCK)?-----[\s\S-]{64,}?KEY(?: BLOCK)?-----")),
         ("generic-api-key", re.compile(r"api_key=\S{12}"))]
def u16(s): return len(s.encode("utf-16-le", "surrogatepass")) // 2
def last_of(repository, conversation, thread=""):
    try:
        seed = json.load(open(log_path + ".seed"))
    except (OSError, ValueError):
        seed = {}
    return LAST.get((repository, conversation, thread), "" if thread else seed.get(conversation, ""))
class H(BaseHTTPRequestHandler):
    def reply(self, status, obj):
        body = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def down(self):
        if os.path.exists(log_path + ".down"):
            self.close_connection = True
            return True
        return False
    def do_GET(self):
        if self.down():
            return
        held()
        url = urllib.parse.urlsplit(self.path)
        q = dict(urllib.parse.parse_qsl(url.query))
        open(log_path, "a").write(json.dumps({"path": url.path, "query": q, "auth": self.headers.get("Authorization", "")}) + "\n")
        if url.path == "/api/conversations/captured-repositories":
            self.reply(200, [{"repository": q["repository"]}] if q.get("repository") in ORG else [])
        elif url.path == "/api/conversations/capture-progress":
            repo, conv = q.get("repository", ""), q.get("conversation", "")
            if os.path.exists(log_path + ".flaky") and READS.get(conv, 0) >= 1:
                self.reply(500, {"error": "the read failed"}); return
            stand = {t: l for (r, c, t), l in LAST.items() if (r, c) == (repo, conv)}
            if last_of(repo, conv):
                stand[""] = last_of(repo, conv)
            old = stale(conv)
            if old:
                stand[""] = old
            self.reply(200, [{"repository": repo, "conversation": conv, "thread": t, "last": stand[t], "erased": erased(conv) and not old}
                             for t in sorted(stand)])
            READS[conv] = READS.get(conv, 0) + 1
        else:
            self.reply(404, {"error": "no such route"})
    def do_POST(self):
        if self.down():
            return
        held()
        raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        entry = {"path": self.path, "auth": self.headers.get("Authorization", ""), "bytes": len(raw)}
        if self.path == "/bucket":
            msg = email.parser.BytesParser(policy=email.policy.HTTP).parsebytes(
                b"Content-Type: " + self.headers["Content-Type"].encode() + b"\r\n\r\n" + raw)
            fields, data, kind = {}, b"", ""
            for part in msg.iter_parts():
                name = part.get_param("name", header="content-disposition")
                if name == "file":
                    data, kind = part.get_payload(decode=True), part.get_content_type()
                else:
                    fields[name] = part.get_payload(decode=True).decode()
            entry["fields"], entry["file_type"] = fields, kind
            ok = fields.get("x-amz-checksum-sha256") == base64.b64encode(hashlib.sha256(data).digest()).decode()
            entry["checksum_ok"] = ok
            open(log_path, "a").write(json.dumps(entry) + "\n")
            if not ok:
                self.send_response(400); self.end_headers(); return
            open(upload_path, "wb").write(data)
            n = 1
            while os.path.exists("%s.%d" % (upload_path, n)):
                n += 1
            open("%s.%d" % (upload_path, n), "wb").write(data)
            self.send_response(204); self.end_headers(); return
        body = json.loads(raw or b"{}")
        entry["body"] = body
        open(log_path, "a").write(json.dumps(entry) + "\n")
        if self.path == "/secret-check":
            if os.path.exists(log_path + ".fail"):
                self.reply(500, {"error": "the scanner is down"}); return
            if len(raw) > 1 << 20:  # the route's own cap: over 1 MiB is a 400
                self.reply(400, {}); return
            t = body.get("text", "")
            if os.path.exists(log_path + ".refuse") and "UNSCANNABLE" in t:
                self.reply(int(open(log_path + ".refuse").read().strip() or 422), {"error": "the scanner cannot read this text"}); return
            spans = [{"rule": rule, "start": u16(t[:m.start()]), "end": u16(t[:m.end()])} for rule, rx in RULES for m in rx.finditer(t)]
            self.reply(200, {"spans": sorted(spans, key=lambda x: x["start"])})
        elif self.path == "/documents/upload-grant":
            sha = body["sha"]
            if os.path.exists(log_path + ".maxsize") and not 1 <= body.get("size", 0) <= int(open(log_path + ".maxsize").read()):
                self.reply(400, {"error": "size is not 1 byte to 50 MB."}); return
            self.reply(200, {"url": "http://127.0.0.1:%d/bucket" % self.server.server_port,
                             "fields": {"key": "acme/" + sha, "Content-Type": "text/plain",
                                        "x-amz-checksum-algorithm": "SHA256",
                                        "x-amz-checksum-sha256": base64.b64encode(bytes.fromhex(sha)).decode()},
                             "object_url": "http://127.0.0.1:%d/bucket/acme/%s" % (self.server.server_port, sha)})
        elif self.path in ("/api/conversations/capture-conversation", "/api/conversations/skip-capture"):
            repo, conv = body.get("repository", ""), body.get("conversation", "")
            if os.path.exists(log_path + ".drop") and open(log_path + ".drop").read().strip() == body.get("thread", ""):
                self.close_connection = True; return
            t = time.monotonic()
            while os.path.exists(log_path + ".pair") and READS.get(conv, 0) < 2 and time.monotonic() - t < 3:
                time.sleep(0.02)
            if repo not in ORG:
                self.reply(422, {"message": "Only the organisation's repositories are captured."})
            elif erased(conv):
                self.reply(422, {"message": "This conversation was erased: it takes no capture."})
            elif conv == "claude-refused" or conv == "claude-halfway" and body.get("after"):
                self.reply(422, {"message": "The file's URL is under another org's prefix: upload it again from this org."})
            elif body.get("after", "") != last_of(repo, conv, body.get("thread", "")):
                self.reply(422, {"message": "This thread is captured through line %s: send what follows it." % last_of(repo, conv, body.get("thread", ""))})
            else:
                LAST[(repo, conv, body.get("thread", ""))] = body.get("last", "")
                self.reply(200, {})
        else:
            self.reply(404, {"error": "no such route"})
    def log_message(self, *a):
        pass
srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
srv.daemon_threads = True
sys.stdout.write("%d\n" % srv.server_port)
sys.stdout.flush()
srv.serve_forever()
PYSRV

capture_server_pid=''
# start_capture_server [hold]
start_capture_server(){
  rm -f "$TMP/cport" "$TMP/creq" "$TMP/cupload" "$TMP/creq.seed" "$TMP/creq.fail" "$TMP/creq.drop" "$TMP/creq.release" \
    "$TMP/creq.hold" "$TMP/creq.down" "$TMP/creq.erased" "$TMP/creq.stale" "$TMP/creq.pair" "$TMP/creq.refuse" "$TMP/creq.slow" "$TMP/creq.flaky" "$TMP/creq.arrived" "$TMP/creq.maxsize"
  : >"$TMP/creq"
  python3 "$TMP/capture-server.py" "$TMP/creq" "$TMP/cupload" "${1:-}" >"$TMP/cport" 2>/dev/null &
  capture_server_pid=$!
  i=0
  while [ ! -s "$TMP/cport" ] && [ "$i" -lt 100 ]; do
    i=$(( i + 1 ))
    sleep 0.05 2>/dev/null || sleep 1
  done
  CAPTURE_PORT=$( tr -d ' \n' <"$TMP/cport" 2>/dev/null )
}
stop_capture_server(){
  [ -n "$capture_server_pid" ] && kill "$capture_server_pid" 2>/dev/null
  wait "$capture_server_pid" 2>/dev/null
  capture_server_pid=''
}

# write_transcript <path> <session id> <kind>: a transcript as Claude Code writes
# it, compact JSON a line, made up. Conversation lines carry uuid, sessionId,
# gitBranch (feature/retries), parentUuid, cwd, version and timestamp;
# bookkeeping lines (a file-history snapshot, a summary) carry no uuid; one line
# with a uuid is another session's; a tool output holds an image (base64 "aW1n",
# three bytes); the last reply is written with \u escapes, as a line the hook
# changes not, and sends byte for byte. Kind 'stripe' puts $CAP_STRIPE in the
# prompt, and half an emoji (a lone surrogate, JSON "\ud83d") after it; 'plain'
# does neither.
# The file ends in half a line (u6, not yet whole). It writes <path>.want, the
# object the hook should upload (lines u1-u5 of the session, the key replaced by
# [redacted: stripe-access-token], the image's data by [binary: 3 bytes]) and
# <path>.last, its last uuid. Kind 'later' appends instead: the rest of u6, then
# u7, with <path>.want and <path>.last for those two lines.
# Uuids are <session id>-u<n>.
CAP_STRIPE="sk_""live_0acme0FAKE0not0a0real0key0"
write_transcript(){
  python3 - "$1" "$2" "$3" "$CAP_STRIPE" <<'PYTR'
import json, sys
path, sid, kind, key = sys.argv[1:5]
def dump(o, escaped=False):
    return json.dumps(o, ensure_ascii=escaped, separators=(",", ":")).replace("HALF-AN-EMOJI", "\\ud83d")
def line(n, kind_, content, parent, session=None):
    return {"parentUuid": parent, "isSidechain": False, "userType": "external", "cwd": "/home/ana/shop",
            "sessionId": session or sid, "version": "2.1.337", "gitBranch": "feature/retries", "type": kind_,
            "message": {"role": kind_, "content": content}, "uuid": "%s-u%d" % (sid, n),
            "timestamp": "2026-12-05T10:%02d:00.000Z" % n}
u = lambda n: "%s-u%d" % (sid, n)
u6 = line(6, "assistant", [{"type": "text", "text": "Then the fourth retry waits for the next minute."}], u(5))
if kind == "later":
    u7 = line(7, "user", "and the 40 turns after that one", u(6))
    whole = dump(u6)
    with open(path, "a", encoding="utf-8") as f:
        f.write(whole[len(whole) // 2:] + "\n" + dump(u7) + "\n")
    open(path + ".want", "w", encoding="utf-8").write(dump(u6) + "\n" + dump(u7) + "\n")
    open(path + ".last", "w").write(u(7))
    sys.exit()
prompt = "Why do the payment retries stop at three?"
said = prompt
if kind == "stripe":
    prompt = "The .env line is STRIPE_KEY=" + key + " and HALF-AN-EMOJI " + prompt
    said = "The .env line is STRIPE_KEY=[redacted: stripe-access-token] and HALF-AN-EMOJI " + prompt[len("The .env line is STRIPE_KEY=" + key + " and HALF-AN-EMOJI "):]
image = {"type": "image", "source": {"type": "base64", "media_type": "image/png", "data": "aW1n"}}
lines = [
    ({"type": "file-history-snapshot", "messageId": "m0", "snapshot": {"trackedFileBackups": {}}, "isSnapshotUpdate": False}, None),
    (line(1, "user", prompt, None), line(1, "user", said, None)),
    (line(2, "assistant", [{"type": "thinking", "thinking": "the gateway limit", "signature": "c2ln"},
                           {"type": "text", "text": "The gateway rate-limits a card after three calls a minute."}], u(1)), "same"),
    (line(3, "assistant", [{"type": "tool_use", "id": "t1", "name": "Bash", "input": {"command": "cat retries.log"}}], u(2)), "same"),
    (line(4, "user", [{"type": "tool_result", "tool_use_id": "t1", "content": [{"type": "text", "text": "retry 3: 429"}, image]}], u(3)),
     line(4, "user", [{"type": "tool_result", "tool_use_id": "t1", "content": [{"type": "text", "text": "retry 3: 429"},
       {"type": "image", "source": {"type": "base64", "media_type": "image/png", "data": "[binary: 3 bytes]"}}]}], u(3))),
    (line(9, "user", "a line another session wrote", None, session="claude-elsewhere"), None),
    ({"type": "summary", "summary": "Payment retries", "leafUuid": u(4)}, None),
    (line(5, "assistant", [{"type": "text", "text": "Café \U0001F600: three is the gateway's limit."}], u(4)), "escaped"),
]
with open(path, "w", encoding="utf-8") as f, open(path + ".want", "w", encoding="utf-8") as w:
    for got, want in lines:
        f.write(dump(got, want == "escaped") + "\n")
        if want is not None:
            w.write(dump(want if isinstance(want, dict) else got, want == "escaped") + "\n")
    whole = dump(u6)
    f.write(whole[:len(whole) // 2])
open(path + ".last", "w").write(u(5))
PYTR
}

# write_large <path> <session id> <kind>: a made-up transcript for the secret
# check's pieces (concern C4), two conversation lines of the shape
# write_transcript writes, with <path>.want (the key masked) and <path>.last.
# /secret-check reads at most 1 MiB, so the hook checks the string values, joined
# by newlines, in pieces: the first ends at character 892,928 of that text (109
# blocks of 8,192 characters, the most under 900,000 JSON bytes) and the next
# repeats the two blocks before that cut.
#   big      1.5 million characters, then a Stripe key in the second line: it
#            lies only in a later piece. The first value, over 1 MiB, is
#            uploaded as [too large: 1500000 bytes] (fork CAH-1-F10).
#   pem      a 2,700-character private key (body lines PEMBODY001..) from 1,300
#            characters before the first cut to past it, 12,000 characters
#            after: no piece holds the whole key unless the pieces overlap.
#   overlap  "set api_key=<Stripe key> in the env": generic-api-key's span ends
#            inside the Stripe key's, so only the furthest end masks the whole
#            key.
write_large(){
  python3 - "$1" "$2" "$3" "$CAP_STRIPE" <<'PYLG'
import json, sys
path, sid, kind, key = sys.argv[1:5]
CUT = 109 * 8192
def dump(o):
    return json.dumps(o, ensure_ascii=False, separators=(",", ":"))
def line(n, kind_, content, parent):
    return {"parentUuid": parent, "isSidechain": False, "userType": "external", "cwd": "/home/ana/shop",
            "sessionId": sid, "version": "2.1.337", "gitBranch": "feature/retries", "type": kind_,
            "message": {"role": kind_, "content": content}, "uuid": "%s-u%d" % (sid, n),
            "timestamp": "2026-12-05T10:%02d:00.000Z" % n}
def walk(node, out):
    for v in (node.values() if isinstance(node, dict) else node):
        if isinstance(v, str):
            out.append(v)
        elif isinstance(v, (dict, list)):
            walk(v, out)
    return out
reply = lambda text: line(2, "assistant", [{"type": "text", "text": text}], "%s-u1" % sid)
if kind == "big":
    lines = [line(1, "user", "x" * 1500000, None), reply("the key is " + key + " at the end")]
    want = [line(1, "user", "[too large: 1500000 bytes]", None), reply("the key is [redacted: stripe-access-token] at the end")]
elif kind == "pem":
    pem = "-----BEGIN PRIVATE KEY-----\n" + "".join("PEMBODY%03d" % i + "A" * 54 + "\n" for i in range(1, 41)) + "-----END PRIVATE KEY-----"
    probe = line(1, "user", "@@HERE@@", None)
    at = "\n".join(walk(probe, [])).index("@@HERE@@")
    pad = "q" * (CUT - 1300 - at)
    lines = [line(1, "user", pad + pem + "r" * 12000, None), reply("that key is the deploy key")]
    text = "\n".join(s for l in lines for s in walk(l, []))
    start = text.index(pem)
    assert start < CUT < start + len(pem), (start, CUT, len(pem))
    want = [line(1, "user", pad + "[redacted: private-key]" + "r" * 12000, None), lines[1]]
else:
    lines = [line(1, "user", "set api_key=" + key + " in the env", None), reply("done")]
    want = [line(1, "user", "set [redacted: generic-api-key] in the env", None), lines[1]]
open(path, "w", encoding="utf-8").write("".join(dump(l) + "\n" for l in lines))
open(path + ".want", "w", encoding="utf-8").write("".join(dump(l) + "\n" for l in want))
open(path + ".last", "w").write("%s-u2" % sid)
PYLG
}

# write_segments <path> <session id> <kind> [branch]: a made-up transcript whose new
# lines go in more than one segment, or one changed by the cap (forks CAH-1-F10,
# F12), with <path>.segs: the segments the worker should capture, in order, each
# {branch, data (the object's bytes), last}, a blank branch one sent with none.
#   switch    two prompts on fix/login, then a third on main whose parentUuid is
#             null (as after a compaction): two segments, 2 lines and 1.
#   nobranch  a prompt whose gitBranch is HEAD (as Claude Code writes one on a
#             detached HEAD), a reply with no gitBranch and one whose gitBranch is
#             "": [branch] is the branch git is on in the clone. On "" (a detached
#             HEAD) one segment with no branch; else two, the HEAD line with no
#             branch, then the other two on [branch].
#   long      eight lines of about 330,000 bytes (2.5 MiB), none over 1 MiB:
#             three segments of 3, 3 and 2 lines, each under 1 MiB.
#   huge      a tool result whose text is 1,572,864 bytes (1.5 MiB; 786,432 two-byte
#             characters) in one line, between a prompt, the tool call and a
#             reply: one segment, the text replaced by [too large: 1572864 bytes]
#             and the rest of the line as written.
#   dense     the prompt and tool call, then as the transcript's last line a tool
#             result whose content is 250,000 numbers (about 1.6 MB), on
#             fix/login-loops-on-safari-after-reset, the uuids 36 characters as
#             real ones are: every string in it is a uuid, sessionId, gitBranch,
#             type or timestamp, or no longer than its marker, so it is sent as
#             written, alone in a segment over 1 MiB ("over"), last its own uuid.
write_segments(){
  python3 - "$1" "$2" "$3" "${4:-}" <<'PYSG'
import json, sys
path, sid, kind, branch = sys.argv[1:5]
def dump(o):
    return json.dumps(o, ensure_ascii=False, separators=(",", ":"))
def ident(n):  # dense's lines carry uuids as long as real ones (36 characters)
    return "a41e6c0b-93d2-4f7a-b8e5-1c0d9f2a6e%02d" % n if kind == "dense" else "%s-u%d" % (sid, n)
def line(n, kind_, content, parent, on):
    o = {"parentUuid": parent and ident(parent), "isSidechain": False, "userType": "external",
         "cwd": "/home/ana/shop", "sessionId": sid, "version": "2.1.337"}
    if on is not None:
        o["gitBranch"] = on
    o.update({"type": kind_, "message": {"role": kind_, "content": content}, "uuid": ident(n),
              "timestamp": "2026-12-05T11:%02d:00.000Z" % n})
    return o
def seg(on, lines):
    return {"branch": on, "data": "".join(dump(l) + "\n" for l in lines), "last": lines[-1]["uuid"]}
if kind == "switch":
    lines = [line(1, "user", "Why does the login loop on Safari?", None, "fix/login"),
             line(2, "user", "And does it loop on Firefox too?", 1, "fix/login"),
             line(3, "user", "Back on main: does the release build pass?", None, "main")]
    segs = [seg("fix/login", lines[:2]), seg("main", lines[2:])]
elif kind == "nobranch":
    lines = [line(1, "user", "Which commit broke the build?", None, "HEAD"),
             line(2, "assistant", [{"type": "text", "text": "The one that bumped the parser."}], 1, None),
             line(3, "assistant", [{"type": "text", "text": "Revert it and the build passes."}], 2, "")]
    segs = [seg(branch, lines)] if not branch else [seg("", lines[:1]), seg(branch, lines[1:])]
elif kind == "long":
    lines = [line(n, "user" if n % 2 else "assistant", "abcdefgh"[n - 1] * 329500, n - 1 or None, "feature/retries")
             for n in range(1, 9)]
    segs = [seg("feature/retries", lines[0:3]), seg("feature/retries", lines[3:6]), seg("feature/retries", lines[6:8])]
elif kind == "dense":
    on = "fix/login-loops-on-safari-after-reset"
    lines = [line(1, "user", "Print every request id.", None, on),
             line(2, "assistant", [{"type": "tool_use", "id": "t1", "name": "Bash", "input": {"command": "ids"}}], 1, on),
             line(3, "user", [{"type": "tool_result", "tool_use_id": "t1", "content": list(range(250000))}], 2, on)]
    segs = [seg(on, lines[:2]), dict(seg(on, lines[2:]), over=True)]
else:
    result = lambda text: line(3, "user", [{"type": "tool_result", "tool_use_id": "t1", "content": [{"type": "text", "text": text}]}],
                               2, "feature/retries")
    lines = [line(1, "user", "Print the whole access log.", None, "feature/retries"),
             line(2, "assistant", [{"type": "tool_use", "id": "t1", "name": "Bash", "input": {"command": "cat access.log"}}], 1,
                  "feature/retries"),
             result("\u00e9" * 786432),
             line(4, "assistant", [{"type": "text", "text": "The log is mostly health checks."}], 3, "feature/retries")]
    segs = [seg("feature/retries", lines[:2] + [result("[too large: 1572864 bytes]")] + lines[3:])]
open(path, "w", encoding="utf-8").write("".join(dump(l) + "\n" for l in lines))
json.dump(segs, open(path + ".segs", "w", encoding="utf-8"))
PYSG
}

# write_subagent <transcript> <agent id> <n> [agent type]: a made-up subagent
# transcript where Claude Code keeps one, <transcript without .jsonl>/subagents/
# agent-<agent id>.jsonl, with agent-<agent id>.meta.json beside it naming the
# agent type (no meta file without one). Its lines are of the shape a subagent's
# are: the parent session's sessionId, isSidechain true, agentId, gitBranch
# feature/retries; uuids <agent id>-s<k>. It holds <n> lines of the session and,
# among them, two lines whose sessionId is another session's (claude-elsewhere)
# and a bookkeeping line with no uuid. It writes <path>.want, the object the
# worker should upload (the session's <n> lines, as written), and <path>.last.
# Called again on a file that exists it appends <n> more lines instead, .want and
# .last for those.
write_subagent(){
  python3 - "$1" "$2" "$3" "${4:-}" <<'PYSA'
import json, os, sys
tp, agent, n, kind = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]
sid = os.path.basename(tp)[:-len(".jsonl")]
folder = os.path.join(tp[:-len(".jsonl")], "subagents")
path = os.path.join(folder, "agent-%s.jsonl" % agent)
os.makedirs(folder, exist_ok=True)
if kind:
    json.dump({"agentType": kind, "description": "Find the retry limit", "isBuiltIn": True}, open(path[:-len(".jsonl")] + ".meta.json", "w"))
first = 1
if os.path.exists(path):
    first = sum(1 for l in open(path, encoding="utf-8") if '"sessionId":"%s"' % sid in l) + 1
def dump(o):
    return json.dumps(o, separators=(",", ":"))
def line(k, session):
    return {"parentUuid": "%s-s%d" % (agent, k - 1) if k > 1 else None, "isSidechain": True, "userType": "external",
            "cwd": "/home/ana/shop", "sessionId": session, "version": "2.1.337", "gitBranch": "feature/retries",
            "agentId": agent, "type": "user" if k % 2 else "assistant",
            "message": {"role": "user" if k % 2 else "assistant", "content": "step %d of the search for the retry limit" % k},
            "uuid": "%s-s%d" % (agent, k), "timestamp": "2026-12-05T10:30:%02d.000Z" % (k % 60)}
mine = [line(k, sid) for k in range(first, first + n)]
other = [dict(line(900 + k, "claude-elsewhere"), message={"role": "user", "content": "a line another session wrote"}) for k in (1, 2)]
rows = mine[:n // 2] + [other[0], {"type": "summary", "summary": "Retry limit", "leafUuid": mine[0]["uuid"]}] + mine[n // 2:] + [other[1]]
with open(path, "a", encoding="utf-8") as f:
    f.write("".join(dump(r) + "\n" for r in rows))
open(path + ".want", "w", encoding="utf-8").write("".join(dump(r) + "\n" for r in mine))
open(path + ".last", "w").write(mine[-1]["uuid"])
PYSA
}

# cap_lines <path> <session id> <from> <to> [unscannable]: made-up transcript lines
# u<from>..u<to> of the session (odd a prompt, even a reply, each its parentUuid the
# line before, gitBranch feature/retries), appended (a new file and .want from 1),
# their bytes appended to <path>.want and the last uuid in <path>.last. The lines
# whose numbers [unscannable], a comma list, names hold UNSCANNABLE <n>, the text
# the stub's secret check refuses while <log>.refuse exists.
cap_lines(){
  python3 - "$1" "$2" "$3" "$4" "${5:-}" <<'PYCL'
import json, sys
path, sid, a, b, odd = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), sys.argv[5]
odd = {int(n) for n in odd.split(",") if n}
rows = []
for n in range(a, b + 1):
    role = "user" if n % 2 else "assistant"
    said = "UNSCANNABLE %d in the retry log" % n if n in odd else ("Does retry %d wait longer?" % n if n % 2 else "Retry %d waits twice as long." % n)
    rows.append(json.dumps({"parentUuid": "%s-u%d" % (sid, n - 1) if n > 1 else None, "isSidechain": False,
                            "userType": "external", "cwd": "/home/ana/shop", "sessionId": sid, "version": "2.1.337",
                            "gitBranch": "feature/retries", "type": role, "message": {"role": role, "content": said},
                            "uuid": "%s-u%d" % (sid, n), "timestamp": "2026-12-05T12:%02d:00.000Z" % (n % 60)},
                           separators=(",", ":")) + "\n")
mode = "w" if a == 1 else "a"
open(path, mode, encoding="utf-8").write("".join(rows))
open(path + ".want", mode, encoding="utf-8").write("".join(rows))
open(path + ".last", "w").write("%s-u%d" % (sid, b))
PYCL
}

# cap_derive <path> <session id> <via> <parent>: the derived-from line Claude Code
# writes in a conversation a /clear or a fork started (D5; key names read from local
# transcripts, no text), put first in the transcript; it carries no uuid, so it is
# never sent: {"type": "derived-from", "v": 1, "sessionId": <session id>,
# "sessions": [{"type": "claude_code_session", "id": <parent>, "via": <via>}]}.
cap_derive(){
  python3 - "$1" "$2" "$3" "$4" <<'PYDV'
import json, os, sys
path, sid, via, parent = sys.argv[1:5]
line = json.dumps({"type": "derived-from", "v": 1, "sessionId": sid,
                   "sessions": [{"type": "claude_code_session", "id": parent, "via": via}]}, separators=(",", ":")) + "\n"
rest = open(path, encoding="utf-8").read() if os.path.exists(path) else ""
open(path, "w", encoding="utf-8").write(line + rest)
PYDV
}

# write_fork <path> <fork id> <parent transcript> <from> <to>: a made-up fork, as
# claude --resume <parent> --fork-session writes one (D4, D5). A new file starts with
# the derived-from line naming the parent with via fork, then a copy of every line of
# the parent that has a uuid, each keeping its uuid with sessionId the fork's, and
# <path>.copied lists the copied uuids, one a line. Then the fork's own lines
# <fork id>-u<from>..u<to> (none when to < from), the first hanging under the last
# copied line, appended on a file that exists; <path>.want holds them and <path>.last
# the last one's uuid. With CAP_FORK_NOW=1 the fork's own lines are stamped with the
# time they are written (a copy keeps its parent's 2026-12-05T12 stamp), as they are
# when the fork's turn runs after its SessionStart.
write_fork(){
  python3 - "$1" "$2" "$3" "$4" "$5" <<'PYFK'
import datetime, json, os, sys
path, sid, parent, a, b = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4]), int(sys.argv[5])
dump = lambda o: json.dumps(o, separators=(",", ":")) + "\n"
out = ""
if not os.path.exists(path):
    pid = os.path.basename(parent)[:-len(".jsonl")]
    copied = []
    out = dump({"type": "derived-from", "v": 1, "sessionId": sid, "sessions": [{"type": "claude_code_session", "id": pid, "via": "fork"}]})
    for raw in open(parent, encoding="utf-8"):
        o = json.loads(raw)
        if o.get("uuid"):
            o["sessionId"] = sid
            copied.append(o["uuid"])
            out += dump(o)
    open(path + ".copied", "w").write("".join(u + "\n" for u in copied))
before = open(path + ".copied").read().split()[-1] if a == 1 else "%s-u%d" % (sid, a - 1)
own = ""
for n in range(a, b + 1):
    role = "user" if n % 2 else "assistant"
    own += dump({"parentUuid": before if n == a else "%s-u%d" % (sid, n - 1), "isSidechain": False, "userType": "external",
                 "cwd": "/home/ana/shop", "sessionId": sid, "version": "2.1.337", "gitBranch": "feature/retries", "type": role,
                 "message": {"role": role, "content": "Fork turn %d: try the retries with jitter instead." % n},
                 "uuid": "%s-u%d" % (sid, n), "timestamp": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"
                 if os.environ.get("CAP_FORK_NOW") == "1" else "2026-12-05T14:%02d:00.000Z" % n})
open(path, "a", encoding="utf-8").write(out + own)
open(path + ".want", "w", encoding="utf-8").write(own)
open(path + ".last", "w").write("%s-u%d" % (sid, b))
PYFK
}

# cap_link <transcript> <follows> <follows_at> <after> [uuids]: "ok" when the request
# log holds one CaptureConversation of the transcript's conversation, after <after>,
# whose follows and follows_at are the ones given (a blank one: the field is not in the
# body), whose upload is the transcript's .want byte for byte (or, given [uuids], a
# comma list, holds exactly those lines in that order), and whose upload holds none of
# the uuids in <transcript>.copied; else what differs.
cap_link(){
  python3 - "$TMP/creq" "$TMP/cupload" "$1" "$2" "$3" "$4" "${5:-}" <<'PYLK' 2>&1
import json, os, sys
log, upload, tp, follows, follows_at, after, uuids = sys.argv[1:8]
conversation = os.path.basename(tp)[:-len(".jsonl")]
cap = [json.loads(l)["body"] for l in open(log) if l.strip() and json.loads(l)["path"] == "/api/conversations/capture-conversation"]
cap = [c for c in cap if c.get("conversation") == conversation]
bad = []
if len(cap) != 1:
    bad.append("%d captures of %s, expected one: %r" % (len(cap), conversation, cap))
else:
    c = cap[0]
    for k, v in (("follows", follows), ("follows_at", follows_at)):
        if v and c.get(k) != v:
            bad.append("%s = %r, expected %r" % (k, c.get(k), v))
        if not v and k in c:
            bad.append("%s = %r, expected none" % (k, c[k]))
    if c.get("after", "") != after:
        bad.append("after = %r, expected %r" % (c.get("after", ""), after))
try:
    got = open(upload, encoding="utf-8").read()
except OSError:
    got = ""
if uuids:
    sent = [json.loads(l).get("uuid") for l in got.splitlines() if l.strip()]
    if sent != uuids.split(","):
        bad.append("uploaded lines %r, expected %r" % (sent, uuids.split(",")))
elif got != open(tp + ".want", encoding="utf-8").read():
    bad.append("uploaded %r, expected %r" % (got[:300], open(tp + ".want", encoding="utf-8").read()[:300]))
copied = open(tp + ".copied").read().split() if os.path.exists(tp + ".copied") else []
leaked = [u for u in copied if '"uuid":"%s"' % u in got]
if leaked:
    bad.append("the upload holds the lines copied from the parent %r" % leaked)
print("; ".join(bad) or "ok")
PYLK
}

# cap_said: what the last hook printed on stdout, its lines joined by " | ".
cap_said(){ python3 -c 'import sys; print(" | ".join(open(sys.argv[1], encoding="utf-8").read().splitlines()))' "$TMP/cout"; }

# cap-took.py <payload file> -- cmd...: cmd with the payload on stdin; prints its
# exit status and the milliseconds it took.
cat >"$TMP/cap-took.py" <<'PYTK'
import subprocess, sys, time
t = time.monotonic()
with open(sys.argv[1], "rb") as i:
    rc = subprocess.run(sys.argv[3:], stdin=i, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode
print(rc, int((time.monotonic() - t) * 1000))
PYTK

# cap_log_lines: how many lines the worker log holds; cap_wait_log <n>: waits, 20 s
# at most, until it holds n.
cap_log_lines(){
  if [ -f "$chome/.local/state/blueprint/capture/worker.log" ]; then
    wc -l <"$chome/.local/state/blueprint/capture/worker.log" | tr -d ' '
  else
    echo 0
  fi
}
cap_wait_log(){
  i=0
  while [ "$( cap_log_lines )" -lt "$1" ] && [ "$i" -lt 200 ]; do
    i=$(( i + 1 ))
    sleep 0.1 2>/dev/null || sleep 1
  done
}
# cap_outcomes <n>: the outcomes of the worker log's last n lines, one a line.
cap_outcomes(){ python3 -c 'import json,sys; [print(json.loads(l).get("outcome", "")) for l in open(sys.argv[1]).read().splitlines()[-int(sys.argv[2]):]]' "$chome/.local/state/blueprint/capture/worker.log" "$1" 2>/dev/null; }
# cap_state: the worker's state dir.
cap_state(){ printf '%s' "$chome/.local/state/blueprint/capture"; }

# cap_segs <transcript> <after>: "ok" when the request log holds one capture per
# segment of the transcript's .segs, in order, each uploaded byte for byte
# (<upload>.<n>) under 1 MiB (one marked "over" may not be), on its branch (a blank one: no branch field, which
# CaptureConversation takes as none, module.yaml:239), its after the one before's
# last (the first's <after>), its last, lines, sha and size; else what differs.
cap_segs(){
  python3 - "$TMP/creq" "$TMP/cupload" "$1" "$2" <<'PYSS' 2>&1
import hashlib, json, os, sys
log, upload, tp, after = sys.argv[1:5]
reqs = [json.loads(l) for l in open(log) if l.strip()]
segs = json.load(open(tp + ".segs", encoding="utf-8"))
cap = [r["body"] for r in reqs if r["path"] == "/api/conversations/capture-conversation"]
bad = []
if len(cap) != len(segs):
    bad.append("%d captures %r, expected %d %r" % (
        len(cap), [(c.get("branch", "-"), c.get("lines"), c.get("after", ""), c.get("last")) for c in cap],
        len(segs), [(s["branch"] or "-", s["data"].count("\n"), s["last"]) for s in segs]))
prev = after
for n, (c, s) in enumerate(zip(cap, segs), 1):
    want = s["data"].encode("utf-8")
    try:
        got = open("%s.%d" % (upload, n), "rb").read()
    except OSError:
        got = None
    if got != want:
        at = next((i for i, (a, b) in enumerate(zip(got or b"", want)) if a != b), min(len(got or b""), len(want)))
        bad.append("segment %d uploaded %s bytes, expected %d, first difference at %d: %r for %r" % (
            n, len(got) if got is not None else "no", len(want), at, (got or b"")[at:at + 60], want[at:at + 60]))
    if got is not None and len(got) >= 1 << 20 and not s.get("over"):
        bad.append("segment %d is %d bytes, not under 1 MiB" % (n, len(got)))
    sha = hashlib.sha256(want).hexdigest()
    expect = {"repository": "github.com/acme/shop", "conversation": os.path.basename(tp)[:-len(".jsonl")],
              "after": prev, "last": s["last"], "lines": want.count(b"\n"), "sha": sha, "size": len(want)}
    for k, v in expect.items():
        if c.get(k, "") != v:
            bad.append("segment %d: %s = %r, expected %r" % (n, k, c.get(k, ""), v))
    if s["branch"] and c.get("branch") != s["branch"]:
        bad.append("segment %d: branch = %r, expected %r" % (n, c.get("branch"), s["branch"]))
    if not s["branch"] and "branch" in c:
        bad.append("segment %d: branch = %r, expected none" % (n, c["branch"]))
    prev = s["last"]
print("; ".join(bad) or "ok")
PYSS
}

# cap_clone <dir> <origin url>: a git clone's worktree with that origin.
cap_clone(){
  rm -rf "$1"
  mkdir -p "$1"
  env -u GIT_DIR -u GIT_WORK_TREE git -C "$1" init -q
  env -u GIT_DIR -u GIT_WORK_TREE git -C "$1" remote add origin "$2"
}

# The person's machine: a home where \`blueprint-pv4 login\` signed in to the stub
# (its one host), and a clone of acme/shop whose origin is
# git@github.com:acme/shop.git, in an interactive Claude Code
# (CLAUDE_CODE_ENTRYPOINT=cli; \`claude -p\` runs hooks with sdk-cli), with no
# capture setting of her own. Ambient Blueprint, Claude and git state is scrubbed
# so the verdict is not a property of who runs the suite.
capture_setup(){
  chome="$TMP/chome"; cwork="$TMP/cwork"
  rm -rf "$chome"
  mkdir -p "$chome/.config/blueprint-pv4"
  printf '{"hosts": {"http://127.0.0.1:%s": {"token": "pv4s_ana"}}}\n' "$CAPTURE_PORT" >"$chome/.config/blueprint-pv4/credentials.json"
  cap_clone "$cwork" git@github.com:acme/shop.git
}

# cap_env NAME=VALUE... -- command...: the command in the person's environment.
cap_env(){
  set -- HOME="$chome" CLAUDE_PROJECT_DIR="$cwork" CLAUDE_CODE_ENTRYPOINT=cli BLUEPRINT_CAPTURE_FOREGROUND=1 "$@"
  env -u BLUEPRINT_ACCESS_TOKEN -u BLUEPRINT_HOST_URL -u BLUEPRINT_CAPTURE -u BLUEPRINT_CAPTURE_REPOSITORY -u BLUEPRINT_CAPTURE_UPLOAD_BYTES -u XDG_STATE_HOME \
      -u CLAUDE_CONFIG_DIR -u GIT_DIR -u GIT_WORK_TREE -u CLAUDE_CODE_ENTRYPOINT "$@"
}

# capture_hook <event> <session id> <transcript> [NAME=VALUE...]: every script
# hooks.json declares for the event, under HOOK_SH, the payload on stdin (with
# $CAP_EXTRA, the event's own fields, appended when set), the
# request log emptied first; stdout, stderr and status in $TMP (status 'missing'
# when none is declared), and whatever it printed added to $TMP/cprinted
# (SessionStart's stdout excepted).
capture_hook(){
  ev=$1 sid=$2 tp=$3
  shift 3
  : >"$TMP/creq"; rm -f "$TMP/cupload" "$TMP/cupload".*
  : >"$TMP/cout"; : >"$TMP/cerr"; cstatus=0
  cscripts=$( capture_args "$ev" )
  if [ -z "$cscripts" ]; then cstatus=missing; return; fi
  for cscript in $cscripts; do
    printf '{"session_id":"%s","transcript_path":"%s","cwd":"%s","hook_event_name":"%s","stop_hook_active":false%s}' \
      "$sid" "$tp" "$cwork" "$ev" "${CAP_EXTRA:-}" |
      cap_env "$@" "$HOOK_SH" "$cscript" >>"$TMP/cout" 2>>"$TMP/cerr"
    crc=$?
    [ "$crc" -eq 0 ] || cstatus=$crc
  done
  # SessionStart's own lines (one when capture is failing or behind, once per
  # repository, once after a masked secret) are asserted by their own cases.
  if [ "$ev" = SessionStart ]; then cat "$TMP/cerr" >>"$TMP/cprinted"; else cat "$TMP/cout" "$TMP/cerr" >>"$TMP/cprinted"; fi
}

# capture_send [NAME=VALUE...] -- [blueprint-send args...]
capture_send(){
  cenv=''
  while [ $# -gt 0 ] && [ "$1" != -- ]; do cenv="$cenv $1"; shift; done
  [ $# -gt 0 ] && shift
  : >"$TMP/creq"; rm -f "$TMP/cupload" "$TMP/cupload".*
  # shellcheck disable=SC2086
  cap_env $cenv "$HOOK_SH" "$SEND_BIN" "$@" >"$TMP/cout" 2>"$TMP/cerr" </dev/null
  cstatus=$?
}

creq_paths(){ python3 -c 'import json,sys; print(" ".join(json.loads(l)["path"] for l in open(sys.argv[1]) if l.strip()))' "$TMP/creq"; }
# cap_outcome: the outcome the worker's last line in worker.log records.
cap_outcome(){ python3 -c 'import json,sys; print(json.loads(open(sys.argv[1]).read().splitlines()[-1]).get("outcome", ""))' "$chome/.local/state/blueprint/capture/worker.log" 2>/dev/null; }

CAP_ASKED='/api/conversations/captured-repositories'
CAP_PROGRESS='/api/conversations/capture-progress'
CAP_SENDS='/secret-check /documents/upload-grant /bucket /api/conversations/capture-conversation'
CAP_ALL="$CAP_ASKED $CAP_PROGRESS $CAP_SENDS"

# cap_sent <transcript> <after> [repository] [conversation] [thread] [agent type]:
# "ok" when the request log holds one capture of the transcript's .want: every
# request as Bearer pv4s_ana, the bucket given its .want byte for byte as
# text/plain, and a CaptureConversation body naming the repository
# (github.com/acme/shop), the conversation (the transcript's file name), the
# thread and agent_type (the main thread's: neither field), after,
# last = its .last, lines = its line count, branch feature/retries, the grant's
# object_url, the sha and size of the bytes, and no follows or follows_at; else
# what differs.
cap_sent(){
  python3 - "$TMP/creq" "$TMP/cupload" "$1" "$2" "${3:-github.com/acme/shop}" "${4:-$( basename "$1" .jsonl )}" "${5:-}" "${6:-}" <<'PYCS' 2>&1
import hashlib, json, sys
log, upload, tp, after, repository, conversation, thread, agent_type = sys.argv[1:9]
reqs = [json.loads(l) for l in open(log) if l.strip()]
want = open(tp + ".want", "rb").read()
last = open(tp + ".last").read()
bad = []
try:
    got = open(upload, "rb").read()
except OSError:
    got = None
if got != want:
    bad.append("uploaded %r, expected %r" % (got, want))
auth = sorted({r["auth"] for r in reqs if r["path"] != "/bucket"})
if auth != ["Bearer pv4s_ana"]:
    bad.append("auth %r, expected ['Bearer pv4s_ana']" % auth)
grant = [r["body"] for r in reqs if r["path"] == "/documents/upload-grant"]
sha = hashlib.sha256(want).hexdigest()
if grant != [{"sha": sha, "size": len(want), "type": "text/plain"}]:
    bad.append("grant %r" % grant)
bucket = [r for r in reqs if r["path"] == "/bucket"]
if [(b["file_type"], b["checksum_ok"]) for b in bucket] != [("text/plain", True)]:
    bad.append("bucket %r" % bucket)
cap = [r["body"] for r in reqs if r["path"] == "/api/conversations/capture-conversation"]
expect = {"repository": repository, "conversation": conversation, "last": last, "lines": want.count(b"\n"),
          "branch": "feature/retries", "sha": sha, "size": len(want)}
if len(cap) != 1:
    bad.append("captures %r, expected one" % cap)
else:
    c = cap[0]
    for k, v in expect.items():
        if c.get(k) != v:
            bad.append("%s = %r, expected %r" % (k, c.get(k), v))
    if not str(c.get("url", "")).endswith("/bucket/acme/" + sha):
        bad.append("url %r is not the grant's object_url" % c.get("url"))
    if c.get("after", "") != after:
        bad.append("after = %r, expected %r" % (c.get("after"), after))
    for k, v in (("thread", thread), ("agent_type", agent_type)):
        if c.get(k, "") != v or not v and k in c:
            bad.append("%s = %r, expected %s" % (k, c.get(k), repr(v) if v else "none (the main thread's)"))
    # A conversation no /clear or fork started follows none (design "The hook (plugin)").
    bad += ["%s = %r, expected none" % (k, c[k]) for k in ("follows", "follows_at") if k in c]
print("; ".join(bad) or "ok")
PYCS
}

# cap_query <path>: the query of the first request to path, as JSON.
cap_query(){ python3 -c 'import json,sys; print(json.dumps(next((json.loads(l).get("query") for l in open(sys.argv[1]) if l.strip() and json.loads(l)["path"] == sys.argv[2]), None), sort_keys=True))' "$TMP/creq" "$1"; }

if ! command -v python3 >/dev/null 2>&1 || ! command -v git >/dev/null 2>&1; then
  fail 'the capture cases need python3 and git' 'one is missing on this machine'
else
  start_capture_server
  if [ -z "$CAPTURE_PORT" ]; then
    fail 'the capture stub server starts' 'no port'
  else
    capture_setup
    : >"$TMP/cprinted"

    # ── Ana joins acme/shop, a repository Blueprint captures. She has set nothing. (F1, F2, F11) ──
    # At 10:02 she pastes a line of her .env file with a live Stripe key into a prompt.
    write_transcript "$TMP/claude-ana.jsonl" claude-ana stripe
    capture_hook Stop claude-ana "$TMP/claude-ana.jsonl"
    creqs=$( creq_paths )
    if [ "$cstatus" = 0 ] && [ "$creqs" = "$CAP_ALL" ] && [ ! -s "$TMP/cout" ] && [ ! -s "$TMP/cerr" ]; then
      pass 'Ana joins acme/shop, set nothing: her first Stop asks whether the repository is the organisation'"'"'s, where the thread stands, checks, takes the grant, uploads and captures, in that order, nobody asked'
    else
      fail 'Ana joins acme/shop, set nothing: her first Stop asks whether the repository is the organisation'"'"'s, where the thread stands, checks, takes the grant, uploads and captures, in that order, nobody asked' \
        "exit $cstatus; requests [$creqs]" "expected [$CAP_ALL]" "stdout: [$( cat "$TMP/cout" )] stderr: [$( cat "$TMP/cerr" )]"
    fi
    cq=$( cap_query "$CAP_ASKED" ) cp=$( cap_query "$CAP_PROGRESS" )
    if [ "$cq" = '{"repository": "github.com/acme/shop"}' ] && [ "$cp" = '{"conversation": "claude-ana", "repository": "github.com/acme/shop"}' ]; then
      pass 'Ana works in the company'"'"'s repository (origin git@github.com:acme/shop.git): Blueprint is asked about github.com/acme/shop, and where conversation claude-ana stands'
    else
      fail 'Ana works in the company'"'"'s repository (origin git@github.com:acme/shop.git): Blueprint is asked about github.com/acme/shop, and where conversation claude-ana stands' \
        "repository question $cq" "progress $cp"
    fi
    cverdict=$( cap_sent "$TMP/claude-ana.jsonl" '' )
    if [ "$cverdict" = ok ] && ! grep -q "$CAP_STRIPE" "$TMP/cupload" && grep -q '\[redacted: stripe-access-token\]' "$TMP/cupload"; then
      pass 'the uploaded object is the session'"'"'s whole uuid lines as written, the Stripe key masked as [redacted: stripe-access-token] and the image a marker; the capture is the main thread of github.com/acme/shop, after blank, last its last line'"'"'s uuid'
    else
      fail 'the uploaded object is the session'"'"'s whole uuid lines as written, the Stripe key masked as [redacted: stripe-access-token] and the image a marker; the capture is the main thread of github.com/acme/shop, after blank, last its last line'"'"'s uuid' \
        "$cverdict" "the key in the upload: $( grep -c "$CAP_STRIPE" "$TMP/cupload" 2>/dev/null )"
    fi
    ctext=$( python3 -c 'import json,sys; sys.stdout.buffer.write("".join(json.loads(l)["body"]["text"] for l in open(sys.argv[1]) if l.strip() and json.loads(l)["path"] == "/secret-check").encode("utf-8", "backslashreplace"))' "$TMP/creq" )
    case $ctext in
      *"$CAP_STRIPE"*'retry 3: 429'*'three is the gateway'*) cchecked=1 ;;
      *) cchecked=0 ;;
    esac
    case $ctext in *aW1n*|*'a line another session wrote'*) cchecked=0 ;; esac
    if [ "$cchecked" = 1 ]; then
      pass 'the secret check is given every string value of the lines it sends, and neither the image'"'"'s bytes nor another session'"'"'s line'
    else
      fail 'the secret check is given every string value of the lines it sends, and neither the image'"'"'s bytes nor another session'"'"'s line' "text: [$( printf '%.600s' "$ctext" )]"
    fi
    coutcome=$( cap_outcome )
    case $coutcome in
      'sent 5 lines'*'1 secret masked'*) pass 'the worker'"'"'s status line says what it sent and that a secret was masked' ;;
      *) fail 'the worker'"'"'s status line says what it sent and that a secret was masked' "outcome: [$coutcome]" ;;
    esac
    # She keeps working: every later turn is captured, from where the thread stands.
    write_transcript "$TMP/claude-ana.jsonl" claude-ana later
    capture_hook Stop claude-ana "$TMP/claude-ana.jsonl"
    creqs=$( creq_paths )
    cverdict=$( cap_sent "$TMP/claude-ana.jsonl" claude-ana-u5 )
    if [ "$cstatus" = 0 ] && [ "$creqs" = "$CAP_PROGRESS $CAP_SENDS" ] && [ "$cverdict" = ok ]; then
      pass 'Ana keeps working: her next turn is captured after line claude-ana-u5, the half line now whole, and Blueprint is not asked about the repository again this session'
    else
      fail 'Ana keeps working: her next turn is captured after line claude-ana-u5, the half line now whole, and Blueprint is not asked about the repository again this session' \
        "requests [$creqs], expected [$CAP_PROGRESS $CAP_SENDS]" "$cverdict"
    fi
    capture_hook Stop claude-ana "$TMP/claude-ana.jsonl"
    creqs=$( creq_paths )
    if [ "$cstatus" = 0 ] && [ "$creqs" = "$CAP_PROGRESS" ]; then
      pass 'a Stop with nothing new asks where the thread stands and sends nothing'
    else
      fail 'a Stop with nothing new asks where the thread stands and sends nothing' "requests [$creqs], expected [$CAP_PROGRESS]"
    fi

    # ── Ana's turn started a subagent (F7): it is a thread of the same conversation ──
    # The subagent (agent a1b2, an Explore agent) wrote 40 lines to its own
    # transcript, and two lines of another session sit among them; the main
    # thread has nothing new. SubagentStop runs with the payload Claude Code gives it.
    csub="$TMP/claude-ana/subagents/agent-a1b2.jsonl"
    write_subagent "$TMP/claude-ana.jsonl" a1b2 40 Explore
    CAP_EXTRA=',"agent_id":"a1b2","agent_type":"Explore","agent_transcript_path":"'"$csub"'"'
    capture_hook SubagentStop claude-ana "$TMP/claude-ana.jsonl"
    CAP_EXTRA=''
    creqs=$( creq_paths ) cverdict=$( cap_sent "$csub" '' github.com/acme/shop claude-ana a1b2 Explore )
    cbodies=$( python3 -c 'import json,sys; print(" ".join("%s/%s/%s/%s" % (b.get("conversation"), b.get("thread", "-"), b.get("agent_type", "-"), b.get("lines")) for b in (json.loads(l)["body"] for l in open(sys.argv[1]) if l.strip() and json.loads(l)["path"].endswith("capture-conversation"))))' "$TMP/creq" )
    if [ "$cstatus" = 0 ] && [ "$creqs" = "$CAP_PROGRESS $CAP_SENDS" ] && [ "$cbodies" = 'claude-ana/a1b2/Explore/40' ] && [ "$cverdict" = ok ] \
       && [ ! -s "$TMP/cout" ] && [ ! -s "$TMP/cerr" ]; then
      pass 'a subagent finishes in the middle of Ana'"'"'s turn: SubagentStop captures its 40 lines as thread a1b2 (agent_type Explore) of conversation claude-ana, and sends no body for the main thread, which has nothing new'
    else
      fail 'a subagent finishes in the middle of Ana'"'"'s turn: SubagentStop captures its 40 lines as thread a1b2 (agent_type Explore) of conversation claude-ana, and sends no body for the main thread, which has nothing new' \
        "exit $cstatus; requests [$creqs], expected [$CAP_PROGRESS $CAP_SENDS]" "capture bodies [$cbodies], expected [claude-ana/a1b2/Explore/40]" "$cverdict"
    fi
    if [ -s "$TMP/cupload" ] && ! grep -q 'claude-elsewhere' "$TMP/cupload" && [ "$( wc -l <"$TMP/cupload" | tr -d ' ' )" = 40 ]; then
      pass 'the two lines of another session in the subagent'"'"'s file are not in the uploaded object, and the capture'"'"'s 40 lines leave them out'
    else
      fail 'the two lines of another session in the subagent'"'"'s file are not in the uploaded object, and the capture'"'"'s 40 lines leave them out' \
        "lines of claude-elsewhere uploaded: $( grep -c claude-elsewhere "$TMP/cupload" 2>/dev/null ); upload lines: $( wc -l 2>/dev/null <"$TMP/cupload" )"
    fi
    coutcome=$( cap_outcome )
    case $coutcome in
      'nothing new in claude-ana; sent 40 lines of claude-ana'"'"'s thread a1b2'*) pass 'the worker'"'"'s status line says the main thread had nothing new and the thread a1b2 sent 40 lines' ;;
      *) fail 'the worker'"'"'s status line says the main thread had nothing new and the thread a1b2 sent 40 lines' "outcome: [$coutcome]" ;;
    esac
    # On every other wake too: the subagent wrote 2 more lines, and a second one
    # (c3d4, no meta file) 3; Ana's Stop sends each thread from where it stands.
    write_subagent "$TMP/claude-ana.jsonl" a1b2 2
    write_subagent "$TMP/claude-ana.jsonl" c3d4 3
    capture_hook Stop claude-ana "$TMP/claude-ana.jsonl"
    creqs=$( creq_paths )
    cbodies=$( python3 -c 'import json,sys; print(" ".join("%s/%s/%s/%s/%s" % (b.get("thread", "-"), b.get("agent_type", "-"), b.get("after", "-"), b.get("last"), b.get("lines")) for b in (json.loads(l)["body"] for l in open(sys.argv[1]) if l.strip() and json.loads(l)["path"].endswith("capture-conversation"))))' "$TMP/creq" )
    if [ "$cstatus" = 0 ] && [ "$creqs" = "$CAP_PROGRESS $CAP_SENDS $CAP_SENDS" ] && [ "$cbodies" = 'a1b2/Explore/a1b2-s40/a1b2-s42/2 c3d4/-/-/c3d4-s3/3' ]; then
      pass 'a Stop also sends each subagent'"'"'s new lines from where its thread stands (a1b2 after a1b2-s40), a subagent with no meta file with no agent_type, and nothing for the main thread'
    else
      fail 'a Stop also sends each subagent'"'"'s new lines from where its thread stands (a1b2 after a1b2-s40), a subagent with no meta file with no agent_type, and nothing for the main thread' \
        "exit $cstatus; requests [$creqs]" "capture bodies [$cbodies], expected [a1b2/Explore/a1b2-s40/a1b2-s42/2 c3d4/-/-/c3d4-s3/3]"
    fi
    coutcome=$( cap_outcome )
    case $coutcome in
      'nothing new in claude-ana; sent 2 lines of claude-ana'"'"'s thread a1b2 '*'; sent 3 lines of claude-ana'"'"'s thread c3d4 '*) pass 'the status line names the main thread (nothing new), then each thread sent, in name order' ;;
      *) fail 'the status line names the main thread (nothing new), then each thread sent, in name order' "outcome: [$coutcome]" ;;
    esac
    # Claude Code's own agents fire SubagentStop with a path that never exists (D5).
    CAP_EXTRA=',"agent_id":"aside","agent_type":"","agent_transcript_path":"'"$TMP/claude-ana/subagents/agent-aside.jsonl"'"'
    capture_hook SubagentStop claude-ana "$TMP/claude-ana.jsonl"
    CAP_EXTRA=''
    creqs=$( creq_paths )
    if [ "$cstatus" = 0 ] && [ "$creqs" = "$CAP_PROGRESS" ] && [ ! -s "$TMP/cout" ] && [ ! -s "$TMP/cerr" ]; then
      pass 'a SubagentStop whose agent transcript never exists, with nothing new in any thread, asks where the threads stand and sends nothing'
    else
      fail 'a SubagentStop whose agent transcript never exists, with nothing new in any thread, asks where the threads stand and sends nothing' "exit $cstatus; requests [$creqs], expected [$CAP_PROGRESS]"
    fi
    # One thread fails alone, and /blueprint-send says which and exits 1: the
    # secret check is down while only a1b2 has a new line.
    write_subagent "$TMP/claude-ana.jsonl" a1b2 1
    : >"$TMP/creq.fail"
    capture_send -- --transcript "$TMP/claude-ana.jsonl"
    rm -f "$TMP/creq.fail"
    creqs=$( creq_paths ) cout=$( head -n 1 "$TMP/cout" ) clines=$( wc -l <"$TMP/cout" | tr -d ' ' )
    case $( sed -n 2p "$TMP/cout" ) in
      "blueprint-send: status: capture of github.com/acme/shop is failing: the last "*" failed, the first at "*" (nothing new in claude-ana; claude-ana's thread a1b2: the secret check answered 500; nothing was sent); "*" masked in all") cstat=1 ;;
      *) cstat=0 ;;
    esac
    if [ "$cstatus" = 1 ] && [ "$creqs" = "$CAP_PROGRESS /secret-check" ] && [ "$clines" = 2 ] && [ "$cstat" = 1 ] \
       && [ "$cout" = "blueprint-send: nothing new in claude-ana; claude-ana's thread a1b2: the secret check answered 500; nothing was sent" ]; then
      pass 'blueprint-send sends the threads too: with the secret check down for thread a1b2 alone it exits 1 and its line names the thread that failed'
    else
      fail 'blueprint-send sends the threads too: with the secret check down for thread a1b2 alone it exits 1 and its line names the thread that failed' "exit $cstatus; requests [$creqs]" "stdout ($clines lines, expected the line and the status): [$( cat "$TMP/cout" )]"
    fi
    # A thread whose line Blueprint stands at is gone from its file fails, and the
    # thread after it is still sent.
    cp "$csub" "$TMP/csub.keep"
    head -n 5 "$TMP/csub.keep" >"$csub"
    write_subagent "$TMP/claude-ana.jsonl" c3d4 1
    capture_send -- --transcript "$TMP/claude-ana.jsonl"
    cp "$TMP/csub.keep" "$csub"
    cout=$( cat "$TMP/cout" )
    cbodies=$( python3 -c 'import json,sys; print(" ".join("%s/%s/%s" % (b.get("thread", "-"), b.get("after", "-"), b.get("last")) for b in (json.loads(l)["body"] for l in open(sys.argv[1]) if l.strip() and json.loads(l)["path"].endswith("capture-conversation"))))' "$TMP/creq" )
    case $cout in
      "blueprint-send: nothing new in claude-ana; Blueprint has captured claude-ana's thread a1b2 through line a1b2-s42, which the transcript does not hold; nothing was sent; sent 1 lines of claude-ana's thread c3d4 "*) csaid=1 ;;
      *) csaid=0 ;;
    esac
    if [ "$cstatus" = 1 ] && [ "$csaid" = 1 ] && [ "$cbodies" = 'c3d4/c3d4-s3/c3d4-s4' ]; then
      pass 'a thread whose captured line is gone from its file is not sent and says so, and the thread after it is still captured (c3d4 after c3d4-s3)'
    else
      fail 'a thread whose captured line is gone from its file is not sent and says so, and the thread after it is still captured (c3d4 after c3d4-s3)' "exit $cstatus; capture bodies [$cbodies]" "stdout: [$cout]"
    fi

    # Blueprint stops answering partway through: Cleo's main thread is captured,
    # then the capture of her subagent's thread aa gets no answer. The line keeps
    # what was sent, names the thread that failed, and stops there: thread zz,
    # after it, is not sent and waits for the next wake.
    write_transcript "$TMP/claude-cleo.jsonl" claude-cleo plain
    write_subagent "$TMP/claude-cleo.jsonl" aa 1
    write_subagent "$TMP/claude-cleo.jsonl" zz 1
    printf 'aa\n' >"$TMP/creq.drop"
    capture_hook Stop claude-cleo "$TMP/claude-cleo.jsonl"
    rm -f "$TMP/creq.drop"
    cbodies=$( python3 -c 'import json,sys; print(" ".join("%s/%s" % (b.get("thread", "-"), b.get("lines")) for b in (json.loads(l)["body"] for l in open(sys.argv[1]) if l.strip() and json.loads(l)["path"].endswith("capture-conversation"))))' "$TMP/creq" )
    coutcome=$( cap_outcome )
    case $coutcome in
      "sent 5 lines of claude-cleo to Blueprint's capture of github.com/acme/shop; 0 secrets masked; claude-cleo's thread aa: Blueprint is unreachable at http://127.0.0.1:$CAPTURE_PORT ("*"); nothing was captured; the 1 thread after it was not sent") csaid=1 ;;
      *) csaid=0 ;;
    esac
    if [ "$cstatus" = 0 ] && [ "$cbodies" = '-/5 aa/1' ] && [ "$csaid" = 1 ] && [ ! -s "$TMP/cout" ] && [ ! -s "$TMP/cerr" ]; then
      pass 'Blueprint stops answering at subagent thread aa: the status line keeps the main thread'"'"'s 5 lines sent, names thread aa as unreachable, and thread zz after it is not sent (no capture body) and is counted as not sent'
    else
      fail 'Blueprint stops answering at subagent thread aa: the status line keeps the main thread'"'"'s 5 lines sent, names thread aa as unreachable, and thread zz after it is not sent (no capture body) and is counted as not sent' \
        "exit $cstatus; capture bodies [$cbodies], expected [-/5 aa/1]" "outcome: [$coutcome]"
    fi

    # ── Bruno set BLUEPRINT_CAPTURE to off (F1): his own switch stops it ──
    write_transcript "$TMP/claude-bruno.jsonl" claude-bruno stripe
    cbad=''
    for ev in UserPromptSubmit Stop SubagentStop SessionEnd SessionStart; do
      capture_hook "$ev" claude-bruno "$TMP/claude-bruno.jsonl" BLUEPRINT_CAPTURE=off
      creqs=$( creq_paths )
      [ "$cstatus" = 0 ] && [ -z "$creqs" ] && [ ! -s "$TMP/cout" ] && [ ! -s "$TMP/cerr" ] || cbad="$cbad $ev:[$cstatus;$creqs]"
    done
    if [ -z "$cbad" ]; then
      pass 'Bruno set BLUEPRINT_CAPTURE=off: on every event nothing is sent, no secret check, no upload, no capture, and nothing is printed'
    else
      fail 'Bruno set BLUEPRINT_CAPTURE=off: on every event nothing is sent, no secret check, no upload, no capture, and nothing is printed' "$cbad"
    fi
    cbad=''

    # ── Ana opens a personal project in the same Claude Code (F11): nothing leaves the laptop ──
    cdots="$TMP/cdots"
    cap_clone "$cdots" git@github.com:ana/dotfiles.git
    write_transcript "$TMP/claude-dots.jsonl" claude-dots stripe
    capture_hook Stop claude-dots "$TMP/claude-dots.jsonl" CLAUDE_PROJECT_DIR="$cdots"
    creqs=$( creq_paths ) cq=$( cap_query "$CAP_ASKED" )
    capture_hook Stop claude-dots "$TMP/claude-dots.jsonl" CLAUDE_PROJECT_DIR="$cdots"
    creqs2=$( creq_paths )
    if [ "$creqs" = "$CAP_ASKED" ] && [ "$cq" = '{"repository": "github.com/ana/dotfiles"}' ] && [ -z "$creqs2" ] && [ ! -e "$TMP/cupload" ]; then
      pass 'Ana'"'"'s personal project (github.com/ana/dotfiles): the request log holds the repository question only, no secret check, no upload, no capture; the next Stop of the session asks nothing'
    else
      fail 'Ana'"'"'s personal project (github.com/ana/dotfiles): the request log holds the repository question only, no secret check, no upload, no capture; the next Stop of the session asks nothing' \
        "first Stop: [$creqs] about $cq, expected [$CAP_ASKED] about github.com/ana/dotfiles" "second Stop: [$creqs2], expected none"
    fi
    # The answer kept for the session is the repository's: the same session in acme/shop is asked again.
    capture_hook Stop claude-dots "$TMP/claude-dots.jsonl"
    creqs=$( creq_paths ) cq=$( cap_query "$CAP_ASKED" )
    if [ "$creqs" = "$CAP_ALL" ] && [ "$cq" = '{"repository": "github.com/acme/shop"}' ]; then
      pass 'the same session in a clone of acme/shop asks about github.com/acme/shop and is captured'
    else
      fail 'the same session in a clone of acme/shop asks about github.com/acme/shop and is captured' "requests [$creqs] about $cq"
    fi

    # ── The repository is named from origin, as Blueprint's reponame.Plain names it ──
    cssh="$TMP/cssh"
    cap_clone "$cssh" ssh://git@git.acme.test:2222/acme/shop.git
    write_transcript "$TMP/claude-ssh.jsonl" claude-ssh plain
    capture_hook Stop claude-ssh "$TMP/claude-ssh.jsonl" CLAUDE_PROJECT_DIR="$cssh"
    cq=$( cap_query "$CAP_ASKED" )
    cverdict=$( cap_sent "$TMP/claude-ssh.jsonl" '' git.acme.test/acme/shop )
    if [ "$cq" = '{"repository": "git.acme.test/acme/shop"}' ] && [ "$cverdict" = ok ]; then
      pass 'origin ssh://git@git.acme.test:2222/acme/shop.git: Blueprint is asked about git.acme.test/acme/shop (the port dropped), and the turn is captured under it'
    else
      fail 'origin ssh://git@git.acme.test:2222/acme/shop.git: Blueprint is asked about git.acme.test/acme/shop (the port dropped), and the turn is captured under it' "asked about $cq" "$cverdict"
    fi
    cvec=$( python3 - "$CAPTURE_PY" "$CAP_VECTORS" <<'PYVEC' 2>&1
import hashlib, importlib.machinery, importlib.util, json, sys
sys.dont_write_bytecode = True
raw = open(sys.argv[2], "rb").read()
if hashlib.sha256(raw).hexdigest() != "943d5174937b508c1f33fa8223a8d96311816b532def9bfba6606557ace54f66":
    print("the vectors' sha256 is %s, not the server's: copy blueprint-pv4 reponame/testdata/plain_repository.json again" % hashlib.sha256(raw).hexdigest()); sys.exit()
loader = importlib.machinery.SourceFileLoader("blueprint_capture", sys.argv[1])
mod = importlib.util.module_from_spec(importlib.util.spec_from_loader("blueprint_capture", loader))
loader.exec_module(mod)
plain = json.loads(raw)["plain"]
bad = ["%r -> %r, expected %r" % (v["remote"], mod.repository_of(v["remote"]), v["repository"]) for v in plain if mod.repository_of(v["remote"]) != v["repository"]]
print("; ".join(bad) or "ok %d" % len(plain))
PYVEC
)
    if [ "$cvec" = 'ok 18' ]; then
      pass 'the capture names a repository as the server'"'"'s shared repository-name table says (a byte-identical copy, sha256 943d5174)'
    else
      fail 'the capture names a repository as the server'"'"'s shared repository-name table says (a byte-identical copy, sha256 943d5174)' "$cvec"
    fi

    # A clone with no origin remote names no repository: nothing is sent.
    cnoorigin="$TMP/cnoorigin"
    rm -rf "$cnoorigin"; mkdir -p "$cnoorigin"; env -u GIT_DIR -u GIT_WORK_TREE git -C "$cnoorigin" init -q
    write_transcript "$TMP/claude-noorigin.jsonl" claude-noorigin plain
    capture_hook Stop claude-noorigin "$TMP/claude-noorigin.jsonl" CLAUDE_PROJECT_DIR="$cnoorigin"
    creqs=$( creq_paths ) coutcome=$( cap_outcome )
    if [ "$cstatus" = 0 ] && [ -z "$creqs" ] && [ "$coutcome" = 'this clone has no origin remote; nothing was sent' ]; then
      pass 'a clone with no origin remote: nothing is sent, and the status says so'
    else
      fail 'a clone with no origin remote: nothing is sent, and the status says so' "requests [$creqs]; outcome: [$coutcome]"
    fi

    # ── Nothing is uploaded unchecked (concern C4) ──
    write_transcript "$TMP/claude-down.jsonl" claude-down stripe
    : >"$TMP/creq.fail"
    capture_hook Stop claude-down "$TMP/claude-down.jsonl"
    rm -f "$TMP/creq.fail"
    creqs=$( creq_paths ) coutcome=$( cap_outcome )
    case $coutcome in *'secret check answered 500'*) csaid=1 ;; *) csaid=0 ;; esac
    if [ "$cstatus" = 0 ] && [ "$creqs" = "$CAP_ASKED $CAP_PROGRESS /secret-check" ] && [ "$csaid" = 1 ] && [ ! -s "$TMP/cout" ] && [ ! -s "$TMP/cerr" ]; then
      pass 'the secret check answers 500: no grant, upload or capture is requested, and the status says the check failed'
    else
      fail 'the secret check answers 500: no grant, upload or capture is requested, and the status says the check failed' \
        "requests [$creqs], expected [$CAP_ASKED $CAP_PROGRESS /secret-check]" "outcome: [$coutcome]"
    fi

    # ── Values over 1 MiB are checked in pieces, spans mapped back (concern C4) ──
    # cap_checks: "<n> <largest body in bytes>" of the /secret-check requests logged.
    cap_checks(){ python3 -c 'import json,sys; b=[json.loads(l)["bytes"] for l in open(sys.argv[1]) if l.strip() and json.loads(l)["path"] == "/secret-check"]; print(len(b), max(b or [0]))' "$TMP/creq"; }
    write_large "$TMP/claude-big.jsonl" claude-big big
    capture_hook Stop claude-big "$TMP/claude-big.jsonl"
    cchecks=$( cap_checks ) cverdict=$( cap_sent "$TMP/claude-big.jsonl" '' )
    if [ "$cstatus" = 0 ] && [ "${cchecks%% *}" -ge 2 ] && [ "${cchecks#* }" -lt 1048576 ] && [ "$cverdict" = ok ] && ! grep -q "$CAP_STRIPE" "$TMP/cupload"; then
      pass 'string values over 900 KB are checked in pieces, each request under 1 MiB, and a key in a later piece is masked in the upload'
    else
      fail 'string values over 900 KB are checked in pieces, each request under 1 MiB, and a key in a later piece is masked in the upload' \
        "secret checks, largest body: [$cchecks] (expected >= 2, < 1048576)" "$( printf '%.600s' "$cverdict" )"
    fi
    write_large "$TMP/claude-pem.jsonl" claude-pem pem
    capture_hook Stop claude-pem "$TMP/claude-pem.jsonl"
    cchecks=$( cap_checks ) cverdict=$( cap_sent "$TMP/claude-pem.jsonl" '' )
    if [ "$cstatus" = 0 ] && [ "${cchecks%% *}" -ge 2 ] && [ "$cverdict" = ok ] && ! grep -q PEMBODY "$TMP/cupload"; then
      pass 'a private key across the first piece'"'"'s cut is masked: the pieces overlap'
    else
      fail 'a private key across the first piece'"'"'s cut is masked: the pieces overlap' \
        "secret checks [$cchecks]; key body lines uploaded: $( grep -o 'PEMBODY[0-9]*' "$TMP/cupload" 2>/dev/null | wc -l | tr -d ' ' ) (expected 0)" "$( printf '%.300s' "$cverdict" )"
    fi
    write_large "$TMP/claude-overlap.jsonl" claude-overlap overlap
    capture_hook Stop claude-overlap "$TMP/claude-overlap.jsonl"
    cverdict=$( cap_sent "$TMP/claude-overlap.jsonl" '' )
    if [ "$cstatus" = 0 ] && [ "$cverdict" = ok ] && ! grep -q 'real0key0' "$TMP/cupload"; then
      pass 'two rules'"'"' overlapping spans are masked to the furthest end: no tail of the key is uploaded'
    else
      fail 'two rules'"'"' overlapping spans are masked to the furthest end: no tail of the key is uploaded' \
        "uploaded: [$( grep -o 'set .\{0,80\} in the env' "$TMP/cupload" 2>/dev/null )] (expected [set [redacted: generic-api-key] in the env])" "$cverdict"
    fi

    # ── One segment per branch, each under 1 MiB (forks CAH-1-F10, F12) ──
    # Ana switches branch in the middle of a session.
    write_segments "$TMP/claude-switch.jsonl" claude-switch switch
    capture_hook Stop claude-switch "$TMP/claude-switch.jsonl"
    cverdict=$( cap_segs "$TMP/claude-switch.jsonl" '' )
    if [ "$cstatus" = 0 ] && [ "$cverdict" = ok ]; then
      pass 'Ana switches branch in the middle of a session: two segments are captured, one on fix/login holding the first two turns, one on main holding the third, after it'
    else
      fail 'Ana switches branch in the middle of a session: two segments are captured, one on fix/login holding the first two turns, one on main holding the third, after it' \
        "exit $cstatus" "$( printf '%.900s' "$cverdict" )"
    fi
    # Ana works on a detached HEAD: her lines name HEAD or no branch, and git is on
    # none. The control: in a clone on fix/fallback the lines naming no branch take
    # it, and the HEAD line still has none: git's branch now is not the one it was
    # written on (fork CAH-1-F12).
    cdetached="$TMP/cdetached" cfallback="$TMP/cfallback"
    cap_clone "$cdetached" git@github.com:acme/shop.git
    cap_clone "$cfallback" git@github.com:acme/shop.git
    ctree=$( env -u GIT_DIR -u GIT_WORK_TREE git -C "$cdetached" mktree </dev/null )
    ccommit=$( env -u GIT_DIR -u GIT_WORK_TREE GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
      GIT_AUTHOR_NAME=Ana GIT_AUTHOR_EMAIL=ana@acme.test GIT_COMMITTER_NAME=Ana GIT_COMMITTER_EMAIL=ana@acme.test \
      git -C "$cdetached" commit-tree "$ctree" -m start )
    env -u GIT_DIR -u GIT_WORK_TREE git -C "$cdetached" update-ref --no-deref HEAD "$ccommit"
    env -u GIT_DIR -u GIT_WORK_TREE git -C "$cfallback" symbolic-ref HEAD refs/heads/fix/fallback
    write_segments "$TMP/claude-detached.jsonl" claude-detached nobranch ''
    capture_hook Stop claude-detached "$TMP/claude-detached.jsonl" CLAUDE_PROJECT_DIR="$cdetached"
    cverdict=$( cap_segs "$TMP/claude-detached.jsonl" '' ) cdstatus=$cstatus
    write_segments "$TMP/claude-fallback.jsonl" claude-fallback nobranch fix/fallback
    capture_hook Stop claude-fallback "$TMP/claude-fallback.jsonl" CLAUDE_PROJECT_DIR="$cfallback"
    cfallbackv=$( cap_segs "$TMP/claude-fallback.jsonl" '' )
    chead=$( env -u GIT_DIR -u GIT_WORK_TREE git -C "$cdetached" symbolic-ref -q HEAD )
    if [ "$cdstatus" = 0 ] && [ "$cverdict" = ok ] && [ -z "$chead" ] && [ "$cstatus" = 0 ] && [ "$cfallbackv" = ok ]; then
      pass 'Ana works on a detached HEAD: lines naming HEAD or no branch are one segment, captured with no branch field, so no branch is tracked; in a clone on fix/fallback the HEAD line is still captured with none, the lines naming none on fix/fallback'
    else
      fail 'Ana works on a detached HEAD: lines naming HEAD or no branch are one segment, captured with no branch field, so no branch is tracked; in a clone on fix/fallback the HEAD line is still captured with none, the lines naming none on fix/fallback' \
        "detached (exit $cdstatus; HEAD -> [$chead]): $( printf '%.600s' "$cverdict" )" "on fix/fallback (exit $cstatus): $( printf '%.600s' "$cfallbackv" )"
    fi
    # A long turn is cut under the cap.
    write_segments "$TMP/claude-long.jsonl" claude-long long
    capture_hook Stop claude-long "$TMP/claude-long.jsonl"
    cverdict=$( cap_segs "$TMP/claude-long.jsonl" '' )
    csizes=$( for f in "$TMP"/cupload.[0-9]*; do [ -f "$f" ] && wc -c <"$f" | tr -d ' '; done | tr '\n' ' ' )
    if [ "$cstatus" = 0 ] && [ "$cverdict" = ok ]; then
      pass "a 2.5 MiB stretch of lines, none over 1 MiB, is captured as three segments in order, each under 1 MiB, each after the one before's last (bytes: $csizes)"
    else
      fail "a 2.5 MiB stretch of lines, none over 1 MiB, is captured as three segments in order, each under 1 MiB, each after the one before's last" \
        "uploads (bytes): [$csizes]" "$( printf '%.900s' "$cverdict" )"
    fi
    # One value too large becomes a marker.
    write_segments "$TMP/claude-huge.jsonl" claude-huge huge
    capture_hook Stop claude-huge "$TMP/claude-huge.jsonl"
    cverdict=$( cap_segs "$TMP/claude-huge.jsonl" '' )
    if [ "$cstatus" = 0 ] && [ "$cverdict" = ok ] && ! grep -q "$( printf '\303\251\303\251\303\251\303\251' )" "$TMP/cupload"; then
      pass 'a 1.5 MiB tool result in one line is stored as [too large: 1572864 bytes], the rest of the line as written, in one segment'
    else
      fail 'a 1.5 MiB tool result in one line is stored as [too large: 1572864 bytes], the rest of the line as written, in one segment' \
        "exit $cstatus" "$( printf '%.900s' "$cverdict" )"
    fi
    # A line over 1 MiB that is mostly numbers: its uuid, sessionId, gitBranch and
    # small values are kept, so it is captured on its branch, last its own uuid, and
    # the next send finds that line.
    cdense=7f3c9a2e-4b1d-4e8a-9c5f-2d6b8e1a0f37
    write_segments "$TMP/$cdense.jsonl" "$cdense" dense
    capture_hook Stop "$cdense" "$TMP/$cdense.jsonl"
    cverdict=$( cap_segs "$TMP/$cdense.jsonl" '' ) cdstatus=$cstatus
    capture_hook Stop "$cdense" "$TMP/$cdense.jsonl"
    creqs=$( creq_paths ) coutcome=$( cap_outcome )
    if [ "$cdstatus" = 0 ] && [ "$cverdict" = ok ] && [ "$cstatus" = 0 ] && [ "$creqs" = "$CAP_PROGRESS" ] && [ "$coutcome" = "nothing new in $cdense" ]; then
      pass 'a line over 1 MiB of numbers is sent as written, alone, on its branch, last its own uuid, and the next send of the same transcript has nothing new'
    else
      fail 'a line over 1 MiB of numbers is sent as written, alone, on its branch, last its own uuid, and the next send of the same transcript has nothing new' \
        "first send (exit $cdstatus): $( printf '%.900s' "$cverdict" )" "second send (exit $cstatus): requests [$creqs], outcome [$coutcome], expected [$CAP_PROGRESS] and [nothing new in $cdense]"
    fi

    # ── Where Blueprint's last line is not in the transcript, nothing is sent ──
    write_transcript "$TMP/claude-lost.jsonl" claude-lost plain
    printf '{"claude-lost": "claude-lost-u99"}\n' >"$TMP/creq.seed"
    capture_hook Stop claude-lost "$TMP/claude-lost.jsonl"
    rm -f "$TMP/creq.seed"
    creqs=$( creq_paths ) coutcome=$( cap_outcome )
    case $coutcome in *claude-lost-u99*) csaid=1 ;; *) csaid=0 ;; esac
    if [ "$creqs" = "$CAP_ASKED $CAP_PROGRESS" ] && [ "$csaid" = 1 ]; then
      pass 'Blueprint stands at a line the transcript does not hold: nothing is checked or sent, and the status names the line'
    else
      fail 'Blueprint stands at a line the transcript does not hold: nothing is checked or sent, and the status names the line' "requests [$creqs]; outcome: [$coutcome]"
    fi
    cstatusf=$( python3 - "$( cap_state )/status/claude-lost.json" "$coutcome" <<'PYSF' 2>&1
import json, re, sys
try:
    s = json.load(open(sys.argv[1]))
except OSError:
    s = {}
want = {"conversation": "claude-lost", "repository": "github.com/acme/shop", "failed": True, "outcome": sys.argv[2],
        "diverged": {"": "claude-lost-u99"}}
ok = {k: s.get(k) for k in want} == want and re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", s.get("at", "")) and sorted(s) == sorted(list(want) + ["at"])
print("ok" if ok else "status %r" % s)
PYSF
)
    if [ "$cstatusf" = ok ]; then
      pass 'Blueprint'"'"'s line not in the file: the status file marks the main thread diverged at claude-lost-u99, failed, with the outcome'
    else
      fail 'Blueprint'"'"'s line not in the file: the status file marks the main thread diverged at claude-lost-u99, failed, with the outcome' "$cstatusf"
    fi

    # ── Who is captured: lanes and claude -p are; Blueprint's own worktrees are not ──
    write_transcript "$TMP/claude-lane.jsonl" claude-lane plain
    mkdir -p "$cwork/.work"; : >"$cwork/.work/lane.yaml"
    capture_hook Stop claude-lane "$TMP/claude-lane.jsonl"
    clane=$( creq_paths ) clanev=$( cap_sent "$TMP/claude-lane.jsonl" '' )
    rm -rf "$cwork/.work"
    write_transcript "$TMP/claude-headless.jsonl" claude-headless plain
    capture_hook Stop claude-headless "$TMP/claude-headless.jsonl" CLAUDE_CODE_ENTRYPOINT=sdk-cli
    cheadless=$( creq_paths )
    cstew="$TMP/shop.blueprint-worktrees/s-9"
    cap_clone "$cstew" git@github.com:acme/shop.git
    write_transcript "$TMP/claude-steward.jsonl" claude-steward plain
    capture_hook Stop claude-steward "$TMP/claude-steward.jsonl" CLAUDE_PROJECT_DIR="$cstew"
    csteward=$( creq_paths )
    if [ "$clane" = "$CAP_ALL" ] && [ "$clanev" = ok ] && [ "$cheadless" = "$CAP_ALL" ] && [ -z "$csteward" ]; then
      pass 'a lane (.work/lane.yaml) and claude -p (sdk-cli) are captured; a Steward design run (*.blueprint-worktrees/*) sends nothing'
    else
      fail 'a lane (.work/lane.yaml) and claude -p (sdk-cli) are captured; a Steward design run (*.blueprint-worktrees/*) sends nothing' \
        "lane [$clane] $clanev" "claude -p [$cheadless]" "design run [$csteward], expected none"
    fi

    # ── The login: the host and token blueprint-pv4 login keeps, else the records, else none ──
    write_transcript "$TMP/claude-nosign.jsonl" claude-nosign plain
    capture_hook Stop claude-nosign "$TMP/claude-nosign.jsonl" HOME="$TMP/chome-none" BLUEPRINT_HOST_URL="http://127.0.0.1:$CAPTURE_PORT"
    cnotoken=$( creq_paths ) cnotokenout=$( tail -n 1 "$TMP/chome-none/.local/state/blueprint/capture/worker.log" 2>/dev/null )
    capture_hook Stop claude-nosign "$TMP/claude-nosign.jsonl" HOME="$TMP/chome-none"
    cnohost=$( creq_paths ) cnohostout=$( tail -n 1 "$TMP/chome-none/.local/state/blueprint/capture/worker.log" 2>/dev/null )
    case "$cnotokenout|$cnohostout" in *'blueprint-pv4 login --host http://127.0.0.1:'*'|'*'blueprint-pv4 login'*) csaid=1 ;; *) csaid=0 ;; esac
    if [ -z "$cnotoken" ] && [ -z "$cnohost" ] && [ "$csaid" = 1 ] && [ "$cstatus" = 0 ] && [ ! -s "$TMP/cout" ] && [ ! -s "$TMP/cerr" ]; then
      pass 'no token, and no login at all: silent, nothing sent, and the status is one line naming blueprint-pv4 login'
    else
      fail 'no token, and no login at all: silent, nothing sent, and the status is one line naming blueprint-pv4 login' \
        "requests [$cnotoken] [$cnohost]" "status: [$cnotokenout] [$cnohostout]"
    fi
    # Two sign-ins and nothing naming one: nothing is sent, and the status line names
    # both hosts and the ways to choose, not "no Blueprint login" (2026-12-20: a dead
    # throwaway host beside the real one read as no login at all).
    mkdir -p "$TMP/chome-two/.config/blueprint-pv4"
    printf '{"hosts": {"http://127.0.0.1:%s": {"token": "pv4s_ana"}, "https://other.example": {"token": "pv4s_other"}}}\n' "$CAPTURE_PORT" \
      >"$TMP/chome-two/.config/blueprint-pv4/credentials.json"
    capture_hook Stop claude-nosign "$TMP/claude-nosign.jsonl" HOME="$TMP/chome-two"
    ctwo=$( creq_paths ) ctwoout=$( tail -n 1 "$TMP/chome-two/.local/state/blueprint/capture/worker.log" 2>/dev/null )
    case "$ctwoout" in *'signed in to several Blueprint hosts'*'https://other.example'*'BLUEPRINT_HOST_URL'*) ctwosaid=1 ;; *) ctwosaid=0 ;; esac
    if [ -z "$ctwo" ] && [ "$ctwosaid" = 1 ] && [ ! -s "$TMP/cout" ] && [ ! -s "$TMP/cerr" ]; then
      pass 'two sign-ins and no record or BLUEPRINT_HOST_URL: silent, nothing sent, and the status names both hosts and how to choose one'
    else
      fail 'two sign-ins and no record or BLUEPRINT_HOST_URL: silent, nothing sent, and the status names both hosts and how to choose one' \
        "requests [$ctwo]" "status: [$ctwoout]"
    fi
    # A blueprint-pv4 connect record names the host and the Blueprint session, even
    # where this laptop is signed in to two hosts; a /blueprint connect record (the
    # blueprint CLI's token) is read before it; BLUEPRINT_HOST_URL and
    # BLUEPRINT_ACCESS_TOKEN before both.
    cgd="$cwork/.git"
    printf '{"hosts": {"http://127.0.0.1:%s": {"token": "pv4s_ana"}, "https://other.example": {"token": "pv4s_other"}}}\n' "$CAPTURE_PORT" \
      >"$chome/.config/blueprint-pv4/credentials.json"
    printf '{"host":"http://127.0.0.1:%s","sessionId":"s-7","branchAtConnect":"feature/retries","connectedAt":"2026-12-05T00:00:00Z","repository":"github.com/acme/shop"}\n' \
      "$CAPTURE_PORT" >"$cgd/blueprint-pv4-connection.json"
    write_transcript "$TMP/claude-pv4.jsonl" claude-pv4 plain
    capture_hook Stop claude-pv4 "$TMP/claude-pv4.jsonl"
    cpv4=$( cap_sent "$TMP/claude-pv4.jsonl" '' ) cpv4s=$( python3 -c 'import json,sys; print(" ".join(json.loads(l)["body"].get("session", "-") for l in open(sys.argv[1]) if l.strip() and json.loads(l)["path"].endswith("capture-conversation")))' "$TMP/creq" )
    mkdir -p "$chome/.config/blueprint"
    python3 - "$chome/.config/blueprint/credentials.json" "http://127.0.0.1:$CAPTURE_PORT" <<'PYCR'
import json, sys
rec = {"v": 1, "host": sys.argv[2], "token": "pv4k_test", "userId": "u1", "email": "a@b.c", "displayName": "A",
       "expiresAt": "2099-01-01T00:00:00Z", "createdAt": "2026-10-26T00:00:00Z", "store": "file"}
json.dump({"v": 1, "accounts": {sys.argv[2]: json.dumps(rec)}}, open(sys.argv[1], "w"))
PYCR
    printf '{"host":"http://127.0.0.1:%s","sessionId":"s-42","branchAtConnect":"main","connectedAt":"2026-10-26T00:00:00Z"}\n' \
      "$CAPTURE_PORT" >"$cgd/blueprint-connection.json"
    write_transcript "$TMP/claude-ts.jsonl" claude-ts plain
    capture_hook Stop claude-ts "$TMP/claude-ts.jsonl"
    cts=$( python3 -c 'import json,sys; r=[json.loads(l) for l in open(sys.argv[1]) if l.strip()]; print(" ".join(sorted({x["auth"] for x in r if x["path"] != "/bucket"})), " ".join(x["body"].get("session", "-") for x in r if x["path"].endswith("capture-conversation")))' "$TMP/creq" )
    write_transcript "$TMP/claude-env.jsonl" claude-env plain
    capture_hook Stop claude-env "$TMP/claude-env.jsonl" BLUEPRINT_HOST_URL="http://127.0.0.1:$CAPTURE_PORT" BLUEPRINT_ACCESS_TOKEN=pv4k_env
    cenvt=$( python3 -c 'import json,sys; r=[json.loads(l) for l in open(sys.argv[1]) if l.strip()]; print(" ".join(sorted({x["auth"] for x in r if x["path"] != "/bucket"})), " ".join(x["body"].get("session", "-") for x in r if x["path"].endswith("capture-conversation")))' "$TMP/creq" )
    rm -f "$cgd/blueprint-connection.json" "$cgd/blueprint-pv4-connection.json"
    printf '{"hosts": {"http://127.0.0.1:%s": {"token": "pv4s_ana"}}}\n' "$CAPTURE_PORT" >"$chome/.config/blueprint-pv4/credentials.json"
    rm -rf "$chome/.config/blueprint"
    if [ "$cpv4" = ok ] && [ "$cpv4s" = s-7 ] && [ "$cts" = 'Bearer pv4k_test s-42' ] && [ "$cenvt" = 'Bearer pv4k_env -' ]; then
      pass 'a blueprint-pv4 connect record names the host and the session (s-7) beside two sign-ins; a /blueprint record and the blueprint CLI token come first (s-42); BLUEPRINT_HOST_URL and BLUEPRINT_ACCESS_TOKEN before both, attached to no session'
    else
      fail 'a blueprint-pv4 connect record names the host and the session (s-7) beside two sign-ins; a /blueprint record and the blueprint CLI token come first (s-42); BLUEPRINT_HOST_URL and BLUEPRINT_ACCESS_TOKEN before both, attached to no session' \
        "pv4 record: $cpv4, session [$cpv4s]" "TS record: [$cts], expected [Bearer pv4k_test s-42]" "env: [$cenvt], expected [Bearer pv4k_env -]"
    fi

    # ── /blueprint-send: send now ──
    write_transcript "$TMP/claude-send.jsonl" claude-send plain
    capture_send -- --transcript "$TMP/claude-send.jsonl"
    creqs=$( creq_paths ) cverdict=$( cap_sent "$TMP/claude-send.jsonl" '' ) clines=$( wc -l <"$TMP/cout" | tr -d ' ' )
    if [ "$cstatus" = 0 ] && [ "$creqs" = "$CAP_ALL" ] && [ "$cverdict" = ok ] && [ "$clines" = 2 ]; then
      pass 'blueprint-send --transcript sends what is new of that conversation now: exit 0, its line and the status'
    else
      fail 'blueprint-send --transcript sends what is new of that conversation now: exit 0, its line and the status' "exit $cstatus; requests [$creqs]; $cverdict" "stdout: [$( cat "$TMP/cout" )] stderr: [$( cat "$TMP/cerr" )]"
    fi
    # BLUEPRINT_CAPTURE=off stops the hook only: blueprint-send is the person
    # asking to send now, and sends.
    write_transcript "$TMP/claude-sendoff.jsonl" claude-sendoff plain
    capture_send BLUEPRINT_CAPTURE=off -- --transcript "$TMP/claude-sendoff.jsonl"
    creqs=$( creq_paths ) cverdict=$( cap_sent "$TMP/claude-sendoff.jsonl" '' )
    if [ "$cstatus" = 0 ] && [ "$creqs" = "$CAP_ALL" ] && [ "$cverdict" = ok ]; then
      pass 'blueprint-send with BLUEPRINT_CAPTURE=off still sends: the setting stops the hook, not send now'
    else
      fail 'blueprint-send with BLUEPRINT_CAPTURE=off still sends: the setting stops the hook, not send now' "exit $cstatus; requests [$creqs]; $cverdict"
    fi
    cconf="$TMP/cconf"
    cproj="$cconf/projects/$( python3 -c 'import os,re,sys; print(re.sub(r"[^A-Za-z0-9]", "-", os.path.realpath(sys.argv[1])))' "$cwork" )"
    mkdir -p "$cproj"
    write_transcript "$cproj/claude-old.jsonl" claude-old plain
    write_transcript "$cproj/claude-new.jsonl" claude-new plain
    touch -t 202601010000 "$cproj/claude-old.jsonl"
    capture_send CLAUDE_CONFIG_DIR="$cconf" --
    cnewest=$( cap_sent "$cproj/claude-new.jsonl" '' )
    capture_send CLAUDE_CONFIG_DIR="$cconf" -- --session-id claude-old
    cnamed=$( cap_sent "$cproj/claude-old.jsonl" '' )
    if [ "$cnewest" = ok ] && [ "$cnamed" = ok ]; then
      pass 'blueprint-send with no arguments sends this project'"'"'s newest conversation, and --session-id the one it names'
    else
      fail 'blueprint-send with no arguments sends this project'"'"'s newest conversation, and --session-id the one it names' "newest: $cnewest" "--session-id claude-old: $cnamed"
    fi
    write_transcript "$TMP/claude-refused.jsonl" claude-refused plain
    capture_send -- --transcript "$TMP/claude-refused.jsonl"
    cout=$( head -n 1 "$TMP/cout" ) clines=$( wc -l <"$TMP/cout" | tr -d ' ' )
    case $cout in *"another org's prefix"*) csaid=1 ;; *) csaid=0 ;; esac
    case $( sed -n 2p "$TMP/cout" ) in 'blueprint-send: status: capture of github.com/acme/shop is failing: the last '*) ;; *) csaid=0 ;; esac
    if [ "$cstatus" = 1 ] && [ "$clines" = 2 ] && [ "$csaid" = 1 ]; then
      pass 'blueprint-send, the capture refused: exit 1, its line with Blueprint'"'"'s message, then the status saying capture is failing'
    else
      fail 'blueprint-send, the capture refused: exit 1, its line with Blueprint'"'"'s message, then the status saying capture is failing' "exit $cstatus; lines $clines" "stdout: [$( cat "$TMP/cout" )]"
    fi
    # A send refused at its second segment says the first is captured.
    crefusedout=$cout
    write_segments "$TMP/claude-halfway.jsonl" claude-halfway switch
    capture_send -- --transcript "$TMP/claude-halfway.jsonl"
    cout=$( head -n 1 "$TMP/cout" ) ccaps=$( creq_paths | tr ' ' '\n' | grep -c capture-conversation ) clines=$( wc -l <"$TMP/cout" | tr -d ' ' )
    case $crefusedout in *"; nothing was captured") csaid=1 ;; *) csaid=0 ;; esac
    case $cout in *"from this org.); the first 1 of 2 segments are captured, the rest are not") ;; *) csaid=0 ;; esac
    case $( sed -n 2p "$TMP/cout" ) in "blueprint-send: status: capture of github.com/acme/shop is failing: the last "*"the first 1 of 2 segments are captured, the rest are not); "*" masked in all") ;; *) csaid=0 ;; esac
    if [ "$cstatus" = 1 ] && [ "$ccaps" = 2 ] && [ "$csaid" = 1 ] && [ "$clines" = 2 ]; then
      pass 'blueprint-send refused at its second segment: exit 1, its line says the first of two segments is captured; refused at its first, that nothing was'
    else
      fail 'blueprint-send refused at its second segment: exit 1, its line says the first of two segments is captured; refused at its first, that nothing was' \
        "exit $cstatus; captures $ccaps" "stdout ($clines lines, expected the line and the status): [$( cat "$TMP/cout" )]; at the first: [$crefusedout]"
    fi

    # ── A subagent stops while the main turn is stopping (CAH-1-F6): two workers never send the same lines ──
    # Two hooks of claude-two fire together. The stub answers a capture only once two
    # progress reads of the conversation were answered (or 3 s on), so two workers that
    # both read where the thread stands before either captured would both upload.
    write_transcript "$TMP/claude-two.jsonl" claude-two plain
    : >"$TMP/creq"; rm -f "$TMP/cupload" "$TMP/cupload".*
    : >"$TMP/creq.pair"
    cbefore=$( cap_log_lines )
    printf '{"session_id":"claude-two","transcript_path":"%s","cwd":"%s","hook_event_name":"Stop"}' "$TMP/claude-two.jsonl" "$cwork" |
      cap_env "$HOOK_SH" "$( capture_args Stop )" >>"$TMP/cprinted" 2>&1 &
    ctwo1=$!
    printf '{"session_id":"claude-two","transcript_path":"%s","cwd":"%s","hook_event_name":"SubagentStop","agent_transcript_path":"%s"}' \
      "$TMP/claude-two.jsonl" "$cwork" "$TMP/claude-two/subagents/agent-x9.jsonl" |
      cap_env "$HOOK_SH" "$( capture_args SubagentStop )" >>"$TMP/cprinted" 2>&1 &
    ctwo2=$!
    wait "$ctwo1"; wait "$ctwo2"
    rm -f "$TMP/creq.pair"
    cbuckets=$( creq_paths | tr ' ' '\n' | grep -c '^/bucket$' )
    cverdict=$( cap_sent "$TMP/claude-two.jsonl" '' )
    ctwo=$( cap_outcomes 2 | sed 's/ to Blueprint.*//' | sort | tr '\n' '|' )
    if [ "$( cap_log_lines )" = $(( cbefore + 2 )) ] && [ "$cbuckets" = 1 ] && [ "$cverdict" = ok ] &&
       [ "$ctwo" = 'nothing new in claude-two|sent 5 lines of claude-two|' ]; then
      pass 'two hooks of one conversation fired together: one worker waits for the other and sends only what it did not, so each line is uploaded once'
    else
      fail 'two hooks of one conversation fired together: one worker waits for the other and sends only what it did not, so each line is uploaded once' \
        "uploads $cbuckets, expected 1; $cverdict" "outcomes [$ctwo], expected [nothing new in claude-two|sent 5 lines of claude-two|]"
    fi

    # ── Blueprint is down for ten minutes (CAH-1-F6): nothing is shown and nothing is lost ──
    write_transcript "$TMP/claude-down.jsonl" claude-down plain
    capture_hook Stop claude-down "$TMP/claude-down.jsonl"
    : >"$TMP/creq.down"
    cdownbad='' cbefore=$( cap_log_lines )
    for cturn in 1 2 3; do
      case $cturn in
        1) write_transcript "$TMP/claude-down.jsonl" claude-down later ;;
        2) cap_lines "$TMP/claude-down.jsonl" claude-down 8 9 ;;
        3) cap_lines "$TMP/claude-down.jsonl" claude-down 10 11 ;;
      esac
      capture_hook Stop claude-down "$TMP/claude-down.jsonl" BLUEPRINT_CAPTURE_FOREGROUND=
      [ "$cstatus" = 0 ] && [ ! -s "$TMP/cout" ] && [ ! -s "$TMP/cerr" ] || cdownbad="$cdownbad turn-$cturn"
      cap_wait_log $(( cbefore + cturn ))
    done
    cdownsaid=$( cap_outcomes 3 | grep -c 'Blueprint is unreachable' )
    rm -f "$TMP/creq.down"
    capture_hook Stop claude-down "$TMP/claude-down.jsonl"
    creqs=$( creq_paths ) cverdict=$( cap_sent "$TMP/claude-down.jsonl" claude-down-u5 )
    if [ -z "$cdownbad" ] && [ "$cdownsaid" = 3 ] && [ "$creqs" = "$CAP_PROGRESS $CAP_SENDS" ] && [ "$cverdict" = ok ]; then
      pass 'Blueprint down for three turns: each Stop exits 0 and prints nothing, and the first worker after it answers captures all three turns, in order, after claude-down-u5'
    else
      fail 'Blueprint down for three turns: each Stop exits 0 and prints nothing, and the first worker after it answers captures all three turns, in order, after claude-down-u5' \
        "hooks that failed or printed:[$cdownbad]; unreachable outcomes $cdownsaid of 3" "then requests [$creqs]; $cverdict"
    fi

    # ── The worker's saved place is lost in the middle of a conversation (CAH-1-F7): Blueprint's line is the truth ──
    cap_lines "$TMP/claude-place.jsonl" claude-place 1 9
    capture_hook Stop claude-place "$TMP/claude-place.jsonl"
    cfirst=$( cap_sent "$TMP/claude-place.jsonl" '' )
    cplace=$( python3 - "$( cap_state )/places/claude-place.json" "$TMP/claude-place.jsonl" <<'PYPL' 2>&1
import json, sys
try:
    p = json.load(open(sys.argv[1]))
except OSError:
    p = {}
t = p.get("threads", {}).get("", {})
whole = open(sys.argv[2], "rb").read()
raw = whole[t.get("at", 0):t.get("end", 0)]
# lineage: none (no /clear or fork started it), worked out once; linked: its first capture
# was accepted; read: the read reached the file's end with nothing left unsent.
print("ok" if p.get("transcript") == sys.argv[2] and t.get("last") == "claude-place-u9" and raw.endswith(b"\n")
      and json.loads(raw)["uuid"] == t["last"] and sorted(p) == ["lineage", "linked", "threads", "transcript"]
      and p["lineage"] == {"follows": "", "follows_at": "", "through": "", "parent": ""} and p["linked"] is True
      and t.get("read") == len(whole) else "places %r, line at it %r" % (p, raw[:80]))
PYPL
)
    rm -rf "$( cap_state )"
    : >"$TMP/claude-place.jsonl.want"
    cap_lines "$TMP/claude-place.jsonl" claude-place 10 12
    capture_hook Stop claude-place "$TMP/claude-place.jsonl"
    creqs=$( creq_paths ) cverdict=$( cap_sent "$TMP/claude-place.jsonl" claude-place-u9 )
    if [ "$cfirst" = ok ] && [ "$cplace" = ok ] && [ "$creqs" = "$CAP_ALL" ] && [ "$cverdict" = ok ]; then
      pass 'captured through claude-place-u9, its saved place (the line'"'"'s uuid and bytes) deleted with the state dir: the worker asks where the thread stands and sends what follows u9'
    else
      fail 'captured through claude-place-u9, its saved place (the line'"'"'s uuid and bytes) deleted with the state dir: the worker asks where the thread stands and sends what follows u9' \
        "first $cfirst; saved place $cplace" "after the loss: requests [$creqs]; $cverdict"
    fi
    # The saved place is the shortcut: a line whose uuid is written twice (k1, k2, then k1
    # again) is read past the place Blueprint's line was captured at, not its first copy.
    python3 - "$TMP/claude-dup.jsonl" <<'PYDU'
import json, sys
path = sys.argv[1]
def line(k, n):
    return json.dumps({"parentUuid": None, "isSidechain": False, "userType": "external", "cwd": "/home/ana/shop",
                       "sessionId": "claude-dup", "version": "2.1.337", "gitBranch": "feature/retries", "type": "user",
                       "message": {"role": "user", "content": "line %d" % n}, "uuid": "claude-dup-k%d" % k,
                       "timestamp": "2026-12-05T13:%02d:00.000Z" % n}, separators=(",", ":")) + "\n"
open(path, "w").write(line(1, 1) + line(2, 2) + line(1, 3))
PYDU
    capture_hook Stop claude-dup "$TMP/claude-dup.jsonl"
    python3 - "$TMP/claude-dup.jsonl" <<'PYDV'
import json, sys
row = json.dumps({"parentUuid": "claude-dup-k1", "isSidechain": False, "userType": "external", "cwd": "/home/ana/shop",
                  "sessionId": "claude-dup", "version": "2.1.337", "gitBranch": "feature/retries", "type": "user",
                  "message": {"role": "user", "content": "line 4"}, "uuid": "claude-dup-k4",
                  "timestamp": "2026-12-05T13:04:00.000Z"}, separators=(",", ":")) + "\n"
open(sys.argv[1], "a").write(row)
open(sys.argv[1] + ".want", "w").write(row)
open(sys.argv[1] + ".last", "w").write("claude-dup-k4")
PYDV
    capture_hook Stop claude-dup "$TMP/claude-dup.jsonl"
    cverdict=$( cap_sent "$TMP/claude-dup.jsonl" claude-dup-k1 )
    # The file rewritten shorter before the place (the k2 line gone): the bytes at the
    # saved place are no longer k4's line, so the file is read from its start.
    python3 - "$TMP/claude-dup.jsonl" <<'PYDW'
import json, sys
rows = [r for r in open(sys.argv[1], "rb").read().splitlines(True) if b'"claude-dup-k2"' not in r]
k5 = json.dumps({"parentUuid": "claude-dup-k4", "isSidechain": False, "userType": "external", "cwd": "/home/ana/shop",
                 "sessionId": "claude-dup", "version": "2.1.337", "gitBranch": "feature/retries", "type": "user",
                 "message": {"role": "user", "content": "line 5"}, "uuid": "claude-dup-k5",
                 "timestamp": "2026-12-05T13:05:00.000Z"}, separators=(",", ":")) + "\n"
open(sys.argv[1], "wb").write(b"".join(rows) + k5.encode())
open(sys.argv[1] + ".want", "w").write(k5)
open(sys.argv[1] + ".last", "w").write("claude-dup-k5")
PYDW
    capture_hook Stop claude-dup "$TMP/claude-dup.jsonl"
    cshorter=$( cap_sent "$TMP/claude-dup.jsonl" claude-dup-k4 )
    [ "$cshorter" = ok ] || cverdict="$cverdict; rewritten shorter: $cshorter"
    if [ "$cverdict" = ok ]; then
      pass 'the saved place is where the read starts while its bytes are still Blueprint'"'"'s line: a uuid written twice sends only what follows the copy captured; a file rewritten shorter is read from its start'
    else
      fail 'the saved place is where the read starts while its bytes are still Blueprint'"'"'s line: a uuid written twice sends only what follows the copy captured; a file rewritten shorter is read from its start' "$cverdict"
    fi

    # ── A refused capture is corrected from Blueprint (design "The hook (plugin)" bullet 8) ──
    # Blueprint stands at u9; the worker's read of where the thread stands says u14 (a
    # read another send overtook), so it sends u15-u16 after u14 and is refused.
    cap_lines "$TMP/claude-stale.jsonl" claude-stale 1 9
    capture_hook Stop claude-stale "$TMP/claude-stale.jsonl"
    : >"$TMP/claude-stale.jsonl.want"
    cap_lines "$TMP/claude-stale.jsonl" claude-stale 10 16
    printf '{"claude-stale": "claude-stale-u14"}\n' >"$TMP/creq.stale"
    capture_hook Stop claude-stale "$TMP/claude-stale.jsonl"
    rm -f "$TMP/creq.stale"
    creqs=$( creq_paths )
    cstale=$( python3 - "$TMP/creq" "$TMP/cupload" "$TMP/claude-stale.jsonl.want" <<'PYST' 2>&1
import json, sys
reqs = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
caps = [(r["body"].get("after"), r["body"].get("last"), r["body"].get("lines")) for r in reqs if r["path"].endswith("capture-conversation")]
want = [("claude-stale-u14", "claude-stale-u16", 2), ("claude-stale-u9", "claude-stale-u16", 7)]
up = open(sys.argv[2], "rb").read() == open(sys.argv[3], "rb").read()
print("ok" if caps == want and up else "captures %r, expected %r; last upload is u10-u16: %s" % (caps, want, up))
PYST
)
    if [ "$creqs" = "$CAP_PROGRESS $CAP_SENDS $CAP_PROGRESS $CAP_SENDS" ] && [ "$cstale" = ok ]; then
      pass 'a capture after u14 refused where Blueprint stands at u9: the worker asks where the thread stands and captures u10-u16 after u9'
    else
      fail 'a capture after u14 refused where Blueprint stands at u9: the worker asks where the thread stands and captures u10-u16 after u9' \
        "requests [$creqs]" "$cstale"
    fi
    # It asks once a send: a second refusal (the read after the first also overtaken,
    # u12) fails the thread, and the next wake goes on; a read that fails after a
    # refusal says both.
    cap_lines "$TMP/claude-twice.jsonl" claude-twice 1 9
    capture_hook Stop claude-twice "$TMP/claude-twice.jsonl"
    cap_lines "$TMP/claude-twice.jsonl" claude-twice 10 16
    printf '{"claude-twice": ["claude-twice-u14", "claude-twice-u12"]}\n' >"$TMP/creq.stale"
    capture_hook Stop claude-twice "$TMP/claude-twice.jsonl"
    ctwice=$( creq_paths ) ctwicesaid=$( cap_outcome )
    ctwicecaps=$( python3 -c 'import json,sys; print(" ".join(json.loads(l)["body"].get("after", "-") for l in open(sys.argv[1]) if l.strip() and json.loads(l)["path"].endswith("capture-conversation")))' "$TMP/creq" )
    write_transcript "$TMP/claude-flaky.jsonl" claude-flaky plain
    printf '{"claude-flaky": "claude-flaky-u2"}\n' >"$TMP/creq.stale"
    : >"$TMP/creq.flaky"
    capture_hook Stop claude-flaky "$TMP/claude-flaky.jsonl"
    rm -f "$TMP/creq.stale" "$TMP/creq.flaky"
    cflaky=$( creq_paths ) cflakysaid=$( cap_outcome )
    case $ctwicesaid in 'CaptureConversation was refused (This thread is captured through line claude-twice-u9: send what follows it.); nothing was captured') csaid=1 ;; *) csaid=0 ;; esac
    case $cflakysaid in "CaptureConversation was refused (This thread is captured through line : send what follows it.); nothing was captured; Blueprint's CaptureProgress answered 500; nothing was sent") ;; *) csaid=0 ;; esac
    if [ "$ctwice" = "$CAP_PROGRESS $CAP_SENDS $CAP_PROGRESS $CAP_SENDS" ] && [ "$ctwicecaps" = 'claude-twice-u14 claude-twice-u12' ] &&
       [ "$cflaky" = "$CAP_ASKED $CAP_PROGRESS $CAP_SENDS $CAP_PROGRESS" ] && [ "$csaid" = 1 ]; then
      pass 'a send asks where the thread stands once after a refusal: refused again, the thread fails with Blueprint'"'"'s message; the read failing, the line says both'
    else
      fail 'a send asks where the thread stands once after a refusal: refused again, the thread fails with Blueprint'"'"'s message; the read failing, the line says both' \
        "refused twice: requests [$ctwice], captures after [$ctwicecaps]; outcome [$ctwicesaid]" "read failing: requests [$cflaky]; outcome [$cflakysaid]"
    fi

    # ── An erased conversation is not uploaded again (fork CAH-1-F14) ──
    write_transcript "$TMP/claude-erased.jsonl" claude-erased plain
    printf '{"claude-erased": "claude-erased-u2", "claude-erasing": "claude-erasing-u2"}\n' >"$TMP/creq.seed"
    printf 'claude-erased\nclaude-erasing\n' >"$TMP/creq.erased"
    capture_hook Stop claude-erased "$TMP/claude-erased.jsonl"
    cerased1=$( creq_paths ) cerasedsaid=$( cap_outcome )
    capture_hook Stop claude-erased "$TMP/claude-erased.jsonl"
    cerased2=$( creq_paths )
    # Erased between the worker's read and its capture: refused, asked again, stopped.
    write_transcript "$TMP/claude-erasing.jsonl" claude-erasing plain
    printf '{"claude-erasing": "claude-erasing-u2"}\n' >"$TMP/creq.stale"
    capture_hook Stop claude-erasing "$TMP/claude-erasing.jsonl"
    cerasing1=$( creq_paths ) cerasingsaid=$( cap_outcome )
    capture_hook Stop claude-erasing "$TMP/claude-erasing.jsonl"
    cerasing2=$( creq_paths )
    rm -f "$TMP/creq.seed" "$TMP/creq.erased" "$TMP/creq.stale"
    case $cerasedsaid in 'Blueprint says claude-erased was erased; nothing of it is prepared or sent again') csaid=1 ;; *) csaid=0 ;; esac
    case $cerasingsaid in 'Blueprint says claude-erasing was erased'*) ;; *) csaid=0 ;; esac
    if [ "$cerased1" = "$CAP_ASKED $CAP_PROGRESS" ] && [ -z "$cerased2" ] && [ "$csaid" = 1 ] &&
       [ "$cerasing1" = "$CAP_ASKED $CAP_PROGRESS $CAP_SENDS $CAP_PROGRESS" ] && [ -z "$cerasing2" ]; then
      pass 'Blueprint says the conversation is erased: no secret check, upload-grant, upload or capture, then or on a later turn; erased after the read, the one refused capture is the last'
    else
      fail 'Blueprint says the conversation is erased: no secret check, upload-grant, upload or capture, then or on a later turn; erased after the read, the one refused capture is the last' \
        "erased: [$cerased1], then [$cerased2]; outcome [$cerasedsaid]" "erased after the read: [$cerasing1], then [$cerasing2]; outcome [$cerasingsaid]"
    fi

    # ── A stretch that cannot be sent is skipped with its reason (fork CAH-1-F7) ──
    # The secret check refuses the text of u3, u4 and u5 (422) every time.
    cap_lines "$TMP/claude-skip.jsonl" claude-skip 1 7 3,4,5
    : >"$TMP/creq.refuse"
    capture_hook Stop claude-skip "$TMP/claude-skip.jsonl"
    rm -f "$TMP/creq.refuse"
    cskipsaid=$( cap_outcome )
    cskip=$( python3 - "$TMP/creq" "$TMP/cupload" "$TMP/claude-skip.jsonl" <<'PYSK' 2>&1
import json, sys
reqs = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
rows = open(sys.argv[3], "rb").read().splitlines(True)
bad = []
sent = [(r["path"].rsplit("/", 1)[1], r["body"]) for r in reqs if r["path"].endswith(("capture-conversation", "skip-capture"))]
kinds = [k for k, _ in sent]
if kinds != ["capture-conversation", "skip-capture", "capture-conversation"]:
    bad.append("sent %r, expected a capture, a skip, a capture" % kinds)
else:
    (_, c1), (_, s), (_, c2) = sent
    if (c1.get("after"), c1["last"], c1["lines"]) != (None, "claude-skip-u2", 2):
        bad.append("first capture %r" % c1)
    want = {"repository": "github.com/acme/shop", "conversation": "claude-skip", "after": "claude-skip-u2",
            "last": "claude-skip-u5", "lines": 3, "reason": "the secret check refused it: the scanner cannot read this text"}
    if s != want:
        bad.append("skip %r, expected %r" % (s, want))
    if (c2.get("after"), c2["last"], c2["lines"]) != ("claude-skip-u5", "claude-skip-u7", 2):
        bad.append("second capture %r" % c2)
for n, part in ((1, rows[0:2]), (2, rows[5:7])):
    try:
        got = open("%s.%d" % (sys.argv[2], n), "rb").read()
    except OSError:
        got = None
    if got != b"".join(part):
        bad.append("upload %d is %s, not the lines as written" % (n, "missing" if got is None else "%d bytes" % len(got)))
texts = [r["body"]["text"] for r in reqs if r["path"] == "/secret-check"]
for n in (3, 4, 5):
    alone = sum(1 for t in texts if "UNSCANNABLE %d " % n in t and "UNSCANNABLE" not in t.replace("UNSCANNABLE %d " % n, ""))
    if alone != 3:
        bad.append("u%d checked alone %d times, expected 3" % (n, alone))
print("; ".join(bad) or "ok")
PYSK
)
    case $cskipsaid in 'sent 4 lines of claude-skip'*'; 3 lines skipped (the secret check refused it: the scanner cannot read this text); 0 secrets masked') csaid=1 ;; *) csaid=0 ;; esac
    if [ "$cskip" = ok ] && [ "$csaid" = 1 ]; then
      pass 'three lines the secret check refuses after three tries each: SkipCapture after u2 through u5 with the reason, and the next capture follows u5'
    else
      fail 'three lines the secret check refuses after three tries each: SkipCapture after u2 through u5 with the reason, and the next capture follows u5' \
        "$cskip" "outcome [$cskipsaid]"
    fi
    # A 429 (too many requests) is the check's state, not the text's: nothing is sent or skipped.
    cap_lines "$TMP/claude-later.jsonl" claude-later 1 3 2
    printf '429' >"$TMP/creq.refuse"
    capture_hook Stop claude-later "$TMP/claude-later.jsonl"
    rm -f "$TMP/creq.refuse"
    creqs=$( creq_paths ) clatersaid=$( cap_outcome )
    if [ "$creqs" = "$CAP_ASKED $CAP_PROGRESS /secret-check" ] && [ "$clatersaid" = 'the secret check answered 429; nothing was sent' ]; then
      pass 'the secret check answering 429: nothing is skipped or sent, and the next wake tries again'
    else
      fail 'the secret check answering 429: nothing is skipped or sent, and the next wake tries again' "requests [$creqs]; outcome [$clatersaid]"
    fi

    # ── A line still over the upload limit after the size fit is skipped, not stuck ──
    # The grant refuses a size over 50 MB (blueprint-pv4 handroutes/document_upload_grant_serve.go:56,
    # objectsign.MaxSize = 50 << 20); BLUEPRINT_CAPTURE_UPLOAD_BYTES lowers the hook's bound to
    # 2 MiB here and <log>.maxsize the stub grant's to the same. u4 is 2.5 MiB of numbers, which the
    # fit cannot shorten: u1-u3 are captured, u4 is a SkipCapture naming its size and the limit,
    # u5-u7 are captured after it, and a second wake has nothing new.
    cap_lines "$TMP/claude-oversized.jsonl" claude-oversized 1 3
    python3 - "$TMP/claude-oversized.jsonl" <<'PYBG'
import json, sys
row = {"parentUuid": "claude-oversized-u3", "isSidechain": False, "userType": "external", "cwd": "/home/ana/shop",
       "sessionId": "claude-oversized", "version": "2.1.337", "gitBranch": "feature/retries", "type": "user",
       "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "toolu_big", "content": list(range(400000))}]},
       "uuid": "claude-oversized-u4", "timestamp": "2026-12-05T12:04:00.000Z"}
open(sys.argv[1], "a", encoding="utf-8").write(json.dumps(row, separators=(",", ":")) + "\n")
PYBG
    cap_lines "$TMP/claude-oversized.jsonl" claude-oversized 5 7
    printf '2097152' >"$TMP/creq.maxsize"
    capture_hook Stop claude-oversized "$TMP/claude-oversized.jsonl" BLUEPRINT_CAPTURE_UPLOAD_BYTES=2097152
    coversizedsaid=$( cap_outcome )
    coversized=$( python3 - "$TMP/creq" "$TMP/cupload" "$TMP/claude-oversized.jsonl" <<'PYBS' 2>&1
import json, sys
reqs = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
rows = open(sys.argv[3], "rb").read().splitlines(True)
bad = []
if len(rows[3]) <= 2097152:
    bad.append("u4 is %d bytes, not over the limit" % len(rows[3]))
sent = [(r["path"].rsplit("/", 1)[1], r["body"]) for r in reqs if r["path"].endswith(("capture-conversation", "skip-capture"))]
kinds = [k for k, _ in sent]
if kinds != ["capture-conversation", "skip-capture", "capture-conversation"]:
    bad.append("sent %r, expected a capture, a skip, a capture" % kinds)
else:
    (_, c1), (_, s), (_, c2) = sent
    if (c1.get("after"), c1["last"], c1["lines"]) != (None, "claude-oversized-u3", 3):
        bad.append("first capture %r" % c1)
    want = {"repository": "github.com/acme/shop", "conversation": "claude-oversized", "after": "claude-oversized-u3",
            "last": "claude-oversized-u4", "lines": 1,
            "reason": "the line is %d bytes, over the 2097152 bytes an upload may be" % len(rows[3])}
    if s != want:
        bad.append("skip %r, expected %r" % ({k: v for k, v in s.items()}, want))
    if (c2.get("after"), c2["last"], c2["lines"]) != ("claude-oversized-u4", "claude-oversized-u7", 3):
        bad.append("second capture %r" % c2)
grants = [r["body"]["size"] for r in reqs if r["path"] == "/documents/upload-grant"]
if grants != [len(b"".join(rows[0:3])), len(b"".join(rows[4:7]))]:
    bad.append("grants asked for %r, expected %r" % (grants, [len(b"".join(rows[0:3])), len(b"".join(rows[4:7]))]))
for n, part in ((1, rows[0:3]), (2, rows[4:7])):
    try:
        got = open("%s.%d" % (sys.argv[2], n), "rb").read()
    except OSError:
        got = None
    if got != b"".join(part):
        bad.append("upload %d is %s, not the lines as written" % (n, "missing" if got is None else "%d bytes" % len(got)))
print("; ".join(bad) or "ok")
PYBS
)
    capture_hook Stop claude-oversized "$TMP/claude-oversized.jsonl" BLUEPRINT_CAPTURE_UPLOAD_BYTES=2097152
    rm -f "$TMP/creq.maxsize"
    coversized2=$( creq_paths ) coversized2said=$( cap_outcome )
    case $coversizedsaid in 'sent 6 lines of claude-oversized'*'; 1 line skipped (the line is '*' bytes, over the 2097152 bytes an upload may be); 0 secrets masked') csaid=1 ;; *) csaid=0 ;; esac
    if [ "$coversized" = ok ] && [ "$csaid" = 1 ] && [ "$coversized2" = "$CAP_PROGRESS" ] && [ "$coversized2said" = 'nothing new in claude-oversized' ]; then
      pass 'a line still over the upload limit after the size fit: SkipCapture after u3 naming its size and the limit, u1-u3 and u5-u7 captured around it, and the next wake has nothing new'
    else
      fail 'a line still over the upload limit after the size fit: SkipCapture after u3 naming its size and the limit, u1-u3 and u5-u7 captured around it, and the next wake has nothing new' \
        "$coversized" "outcome [$coversizedsaid]; next wake [$coversized2] [$coversized2said]"
    fi
    # The bound's edge: a line of exactly the limit's bytes, its newline counted, is uploaded,
    # and one byte more is skipped. u2 is 2097152 bytes and u3 2097153 (numbers the fit cannot
    # shorten), each alone in its segment; the stub grant refuses over 2097152, so a bound that
    # left the newline out would ask a grant for u3 and stop there on every wake.
    cap_lines "$TMP/claude-edge.jsonl" claude-edge 1 1
    python3 - "$TMP/claude-edge.jsonl" <<'PYEG'
import json, sys
def row(n, size):
    base = {"parentUuid": "claude-edge-u%d" % (n - 1), "isSidechain": False, "userType": "external",
            "cwd": "/home/ana/shop", "sessionId": "claude-edge", "version": "2.1.337", "gitBranch": "feature/retries",
            "type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "toolu_edge",
            "content": []}]}, "uuid": "claude-edge-u%d" % n, "timestamp": "2026-12-05T12:%02d:00.000Z" % n}
    empty = len(json.dumps(base, separators=(",", ":"))) + 1
    zeros = (size - empty + 1) // 2
    numbers = [0] * zeros
    if (size - empty + 1) % 2:
        numbers[0] = 10
    base["message"]["content"][0]["content"] = numbers
    out = json.dumps(base, separators=(",", ":")) + "\n"
    assert len(out.encode()) == size, (len(out.encode()), size)
    return out
open(sys.argv[1], "a", encoding="utf-8").write(row(2, 2097152) + row(3, 2097153))
PYEG
    cap_lines "$TMP/claude-edge.jsonl" claude-edge 4 4
    printf '2097152' >"$TMP/creq.maxsize"
    capture_hook Stop claude-edge "$TMP/claude-edge.jsonl" BLUEPRINT_CAPTURE_UPLOAD_BYTES=2097152
    cedgesaid=$( cap_outcome )
    cedge=$( python3 - "$TMP/creq" "$TMP/cupload" "$TMP/claude-edge.jsonl" <<'PYBE' 2>&1
import json, sys
reqs = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
rows = open(sys.argv[3], "rb").read().splitlines(True)
bad = []
if [len(r) for r in rows[1:3]] != [2097152, 2097153]:
    bad.append("u2, u3 are %r bytes, not [2097152, 2097153]" % [len(r) for r in rows[1:3]])
sent = [(r["path"].rsplit("/", 1)[1], r["body"]) for r in reqs if r["path"].endswith(("capture-conversation", "skip-capture"))]
got = [(k, b.get("after"), b["last"], b["lines"]) for k, b in sent]
want = [("capture-conversation", None, "claude-edge-u1", 1), ("capture-conversation", "claude-edge-u1", "claude-edge-u2", 1),
        ("skip-capture", "claude-edge-u2", "claude-edge-u3", 1), ("capture-conversation", "claude-edge-u3", "claude-edge-u4", 1)]
if got != want:
    bad.append("sent %r, expected %r" % (got, want))
skips = [b.get("reason") for k, b in sent if k == "skip-capture"]
if skips != ["the line is 2097153 bytes, over the 2097152 bytes an upload may be"]:
    bad.append("skip reasons %r" % skips)
grants = [r["body"]["size"] for r in reqs if r["path"] == "/documents/upload-grant"]
if grants != [len(rows[0]), 2097152, len(rows[3])]:
    bad.append("grants asked for %r, expected %r" % (grants, [len(rows[0]), 2097152, len(rows[3])]))
for n, part in ((1, rows[0]), (2, rows[1]), (3, rows[3])):
    try:
        up = open("%s.%d" % (sys.argv[2], n), "rb").read()
    except OSError:
        up = None
    if up != part:
        bad.append("upload %d is %s, not the line as written" % (n, "missing" if up is None else "%d bytes" % len(up)))
print("; ".join(bad) or "ok")
PYBE
)
    capture_hook Stop claude-edge "$TMP/claude-edge.jsonl" BLUEPRINT_CAPTURE_UPLOAD_BYTES=2097152
    rm -f "$TMP/creq.maxsize"
    cedge2=$( creq_paths ) cedge2said=$( cap_outcome )
    case $cedgesaid in 'sent 3 lines of claude-edge'*'; 1 line skipped (the line is 2097153 bytes, over the 2097152 bytes an upload may be); 0 secrets masked') cesaid=1 ;; *) cesaid=0 ;; esac
    if [ "$cedge" = ok ] && [ "$cesaid" = 1 ] && [ "$cedge2" = "$CAP_PROGRESS" ] && [ "$cedge2said" = 'nothing new in claude-edge' ]; then
      pass 'the upload bound'"'"'s edge, newline counted: a line of exactly the limit is captured, one of the limit + 1 bytes is a SkipCapture, and the next wake has nothing new'
    else
      fail 'the upload bound'"'"'s edge, newline counted: a line of exactly the limit is captured, one of the limit + 1 bytes is a SkipCapture, and the next wake has nothing new' \
        "$cedge" "outcome [$cedgesaid]; next wake [$cedge2] [$cedge2said]"
    fi
    # The bound's default is the grant's, 50 MB (objectsign.MaxSize = 50 << 20 = 52428800), and
    # only a positive whole number in BLUEPRINT_CAPTURE_UPLOAD_BYTES changes it.
    cbound=$( python3 - "$CAPTURE_PY" <<'PYUB' 2>&1
import importlib.machinery, importlib.util, sys
sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("blueprint_capture", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("blueprint_capture", loader))
loader.exec_module(m)
bound = getattr(m, "upload_bytes", lambda env: None)
got = [getattr(m, "UPLOAD_BYTES", None)] + [bound(e) for e in ({}, {"BLUEPRINT_CAPTURE_UPLOAD_BYTES": ""},
       {"BLUEPRINT_CAPTURE_UPLOAD_BYTES": "0"}, {"BLUEPRINT_CAPTURE_UPLOAD_BYTES": "-5"},
       {"BLUEPRINT_CAPTURE_UPLOAD_BYTES": "1.5"}, {"BLUEPRINT_CAPTURE_UPLOAD_BYTES": "4096"},
       {"BLUEPRINT_CAPTURE_UPLOAD_BYTES": "99999999"})]
want = [52428800, 52428800, 52428800, 52428800, 52428800, 52428800, 4096, 52428800]
print("ok" if got == want else "got %r, expected %r" % (got, want))
PYUB
)
    if [ "$cbound" = ok ]; then
      pass 'the upload bound defaults to the grant'"'"'s 50 MB (52428800 bytes); BLUEPRINT_CAPTURE_UPLOAD_BYTES sets it only to a positive whole number, never above the grant'"'"'s'
    else
      fail 'the upload bound defaults to the grant'"'"'s 50 MB (52428800 bytes); BLUEPRINT_CAPTURE_UPLOAD_BYTES sets it only to a positive whole number, never above the grant'"'"'s' "$cbound"
    fi

    # ── An unwatched run waits for its send (fork CAH-1-F6): claude -p and a lane ──
    # The stub answers each request 0.3 s late (<log>.slow), so a worker the hook did not
    # wait for has not logged its capture when the hook returns.
    : >"$TMP/creq.slow"
    write_transcript "$TMP/claude-sdk.jsonl" claude-sdk plain
    capture_hook Stop claude-sdk "$TMP/claude-sdk.jsonl" CLAUDE_CODE_ENTRYPOINT=sdk-cli BLUEPRINT_CAPTURE_FOREGROUND=
    csdk=$( creq_paths ) csdkst=$cstatus
    mkdir -p "$cwork/.work"; : >"$cwork/.work/lane.yaml"
    write_transcript "$TMP/claude-lanew.jsonl" claude-lanew plain
    capture_hook Stop claude-lanew "$TMP/claude-lanew.jsonl" BLUEPRINT_CAPTURE_FOREGROUND=
    clanew=$( creq_paths ) clanest=$cstatus
    rm -rf "$cwork/.work" "$TMP/creq.slow"
    if [ "$csdk" = "$CAP_ALL" ] && [ "$clanew" = "$CAP_ALL" ] && [ "$csdkst$clanest" = 00 ]; then
      pass 'claude -p (sdk-cli) and a lane: the Stop hook returns only after its worker'"'"'s capture is logged'
    else
      fail 'claude -p (sdk-cli) and a lane: the Stop hook returns only after its worker'"'"'s capture is logged' \
        "sdk-cli: exit $csdkst, requests [$csdk]" "lane: exit $clanest, requests [$clanew]"
    fi
    # Bounded: with Blueprint holding every answer, the sdk-cli Stop gives up after
    # BLUEPRINT_CAPTURE_STOP_WAIT_S (1 s here), and its SubagentStop does not wait.
    write_transcript "$TMP/claude-bound.jsonl" claude-bound plain
    : >"$TMP/creq"; rm -f "$TMP/creq.release"; : >"$TMP/creq.hold"
    cbefore=$( cap_log_lines )
    printf '{"session_id":"claude-bound","transcript_path":"%s","cwd":"%s","hook_event_name":"Stop"}' "$TMP/claude-bound.jsonl" "$cwork" >"$TMP/cpay"
    cstopt=$( cap_env BLUEPRINT_CAPTURE_FOREGROUND= CLAUDE_CODE_ENTRYPOINT=sdk-cli BLUEPRINT_CAPTURE_STOP_WAIT_S=1 \
      python3 "$TMP/cap-took.py" "$TMP/cpay" -- "$HOOK_SH" "$( capture_args Stop )" )
    printf '{"session_id":"claude-bound","transcript_path":"%s","cwd":"%s","hook_event_name":"SubagentStop"}' "$TMP/claude-bound.jsonl" "$cwork" >"$TMP/cpay"
    csubt=$( cap_env BLUEPRINT_CAPTURE_FOREGROUND= CLAUDE_CODE_ENTRYPOINT=sdk-cli BLUEPRINT_CAPTURE_STOP_WAIT_S=30 \
      python3 "$TMP/cap-took.py" "$TMP/cpay" -- "$HOOK_SH" "$( capture_args SubagentStop )" )
    : >"$TMP/creq.release"
    cap_wait_log $(( cbefore + 2 ))
    rm -f "$TMP/creq.hold" "$TMP/creq.release"
    cstopms=${cstopt#* } csubms=${csubt#* }
    if [ "${cstopt% *}" = 0 ] && [ "$cstopms" -ge 900 ] && [ "$cstopms" -lt 4000 ] && [ "${csubt% *}" = 0 ] && [ "$csubms" -lt 4000 ]; then
      pass 'claude -p with Blueprint holding every answer: its Stop waits its 1 s bound and exits 0, its SubagentStop does not wait'
    else
      fail 'claude -p with Blueprint holding every answer: its Stop waits its 1 s bound and exits 0, its SubagentStop does not wait' \
        "Stop: exit and ms [$cstopt], expected 0 in 900-3999" "SubagentStop: [$csubt], expected 0 in under 4000"
    fi

    # ── No retry outlives the worker: a send ends at its lifetime, a request at its deadline ──
    : >"$TMP/creq"; rm -f "$TMP/creq.release"; : >"$TMP/creq.hold"
    write_transcript "$TMP/claude-life.jsonl" claude-life plain
    printf '{"session_id":"claude-life","transcript_path":"%s","cwd":"%s","hook_event_name":"Stop"}' "$TMP/claude-life.jsonl" "$cwork" >"$TMP/cpay"
    clife=$( cap_env BLUEPRINT_CAPTURE_LIFETIME_S=1 python3 "$TMP/cap-took.py" "$TMP/cpay" -- "$HOOK_SH" "$( capture_args Stop )" )
    clifesaid=$( cap_outcome )
    write_transcript "$TMP/claude-slow.jsonl" claude-slow plain
    printf '{"session_id":"claude-slow","transcript_path":"%s","cwd":"%s","hook_event_name":"Stop"}' "$TMP/claude-slow.jsonl" "$cwork" >"$TMP/cpay"
    cslow=$( cap_env BLUEPRINT_CAPTURE_REQUEST_S=1 python3 "$TMP/cap-took.py" "$TMP/cpay" -- "$HOOK_SH" "$( capture_args Stop )" )
    cslowsaid=$( cap_outcome )

    # The socket's own timeout ending a request before the join does gives the same
    # reason: a join made slower than the socket (3x its limit) still logs "no answer in 1s".
    csock=$( python3 -B - "$PLUGIN/hooks/blueprint-capture.py" "http://127.0.0.1:$CAPTURE_PORT$CAP_ASKED" <<'PYSO' 2>&1
import importlib.machinery, importlib.util, sys, threading
loader = importlib.machinery.SourceFileLoader("blueprint_capture", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("blueprint_capture", loader))
loader.exec_module(m)
class SlowJoin(threading.Thread):
    def join(self, timeout=None):
        return super().join(None if timeout is None else timeout * 3)
m.threading = type("T", (), {"Thread": SlowJoin})
m._request_s = 1.0
try:
    m.request(sys.argv[2], None, {}, method="GET")
    print("answered")
except m.Unreachable as e:
    print(e)
PYSO
)
    : >"$TMP/creq.release"
    i=0
    while [ "$( wc -l <"$TMP/creq" | tr -d ' ' )" -lt 3 ] && [ "$i" -lt 100 ]; do i=$(( i + 1 )); sleep 0.1 2>/dev/null || sleep 1; done
    rm -f "$TMP/creq.hold" "$TMP/creq.release"
    case $clifesaid in *"(the send's lifetime ran out)"*) csaid=1 ;; *) csaid=0 ;; esac
    case $cslowsaid in *'(no answer in 1s)'*) ;; *) csaid=0 ;; esac
    [ "$csock" = 'no answer in 1s' ] || csaid=0
    if [ "${clife% *}" = 0 ] && [ "${clife#* }" -lt 4000 ] && [ "${cslow% *}" = 0 ] && [ "${cslow#* }" -lt 4000 ] && [ "$csaid" = 1 ]; then
      pass 'Blueprint never answering: a worker with a 1 s lifetime ends at it, one with a 1 s request deadline ends at that (the socket timing out first too), and each logs why'
    else
      fail 'Blueprint never answering: a worker with a 1 s lifetime ends at it, one with a 1 s request deadline ends at that (the socket timing out first too), and each logs why' \
        "lifetime: [$clife] [$clifesaid]" "request deadline: [$cslow] [$cslowsaid]" "socket timeout first: [$csock]"
    fi
    # Another send holding the conversation's lock past this worker's lifetime: it
    # sends nothing and says so. A state dir it cannot write: nothing is sent.
    write_transcript "$TMP/claude-busy.jsonl" claude-busy plain
    mkdir -p "$( cap_state )/locks"; rm -f "$TMP/cbusy.ready"
    python3 -c 'import fcntl, sys, time
f = open(sys.argv[1], "a+b"); fcntl.flock(f.fileno(), fcntl.LOCK_EX); open(sys.argv[2], "w").close(); time.sleep(20)' \
      "$( cap_state )/locks/claude-busy.lock" "$TMP/cbusy.ready" &
    cbusypid=$!
    i=0; while [ ! -f "$TMP/cbusy.ready" ] && [ "$i" -lt 100 ]; do i=$(( i + 1 )); sleep 0.1 2>/dev/null || sleep 1; done
    capture_hook Stop claude-busy "$TMP/claude-busy.jsonl" BLUEPRINT_CAPTURE_LIFETIME_S=1
    cbusy=$( creq_paths ) cbusysaid=$( cap_outcome )
    kill "$cbusypid" 2>/dev/null; wait "$cbusypid" 2>/dev/null
    : >"$TMP/cstatefile"
    capture_send XDG_STATE_HOME="$TMP/cstatefile" -- --transcript "$TMP/claude-busy.jsonl"
    cnostate=$( creq_paths ) cnostatesaid=$( head -n 1 "$TMP/cout" ) clines=$( wc -l <"$TMP/cout" | tr -d ' ' )
    case $cbusysaid in 'another send of claude-busy still held its lock after 1s; nothing was sent') csaid=1 ;; *) csaid=0 ;; esac
    case $cnostatesaid in 'blueprint-send: could not open the lock of claude-busy ('*'); nothing was sent') ;; *) csaid=0 ;; esac
    # The status line: the state dir is a file, so no record of the repository can be read.
    [ "$clines" = 2 ] && [ "$( sed -n 2p "$TMP/cout" )" = 'blueprint-send: status: no send of github.com/acme/shop has run on this laptop yet' ] || csaid=0
    if [ -z "$cbusy" ] && [ -z "$cnostate" ] && [ "$cstatus" = 1 ] && [ "$csaid" = 1 ]; then
      pass 'another send holds the lock past the worker'"'"'s lifetime, or the state dir cannot be written: nothing is sent, and the line says why'
    else
      fail 'another send holds the lock past the worker'"'"'s lifetime, or the state dir cannot be written: nothing is sent, and the line says why' \
        "lock held: requests [$cbusy]; outcome [$cbusysaid]" "state dir a file: exit $cstatus; requests [$cnostate]; $clines lines: [$( cat "$TMP/cout" )]"
    fi
    # A send killed while it holds the lock frees it (fork CAH-1-F6, option A): the system
    # releases a dead holder's lock, so the conversation's next Stop sends.
    rm -f "$TMP/creq.release" "$TMP/creq.arrived" "$TMP/cdead.pid"; : >"$TMP/creq.hold"
    ( cap_env sh -c 'echo $$ >"$1"; shift; exec "$@"' sh "$TMP/cdead.pid" "$HOOK_SH" "$SEND_BIN" --transcript "$TMP/claude-busy.jsonl" \
        >/dev/null 2>&1 </dev/null ) &
    cdeadsh=$!
    i=0; while [ ! -f "$TMP/creq.arrived" ] && [ "$i" -lt 100 ]; do i=$(( i + 1 )); sleep 0.1 2>/dev/null || sleep 1; done
    kill -9 "$( cat "$TMP/cdead.pid" )" 2>/dev/null; wait "$cdeadsh" 2>/dev/null
    : >"$TMP/creq.release"
    i=0; while [ ! -s "$TMP/creq" ] && [ "$i" -lt 100 ]; do i=$(( i + 1 )); sleep 0.1 2>/dev/null || sleep 1; done
    rm -f "$TMP/creq.hold" "$TMP/creq.release" "$TMP/creq.arrived"
    capture_hook Stop claude-busy "$TMP/claude-busy.jsonl" BLUEPRINT_CAPTURE_LIFETIME_S=3
    cdead=$( creq_paths ) cdeadsaid=$( cap_outcome )
    cdeadok=0; [ "$cdead" = "$CAP_ALL" ] && [ "$cstatus" = 0 ] && cdeadok=1
    case $cdeadsaid in *'still held its lock'*) cdeadok=0 ;; esac
    if [ "$cdeadok" = 1 ]; then
      pass 'a send killed (kill -9) while it holds the conversation'"'"'s lock frees it: the next Stop sends'
    else
      fail 'a send killed (kill -9) while it holds the conversation'"'"'s lock frees it: the next Stop sends' \
        "exit $cstatus; requests [$cdead], expected [$CAP_ALL]; outcome [$cdeadsaid]"
    fi
    # Who waits at Stop: each entry point nobody watches, and a lane by project dir or cwd.
    cunw=$( python3 -B - "$PLUGIN/hooks/blueprint-capture-worker.py" "$TMP/cunw-lane" <<'PYUW' 2>&1
import importlib.machinery, importlib.util, os, sys
loader = importlib.machinery.SourceFileLoader("capture_worker", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("capture_worker", loader))
loader.exec_module(m)
lane = sys.argv[2]
os.makedirs(os.path.join(lane, ".work"), exist_ok=True)
open(os.path.join(lane, ".work", "lane.yaml"), "w").close()
got = [m.unwatched({"CLAUDE_CODE_ENTRYPOINT": e}, {}) for e in ("sdk-cli", "sdk-ts", "sdk-py", "claude-code-github-action", "cli", "")]
got += [m.unwatched({"CLAUDE_CODE_ENTRYPOINT": "cli"}, {"cwd": lane}), m.unwatched({"CLAUDE_CODE_ENTRYPOINT": "cli", "CLAUDE_PROJECT_DIR": lane}, {})]
print(got)
PYUW
)
    if [ "$cunw" = '[True, True, True, True, False, False, True, True]' ]; then
      pass 'unwatched: sdk-cli, sdk-ts, sdk-py and the GitHub action are, cli and none are not, and a lane is by its cwd or its project dir'
    else
      fail 'unwatched: sdk-cli, sdk-ts, sdk-py and the GitHub action are, cli and none are not, and a lane is by its cwd or its project dir' "got $cunw"
    fi

    # ── After a clear, the new conversation names the one it follows (design "The hook (plugin)"; fork CAH-1-F9) ──
    # Ana runs /clear: SessionEnd with reason clear for claude-before, then SessionStart
    # with source clear for claude-after, a new file whose derived-from line names
    # claude-before with via clear (D5). Its first capture carries follows
    # (CaptureConversation's follows, blueprint-pv4 modules/conversations/module.yaml)
    # and no follows_at: the whole of claude-before comes before it.
    # The link comes from that derived-from line alone: the two hooks of the clear
    # send no link. Its SessionEnd finds nothing new in claude-before, and its
    # SessionStart, run before Claude Code writes claude-after's file (measured live:
    # a new conversation's file appears at its first turn), sends nothing at all.
    mkdir -p "$TMP/cclear"
    cap_lines "$TMP/cclear/claude-before.jsonl" claude-before 1 4
    capture_hook Stop claude-before "$TMP/cclear/claude-before.jsonl"
    CAP_EXTRA=',"reason":"clear"'
    capture_hook SessionEnd claude-before "$TMP/cclear/claude-before.jsonl"
    cendreq=$( creq_paths )
    CAP_EXTRA=',"source":"clear"'
    capture_hook SessionStart claude-after "$TMP/cclear/claude-after.jsonl"
    cstartreq=$( creq_paths )
    CAP_EXTRA=''
    if [ "$cendreq" = "$CAP_PROGRESS" ] && [ -z "$cstartreq" ]; then
      pass 'the clear'"'"'s SessionEnd finds nothing new in claude-before (one progress question), and its SessionStart, before claude-after has a file, sends nothing'
    else
      fail 'the clear'"'"'s SessionEnd finds nothing new in claude-before (one progress question), and its SessionStart, before claude-after has a file, sends nothing' \
        "SessionEnd requests [$cendreq], expected [$CAP_PROGRESS]" "SessionStart requests [$cstartreq], expected none"
    fi
    cap_lines "$TMP/cclear/claude-after.jsonl" claude-after 1 2
    cap_derive "$TMP/cclear/claude-after.jsonl" claude-after clear claude-before
    capture_hook Stop claude-after "$TMP/cclear/claude-after.jsonl"
    cfirst=$( cap_link "$TMP/cclear/claude-after.jsonl" claude-before '' '' )
    cap_lines "$TMP/cclear/claude-after.jsonl" claude-after 3 4
    capture_hook Stop claude-after "$TMP/cclear/claude-after.jsonl"
    cnext=$( cap_link "$TMP/cclear/claude-after.jsonl" '' '' claude-after-u2 claude-after-u3,claude-after-u4 )
    if [ "$cfirst" = ok ] && [ "$cnext" = ok ]; then
      pass 'after a clear (SessionEnd reason clear for claude-before, SessionStart source clear for claude-after), claude-after'"'"'s first capture names claude-before as the conversation it follows, with no follows_at; its next capture names none'
    else
      fail 'after a clear (SessionEnd reason clear for claude-before, SessionStart source clear for claude-after), claude-after'"'"'s first capture names claude-before as the conversation it follows, with no follows_at; its next capture names none' \
        "first: $cfirst" "next: $cnext"
    fi

    # ── A forked conversation is not captured twice (owner ruling 2026-12-05, decisions.md D23) ──
    # claude-parent is captured through its line u4; claude --resume claude-parent
    # --fork-session starts claude-fork, whose file copies those four lines under its
    # own sessionId, uuids kept, and whose derived-from names claude-parent with via
    # fork (D4). The parent goes on after the fork (u5, u6): follows_at is the last
    # line the fork copied, not the parent's last. (Claude Code 2.1.337 writes a fork's
    # file only at its first turn, hooks/README.md; a file already there at SessionStart,
    # holding only copies, has nothing to send.)
    mkdir -p "$TMP/cfork"
    cap_lines "$TMP/cfork/claude-parent.jsonl" claude-parent 1 4
    capture_hook Stop claude-parent "$TMP/cfork/claude-parent.jsonl"
    write_fork "$TMP/cfork/claude-fork.jsonl" claude-fork "$TMP/cfork/claude-parent.jsonl" 1 0
    cap_lines "$TMP/cfork/claude-parent.jsonl" claude-parent 5 6
    CAP_EXTRA=',"source":"fork"'
    capture_hook SessionStart claude-fork "$TMP/cfork/claude-fork.jsonl"
    CAP_EXTRA=''
    cforkstart=$( python3 -c 'import json,sys; print(sum(1 for l in open(sys.argv[1]) if l.strip() and json.loads(l)["path"] == "/api/conversations/capture-conversation" and json.loads(l)["body"].get("conversation") == "claude-fork"))' "$TMP/creq" )
    write_fork "$TMP/cfork/claude-fork.jsonl" claude-fork "$TMP/cfork/claude-parent.jsonl" 1 2
    capture_hook Stop claude-fork "$TMP/cfork/claude-fork.jsonl"
    cfirst=$( cap_link "$TMP/cfork/claude-fork.jsonl" claude-parent claude-parent-u4 '' )
    write_fork "$TMP/cfork/claude-fork.jsonl" claude-fork "$TMP/cfork/claude-parent.jsonl" 3 4
    capture_hook Stop claude-fork "$TMP/cfork/claude-fork.jsonl"
    cnext=$( cap_link "$TMP/cfork/claude-fork.jsonl" '' '' claude-fork-u2 )
    if [ "$cforkstart" = 0 ] && [ "$cfirst" = ok ] && [ "$cnext" = ok ]; then
      pass 'a fork of claude-parent: its SessionStart, holding only the copied lines, sends nothing; its first capture holds only its own lines, none of the copied uuids, with follows claude-parent and follows_at claude-parent-u4, the last line it copied; its second wake sends only its new lines and no link'
    else
      fail 'a fork of claude-parent: its SessionStart, holding only the copied lines, sends nothing; its first capture holds only its own lines, none of the copied uuids, with follows claude-parent and follows_at claude-parent-u4, the last line it copied; its second wake sends only its new lines and no link' \
        "captures of claude-fork at its SessionStart: $cforkstart, expected 0" "first: $cfirst" "second: $cnext"
    fi

    # ── A fork whose parent's transcript is not beside it (decisions.md D23) ──
    # cfk_count <conversation>: how many CaptureConversation requests of it the last hook made.
    cfk_count(){ python3 -c 'import json,sys; print(sum(1 for l in open(sys.argv[1]) if l.strip() and json.loads(l)["path"] == "/api/conversations/capture-conversation" and json.loads(l)["body"].get("conversation") == sys.argv[2]))' "$TMP/creq" "$1"; }
    # claude-pelse was a session of another worktree of acme/shop, so its transcript is in
    # Claude Code's folder for that one (~/.claude/projects/<that worktree>/); claude
    # --resume claude-pelse --fork-session here writes claude-felse in this one. The
    # parent is found there and the copies told by their uuids, as beside it.
    cpelse="$chome/.claude/projects/-home-ana-shop-retries"
    mkdir -p "$cpelse" "$TMP/cfelse"
    cap_lines "$cpelse/claude-pelse.jsonl" claude-pelse 1 4
    write_fork "$TMP/cfelse/claude-felse.jsonl" claude-felse "$cpelse/claude-pelse.jsonl" 1 2
    capture_hook Stop claude-felse "$TMP/cfelse/claude-felse.jsonl"
    celse=$( cap_link "$TMP/cfelse/claude-felse.jsonl" claude-pelse claude-pelse-u4 '' )
    if [ "$celse" = ok ]; then
      pass 'a fork whose parent'"'"'s transcript is in another of Claude Code'"'"'s project folders: its first capture holds only its own lines, with follows claude-pelse and follows_at claude-pelse-u4'
    else
      fail 'a fork whose parent'"'"'s transcript is in another of Claude Code'"'"'s project folders: its first capture holds only its own lines, with follows claude-pelse and follows_at claude-pelse-u4' "$celse"
    fi
    # The parent's transcript beside it, with a line of the fork's own (a made-up
    # SessionStart hook_success attachment carrying a uuid) ahead of the copies: the
    # copies are exactly the uuids the fork shares with the parent, so the own line ahead
    # of them is sent with the rest, and follows_at is still the last copy in file order.
    mkdir -p "$TMP/cfown"
    cap_lines "$TMP/cfown/claude-pown.jsonl" claude-pown 1 4
    write_fork "$TMP/cfown/claude-fown.jsonl" claude-fown "$TMP/cfown/claude-pown.jsonl" 1 2
    python3 - "$TMP/cfown/claude-fown.jsonl" <<'PYOW'
import json, sys
path = sys.argv[1]
rows = open(path, encoding="utf-8").read().splitlines(True)
own = json.dumps({"parentUuid": None, "isSidechain": False, "userType": "external", "cwd": "/home/ana/shop",
                  "sessionId": "claude-fown", "version": "2.1.337", "gitBranch": "feature/retries", "type": "attachment",
                  "attachment": {"type": "hook_success", "hookName": "SessionStart:resume", "content": "made up"},
                  "uuid": "claude-fown-a0", "timestamp": "2026-12-05T14:00:00.000Z"},
                 separators=(",", ":")) + "\n"
open(path, "w", encoding="utf-8").write(rows[0] + own + "".join(rows[1:]))
PYOW
    capture_hook Stop claude-fown "$TMP/cfown/claude-fown.jsonl"
    cown=$( cap_link "$TMP/cfown/claude-fown.jsonl" claude-pown claude-pown-u4 '' claude-fown-a0,claude-fown-u1,claude-fown-u2 )
    if [ "$cown" = ok ]; then
      pass 'a fork whose parent'"'"'s transcript is beside it, with an own line ahead of the copies: its first capture holds only its own lines, that one first, none of the copied uuids, with follows claude-pown and follows_at claude-pown-u4, the last copy'
    else
      fail 'a fork whose parent'"'"'s transcript is beside it, with an own line ahead of the copies: its first capture holds only its own lines, that one first, none of the copied uuids, with follows claude-pown and follows_at claude-pown-u4, the last copy' "$cown"
    fi
    # The parent's transcript is nowhere (cleaned up, or another laptop's). The hook saw
    # the fork's SessionStart (source fork), before Claude Code wrote the fork's file;
    # a copy keeps its parent's timestamp, so the lines stamped before that are the copies.
    mkdir -p "$TMP/cfgone"
    cap_lines "$TMP/cfgone/claude-pgone.jsonl" claude-pgone 1 4
    CAP_EXTRA=',"source":"fork"'
    capture_hook SessionStart claude-fgone "$TMP/cfgone/claude-fgone.jsonl"
    CAP_EXTRA=''
    export CAP_FORK_NOW=1
    write_fork "$TMP/cfgone/claude-fgone.jsonl" claude-fgone "$TMP/cfgone/claude-pgone.jsonl" 1 2
    unset CAP_FORK_NOW
    rm -f "$TMP/cfgone/claude-pgone.jsonl"
    cfgonerec="$( cap_state )/forks/claude-fgone.json"
    [ -f "$cfgonerec" ] && cgonekept=1 || cgonekept=0
    capture_hook Stop claude-fgone "$TMP/cfgone/claude-fgone.jsonl"
    cgone=$( cap_link "$TMP/cfgone/claude-fgone.jsonl" claude-pgone claude-pgone-u4 '' )
    if [ "$cgone" = ok ]; then
      pass 'a fork whose parent'"'"'s transcript is nowhere, its SessionStart seen: its first capture holds only the lines stamped after that, with follows claude-pgone and follows_at claude-pgone-u4, the last line stamped before'
    else
      fail 'a fork whose parent'"'"'s transcript is nowhere, its SessionStart seen: its first capture holds only the lines stamped after that, with follows claude-pgone and follows_at claude-pgone-u4, the last line stamped before' "$cgone"
    fi
    # Its first capture accepted, the lineage is kept in the saved place, so the record of
    # its SessionStart goes (decisions.md D24); the next wake still sends only its new
    # lines, after the last, with no link and none of the copies.
    [ -e "$cfgonerec" ] && cgonegone=0 || cgonegone=1
    export CAP_FORK_NOW=1
    write_fork "$TMP/cfgone/claude-fgone.jsonl" claude-fgone "$TMP/cfgone/claude-pgone.jsonl" 3 4
    unset CAP_FORK_NOW
    capture_hook Stop claude-fgone "$TMP/cfgone/claude-fgone.jsonl"
    cgonenext=$( cap_link "$TMP/cfgone/claude-fgone.jsonl" '' '' claude-fgone-u2 claude-fgone-u3,claude-fgone-u4 )
    if [ "$cgonekept" = 1 ] && [ "$cgonegone" = 1 ] && [ "$cgonenext" = ok ]; then
      pass 'a fork whose parent'"'"'s transcript is nowhere: the record of its SessionStart, there before its first capture, is removed once that capture is accepted, and its next wake sends only its new lines, with no link and no copies'
    else
      fail 'a fork whose parent'"'"'s transcript is nowhere: the record of its SessionStart, there before its first capture, is removed once that capture is accepted, and its next wake sends only its new lines, with no link and no copies' \
        "record there before the first capture: $cgonekept, expected 1" "record removed after it: $cgonegone, expected 1" "next wake: $cgonenext"
    fi
    # Any wake removes a fork's record left more than 30 days (a fork never captured:
    # capture off, or no turn), and keeps a younger one of a fork not captured yet.
    python3 - "$( cap_state )/forks" <<'PYOLD'
import json, os, sys, time
os.makedirs(sys.argv[1], exist_ok=True)
for name, days in (("claude-fstale", 31), ("claude-fyoung", 29)):
    path = os.path.join(sys.argv[1], name + ".json")
    json.dump({"started": time.time() - days * 86400}, open(path, "w"))
    os.utime(path, (time.time() - days * 86400,) * 2)
PYOLD
    capture_hook Stop claude-fgone "$TMP/cfgone/claude-fgone.jsonl"
    [ -e "$( cap_state )/forks/claude-fstale.json" ] && cstale=kept || cstale=removed
    [ -e "$( cap_state )/forks/claude-fyoung.json" ] && cyoung=kept || cyoung=removed
    if [ "$cstale" = removed ] && [ "$cyoung" = kept ] && [ "$cstatus" = 0 ]; then
      pass 'a wake removes a fork'"'"'s SessionStart record written 31 days ago and keeps one written 29 days ago, of a fork not captured yet'
    else
      fail 'a wake removes a fork'"'"'s SessionStart record written 31 days ago and keeps one written 29 days ago, of a fork not captured yet' \
        "31 days: $cstale, expected removed" "29 days: $cyoung, expected kept" "exit $cstatus"
    fi
    # The same, with a line of the fork's own stamped after its SessionStart (a made-up
    # SessionStart hook_success attachment carrying a uuid) ahead of the copies: the
    # copies are the lines stamped before it wherever they sit, so the own line ahead of
    # them is sent with the rest, and follows_at is still the last copy.
    mkdir -p "$TMP/cfearly"
    cap_lines "$TMP/cfearly/claude-pearly.jsonl" claude-pearly 1 4
    CAP_EXTRA=',"source":"fork"'
    capture_hook SessionStart claude-fearly "$TMP/cfearly/claude-fearly.jsonl"
    CAP_EXTRA=''
    export CAP_FORK_NOW=1
    write_fork "$TMP/cfearly/claude-fearly.jsonl" claude-fearly "$TMP/cfearly/claude-pearly.jsonl" 1 2
    unset CAP_FORK_NOW
    python3 - "$TMP/cfearly/claude-fearly.jsonl" <<'PYEA'
import datetime, json, sys
path = sys.argv[1]
rows = open(path, encoding="utf-8").read().splitlines(True)
own = json.dumps({"parentUuid": None, "isSidechain": False, "userType": "external", "cwd": "/home/ana/shop",
                  "sessionId": "claude-fearly", "version": "2.1.337", "gitBranch": "feature/retries", "type": "attachment",
                  "attachment": {"type": "hook_success", "hookName": "SessionStart:resume", "content": "made up"},
                  "uuid": "claude-fearly-a0",
                  "timestamp": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"},
                 separators=(",", ":")) + "\n"
open(path, "w", encoding="utf-8").write(rows[0] + own + "".join(rows[1:]))
PYEA
    rm -f "$TMP/cfearly/claude-pearly.jsonl"
    capture_hook Stop claude-fearly "$TMP/cfearly/claude-fearly.jsonl"
    cearly=$( cap_link "$TMP/cfearly/claude-fearly.jsonl" claude-pearly claude-pearly-u4 '' claude-fearly-a0,claude-fearly-u1,claude-fearly-u2 )
    if [ "$cearly" = ok ]; then
      pass 'a fork whose parent'"'"'s transcript is nowhere, its SessionStart seen, with an own line stamped after that ahead of the copies: its first capture holds only its own lines, that one first, with follows claude-pearly and follows_at claude-pearly-u4, the last copy'
    else
      fail 'a fork whose parent'"'"'s transcript is nowhere, its SessionStart seen, with an own line stamped after that ahead of the copies: its first capture holds only its own lines, that one first, with follows claude-pearly and follows_at claude-pearly-u4, the last copy' "$cearly"
    fi
    # Nowhere either, and no SessionStart of it seen (capture turned on mid-session): what
    # the file holds when the worker first reads it cannot be told from copies, so none of
    # it is sent, never a parent's line twice; what comes after it is, with follows and
    # no follows_at.
    mkdir -p "$TMP/cfnone"
    cap_lines "$TMP/cfnone/claude-pnone.jsonl" claude-pnone 1 4
    write_fork "$TMP/cfnone/claude-fnone.jsonl" claude-fnone "$TMP/cfnone/claude-pnone.jsonl" 1 2
    rm -f "$TMP/cfnone/claude-pnone.jsonl"
    capture_hook Stop claude-fnone "$TMP/cfnone/claude-fnone.jsonl"
    cnonefirst=$( cfk_count claude-fnone )
    write_fork "$TMP/cfnone/claude-fnone.jsonl" claude-fnone "$TMP/cfnone/claude-pnone.jsonl" 3 4
    capture_hook Stop claude-fnone "$TMP/cfnone/claude-fnone.jsonl"
    cnonenext=$( cap_link "$TMP/cfnone/claude-fnone.jsonl" claude-pnone '' '' claude-fnone-u3,claude-fnone-u4 )
    if [ "$cnonefirst" = 0 ] && [ "$cnonenext" = ok ]; then
      pass 'a fork whose parent'"'"'s transcript is nowhere and whose SessionStart was not seen: nothing of what its file held at the first read is sent; its next lines go with follows claude-pnone and no follows_at'
    else
      fail 'a fork whose parent'"'"'s transcript is nowhere and whose SessionStart was not seen: nothing of what its file held at the first read is sent; its next lines go with follows claude-pnone and no follows_at' \
        "captures at the first read: $cnonefirst, expected 0" "next: $cnonenext"
    fi

    # ── A fork's subagent thread copied from the parent's is not sent twice (D23) ──
    # Claude Code 2.1.337 copies no subagent file into a fork (hooks/README.md, measured);
    # should one copy the parent's agent-a9c8.jsonl under the fork's sessionId, the
    # lines it shares with the parent's file of the same agent are not sent, and the
    # thread's own line is.
    mkdir -p "$TMP/cfsub"
    cap_lines "$TMP/cfsub/claude-psub.jsonl" claude-psub 1 2
    write_subagent "$TMP/cfsub/claude-psub.jsonl" a9c8 3
    write_fork "$TMP/cfsub/claude-fsub.jsonl" claude-fsub "$TMP/cfsub/claude-psub.jsonl" 1 2
    python3 - "$TMP/cfsub/claude-psub/subagents/agent-a9c8.jsonl" "$TMP/cfsub/claude-fsub/subagents/agent-a9c8.jsonl" <<'PYFS'
import json, os, sys
src, dst = sys.argv[1:3]
os.makedirs(os.path.dirname(dst), exist_ok=True)
out = []
for raw in open(src, encoding="utf-8"):
    o = json.loads(raw)
    if o.get("sessionId") == "claude-psub":
        o["sessionId"] = "claude-fsub"
        out.append(o)
own = dict(out[-1], uuid="a9c8-s9", parentUuid=out[-1]["uuid"], message={"role": "user", "content": "step 9 of the fork's own search"})
open(dst, "w", encoding="utf-8").write("".join(json.dumps(o, separators=(",", ":")) + "\n" for o in out + [own]))
PYFS
    capture_hook Stop claude-fsub "$TMP/cfsub/claude-fsub.jsonl"
    cfsub=$( python3 - "$TMP/creq" "$TMP" <<'PYFT' 2>&1
import glob, json, sys
log, tmp = sys.argv[1:3]
cap = [json.loads(l)["body"] for l in open(log) if l.strip() and json.loads(l)["path"] == "/api/conversations/capture-conversation"]
sub = [(c.get("after"), c.get("last"), c.get("lines")) for c in cap if c.get("conversation") == "claude-fsub" and c.get("thread") == "a9c8"]
bad = [] if sub == [(None, "a9c8-s9", 1)] else ["thread a9c8 captures (after, last, lines) %r, expected [(None, 'a9c8-s9', 1)]" % sub]
up = "".join(open(f, encoding="utf-8").read() for f in sorted(glob.glob(tmp + "/cupload.*")))
bad += ["the upload holds the copied line %s" % u for u in ("a9c8-s1", "a9c8-s2", "a9c8-s3") if '"uuid":"%s"' % u in up]
print("; ".join(bad) or "ok")
PYFT
    )
    if [ "$cfsub" = ok ]; then
      pass 'a fork'"'"'s subagent file copied from the parent'"'"'s (same agent, the fork'"'"'s sessionId): only its own line a9c8-s9 is sent, none of the three it shares with the parent'"'"'s'
    else
      fail 'a fork'"'"'s subagent file copied from the parent'"'"'s (same agent, the fork'"'"'s sessionId): only its own line a9c8-s9 is sent, none of the three it shares with the parent'"'"'s' "$cfsub"
    fi

    # ── A conversation whose first stretch was skipped still names the one it follows ──
    # claude-cskip, started by a /clear of claude-before, opens with a line over the
    # upload bound: its first wake sends it as a SkipCapture, which carries no follows.
    # The first CaptureConversation, at the next wake, after that line, carries it.
    cap_derive "$TMP/cclear/claude-cskip.jsonl" claude-cskip clear claude-before
    python3 - "$TMP/cclear/claude-cskip.jsonl" <<'PYSK'
import json, sys
row = {"parentUuid": None, "isSidechain": False, "userType": "external", "cwd": "/home/ana/shop", "sessionId": "claude-cskip",
       "version": "2.1.337", "gitBranch": "feature/retries", "type": "user",
       "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "toolu_big", "content": list(range(400000))}]},
       "uuid": "claude-cskip-u1", "timestamp": "2026-12-05T12:01:00.000Z"}
open(sys.argv[1], "a", encoding="utf-8").write(json.dumps(row, separators=(",", ":")) + "\n")
PYSK
    capture_hook Stop claude-cskip "$TMP/cclear/claude-cskip.jsonl" BLUEPRINT_CAPTURE_UPLOAD_BYTES=2097152
    cskipfirst=$( creq_paths | tr ' ' '\n' | grep -c -e skip-capture -e capture-conversation | tr -d ' ' )
    cskipskip=$( creq_paths | tr ' ' '\n' | grep -c skip-capture | tr -d ' ' )
    cap_lines "$TMP/cclear/claude-cskip.jsonl" claude-cskip 2 3
    capture_hook Stop claude-cskip "$TMP/cclear/claude-cskip.jsonl" BLUEPRINT_CAPTURE_UPLOAD_BYTES=2097152
    cskipnext=$( cap_link "$TMP/cclear/claude-cskip.jsonl" claude-before '' claude-cskip-u1 claude-cskip-u2,claude-cskip-u3 )
    if [ "$cskipfirst" = 1 ] && [ "$cskipskip" = 1 ] && [ "$cskipnext" = ok ]; then
      pass 'a cleared conversation whose first line was skipped (over the upload bound): its first CaptureConversation, after that line, still names claude-before'
    else
      fail 'a cleared conversation whose first line was skipped (over the upload bound): its first CaptureConversation, after that line, still names claude-before' \
        "first wake: $cskipfirst requests that send, $cskipskip of them SkipCapture (expected 1 and 1): [$( creq_paths )]" "next: $cskipnext"
    fi

    # ── At SessionStart the worker finishes what it started, and only that (design "The hook (plugin)") ──
    # claude-begun was captured through u2, then its session ended before a wake sent
    # u3 and u4; claude-older, an older transcript of the project, was never started
    # (no saved place). A new session starts in the same project.
    mkdir -p "$TMP/cfin"
    cap_lines "$TMP/cfin/claude-begun.jsonl" claude-begun 1 2
    capture_hook Stop claude-begun "$TMP/cfin/claude-begun.jsonl"
    cap_lines "$TMP/cfin/claude-begun.jsonl" claude-begun 3 4
    cap_lines "$TMP/cfin/claude-older.jsonl" claude-older 1 2
    capture_hook SessionStart claude-next "$TMP/cfin/claude-next.jsonl"
    cbegun=$( cap_link "$TMP/cfin/claude-begun.jsonl" '' '' claude-begun-u2 claude-begun-u3,claude-begun-u4 )
    colder=$( grep -c 'claude-older' "$TMP/creq" )
    if [ "$cstatus" = 0 ] && [ "$cbegun" = ok ] && [ "$colder" = 0 ]; then
      pass 'at SessionStart the worker finishes claude-begun, which it had started (u3 and u4 after u2), and sends nothing of claude-older, which has no saved place'
    else
      fail 'at SessionStart the worker finishes claude-begun, which it had started (u3 and u4 after u2), and sends nothing of claude-older, which has no saved place' \
        "exit $cstatus; claude-begun: $cbegun" "requests naming claude-older: $colder, expected 0"
    fi

    # A conversation captured to its last line, after which Claude Code wrote lines with
    # no uuid (a cost-state and a queue-operation, as most transcripts end), holds nothing
    # to send: SessionStart leaves it alone. claude-more, in the same folder, got another
    # line with a uuid after such lines: it is finished, so this SessionStart did look.
    mkdir -p "$TMP/cdone"
    cap_lines "$TMP/cdone/claude-done.jsonl" claude-done 1 2
    capture_hook Stop claude-done "$TMP/cdone/claude-done.jsonl"
    printf '{"type":"cost-state","sessionId":"claude-done"}\n{"type":"queue-operation","sessionId":"claude-done"}\n' >>"$TMP/cdone/claude-done.jsonl"
    cap_lines "$TMP/cdone/claude-more.jsonl" claude-more 1 2
    capture_hook Stop claude-more "$TMP/cdone/claude-more.jsonl"
    printf '{"type":"cost-state","sessionId":"claude-more"}\n' >>"$TMP/cdone/claude-more.jsonl"
    cap_lines "$TMP/cdone/claude-more.jsonl" claude-more 3 3
    capture_hook SessionStart claude-later "$TMP/cdone/claude-later.jsonl"
    cdone=$( grep -c 'claude-done' "$TMP/creq" )
    cmore=$( cap_link "$TMP/cdone/claude-more.jsonl" '' '' claude-more-u2 claude-more-u3 )
    if [ "$cdone" = 0 ] && [ "$cmore" = ok ]; then
      pass 'at SessionStart a conversation captured to its last line, its file ending in lines with no uuid, is not sent again; one with a new line after such lines is finished'
    else
      fail 'at SessionStart a conversation captured to its last line, its file ending in lines with no uuid, is not sent again; one with a new line after such lines is finished' \
        "requests naming claude-done: $cdone, expected 0" "claude-more: $cmore"
    fi

    # ── One line at SessionStart: capture failing or behind, the first time in a repository, a masked secret (user story 8, fork CAH-1-F1) ──
    # A state of its own (XDG_STATE_HOME), so no earlier case's sends count. Each
    # SessionStart names a transcript in a folder that holds none, so it neither sends
    # nor finishes anything: what it prints is read from what the Stops left.
    cns="$TMP/cnote" cnt="$TMP/cn"
    rm -rf "$cns" "$cnt"; mkdir -p "$cnt"
    cn_start(){ cnid=$1; shift; capture_hook SessionStart "$cnid" "$TMP/cn-none/$cnid.jsonl" XDG_STATE_HOME="$cns" "$@"; }
    # cn_check <what> <n> <text>...: the last SessionStart exited 0 and printed n lines
    # on stdout holding every text, and nothing on stderr.
    cn_check(){
      cwhat=$1 cn=$2; shift 2
      cgot=$( cap_said ) clines=$( wc -l <"$TMP/cout" | tr -d ' ' ) cok=1
      for cpat in "$@"; do case $cgot in *"$cpat"*) ;; *) cok=0 ;; esac; done
      if [ "$cstatus" = 0 ] && [ "$clines" = "$cn" ] && [ "$cok" = 1 ] && [ ! -s "$TMP/cerr" ]; then
        pass "$cwhat"
      else
        fail "$cwhat" "exit $cstatus; $clines lines, expected $cn: [$cgot]" "stderr: [$( cat "$TMP/cerr" )]"
      fi
    }
    cn_start claude-n0
    cn_check 'before any send of the repository a SessionStart prints nothing: the hook asks Blueprint nothing, and nothing says yet that acme/shop is captured' 0
    cap_lines "$cnt/claude-n1.jsonl" claude-n1 1 2
    capture_hook Stop claude-n1 "$cnt/claude-n1.jsonl" XDG_STATE_HOME="$cns"
    cn_start claude-n2
    cn_check 'the first SessionStart in acme/shop after it is captured prints one line: its Claude Code conversations go to Blueprint, and BLUEPRINT_CAPTURE=off turns that off' 1 \
      'Claude Code conversations in github.com/acme/shop go to Blueprint' 'BLUEPRINT_CAPTURE=off'
    cn_start claude-n3
    cn_check 'the next session in acme/shop prints nothing' 0
    cap_clone "$TMP/cn-dots" git@github.com:ana/dotfiles.git
    capture_hook Stop claude-n1 "$cnt/claude-n1.jsonl" XDG_STATE_HOME="$cns" CLAUDE_PROJECT_DIR="$TMP/cn-dots"
    cn_start claude-n4 CLAUDE_PROJECT_DIR="$TMP/cn-dots"
    cn_check 'a SessionStart in a personal project Blueprint does not capture (github.com/ana/dotfiles) prints nothing' 0
    : >"$TMP/creq.fail"
    cap_lines "$cnt/claude-n1.jsonl" claude-n1 3 4
    capture_hook Stop claude-n1 "$cnt/claude-n1.jsonl" XDG_STATE_HOME="$cns"
    capture_hook Stop claude-n1 "$cnt/claude-n1.jsonl" XDG_STATE_HOME="$cns"
    cn_start claude-n5
    cn_check 'two failed sends in a row: a SessionStart prints nothing' 0
    capture_hook Stop claude-n1 "$cnt/claude-n1.jsonl" XDG_STATE_HOME="$cns"
    cn_start claude-n6
    cn_check 'the last three sends of acme/shop failed: a SessionStart prints one line saying capture is failing and how to see the status' 1 \
      'capture of github.com/acme/shop is failing: the last 3 sends failed' 'the secret check answered 500' '/blueprint-send shows the status'
    rm -f "$TMP/creq.fail"
    capture_hook Stop claude-n1 "$cnt/claude-n1.jsonl" XDG_STATE_HOME="$cns"
    cn_start claude-n7
    cn_check 'a send that works again: the next SessionStart prints nothing' 0
    : >"$TMP/creq.fail"
    cap_lines "$cnt/claude-n1.jsonl" claude-n1 5 6
    capture_hook Stop claude-n1 "$cnt/claude-n1.jsonl" XDG_STATE_HOME="$cns"
    rm -f "$TMP/creq.fail"
    python3 - "$cns/blueprint/capture/repositories/github.com_acme_shop.json" <<'PYAGO'
import json, sys, time
record = json.load(open(sys.argv[1]))
record["failing_since"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - 3 * 3600 - 60))
json.dump(record, open(sys.argv[1], "w"))
PYAGO
    cn_start claude-n8
    cn_check 'one failed send, the first since a send worked three hours ago: a SessionStart prints one line saying capture is 3 hours behind' 1 \
      'capture of github.com/acme/shop is 3 hours behind' '/blueprint-send shows the status'
    capture_hook Stop claude-n1 "$cnt/claude-n1.jsonl" XDG_STATE_HOME="$cns"
    write_transcript "$cnt/claude-n9.jsonl" claude-n9 stripe
    capture_hook Stop claude-n9 "$cnt/claude-n9.jsonl" XDG_STATE_HOME="$cns"
    cn_start claude-n10
    cn_check 'a send masked a secret: the next SessionStart prints one line saying so' 1 \
      'masked 1 secret in github.com/acme/shop' '/blueprint-send shows the status'
    cn_start claude-n11
    cn_check 'the session after it prints nothing: the masked secret is told once' 0

    # ── /blueprint-send: send now, show status ──
    # Blueprint was down at the turn's Stop; blueprint-send sends what was unsent and
    # prints the repository's status after its own line.
    write_transcript "$TMP/claude-unsent.jsonl" claude-unsent plain
    : >"$TMP/creq.down"
    capture_hook Stop claude-unsent "$TMP/claude-unsent.jsonl"
    rm -f "$TMP/creq.down"
    capture_send -- --transcript "$TMP/claude-unsent.jsonl"
    cverdict=$( cap_sent "$TMP/claude-unsent.jsonl" '' ) cgot=$( cap_said ) clines=$( wc -l <"$TMP/cout" | tr -d ' ' )
    case $cgot in 'blueprint-send: sent 5 lines of claude-unsent'*' | blueprint-send: status: capture of github.com/acme/shop works: the last send, at '*', did not fail; '*' masked in all') csaid=1 ;; *) csaid=0 ;; esac
    if [ "$cstatus" = 0 ] && [ "$cverdict" = ok ] && [ "$clines" = 2 ] && [ "$csaid" = 1 ]; then
      pass 'blueprint-send sends what the down Blueprint left unsent, then prints the status: two lines, exit 0'
    else
      fail 'blueprint-send sends what the down Blueprint left unsent, then prints the status: two lines, exit 0' "exit $cstatus; $cverdict" "stdout: [$cgot]"
    fi

    # ── No path prints a question or a block decision (concern C3) ──
    case $( cat "$TMP/cprinted" ) in
      '') pass 'no capture hook run in this section printed anything: no question, no block decision' ;;
      *) fail 'no capture hook run in this section printed anything: no question, no block decision' "printed: [$( cat "$TMP/cprinted" )]" ;;
    esac

    # Never blocks, whatever arrives: no payload, garbage, no project dir.
    cbad=''
    for ev in UserPromptSubmit Stop SubagentStop SessionEnd SessionStart; do
      for cscript in $( capture_args "$ev" ); do
        cap_env "$HOOK_SH" "$cscript" >/dev/null 2>&1 </dev/null || cbad="$cbad $ev-empty"
        printf 'not json' | cap_env "$HOOK_SH" "$cscript" >/dev/null 2>&1 || cbad="$cbad $ev-garbage"
        env -u CLAUDE_PROJECT_DIR -u XDG_STATE_HOME HOME="$chome" BLUEPRINT_CAPTURE_FOREGROUND=1 "$HOOK_SH" "$cscript" >/dev/null 2>&1 </dev/null || cbad="$cbad $ev-no-project"
      done
    done
    if [ -z "$cbad" ] && [ -n "$( capture_args Stop )" ]; then
      pass 'an empty payload, garbage and no CLAUDE_PROJECT_DIR all exit 0'
    else
      fail 'an empty payload, garbage and no CLAUDE_PROJECT_DIR all exit 0' "non-zero on:$cbad"
    fi
  fi
  stop_capture_server
  if [ -n "$CAPTURE_PORT" ]; then
    write_transcript "$TMP/claude-gone.jsonl" claude-gone plain
    capture_send -- --transcript "$TMP/claude-gone.jsonl"
    cout=$( head -n 1 "$TMP/cout" ) clines=$( wc -l <"$TMP/cout" | tr -d ' ' )
    case $cout in *'unreachable'*) csaid=1 ;; *) csaid=0 ;; esac
    case $( sed -n 2p "$TMP/cout" ) in 'blueprint-send: status: capture of github.com/acme/shop is failing: the last '*'unreachable'*) ;; *) csaid=0 ;; esac
    if [ "$cstatus" = 1 ] && [ "$clines" = 2 ] && [ "$csaid" = 1 ]; then
      pass 'blueprint-send with Blueprint unreachable: its line and the status, exit 1, nothing sent'
    else
      fail 'blueprint-send with Blueprint unreachable: its line and the status, exit 1, nothing sent' "exit $cstatus; lines $clines" "stdout: [$( cat "$TMP/cout" )] stderr: [$( cat "$TMP/cerr" )]"
    fi
  fi
fi

# ── The hook wakes a detached worker and returns at once (CAH-1 F6, concern C3) ──
#
# On UserPromptSubmit, Stop, SubagentStop, SessionEnd and SessionStart the hook
# only wakes hooks/blueprint-capture-worker.py in a session and process group of
# its own, stdio closed, and exits; the worker appends one line to
# <state>/blueprint/capture/worker.log naming the event, the session, the
# transcript, agent_transcript_path, source and reason. Two things prove the
# order, not a clock: the stub holds every request until the hook has returned
# (start_capture_server hold, released by $TMP/creq.release), and the log is a
# FIFO nobody reads while the hook runs. A hook that waits for Blueprint, or for a
# worker writing in the foreground, cannot return by itself: cap-timed.py kills it
# at 10 s (status 124), and a line read afterwards was written after it returned.
# A request log read before the release is empty by construction (the stub logs a
# request when it answers it), so it is no evidence and no verdict reads it. The
# worker's requests time out 30 s after it sends them (REQUEST_S in
# blueprint-capture.py), so the release must come within 30 s of the hook
# returning; only cap-detached.py runs in between. The suite's entry point is
# cli (cap_env), an interactive session, whose Stop hook waits for nothing.
# A hook that waits a while and then gives up passes both; a clock catches it,
# read against a control rather than a fixed number so load moves no verdict:
# each event also runs cap-control.sh, a stand-in that is none of the hook's code
# (the same sh line starting python3 on cap-control.py, which reads the payload
# from stdin, imports the standard-library modules the worker module imports and
# parses the JSON), once before the hook and once after the worker's line, and
# each hook's time less the mean of the two controls run beside it, the median of the
# five, stays within 250 ms or the controls' median, whichever is more. Load slows hook
# and control alike, and pairing each hook with the controls beside it keeps load that
# comes and goes (other suites on the machine) out of the verdict; a
# wait anywhere in the hook (blueprint-capture.sh, the worker module's import,
# main(), hook()) grows the hook's time and not the control's, which runs none of
# that code.
# Every other capture case sets BLUEPRINT_CAPTURE_FOREGROUND=1 (cap_env), which
# runs the worker to its end before the hook returns.

printf '\nblueprint-capture worker (CAH-1 F6): the hook wakes it and returns at once\n'

# cap-timed.py <payload file> <out prefix> -- cmd...: cmd in a session and process
# group of its own with the payload on stdin and its stdout and stderr on pipes, as
# Claude Code runs a hook; prints its exit status, the milliseconds until it exited
# and both pipes reached EOF (a process that inherited either holds it open), and
# its pid. It kills the group at 10 s (status 124); a pipe still open 5 s in is
# status 125, the output read until then kept in <out prefix>.out and .err.
cat >"$TMP/cap-timed.py" <<'PYTM'
import os, selectors, signal, subprocess, sys, time
payload, prefix, cmd = sys.argv[1], sys.argv[2], sys.argv[4:]
t = time.monotonic()
with open(payload, "rb") as i:
    p = subprocess.Popen(cmd, stdin=i, stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True)
got = {p.stdout: b"", p.stderr: b""}
sel = selectors.DefaultSelector()
for f in got:
    sel.register(f, selectors.EVENT_READ)
while sel.get_map() and time.monotonic() - t < 5:
    for key, _ in sel.select(timeout=0.05):
        chunk = os.read(key.fileobj.fileno(), 65536)
        if chunk:
            got[key.fileobj] += chunk
        else:
            sel.unregister(key.fileobj)
still_open = bool(sel.get_map())
try:
    rc = p.wait(timeout=max(0.1, 10 - (time.monotonic() - t)))
except subprocess.TimeoutExpired:
    os.killpg(p.pid, signal.SIGKILL)
    p.wait()
    rc = 124
ms = int((time.monotonic() - t) * 1000)
for f in got:
    f.close()
open(prefix + ".out", "wb").write(got[p.stdout])
open(prefix + ".err", "wb").write(got[p.stderr])
print(125 if still_open and rc != 124 else rc, ms, p.pid)
PYTM

# cap-control.sh: the control the hook is timed against, built like
# blueprint-capture.sh (python3 looked up, then started on one script) but
# running only cap-control.py, whose exit status it passes on so a broken
# control shows.
cat >"$TMP/cap-control.sh" <<'SHCT'
command -v python3 >/dev/null 2>&1 || exit 0
python3 "$(dirname -- "$0")/cap-control.py"
exit $?
SHCT
cat >"$TMP/cap-control.py" <<'PYCT'
import datetime, importlib.machinery, importlib.util, json, os, subprocess, sys
json.loads(sys.stdin.read())
PYCT

# cap-detached.py <hook pid> <needle>: the worker a hook woke (the one
# blueprint-capture-worker.py run process whose arguments hold the needle), "ok"
# when it leads a session and a process group of its own, none of them the hook's,
# and, where /proc shows them, its stdin, stdout and stderr are /dev/null; then the
# payload keys it was given, sorted, after a tab.
cat >"$TMP/cap-detached.py" <<'PYDT'
import json, os, subprocess, sys
hook, needle = int(sys.argv[1]), sys.argv[2]
ps = subprocess.run(["ps", "-A", "-ww", "-o", "pid=", "-o", "args="], capture_output=True, text=True).stdout
found = [(int(l.split(None, 1)[0]), l.split(None, 1)[1]) for l in ps.splitlines()
         if "blueprint-capture-worker.py run " in l and needle in l]
if len(found) != 1:
    print("%d workers running with %s, expected 1\t" % (len(found), needle)); sys.exit()
w, args = found[0]
bad = []
try:
    sid, pgid = os.getsid(w), os.getpgid(w)
    if sid != w or sid == hook:
        bad.append("session %d, expected its own (%d), not the hook's (%d)" % (sid, w, hook))
    if pgid != w or pgid == hook:
        bad.append("process group %d, expected its own (%d), not the hook's (%d)" % (pgid, w, hook))
    if os.path.isdir("/proc/%d/fd" % w):
        for n in (0, 1, 2):
            to = os.readlink("/proc/%d/fd/%d" % (w, n))
            if to != "/dev/null":
                bad.append("fd %d is %s, expected /dev/null" % (n, to))
except OSError as err:
    bad.append("worker %d: %s" % (w, err))
try:
    keys = ",".join(sorted(json.loads(args.split("blueprint-capture-worker.py run ", 1)[1])))
except ValueError:
    keys = "unreadable"
print("%s\t%s" % ("; ".join(bad) or "ok", keys))
PYDT

# cap-fifo.py <fifo> <seconds>: the first line a writer puts in the FIFO, or
# nothing when none comes in time. A writer's open blocks until this one opens
# the FIFO, so what it prints was written after this started.
cat >"$TMP/cap-fifo.py" <<'PYFF'
import signal, sys
def late(*a):
    raise TimeoutError
signal.signal(signal.SIGALRM, late)
signal.alarm(int(sys.argv[2]))
try:
    with open(sys.argv[1], encoding="utf-8") as f:
        sys.stdout.write(f.readline())
except TimeoutError:
    pass
PYFF

# cap_payload <event> <session id>: the event's payload as Claude Code sends it,
# with the fields of its own (prompt; stop_hook_active; agent_id, agent_type,
# agent_transcript_path; reason; source). Made up: no transcript is read here.
cap_payload(){
  case $1 in
    UserPromptSubmit) cextra=',"prompt":"why do the retries stop at three?"' ;;
    Stop) cextra=',"stop_hook_active":false' ;;
    SubagentStop) cextra=',"stop_hook_active":false,"agent_id":"a1b2","agent_type":"Explore","agent_transcript_path":"'"$TMP/$2/subagents/agent-a1b2.jsonl"'"' ;;
    SessionEnd) cextra=',"reason":"clear"' ;;
    SessionStart) cextra=',"source":"clear"' ;;
  esac
  printf '{"session_id":"%s","transcript_path":"%s","cwd":"%s","hook_event_name":"%s"%s}' \
    "$2" "$TMP/claude-7f3a.jsonl" "$cwork" "$1" "$cextra"
}

# cap_line_ok <event> <session id> <line>: "ok" when the worker's line is one JSON
# object naming what the payload of cap_payload carries, else what differs.
cap_line_ok(){
  python3 - "$1" "$2" "$3" "$TMP" <<'PYLN' 2>&1
import datetime, json, sys
ev, sid, line, tmp = sys.argv[1:5]
try:
    got = json.loads(line)
except ValueError:
    print("not one JSON line: %r" % line); sys.exit()
want = {"event": ev, "session_id": sid, "transcript_path": tmp + "/claude-7f3a.jsonl",
        "agent_transcript_path": tmp + "/" + sid + "/subagents/agent-a1b2.jsonl" if ev == "SubagentStop" else "",
        "source": "clear" if ev == "SessionStart" else "", "reason": "clear" if ev == "SessionEnd" else ""}
bad = ["%s = %r, expected %r" % (k, got.get(k), v) for k, v in want.items() if got.get(k) != v]
try:
    datetime.datetime.strptime(got.get("at", ""), "%Y-%m-%dT%H:%M:%S.%fZ")
except (TypeError, ValueError):
    bad.append("at = %r is not a UTC time" % got.get("at"))
print("; ".join(bad) or "ok")
PYLN
}

if command -v python3 >/dev/null 2>&1 && command -v mkfifo >/dev/null 2>&1; then
  start_capture_server hold
  if [ -z "$CAPTURE_PORT" ]; then
    fail 'the holding capture stub server starts' 'no port'
  else
    capture_setup
    # Conversation claude-wake stands at its line u5 in Blueprint, so a wake finds
    # nothing new until the turn SessionEnd closes is appended (its u6 and u7).
    write_transcript "$TMP/claude-7f3a.jsonl" claude-wake plain
    printf '{"claude-wake": "claude-wake-u5"}
' >"$TMP/creq.seed"
    cstate="$chome/.local/state/blueprint/capture"
    clog="$cstate/worker.log"
    mkdir -p "$cstate/notices"
    # Ana has seen the line that says acme/shop is captured, so SessionStart, whose
    # workers before it learn that, prints nothing here either.
    printf '{"captured": true}\n' >"$cstate/notices/github.com_acme_shop.json"
    chooks='' cctls='' cctlbad=''
    for ev in UserPromptSubmit Stop SubagentStop SessionEnd SessionStart; do
      cscript=$( capture_args "$ev" )
      if [ -z "$cscript" ]; then
        fail "$ev: hooks.json runs blueprint-capture.sh" 'no blueprint-capture.sh entry under it'
        continue
      fi
      rm -f "$clog" "$TMP/creq.release"; mkfifo "$clog"
      : >"$TMP/creq"
      [ "$ev" = SessionEnd ] && write_transcript "$TMP/claude-7f3a.jsonl" claude-wake later
      cap_payload "$ev" claude-wake >"$TMP/cpay"
      cctl=$( cap_env python3 "$TMP/cap-timed.py" "$TMP/cpay" "$TMP/cctl" -- "$HOOK_SH" "$TMP/cap-control.sh" )
      cctls="$cctls $( printf '%s' "$cctl" | cut -d' ' -f2 )"
      [ "${cctl%% *}" = 0 ] && [ ! -s "$TMP/cctl.out" ] && [ ! -s "$TMP/cctl.err" ] || cctlbad="$cctlbad $ev: [$cctl] stdout [$( cat "$TMP/cctl.out" )] stderr [$( cat "$TMP/cctl.err" )];"
      ctimed=$( cap_env BLUEPRINT_CAPTURE_FOREGROUND= \
        python3 "$TMP/cap-timed.py" "$TMP/cpay" "$TMP/ctimed" -- "$HOOK_SH" "$cscript" )
      crc=${ctimed%% *} crest=${ctimed#* }
      cms=${crest%% *} cpid=${crest#* }
      chooks="$chooks $cms"
      # The worker is still running here: its requests are held, its line not written.
      cdet=$( python3 "$TMP/cap-detached.py" "$cpid" "$TMP/claude-7f3a.jsonl" )
      : >"$TMP/creq.release"
      cline=$( python3 "$TMP/cap-fifo.py" "$clog" 30 )
      cverdict=$( cap_line_ok "$ev" claude-wake "$cline" )
      cctl=$( cap_env python3 "$TMP/cap-timed.py" "$TMP/cpay" "$TMP/cctl" -- "$HOOK_SH" "$TMP/cap-control.sh" )
      cctls="$cctls $( printf '%s' "$cctl" | cut -d' ' -f2 )"
      [ "${cctl%% *}" = 0 ] && [ ! -s "$TMP/cctl.out" ] && [ ! -s "$TMP/cctl.err" ] || cctlbad="$cctlbad $ev: [$cctl] stdout [$( cat "$TMP/cctl.out" )] stderr [$( cat "$TMP/cctl.err" )];"
      if [ "$crc" = 0 ] && [ ! -s "$TMP/ctimed.out" ] && [ ! -s "$TMP/ctimed.err" ] && [ "$cverdict" = ok ]; then
        pass "$ev, Blueprint holding every answer until the hook returns: the hook exits 0 printing nothing, and the worker writes its line naming $ev after it returned"
      else
        fail "$ev, Blueprint holding every answer until the hook returns: the hook exits 0 printing nothing, and the worker writes its line naming $ev after it returned" \
          "exit $crc after $cms ms (expected 0; 124 is cap-timed.py killing a hook that waited, 125 a hook still running 5 s in)" "stdout: [$( cat "$TMP/ctimed.out" )] stderr: [$( cat "$TMP/ctimed.err" )]" "line: [$cline] $cverdict"
      fi
      cdetv=$( printf '%s' "$cdet" | cut -f1 ) ckeys=$( printf '%s' "$cdet" | cut -f2 )
      if [ "$cdetv" = ok ]; then
        pass "$ev: the worker leads a session and a process group of its own, stdin, stdout and stderr on /dev/null"
      else
        fail "$ev: the worker leads a session and a process group of its own, stdin, stdout and stderr on /dev/null" "$cdetv"
      fi
      if [ "$ev" = SubagentStop ]; then
        # The worker gets only the payload keys it reads, not agent_id, agent_type or stop_hook_active.
        if [ "$ckeys" = agent_transcript_path,cwd,hook_event_name,session_id,transcript_path ]; then
          pass 'SubagentStop: the worker is given only the payload keys it reads'
        else
          fail 'SubagentStop: the worker is given only the payload keys it reads' "got [$ckeys], expected [agent_transcript_path,cwd,hook_event_name,session_id,transcript_path]"
        fi
      fi
      if [ "$ev" = SessionEnd ]; then
        # Ana ends the session right after a turn (CAH-1-F6): the send outlives the hook.
        cexpect="$CAP_PROGRESS $CAP_SENDS"
        cafter=$( creq_paths )
        if [ "$crc" = 0 ] && [ "$cafter" = "$cexpect" ]; then
          pass 'Ana ends the session right after a turn: the SessionEnd hook returns before Blueprint answers a request, and the worker it woke sends the turn after it'
        else
          fail 'Ana ends the session right after a turn: the SessionEnd hook returns before Blueprint answers a request, and the worker it woke sends the turn after it' \
            "exit $crc after $cms ms" "requests after: [$cafter], expected [$cexpect]"
        fi
      fi
      rm -f "$clog"
    done
    # A hook that waits a while and gives up: each hook against the two controls beside it, the median of the five.
    cclock=$( python3 -c '
import statistics, sys
hooks, ctls = [[int(x) for x in a.split()] for a in sys.argv[1:3]]
if len(hooks) != 5 or len(ctls) != 10:
    print("timed %d hooks and %d controls, expected 5 and 10" % (len(hooks), len(ctls))); sys.exit()
# Each hook against the two controls run beside it, before and after: load that comes
# and goes while the suite runs moves both, so the excess is what the hook adds.
over = [hk - (ctls[2 * i] + ctls[2 * i + 1]) / 2 for i, hk in enumerate(hooks)]
x, c = statistics.median(over), statistics.median(ctls)
limit = max(250, c)
print("ok: hooks %s ms, %d ms over the controls beside each (median of %s), limit %d ms, controls %s ms" % (hooks, x, [int(o) for o in over], limit, ctls) if x <= limit else "hooks took %d ms more than the controls (cap-control.sh) run beside each (median of %s), over %d ms, 250 ms or the controls median, whichever is more: hooks %s ms, controls %s ms"
      % (x, [int(o) for o in over], limit, hooks, ctls))' "$chooks" "$cctls" 2>&1 )
    if [ -z "$cctlbad" ]; then
      pass 'the control cap-control.sh exits 0 printing nothing, all ten times'
    else
      fail 'the control cap-control.sh exits 0 printing nothing, all ten times' "$cctlbad"
    fi
    if [ "${cclock%%:*}" = ok ]; then
      pass 'the hook takes no longer than the cap-control.sh runs beside it, python3 reading the payload with the same imports and none of the hook'"'"'s code, plus 250 ms or their median time ('"${cclock#ok: }"')'
    else
      fail 'the hook takes no longer than the cap-control.sh runs beside it, python3 reading the payload with the same imports and none of the hook'"'"'s code, plus 250 ms or their median time' "$cclock"
    fi

    # The stub answers at once from here on.
    : >"$TMP/creq.release"
    # Foreground (BLUEPRINT_CAPTURE_FOREGROUND=1): the line is there when the hook returns.
    cscript=$( capture_args Stop )
    cap_payload Stop claude-fg | cap_env "$HOOK_SH" "$cscript" >"$TMP/cout" 2>"$TMP/cerr"
    cstatus=$?
    cline=$( cat "$clog" 2>/dev/null )
    cverdict=$( cap_line_ok Stop claude-fg "$cline" )
    if [ "$cstatus" = 0 ] && [ "$cverdict" = ok ] && [ ! -s "$TMP/cout" ]; then
      pass 'in foreground mode the worker'"'"'s line is in the log when the hook returns'
    else
      fail 'in foreground mode the worker'"'"'s line is in the log when the hook returns' "exit $cstatus; line [$cline] $cverdict" "stdout: [$( cat "$TMP/cout" )]"
    fi
    rm -f "$clog"
    # BLUEPRINT_CAPTURE=off wakes nothing.
    cap_payload Stop claude-off | cap_env BLUEPRINT_CAPTURE=off "$HOOK_SH" "$cscript" >"$TMP/cout" 2>"$TMP/cerr"
    cstatus=$?
    if [ "$cstatus" = 0 ] && [ ! -e "$clog" ] && [ ! -s "$TMP/cout" ] && [ ! -s "$TMP/cerr" ]; then
      pass 'BLUEPRINT_CAPTURE=off: the hook wakes no worker and prints nothing'
    else
      fail 'BLUEPRINT_CAPTURE=off: the hook wakes no worker and prints nothing' "exit $cstatus; log: [$( cat "$clog" 2>/dev/null )]" "stdout: [$( cat "$TMP/cout" )] stderr: [$( cat "$TMP/cerr" )]"
    fi
    # The worker gets only the payload keys it reads: a 2 MiB prompt, longer than one
    # argument may be (Linux) and than all of them together (macOS), still wakes it.
    cscript=$( capture_args UserPromptSubmit )
    rm -f "$clog"; mkfifo "$clog"
    python3 -c 'import json, sys; print(json.dumps({"session_id": "claude-big", "transcript_path": sys.argv[1] + "/claude-7f3a.jsonl", "hook_event_name": "UserPromptSubmit", "prompt": "p" * (2 << 20)}))' "$TMP" >"$TMP/cpay"
    ctimed=$( cap_env BLUEPRINT_CAPTURE_FOREGROUND= python3 "$TMP/cap-timed.py" "$TMP/cpay" "$TMP/ctimed" -- "$HOOK_SH" "$cscript" )
    cline=$( python3 "$TMP/cap-fifo.py" "$clog" 10 )
    cverdict=$( cap_line_ok UserPromptSubmit claude-big "$cline" )
    if [ "$ctimed" != "${ctimed#0 }" ] && [ "$cverdict" = ok ]; then
      pass 'a 2 MiB prompt: the hook exits 0 and the worker still writes its line'
    else
      fail 'a 2 MiB prompt: the hook exits 0 and the worker still writes its line' "status and ms: $ctimed" "line: [$( printf '%.200s' "$cline" )] $cverdict"
    fi
    rm -f "$clog"
    # No python3 on PATH: silent, exit 0.
    cshabs=$( command -v "$HOOK_SH" )
    cscript=$( capture_args Stop )
    cap_payload Stop claude-nopy | cap_env PATH=/nonexistent "$cshabs" "$cscript" >"$TMP/cout" 2>"$TMP/cerr"
    cstatus=$?
    if [ "$cstatus" = 0 ] && [ ! -s "$TMP/cout" ] && [ ! -s "$TMP/cerr" ]; then
      pass 'no python3 on PATH: exit 0, nothing printed'
    else
      fail 'no python3 on PATH: exit 0, nothing printed' "exit $cstatus" "stdout: [$( cat "$TMP/cout" )] stderr: [$( cat "$TMP/cerr" )]"
    fi

    # ── SessionStart's own work is bounded (concern C3, decisions.md D26) ──
    # What the session waits for at SessionStart (the module load, a fork's start
    # written, notices()'s git call and the local record it reads) gets 1 s in all
    # (START_S in blueprint-capture-worker.py): a local record made slow cannot hold
    # the session. Here the repository's record is a FIFO nobody writes, then git sleeps
    # 8 s. The hook must exit 0 within the bound plus 2.5 s, printing nothing. The
    # payload's transcript is nowhere, so the worker it wakes sends nothing and never
    # reads the FIFO.
    cscript=$( capture_args SessionStart )
    cslow="$TMP/cslow" cslow2="$TMP/cslow2"
    rm -rf "$cslow" "$cslow2" "$TMP/cslowbin"
    mkdir -p "$cslow/blueprint/capture/repositories" "$cslow2/blueprint/capture/repositories" "$TMP/cslowbin"
    mkfifo "$cslow/blueprint/capture/repositories/github.com_acme_shop.json"
    printf '{"repository": "github.com/acme/shop", "captured": true}\n' >"$cslow2/blueprint/capture/repositories/github.com_acme_shop.json"
    printf '#!/bin/sh\nexec sleep 8\n' >"$TMP/cslowbin/git"; chmod +x "$TMP/cslowbin/git"
    printf '{"session_id":"claude-slow","transcript_path":"%s","cwd":"%s","hook_event_name":"SessionStart","source":"startup"}' \
      "$TMP/cslow-none/claude-slow.jsonl" "$cwork" >"$TMP/cpay"
    for cslowcase in 'the repository'"'"'s record a FIFO nobody writes' 'git sleeping 8 s'; do
      case $cslowcase in
        git*) ctimed=$( cap_env BLUEPRINT_CAPTURE_FOREGROUND= XDG_STATE_HOME="$cslow2" PATH="$TMP/cslowbin:$PATH" \
                python3 "$TMP/cap-timed.py" "$TMP/cpay" "$TMP/ctimed" -- "$HOOK_SH" "$cscript" ) ;;
        *) ctimed=$( cap_env BLUEPRINT_CAPTURE_FOREGROUND= XDG_STATE_HOME="$cslow" \
             python3 "$TMP/cap-timed.py" "$TMP/cpay" "$TMP/ctimed" -- "$HOOK_SH" "$cscript" ) ;;
      esac
      crc=${ctimed%% *} crest=${ctimed#* }
      cms=${crest%% *}
      if [ "$crc" = 0 ] && [ "$cms" -le 3500 ] && [ ! -s "$TMP/ctimed.out" ] && [ ! -s "$TMP/ctimed.err" ]; then
        pass "SessionStart with $cslowcase: the hook exits 0 within 3500 ms (the 1 s bound plus 2.5 s), printing nothing ($cms ms)"
      else
        fail "SessionStart with $cslowcase: the hook exits 0 within 3500 ms (the 1 s bound plus 2.5 s), printing nothing" \
          "exit $crc after $cms ms (124 is cap-timed.py killing a hook still running at 10 s, 125 one still running 5 s in)" "stdout: [$( cat "$TMP/ctimed.out" )] stderr: [$( cat "$TMP/ctimed.err" )]"
      fi
    done
    rm -f "$cslow/blueprint/capture/repositories/github.com_acme_shop.json"
    # The same record with git answering: the first-time line is printed, and kept as
    # told; the slow run above, which printed nothing, kept nothing.
    ctimed=$( cap_env BLUEPRINT_CAPTURE_FOREGROUND= XDG_STATE_HOME="$cslow2" \
      python3 "$TMP/cap-timed.py" "$TMP/cpay" "$TMP/ctimed" -- "$HOOK_SH" "$cscript" )
    ctold=$( cat "$cslow2/blueprint/capture/notices/github.com_acme_shop.json" 2>/dev/null )
    if [ "${ctimed%% *}" = 0 ] && [ "$( cat "$TMP/ctimed.out" )" = 'Blueprint: Claude Code conversations in github.com/acme/shop go to Blueprint, secrets masked; BLUEPRINT_CAPTURE=off in your own Claude Code settings turns that off' ] \
        && [ ! -s "$TMP/ctimed.err" ] && [ "$ctold" = '{"captured": true}' ]; then
      pass 'SessionStart with the record readable and git answering, the worker woken detached: the first-time line is printed, then kept as told'
    else
      fail 'SessionStart with the record readable and git answering, the worker woken detached: the first-time line is printed, then kept as told' \
        "status and ms: $ctimed" "stdout: [$( cat "$TMP/ctimed.out" )] stderr: [$( cat "$TMP/ctimed.err" )]" "told: [$ctold], expected [{\"captured\": true}]"
    fi
    # session_start in-process, START_S set to 0.3 s and notices() made up: lines found in
    # time are printed and then kept; lines found after the deadline are neither printed
    # nor kept, even once found.
    cstartv=$( python3 -B - "$PLUGIN/hooks/blueprint-capture-worker.py" <<'PYST' 2>&1
import importlib.machinery, importlib.util, io, json, sys, threading, time
loader = importlib.machinery.SourceFileLoader("capture_worker", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("capture_worker", loader))
loader.exec_module(m)
kept, release, bad = [], threading.Event(), []
class Fake:
    def __init__(self, slow):
        self.slow = slow
    def notices(self, env, project, cwd, session_id=""):
        if self.slow:
            release.wait(3)
        return ["Blueprint: made up"], lambda: kept.append("slow" if self.slow else "fast")
m.START_S = 0.3
m.run = lambda env, raw: None
for slow in (False, True):
    fake = Fake(slow)
    m.capture_module = lambda: fake
    out, real = io.StringIO(), sys.stdout
    sys.stdout = out
    t = time.monotonic()
    m.hook({"BLUEPRINT_CAPTURE_FOREGROUND": "1", "CLAUDE_PROJECT_DIR": "/nonexistent"},
           json.dumps({"hook_event_name": "SessionStart", "session_id": "claude-made-up"}))
    ms = int((time.monotonic() - t) * 1000)
    sys.stdout = real
    if not slow:
        if out.getvalue() != "Blueprint: made up\n" or kept != ["fast"]:
            bad.append("found in time: printed %r, kept %r; expected 'Blueprint: made up\\n' and ['fast']" % (out.getvalue(), kept))
    else:
        release.set()
        time.sleep(0.8)
        if out.getvalue() or ms > 1000 or kept != ["fast"]:
            bad.append("found late: printed %r after %d ms, kept %r; expected nothing within 1000 ms and ['fast']" % (out.getvalue(), ms, kept))
print("; ".join(bad) or "ok")
PYST
)
    if [ "$cstartv" = ok ]; then
      pass 'SessionStart'"'"'s lines found within START_S are printed, then kept as told; found after it, neither printed nor kept, and the hook returns at START_S'
    else
      fail 'SessionStart'"'"'s lines found within START_S are printed, then kept as told; found after it, neither printed nor kept, and the hook returns at START_S' "$cstartv"
    fi
  fi
  stop_capture_server
else
  fail 'the capture worker cases need python3 and mkfifo' 'one is missing on this machine'
fi

# ── Signing a laptop in to pv4 and connecting a checkout (bin/blueprint-pv4) ──
#
# 1.12 (design seams 1 and 2, AC7). `blueprint-pv4 login --host <h>` signs this
# laptop in by RFC 8628 device code as the client `blueprint-cli` and keeps the
# `pv4s_` token owner-only in ~/.config/blueprint-pv4/credentials.json, keyed by
# host; `connect` reads HubCards for this checkout's origin and keeps the cards
# on its branch: one is recorded in the git dir's blueprint-pv4-connection.json,
# none is CONNECT_NO_SESSION (nothing is started, U1-12-F6 A), several are
# CONNECT_SEVERAL and `--session <id>` records the one picked. The pv4 server is
# a python stub on an ephemeral port that logs every request; HOME points at a
# temp dir in every case, so the real ~/.config is never read or written.

printf '\nblueprint-pv4 (device sign-in, connect)\n'

PV4_BIN="$PLUGIN/bin/blueprint-pv4"

cat >"$TMP/pv4-server.py" <<'PYPV4'
# A pv4 tenant stub. POST /device/code answers a code to the declared
# client blueprint-cli only; POST /device/token answers authorization_pending
# once, then the pv4s_ token (approved at once); GET /session answers who the
# bearer is; POST /sign-out ends it; GET /api/session_engine/hub-card
# answers the cards in the file argv[2] filtered by repository and session, and
# refuses any other filter with a 422, as pv4's /api read of HubCard does; the
# deleted /api/session_engine/hub-cards is a 404 like any unknown route. Every request is a JSON line in argv[1].
#
# The laptop listener's half (1.12 slice 9) follows the JSON script in argv[3],
# re-read on each request: POST /api/session_engine/session/<id>/<command>
# (attach-laptop, detach-laptop, answer-laptop-ring, as JSON, the shape pv4's /api
# commands take) answers 200 {}, an answer-laptop-ring taking the script's
# "answer"["<run>"] replies in turn ([status, body], the last repeated); GET
# /live/session_engine/session-boards is the script's "streams"[n] for the n-th
# connection (the last repeated): its frames as pv4's live hub writes them
# (live/stream.go: `id:` for an update, `event: <name>`, `data: <json>`), then the
# stream closes, or with "hold" pings until the client goes; GET
# /api/session_engine/open-laptop-rings lists the script's "open" rows on the
# session_id asked whose "from_stream" connection has opened and whose run no
# answer has taken yet, as the read model drops an answered ring.
import json, sys, threading, time, urllib.parse
from http.server import BaseHTTPRequestHandler, HTTPServer
try:
    from http.server import ThreadingHTTPServer
except ImportError:  # before 3.7
    from socketserver import ThreadingMixIn
    class ThreadingHTTPServer(ThreadingMixIn, HTTPServer):
        daemon_threads = True
log_path, cards_path = sys.argv[1], sys.argv[2]
script_path = sys.argv[3] if len(sys.argv) > 3 else ""
TOKEN = "pv4s_stubtoken0123456789"
polls = {"n": 0}
lock = threading.Lock()
listen = {"streams": 0, "taken": set(), "answers": {}}
def script():
    try:
        return json.load(open(script_path))
    except (OSError, ValueError):
        return {}
class H(BaseHTTPRequestHandler):
    def reply(self, status, obj):
        body = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def log(self, form, body=None):
        u = urllib.parse.urlsplit(self.path)
        entry = {"method": self.command, "path": u.path, "query": dict(urllib.parse.parse_qsl(u.query)),
                 "auth": self.headers.get("Authorization", ""), "form": form}
        if body is not None: entry["json"] = body
        with lock:
            open(log_path, "a").write(json.dumps(entry) + "\n")
        return u, entry
    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length") or 0)).decode()
        if self.headers.get("Content-Type", "").startswith("application/json"):
            try:
                body = json.loads(raw or "null")
            except ValueError:
                body = "not JSON: " + raw
            form = {}
        else:
            body, form = None, dict(urllib.parse.parse_qsl(raw))
        u, _ = self.log(form, body)
        parts = u.path.split("/")
        if len(parts) == 6 and parts[:4] == ["", "api", "session_engine", "session"]:
            if self.headers.get("Authorization", "") != "Bearer " + TOKEN:
                self.reply(401, {"message": "sign in first"}); return
            if parts[5] == "answer-laptop-ring" and isinstance(body, dict):
                run = str(body.get("run"))
                replies = script().get("answer", {}).get(run) or [[200, {}]]
                with lock:
                    n = listen["answers"].get(run, 0)
                    listen["answers"][run] = n + 1
                status, out = replies[min(n, len(replies) - 1)]
                if status == 200:
                    with lock: listen["taken"].add(run)
                self.reply(status, out); return
            if parts[5] in ("attach-laptop", "detach-laptop"):
                self.reply(200, {}); return
            self.reply(404, {"error": "no such route"}); return
        if u.path == "/device/code":
            if form.get("client_id") != "blueprint-cli":
                self.reply(400, {"error": "invalid_client", "error_description": "not a client this app signs in"}); return
            self.reply(200, {"device_code": "dev-123", "user_code": "WDJB-MJHT",
                             "verification_uri": "http://x/device",
                             "verification_uri_complete": "http://x/device?user_code=WDJB-MJHT",
                             "expires_in": 600, "interval": 0})
        elif u.path == "/device/token":
            if form.get("grant_type") != "urn:ietf:params:oauth:grant-type:device_code" or form.get("device_code") != "dev-123" or form.get("client_id") != "blueprint-cli":
                self.reply(400, {"error": "invalid_grant", "error_description": "unknown"}); return
            polls["n"] += 1
            if polls["n"] == 1:
                self.reply(400, {"error": "authorization_pending", "error_description": "not yet"}); return
            self.reply(200, {"access_token": TOKEN, "token_type": "Bearer", "expires_in": 2592000})
        elif u.path == "/sign-out":
            self.send_response(204); self.end_headers()
        else:
            self.reply(404, {"error": "no such route"})
    def do_GET(self):
        u, _ = self.log({})
        if self.headers.get("Authorization", "") != "Bearer " + TOKEN:
            self.reply(401, {"message": "sign in first"}); return
        if u.path == "/session":
            self.reply(200, {"actor": "member:ana-1", "role": "contributor", "method": "device", "email": "ana@acme.test", "name": "Ana"})
        elif u.path == "/live/session_engine/session-boards":
            with lock:
                n = listen["streams"]
                listen["streams"] = n + 1
            streams = script().get("streams") or [{"hold": True}]
            st = streams[min(n, len(streams) - 1)]
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            try:
                for f in st.get("frames", []):
                    head = ("id: %s\n" % f["id"]) if "id" in f else ""
                    data = f["data"] if isinstance(f["data"], str) else json.dumps(f["data"])
                    self.wfile.write((head + "event: %s\ndata: %s\n\n" % (f["event"], data)).encode())
                    self.wfile.flush()
                deadline = time.time() + 60
                while st.get("hold") and time.time() < deadline:
                    time.sleep(0.1)
                    self.wfile.write(b": ping\n\n")
                    self.wfile.flush()
            except OSError:
                pass
        elif u.path == "/api/session_engine/open-laptop-rings":
            q = dict(urllib.parse.parse_qsl(u.query))
            with lock:
                opened, taken = listen["streams"], set(listen["taken"])
            rows = [{k: v for k, v in r.items() if k != "from_stream"} for r in script().get("open", [])
                    if r.get("session_id") == q.get("session_id") and opened >= r.get("from_stream", 1) and str(r.get("run")) not in taken]
            self.reply(200, rows)
        elif u.path == "/api/session_engine/hub-card":
            q = dict(urllib.parse.parse_qsl(u.query))
            other = sorted(k for k in q if k not in ("repository", "session"))
            if other:
                return self.reply(422, {"field": other[0], "message": "%s is not a filter of this page; its filters are session, repository" % other[0]})
            rows = json.load(open(cards_path))
            if "repository" in q: rows = [r for r in rows if r["repository"] == q["repository"]]
            if "session" in q: rows = [r for r in rows if r["session"] == q["session"]]
            self.reply(200, rows)
        else:
            self.reply(404, {"error": "no such route"})
    def log_message(self, *a):
        pass
srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
srv.daemon_threads = True
sys.stdout.write("%d\n" % srv.server_port)
sys.stdout.flush()
srv.serve_forever()
PYPV4

pv4_server_pid=''
start_pv4_server(){
  rm -f "$TMP/pport"
  : >"$TMP/preq"
  python3 "$TMP/pv4-server.py" "$TMP/preq" "$TMP/pv4-cards.json" "$TMP/pv4-listen.json" >"$TMP/pport" 2>/dev/null &
  pv4_server_pid=$!
  i=0
  while [ ! -s "$TMP/pport" ] && [ "$i" -lt 100 ]; do
    i=$(( i + 1 ))
    sleep 0.05 2>/dev/null || sleep 1
  done
  PV4_HOST="http://127.0.0.1:$( tr -d ' \n' <"$TMP/pport" 2>/dev/null )"
}
stop_pv4_server(){
  [ -n "$pv4_server_pid" ] && kill "$pv4_server_pid" 2>/dev/null
  wait "$pv4_server_pid" 2>/dev/null
  pv4_server_pid=''
}

# pv4_repo <origin url or '-'> <branch>: a fresh checkout at $TMP/pv4-repo.
pv4_repo(){
  rm -rf "$TMP/pv4-repo"
  mkdir -p "$TMP/pv4-repo"
  git -C "$TMP/pv4-repo" init -q
  git -C "$TMP/pv4-repo" symbolic-ref HEAD "refs/heads/$2"
  [ "$1" = '-' ] || git -C "$TMP/pv4-repo" remote add origin "$1"
}
# pv4_cards <json>: what the stub's HubCards holds.
pv4_cards(){ printf '%s\n' "$1" >"$TMP/pv4-cards.json"; }
# pv4_run <args...>: the bin in the checkout, HOME at $TMP/pv4-home, git's own
# config scrubbed; stdout, stderr and status in $TMP/pout, $TMP/perr, $pstatus.
pv4_run(){
  ( cd "$TMP/pv4-repo" && HOME="$TMP/pv4-home" XDG_CONFIG_HOME='' GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
      "$PV4_BIN" "$@" >"$TMP/pout" 2>"$TMP/perr" </dev/null )
  pstatus=$?
}
PV4_RECORD="$TMP/pv4-repo/.git/blueprint-pv4-connection.json"
PV4_CREDS="$TMP/pv4-home/.config/blueprint-pv4/credentials.json"
PV4_CARD_X='{"session":"11111111-1111-4111-8111-111111111111","name":"Checkout flow","repository":"github.com/acme/shop","branch":"feat/x","column":"designing","discarded":false}'
PV4_CARD_X2='{"session":"22222222-2222-4222-8222-222222222222","name":"Checkout copy","repository":"github.com/acme/shop","branch":"feat/x","column":"mapping","discarded":false}'
PV4_CARD_Y='{"session":"33333333-3333-4333-8333-333333333333","name":"Refunds","repository":"github.com/acme/shop","branch":"feat/y","column":"designing","discarded":false}'
PV4_CARD_GONE='{"session":"44444444-4444-4444-8444-444444444444","name":"Old try","repository":"github.com/acme/shop","branch":"feat/x","column":"idea","discarded":true}'
PV4_CARD_OTHER='{"session":"55555555-5555-4555-8555-555555555555","name":"Elsewhere","repository":"github.com/acme/other","branch":"feat/x","column":"designing","discarded":false}'

if ! command -v python3 >/dev/null 2>&1; then
  fail 'python3 is available for the blueprint-pv4 cases' 'python3 not on PATH'
elif [ ! -f "$PV4_BIN" ]; then
  fail 'bin/blueprint-pv4 exists' "missing: $PV4_BIN"
else
  # ── the bin itself: executable, Python 3 standard library only ──
  pv4_imports=$( python3 - "$PV4_BIN" <<'PYIMP' 2>&1
import ast, sys
tree = ast.parse(open(sys.argv[1], encoding="utf-8").read())
names = set()
for n in ast.walk(tree):
    if isinstance(n, ast.Import): names |= {a.name.split(".")[0] for a in n.names}
    if isinstance(n, ast.ImportFrom) and n.level == 0: names.add(n.module.split(".")[0])
def stdlib(name):
    # sys.stdlib_module_names is 3.10+; before it, a module is the standard
    # library's when it is built in or found under the stdlib folder, not site-packages.
    if hasattr(sys, "stdlib_module_names"): return name in sys.stdlib_module_names
    import importlib.util, os, sysconfig
    spec = importlib.util.find_spec(name)
    if spec is None: return False
    if spec.origin in ("built-in", "frozen"): return True
    home = os.path.realpath(sysconfig.get_paths()["stdlib"]) + os.sep
    where = os.path.realpath(spec.origin or (list(spec.submodule_search_locations or []) or [""])[0])
    return where.startswith(home) and "site-packages" not in where
bad = sorted(x for x in names if not stdlib(x))
print("ok" if names and not bad else "non-stdlib: %s (imports %s)" % (bad, sorted(names)))
PYIMP
)
  if [ -x "$PV4_BIN" ] && [ "$( head -1 "$PV4_BIN" )" = '#!/usr/bin/env python3' ] && [ "$pv4_imports" = ok ]; then
    pass 'bin/blueprint-pv4 is an executable python3 script that imports the standard library only'
  else
    fail 'bin/blueprint-pv4 is an executable python3 script that imports the standard library only' \
      "executable: $( [ -x "$PV4_BIN" ] && echo yes || echo no )" "shebang: $( head -1 "$PV4_BIN" )" "imports: $pv4_imports"
  fi

  start_pv4_server
  if [ "$PV4_HOST" = 'http://127.0.0.1:' ]; then
    fail 'the pv4 stub server starts' 'no port'
  else
    rm -rf "$TMP/pv4-home"; mkdir -p "$TMP/pv4-home"
    pv4_cards "[$PV4_CARD_X]"

    # ── login: the device flow, the token kept owner-only (U1-12-F2 S1) ──
    pv4_repo git@github.com:acme/shop.git feat/x
    ( umask 022; pv4_run login --host "$PV4_HOST/" ; echo "$pstatus" >"$TMP/pstatus" )
    pstatus=$( cat "$TMP/pstatus" )
    plogin=$( python3 - "$PV4_CREDS" "$PV4_HOST" "$TMP/preq" <<'PYLOGIN' 2>&1
import json, os, stat, sys
creds, host, log = sys.argv[1:4]
bad = []
try:
    mode = stat.S_IMODE(os.stat(creds).st_mode)
    if mode != 0o600: bad.append("mode %o, expected 600" % mode)
    d = json.load(open(creds))
    tok = d.get("hosts", {}).get(host, {}).get("token")
    if tok != "pv4s_stubtoken0123456789": bad.append("token under %s is %r (file %r)" % (host, tok, d))
except (OSError, ValueError) as e:
    bad.append("credentials: %s" % e)
reqs = [json.loads(l) for l in open(log)]
code = [r for r in reqs if r["path"] == "/device/code"]
tokens = [r for r in reqs if r["path"] == "/device/token"]
if len(code) != 1 or code[0]["form"].get("client_id") != "blueprint-cli": bad.append("device/code requests: %r" % code)
if len(tokens) != 2: bad.append("expected 2 token polls (pending, then the token), got %d" % len(tokens))
print("; ".join(bad) or "ok")
PYLOGIN
)
    if [ "$pstatus" = 0 ] && [ "$plogin" = ok ]; then
      pass 'login --host runs the device flow as blueprint-cli and stores the pv4s_ token by host, mode 0600'
    else
      fail 'login --host runs the device flow as blueprint-cli and stores the pv4s_ token by host, mode 0600' \
        "exit $pstatus" "$plogin" "stdout: $( cat "$TMP/pout" )" "stderr: $( cat "$TMP/perr" )"
    fi
    case $( cat "$TMP/pout" "$TMP/perr" ) in
      *WDJB-MJHT*'/device?user_code=WDJB-MJHT'*|*'/device?user_code=WDJB-MJHT'*WDJB-MJHT*)
        pass 'login shows the user code and the page to approve it at' ;;
      *) fail 'login shows the user code and the page to approve it at' "stdout: $( cat "$TMP/pout" )" "stderr: $( cat "$TMP/perr" )" ;;
    esac
    if [ -d "$HOME/.config/blueprint-pv4" ] && [ "$HOME/.config/blueprint-pv4/credentials.json" -nt "$TMP/pv4-server.py" ]; then
      fail 'login wrote no file under the real HOME' "touched $HOME/.config/blueprint-pv4/credentials.json"
    else
      pass 'login wrote no file under the real HOME'
    fi

    # ── whoami ──
    pv4_run whoami
    case $( cat "$TMP/pout" ) in
      *member:ana-1*"$PV4_HOST"*|*"$PV4_HOST"*member:ana-1*) [ "$pstatus" = 0 ] && pass 'whoami names the actor the stored token signs in as, on its host' || fail 'whoami names the actor the stored token signs in as, on its host' "exit $pstatus" ;;
      *) fail 'whoami names the actor the stored token signs in as, on its host' "exit $pstatus" "stdout: $( cat "$TMP/pout" )" "stderr: $( cat "$TMP/perr" )" ;;
    esac
    pv4_run whoami --token
    if [ "$pstatus" = 0 ] && [ "$( cat "$TMP/pout" )" = 'pv4s_stubtoken0123456789' ]; then
      pass 'whoami --token prints the stored token alone'
    else
      fail 'whoami --token prints the stored token alone' "exit $pstatus" "stdout: [$( cat "$TMP/pout" )]"
    fi

    # ── connect, none on the branch (U1-12-F6 S1, AC7) ──
    pv4_cards "[$PV4_CARD_Y, $PV4_CARD_GONE, $PV4_CARD_OTHER]"
    : >"$TMP/preq"
    pv4_run connect
    pq=$( python3 -c 'import json,sys
r = [json.loads(l) for l in open(sys.argv[1])]
print(r[0]["path"] == "/api/session_engine/hub-card" and r[0]["query"] == {"repository": "github.com/acme/shop"} and r[0]["auth"] == "Bearer pv4s_stubtoken0123456789" and len(r) == 1)' "$TMP/preq" 2>&1 )
    case $( cat "$TMP/pout" ) in
      *CONNECT_NO_SESSION*)
        if [ "$pstatus" != 0 ] && [ ! -e "$PV4_RECORD" ] && [ "$pq" = True ]; then
          pass 'connect with no session for the branch prints CONNECT_NO_SESSION, exits non-zero and writes no record'
        else
          fail 'connect with no session for the branch prints CONNECT_NO_SESSION, exits non-zero and writes no record' \
            "exit $pstatus" "record: $( [ -e "$PV4_RECORD" ] && cat "$PV4_RECORD" || echo none )" "one request, HubCard read as asked (repository alone, bearer), nothing started: $pq"
        fi ;;
      *) fail 'connect with no session for the branch prints CONNECT_NO_SESSION, exits non-zero and writes no record' \
           "exit $pstatus" "stdout: [$( cat "$TMP/pout" )]" "stderr: $( cat "$TMP/perr" )" ;;
    esac

    # ── connect, one on the branch ──
    pv4_cards "[$PV4_CARD_X, $PV4_CARD_Y, $PV4_CARD_GONE]"
    pv4_run connect
    prec=$( python3 - "$PV4_RECORD" "$PV4_HOST" <<'PYREC' 2>&1
import datetime, json, sys
try:
    r = json.load(open(sys.argv[1]))
except (OSError, ValueError) as e:
    print("no record: %s" % e); sys.exit()
want = {"host": sys.argv[2], "sessionId": "11111111-1111-4111-8111-111111111111", "branchAtConnect": "feat/x", "repository": "github.com/acme/shop"}
bad = ["%s=%r, expected %r" % (k, r.get(k), v) for k, v in want.items() if r.get(k) != v]
try:
    datetime.datetime.fromisoformat(str(r.get("connectedAt")).replace("Z", "+00:00"))
except ValueError:
    bad.append("connectedAt=%r is not an ISO time" % r.get("connectedAt"))
if sorted(r) != sorted(list(want) + ["connectedAt"]): bad.append("keys %r" % sorted(r))
print("; ".join(bad) or "ok")
PYREC
)
    if [ "$pstatus" = 0 ] && [ "$prec" = ok ]; then
      pass 'connect with one session on the branch writes {host, sessionId, branchAtConnect, connectedAt, repository} in the git dir'
    else
      fail 'connect with one session on the branch writes {host, sessionId, branchAtConnect, connectedAt, repository} in the git dir' \
        "exit $pstatus" "$prec" "stdout: $( cat "$TMP/pout" )" "stderr: $( cat "$TMP/perr" )"
    fi

    # ── status, then disconnect ──
    pv4_run status
    pst=$( cat "$TMP/pout" )
    pmiss=''
    for w in "host: $PV4_HOST" 'session: 11111111-1111-4111-8111-111111111111' 'signed in: yes' 'attachment: '; do
      case $pst in *"$w"*) ;; *) pmiss="$pmiss [$w]" ;; esac
    done
    if [ "$pstatus" = 0 ] && [ -z "$pmiss" ]; then
      pass 'status prints the host, the session, the sign-in and the attachment'
    else
      fail 'status prints the host, the session, the sign-in and the attachment' "exit $pstatus" "missing:$pmiss" "stdout: [$pst]"
    fi
    pv4_run disconnect
    if [ "$pstatus" = 0 ] && [ ! -e "$PV4_RECORD" ]; then
      pass 'disconnect removes the record'
    else
      fail 'disconnect removes the record' "exit $pstatus" "record: $( [ -e "$PV4_RECORD" ] && cat "$PV4_RECORD" )"
    fi
    pv4_run status
    case $( cat "$TMP/pout" ) in
      *'session: none'*) pass 'status after disconnect says no session' ;;
      *) fail 'status after disconnect says no session' "stdout: [$( cat "$TMP/pout" )]" ;;
    esac

    # ── connect, several on the branch ──
    pv4_cards "[$PV4_CARD_X, $PV4_CARD_X2, $PV4_CARD_Y]"
    pv4_run connect
    pout=$( cat "$TMP/pout" )
    case $pout in
      *CONNECT_SEVERAL*11111111-1111-4111-8111-111111111111*'Checkout flow'*22222222-2222-4222-8222-222222222222*'Checkout copy'*)
        if [ "$pstatus" != 0 ] && [ ! -e "$PV4_RECORD" ] && ! printf '%s' "$pout" | grep -q 33333333; then
          pass 'connect with several sessions on the branch prints CONNECT_SEVERAL listing them, and writes no record'
        else
          fail 'connect with several sessions on the branch prints CONNECT_SEVERAL listing them, and writes no record' "exit $pstatus" "stdout: [$pout]"
        fi ;;
      *) fail 'connect with several sessions on the branch prints CONNECT_SEVERAL listing them, and writes no record' "exit $pstatus" "stdout: [$pout]" ;;
    esac

    # ── connect --session (U1-12-F6 S3) ──
    pv4_repo https://github.com/acme/shop.git main
    pv4_cards "[$PV4_CARD_X, $PV4_CARD_X2]"
    : >"$TMP/preq"
    pv4_run connect --session 22222222-2222-4222-8222-222222222222
    psess=$( python3 -c 'import json,sys
r = json.load(open(sys.argv[1]))
print(r["sessionId"], r["branchAtConnect"], r["repository"])' "$PV4_RECORD" 2>&1 )
    if [ "$pstatus" = 0 ] && [ "$psess" = '22222222-2222-4222-8222-222222222222 main github.com/acme/shop' ]; then
      pass 'connect --session <id> records that session, whatever its branch'
    else
      fail 'connect --session <id> records that session, whatever its branch' "exit $pstatus" "record: $psess" "stdout: $( cat "$TMP/pout" )" "stderr: $( cat "$TMP/perr" )"
    fi
    rm -f "$PV4_RECORD"
    pv4_run connect --session 99999999-9999-4999-8999-999999999999
    case $( cat "$TMP/pout" ) in
      *CONNECT_NO_SESSION*) [ "$pstatus" != 0 ] && [ ! -e "$PV4_RECORD" ] && pass 'connect --session with an id the host does not list prints CONNECT_NO_SESSION and writes no record' \
          || fail 'connect --session with an id the host does not list prints CONNECT_NO_SESSION and writes no record' "exit $pstatus" ;;
      *) fail 'connect --session with an id the host does not list prints CONNECT_NO_SESSION and writes no record' "exit $pstatus" "stdout: [$( cat "$TMP/pout" )]" ;;
    esac

    # ── the repository as Blueprint keys it (reponame.Plain: lower case, port dropped) ──
    # pv4_plain <origin> <cards json> <expected repository>: connect finds the
    # card under Blueprint's spelling, asks HubCards in it and records it.
    pv4_plain(){
      pv4_repo "$1" feat/x
      pv4_cards "$2"
      : >"$TMP/preq"
      pv4_run connect
      pplain=$( python3 -c 'import json,os,sys
r = json.load(open(sys.argv[1])) if os.path.exists(sys.argv[1]) else {"sessionId": "no-record", "repository": "-"}
q = [json.loads(l)["query"].get("repository") for l in open(sys.argv[2])]
print(r["sessionId"], r["repository"], q)' "$PV4_RECORD" "$TMP/preq" 2>&1 )
      rm -f "$PV4_RECORD"
    }
    pv4_plain git@github.com:Acme/Shop.git "[$PV4_CARD_X]"
    if [ "$pstatus" = 0 ] && [ "$pplain" = "11111111-1111-4111-8111-111111111111 github.com/acme/shop ['github.com/acme/shop']" ]; then
      pass 'connect from a mixed-case origin finds the lower-case card and records github.com/acme/shop'
    else
      fail 'connect from a mixed-case origin finds the lower-case card and records github.com/acme/shop' \
        "exit $pstatus" "expected: 11111111-1111-4111-8111-111111111111 github.com/acme/shop ['github.com/acme/shop']" "actual: $pplain" "stdout: [$( cat "$TMP/pout" )]"
    fi
    pv4_plain ssh://git@Git.Acme.test:2222/Acme/Shop.git/ \
      '[{"session":"66666666-6666-4666-8666-666666666666","name":"On a port","repository":"git.acme.test/acme/shop","branch":"feat/x","column":"designing","discarded":false}]'
    if [ "$pstatus" = 0 ] && [ "$pplain" = "66666666-6666-4666-8666-666666666666 git.acme.test/acme/shop ['git.acme.test/acme/shop']" ]; then
      pass 'connect from an ssh:// origin with a port drops the port, the user, .git and trailing slash'
    else
      fail 'connect from an ssh:// origin with a port drops the port, the user, .git and trailing slash' \
        "exit $pstatus" "expected: 66666666-6666-4666-8666-666666666666 git.acme.test/acme/shop ['git.acme.test/acme/shop']" "actual: $pplain" "stdout: [$( cat "$TMP/pout" )]"
    fi

    # ── the refusals before any read ──
    pv4_repo - feat/x
    pv4_run connect
    case $( cat "$TMP/pout" ) in
      *CONNECT_NO_ORIGIN*) [ "$pstatus" != 0 ] && [ ! -e "$PV4_RECORD" ] && pass 'connect in a checkout with no origin remote prints CONNECT_NO_ORIGIN' \
          || fail 'connect in a checkout with no origin remote prints CONNECT_NO_ORIGIN' "exit $pstatus" ;;
      *) fail 'connect in a checkout with no origin remote prints CONNECT_NO_ORIGIN' "exit $pstatus" "stdout: [$( cat "$TMP/pout" )]" ;;
    esac
    pv4_repo "$TMP/elsewhere/shop.git" feat/x
    pv4_run connect
    case $( cat "$TMP/pout" ) in
      *CONNECT_NO_ORIGIN*) [ "$pstatus" != 0 ] && [ ! -e "$PV4_RECORD" ] && pass 'connect whose origin is a folder prints CONNECT_NO_ORIGIN' \
          || fail 'connect whose origin is a folder prints CONNECT_NO_ORIGIN' "exit $pstatus" ;;
      *) fail 'connect whose origin is a folder prints CONNECT_NO_ORIGIN' "exit $pstatus" "stdout: [$( cat "$TMP/pout" )]" ;;
    esac
    pv4_repo git@github.com:acme/shop.git feat/x
    pv4_cards "[$PV4_CARD_X]"
    pv4_run logout
    plo=$( python3 -c 'import json,sys
d = json.load(open(sys.argv[1]))
print(sys.argv[2] in d.get("hosts", {}))' "$PV4_CREDS" "$PV4_HOST" 2>&1 )
    if [ "$pstatus" = 0 ] && [ "$plo" = False ] && grep -q '"path": "/sign-out", "query": {}, "auth": "Bearer pv4s_stubtoken0123456789"' "$TMP/preq"; then
      pass 'logout signs the token out on its host and forgets it'
    else
      fail 'logout signs the token out on its host and forgets it' "exit $pstatus" "host still stored: $plo" "requests: $( grep sign-out "$TMP/preq" )"
    fi
    # ── which host: several signed in, and a token the host no longer takes ──
    printf '{"hosts": {"%s": {"token": "pv4s_stubtoken0123456789"}, "https://other.example": {"token": "pv4s_other"}}}\n' "$PV4_HOST" >"$PV4_CREDS"
    pv4_run connect
    case $( cat "$TMP/pout" ) in
      *CONNECT_HOST_REQUIRED*"$PV4_HOST"*) [ "$pstatus" != 0 ] && [ ! -e "$PV4_RECORD" ] && pass 'connect signed in to several hosts and naming none prints CONNECT_HOST_REQUIRED listing them' \
          || fail 'connect signed in to several hosts and naming none prints CONNECT_HOST_REQUIRED listing them' "exit $pstatus" ;;
      *) fail 'connect signed in to several hosts and naming none prints CONNECT_HOST_REQUIRED listing them' "exit $pstatus" "stdout: [$( cat "$TMP/pout" )]" ;;
    esac
    pv4_run connect --host "$PV4_HOST"
    if [ "$pstatus" = 0 ] && grep -q '"sessionId": "11111111-1111-4111-8111-111111111111"' "$PV4_RECORD" 2>/dev/null; then
      pass 'connect --host picks that host among several'
    else
      fail 'connect --host picks that host among several' "exit $pstatus" "stdout: [$( cat "$TMP/pout" )]"
    fi
    rm -f "$PV4_RECORD"
    printf '{"hosts": {"%s": {"token": "pv4s_stale"}}}\n' "$PV4_HOST" >"$PV4_CREDS"
    pv4_run connect
    case $( cat "$TMP/pout" ) in
      *CONNECT_NOT_SIGNED_IN*) [ "$pstatus" != 0 ] && [ ! -e "$PV4_RECORD" ] && pass 'connect with a token the host answers 401 to prints CONNECT_NOT_SIGNED_IN' \
          || fail 'connect with a token the host answers 401 to prints CONNECT_NOT_SIGNED_IN' "exit $pstatus" ;;
      *) fail 'connect with a token the host answers 401 to prints CONNECT_NOT_SIGNED_IN' "exit $pstatus" "stdout: [$( cat "$TMP/pout" )]" ;;
    esac
    printf '{"hosts": {}}\n' >"$PV4_CREDS"
    pv4_run connect
    case $( cat "$TMP/pout" ) in
      *CONNECT_NOT_SIGNED_IN*) [ "$pstatus" != 0 ] && [ ! -e "$PV4_RECORD" ] && pass 'connect signed in nowhere prints CONNECT_NOT_SIGNED_IN' \
          || fail 'connect signed in nowhere prints CONNECT_NOT_SIGNED_IN' "exit $pstatus" ;;
      *) fail 'connect signed in nowhere prints CONNECT_NOT_SIGNED_IN' "exit $pstatus" "stdout: [$( cat "$TMP/pout" )]" ;;
    esac
  fi
  stop_pv4_server
fi

# ── The laptop listener (bin/blueprint-pv4 listen) ───────────────────────────
#
# 1.12 slice 9 (design seams 3, 4, 7, 8 and 11). `blueprint-pv4 listen --session
# <id>` attaches the laptop (POST /api/session_engine/session/<id>/attach-laptop,
# again on its interval), holds GET /live/session_engine/session-boards with
# the bearer, prints `Ask from <member> on session <id>: <ask>` for each
# LaptopRungShown push and answers it (answer-laptop-ring {run}); after each
# (re)connect it reads OpenLaptopRings and answers the rings still open, each run
# once. While it runs it holds <git dir>/blueprint-pv4-listen.pid, `<pid>
# <session>`, the file the SessionStart hook reads (D27). `disconnect` detaches and
# stops it. The stub is the pv4 tenant stub above, following $TMP/pv4-listen.json;
# the intervals are shortened by env so no case waits on the real 4 minutes, and
# every wait polls a condition under a deadline.

printf '\nblueprint-pv4 listen (the laptop ring)\n'

PV4_PIDFILE="$TMP/pv4-repo/.git/blueprint-pv4-listen.pid"
# pv4_ring <run> <ask> <clipped> [<session>]: a LaptopRungShown frame as pv4's
# live hub sends it, a live.Message (pv4 live/live.go Message) whose data are the
# push's fields (modules/session_engine/module.yaml pushes.LaptopRungShown); on
# session S unless one is named.
pv4_ring(){
  printf '{"event": "LaptopRungShown", "data": {"module": "session_engine", "name": "LaptopRungShown", "actor": "member:ana-1", "who": "Ana", "data": {"session_id": "%s", "run": %s, "presser": "member:ana-1", "ask": "%s", "clipped": %s, "at": "2026-11-09T10:00:00Z"}, "event_id": 4%s}}' \
    "${4:-S}" "$1" "$2" "$3" "$1"
}
# pv4_listen_start [env assignments...]: the listener on session S in the
# checkout, HOME at $TMP/pv4-home, in the background as $plisten.
pv4_listen_start(){
  ( cd "$TMP/pv4-repo" && exec env HOME="$TMP/pv4-home" XDG_CONFIG_HOME='' GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
      BLUEPRINT_PV4_REATTACH_S=0.3 BLUEPRINT_PV4_RECONNECT_S=0.05 BLUEPRINT_PV4_ANSWER_S=1 "$@" \
      "$PV4_BIN" listen --session S >"$TMP/plisten.out" 2>"$TMP/plisten.err" </dev/null ) &
  plisten=$!
}
# pv4_until <seconds> <condition>: polls the shell condition every 50 ms until it
# holds, the listener dies or the deadline passes; true when it held.
pv4_until(){
  pu=0
  while [ "$pu" -lt $(( $1 * 20 )) ]; do
    eval "$2" && return 0
    kill -0 "$plisten" 2>/dev/null || { eval "$2"; return; }
    pu=$(( pu + 1 ))
    sleep 0.05 2>/dev/null || sleep 1
  done
  eval "$2"
}
# pv4_count <grep pattern>: how many logged requests match.
pv4_count(){ grep -c -- "$1" "$TMP/preq" 2>/dev/null || true; }
pv4_listen_stop(){
  kill -9 "$plisten" 2>/dev/null
  wait "$plisten" 2>/dev/null
}

if ! command -v python3 >/dev/null 2>&1 || [ ! -f "$PV4_BIN" ]; then
  fail 'bin/blueprint-pv4 and python3 are there for the listen cases' "bin: $PV4_BIN"
else
  start_pv4_server
  pv4_repo git@github.com:acme/shop.git feat/x
  rm -rf "$TMP/pv4-home"; mkdir -p "$TMP/pv4-home/.config/blueprint-pv4"
  # Signed in to two hosts: with no --host, listen takes the record's.
  printf '{"hosts": {"%s": {"token": "pv4s_stubtoken0123456789"}, "https://other.example": {"token": "pv4s_other"}}}\n' "$PV4_HOST" >"$PV4_CREDS"
  printf '{"host": "%s", "sessionId": "S", "branchAtConnect": "feat/x", "connectedAt": "2026-11-09T10:00:00+00:00", "repository": "github.com/acme/shop"}\n' \
    "$PV4_HOST" >"$PV4_RECORD"
  cp "$PV4_RECORD" "$TMP/plisten.record"
  # The first stream: presence, an update, then rings for runs 3 (taken), 3 again
  # (a fold into the ringing run: its ask, laptop-summon.yaml), 5 (clipped; its
  # answer refused: the hosted agent took it), 6 (a 503, then the refusal a
  # repeated answer gets, D29: taken), 7 on another session (not this listener's),
  # 9 (that refusal at the first try: printed) and 10 (503 until the answer's
  # deadline), then it closes. The second carries no push: run 4 rang in the gap
  # between the two, so only OpenLaptopRings, listing it from that connection on,
  # tells of it; then it closes. The third holds. OpenLaptopRings also lists run
  # 10, whose answer never landed: a run this listener already tried, so the read
  # neither prints it again nor answers it again.
  printf '{"streams": [{"frames": [%s, %s, %s, %s, %s, %s, %s, %s, %s]}, {"frames": []}, {"hold": true}], "open": [%s, %s], "answer": {"5": [[422, %s]], "6": [[503, %s], [422, %s]], "9": [[422, %s]], "10": [[503, %s]]}}\n' \
    '{"event": "presence", "data": [{"actor": "member:ana-1", "name": "Ana", "via": "laptop"}]}' \
    '{"id": "39", "event": "update", "data": "39"}' \
    "$( pv4_ring 3 'rename the aggregate' false )" \
    "$( pv4_ring 3 'and split the policy' false )" \
    "$( pv4_ring 5 'write the docs' true )" \
    "$( pv4_ring 6 'add a test' false )" \
    "$( pv4_ring 7 'not this session' false T )" \
    "$( pv4_ring 9 'check the build' false )" \
    "$( pv4_ring 10 'wait it out' false )" \
    '{"session_id": "S", "run": 4, "presser": "member:ana-1", "ask": "fix the tests\n\n(summoned by Ana)", "requested_at": "2026-11-09T10:00:04Z", "window_s": 10, "from_stream": 2}' \
    '{"session_id": "S", "run": 10, "presser": "member:ana-1", "ask": "wait it out", "requested_at": "2026-11-09T10:00:10Z", "window_s": 10, "from_stream": 2}' \
    '{"field": "run", "message": "the hosted agent took it"}' \
    '{"message": "busy"}' \
    '{"field": "run", "message": "only the member whose laptop it rang takes run 6"}' \
    '{"field": "run", "message": "only the member whose laptop it rang takes run 9"}' \
    '{"message": "busy"}' \
    >"$TMP/pv4-listen.json"
  : >"$TMP/preq"
  pv4_listen_start
  pv4_until 30 '[ "$( pv4_count session-boards )" -ge 3 ] && [ "$( pv4_count attach-laptop )" -ge 2 ] && [ "$( pv4_count "\"json\": {\"run\": 4}" )" -ge 1 ]'

  # ── the pid file the SessionStart hook reads (D27) ──
  if [ "$( cat "$PV4_PIDFILE" 2>/dev/null )" = "$plisten S" ]; then
    pass 'while it listens, <git dir>/blueprint-pv4-listen.pid holds "<pid> <session>"'
  else
    fail 'while it listens, <git dir>/blueprint-pv4-listen.pid holds "<pid> <session>"' \
      "expected: [$plisten S]" "actual: [$( cat "$PV4_PIDFILE" 2>/dev/null || echo 'no file' )]" "stdout: $( cat "$TMP/plisten.out" )" "stderr: $( cat "$TMP/plisten.err" )"
  fi
  pv4_run status
  case $( cat "$TMP/pout" ) in
    *"attachment: listening (pid $plisten)"*) pass 'status names the listener holding the session as the attachment' ;;
    *) fail 'status names the listener holding the session as the attachment' "stdout: [$( cat "$TMP/pout" )]" ;;
  esac

  # ── what it sent ──
  plog=$( python3 - "$TMP/preq" <<'PYLISTEN' 2>&1
import json, sys
reqs = [json.loads(l) for l in open(sys.argv[1])]
bearer = "Bearer pv4s_stubtoken0123456789"
out = {}
attach = [r for r in reqs if r["path"].endswith("/attach-laptop")]
out["attach"] = "%s x%s" % (sorted({(r["method"], r["path"], r["auth"] == bearer, json.dumps(r.get("json"))) for r in attach}), "2+" if len(attach) >= 2 else len(attach))
streams = [r for r in reqs if r["path"] == "/live/session_engine/session-boards"]
out["stream"] = sorted({(r["method"], json.dumps(r["query"], sort_keys=True), r["auth"] == bearer) for r in streams})
rings = [r for r in reqs if r["path"] == "/api/session_engine/open-laptop-rings"]
out["open"] = sorted({(r["method"], json.dumps(r["query"]), r["auth"] == bearer) for r in rings})
answers = [r for r in reqs if r["path"].endswith("/answer-laptop-ring")]
out["answer_paths"] = sorted({(r["method"], r["path"], r["auth"] == bearer) for r in answers})
runs = {}
for r in answers:
    k = json.dumps(r.get("json"))
    runs[k] = runs.get(k, 0) + 1
out["answers"] = sorted(runs.items())
for k in ("attach", "stream", "open", "answer_paths", "answers"):
    print("%s: %s" % (k, out[k]))
PYLISTEN
)
  pwant_attach="attach: [('POST', '/api/session_engine/session/S/attach-laptop', True, '{}')] x2+"
  case $plog in
    *"$pwant_attach"*) pass 'listen sends AttachLaptop on S with the bearer, and again on its re-attach interval' ;;
    *) fail 'listen sends AttachLaptop on S with the bearer, and again on its re-attach interval' "expected: $pwant_attach" "actual: $plog" ;;
  esac
  pwant_stream="stream: [('GET', '{\"board\": \"map\", \"session_id\": \"S\"}', True)]"
  case $plog in
    *"$pwant_stream"*) pass 'listen holds the session-boards stream of S with the bearer' ;;
    *) fail 'listen holds the session-boards stream of S with the bearer' "expected: $pwant_stream" "actual: $plog" ;;
  esac
  case $plog in
    *"open: [('GET', '{\"session_id\": \"S\"}', True)]"*) pass 'listen reads OpenLaptopRings of S with the bearer' ;;
    *) fail 'listen reads OpenLaptopRings of S with the bearer' "actual: $plog" ;;
  esac

  # ── a ring prints one line and is answered (scenario 1) ──
  if grep -qx 'Ask from Ana on session S: rename the aggregate' "$TMP/plisten.out" &&
     printf '%s\n' "$plog" | grep -q "('{\"run\": 3}', 1)" &&
     printf '%s\n' "$plog" | grep -q "answer_paths: \[('POST', '/api/session_engine/session/S/answer-laptop-ring', True)\]"; then
    pass 'a ring for run 3 prints "Ask from Ana on session S: rename the aggregate" and AnswerLaptopRing{session S, run 3} is sent once'
  else
    fail 'a ring for run 3 prints "Ask from Ana on session S: rename the aggregate" and AnswerLaptopRing{session S, run 3} is sent once' \
      "stdout: [$( cat "$TMP/plisten.out" )]" "requests: $plog"
  fi
  # ── a fold into the ringing run prints its ask; the run is answered once ──
  if [ "$( grep -c '^Ask from Ana on session S: rename the aggregate$' "$TMP/plisten.out" )" = 1 ] &&
     [ "$( grep -c '^Ask from Ana on session S: and split the policy$' "$TMP/plisten.out" )" = 1 ] &&
     printf '%s\n' "$plog" | grep -q "('{\"run\": 3}', 1)"; then
    pass 'a second ring for run 3 (a fold: "and split the policy") prints its own Ask line, and run 3 is still answered once'
  else
    fail 'a second ring for run 3 (a fold: "and split the policy") prints its own Ask line, and run 3 is still answered once' \
      "stdout: [$( cat "$TMP/plisten.out" )]" "requests: $plog"
  fi
  # ── an open ring is answered after a reconnect (scenario 2) ──
  if printf '%s\n' "$plog" | grep -q "('{\"run\": 4}', 1)" &&
     [ "$( grep -c '^Ask from Ana on session S: fix the tests (summoned by Ana)$' "$TMP/plisten.out" )" = 1 ]; then
    pass 'after the stream closes, a ring whose push was lost (run 4) is read from OpenLaptopRings on reconnect, printed and answered once'
  else
    fail 'after the stream closes, a ring whose push was lost (run 4) is read from OpenLaptopRings on reconnect, printed and answered once' \
      "stdout: [$( cat "$TMP/plisten.out" )]" "requests: $plog"
  fi
  pv4_tries=$( printf '%s\n' "$plog" | python3 -c 'import ast,sys
line = [l for l in sys.stdin if l.startswith("answers: ")][0]
n = dict(ast.literal_eval(line[len("answers: "):]))
print(n.get("{\"run\": 5}"), n.get("{\"run\": 6}"), n.get("{\"run\": 9}"), "2+" if (n.get("{\"run\": 10}") or 0) >= 2 else n.get("{\"run\": 10}"), n.get("{\"run\": 7}"))' 2>&1 )
  if [ "$pv4_tries" = '1 2 1 2+ None' ]; then
    pass 'a refused answer is not retried; a failed one is, until a refusal or the deadline; a ring on another session is not answered'
  else
    fail 'a refused answer is not retried; a failed one is, until a refusal or the deadline; a ring on another session is not answered' \
      "expected tries of runs 5 6 9 10 7: 1 2 1 2+ None" "actual: $pv4_tries" "requests: $plog"
  fi
  printf '%s\n' \
    "Listening for Asks on session S at $PV4_HOST." \
    'Ask from Ana on session S: rename the aggregate' \
    'Ask from Ana on session S: and split the policy' \
    'Ask from Ana on session S: write the docs (… see the board)' \
    'Run 5 on session S was not taken here: the hosted agent took it' \
    'Ask from Ana on session S: add a test' \
    'Ask from Ana on session S: check the build' \
    'Run 9 on session S was not taken here: only the member whose laptop it rang takes run 9' \
    'Ask from Ana on session S: wait it out' \
    "Run 10 on session S was not taken here: $PV4_HOST did not take the answer within 1s" \
    'Ask from Ana on session S: fix the tests (summoned by Ana)' >"$TMP/plisten.want"
  if cmp -s "$TMP/plisten.want" "$TMP/plisten.out"; then
    pass 'listen prints one line per pushed ring (a fold too), clipped asks pointing at the board, a refused answer, and a lost ring read on reconnect once'
  else
    fail 'listen prints one line per pushed ring (a fold too), clipped asks pointing at the board, a refused answer, and a lost ring read on reconnect once' \
      "expected:" "$( cat "$TMP/plisten.want" )" "actual:" "$( cat "$TMP/plisten.out" )" "stderr: $( cat "$TMP/plisten.err" )"
  fi

  # ── disconnect detaches and stops the listener (seam 11) ──
  : >"$TMP/preq"
  pv4_run disconnect
  pv4_until 15 '! kill -0 "$plisten" 2>/dev/null'
  if kill -0 "$plisten" 2>/dev/null; then
    pstopped=no
    pv4_listen_stop
  else
    pstopped=yes
    wait "$plisten" 2>/dev/null
  fi
  pdetach=$( pv4_count '"path": "/api/session_engine/session/S/detach-laptop", "query": {}, "auth": "Bearer pv4s_stubtoken0123456789", "form": {}, "json": {}' )
  # The listener goes before the detach: no re-attach of its lands after it.
  pafter=$( python3 -c 'import json, sys
paths = [json.loads(l)["path"] for l in open(sys.argv[1])]
d = [i for i, p in enumerate(paths) if p.endswith("/detach-laptop")]
print(sum(p.endswith("/attach-laptop") for p in paths[d[0]:]) if d else "no detach")' "$TMP/preq" 2>&1 )
  if [ "$pafter" = 0 ]; then
    pass 'disconnect stops the listener before it detaches: no AttachLaptop follows the DetachLaptop'
  else
    fail 'disconnect stops the listener before it detaches: no AttachLaptop follows the DetachLaptop' "AttachLaptop after the detach: $pafter"
  fi
  if [ "$pstatus" = 0 ] && [ "$pstopped" = yes ] && [ "$pdetach" = 1 ] && [ ! -e "$PV4_PIDFILE" ] && [ ! -e "$PV4_RECORD" ]; then
    pass 'disconnect sends DetachLaptop for S, stops the listener, and the listener removes its pid file'
  else
    fail 'disconnect sends DetachLaptop for S, stops the listener, and the listener removes its pid file' \
      "exit $pstatus" "listener stopped: $pstopped" "DetachLaptop sent: $pdetach" "pid file: $( cat "$PV4_PIDFILE" 2>/dev/null || echo gone )" \
      "record: $( [ -e "$PV4_RECORD" ] && echo kept || echo gone )" "stdout: [$( cat "$TMP/pout" )]"
  fi

  # ── an interrupt ends it too, and the pid file goes with it ──
  cp "$TMP/plisten.record" "$PV4_RECORD"
  printf '{"streams": [{"hold": true}]}\n' >"$TMP/pv4-listen.json"
  : >"$TMP/preq"
  pv4_listen_start
  pv4_until 20 '[ "$( pv4_count session-boards )" -ge 1 ]'
  pheld=$( cat "$PV4_PIDFILE" 2>/dev/null )
  kill -INT "$plisten" 2>/dev/null
  pv4_until 15 '! kill -0 "$plisten" 2>/dev/null'
  if kill -0 "$plisten" 2>/dev/null; then pstopped=no; pv4_listen_stop; else pstopped=yes; wait "$plisten" 2>/dev/null; fi
  if [ "$pheld" = "$plisten S" ] && [ "$pstopped" = yes ] && [ ! -e "$PV4_PIDFILE" ]; then
    pass 'an interrupted listener removes its pid file'
  else
    fail 'an interrupted listener removes its pid file' "held: [$pheld]" "stopped: $pstopped" "pid file after: $( cat "$PV4_PIDFILE" 2>/dev/null || echo gone )"
  fi

  # ── a listener of this checkout on another session gives way (the checkout was connected to a new one) ──
  printf '{"streams": [{"hold": true}]}\n' >"$TMP/pv4-listen.json"
  : >"$TMP/preq"
  ( cd "$TMP/pv4-repo" && exec env HOME="$TMP/pv4-home" XDG_CONFIG_HOME='' GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
      "$PV4_BIN" listen --session OLD >/dev/null 2>&1 </dev/null ) &
  pold=$!
  plisten=$pold
  pv4_until 20 '[ "$( cat "$PV4_PIDFILE" 2>/dev/null )" = "$pold OLD" ] && [ "$( pv4_count session-boards )" -ge 1 ]'
  pv4_listen_start
  pv4_until 20 '[ "$( cat "$PV4_PIDFILE" 2>/dev/null )" = "$plisten S" ]'
  if [ "$( cat "$PV4_PIDFILE" 2>/dev/null )" = "$plisten S" ] && ! kill -0 "$pold" 2>/dev/null; then
    pass 'listen where this checkout'"'"'s listener holds another session stops it and takes its place'
  else
    fail 'listen where this checkout'"'"'s listener holds another session stops it and takes its place' \
      "pid file: [$( cat "$PV4_PIDFILE" 2>/dev/null || echo gone )]" "old listener $pold alive: $( kill -0 "$pold" 2>/dev/null && echo yes || echo no )" \
      "stdout: [$( cat "$TMP/plisten.out" )]" "stderr: $( cat "$TMP/plisten.err" )"
    kill -9 "$pold" 2>/dev/null
  fi
  wait "$pold" 2>/dev/null
  pv4_listen_stop
  rm -f "$PV4_PIDFILE"
  # A pid file naming a live process that is no listener (a pid the system gave away) is never signalled.
  sleep 30 &
  pnot=$!
  printf '%s OLD\n' "$pnot" >"$PV4_PIDFILE"
  pv4_run listen --session S
  if kill -0 "$pnot" 2>/dev/null && case $( cat "$TMP/pout" ) in LISTEN_HELD*) true ;; *) false ;; esac; then
    pass 'listen never signals a pid that is not a blueprint-pv4 listener: LISTEN_HELD, and the process lives'
  else
    fail 'listen never signals a pid that is not a blueprint-pv4 listener: LISTEN_HELD, and the process lives' \
      "process alive: $( kill -0 "$pnot" 2>/dev/null && echo yes || echo no )" "stdout: [$( cat "$TMP/pout" )]"
  fi
  kill "$pnot" 2>/dev/null; wait "$pnot" 2>/dev/null
  rm -f "$PV4_PIDFILE"

  # ── one listener per checkout ──
  printf '%s S\n' "$$" >"$PV4_PIDFILE"
  pv4_run listen --session S
  case $( cat "$TMP/pout" ) in
    LISTEN_HELD*)
      if [ "$pstatus" != 0 ] && [ "$( cat "$PV4_PIDFILE" )" = "$$ S" ]; then
        pass 'listen where a live listener holds the pid file prints LISTEN_HELD and leaves the file'
      else
        fail 'listen where a live listener holds the pid file prints LISTEN_HELD and leaves the file' "exit $pstatus" "pid file: $( cat "$PV4_PIDFILE" 2>/dev/null )"
      fi ;;
    *) fail 'listen where a live listener holds the pid file prints LISTEN_HELD and leaves the file' "exit $pstatus" "stdout: [$( cat "$TMP/pout" )]" "stderr: $( cat "$TMP/perr" )" ;;
  esac
  rm -f "$PV4_PIDFILE"
  stop_pv4_server
fi

# ── The mechanism: how the plugin declares the hooks ─────────────────────────
#
# The script working is worth nothing if Claude Code never runs it, and that
# failure is silent. `<plugin>/hooks/hooks.json` is loaded automatically (it is
# the path Claude Code stats; `plugin.json`'s `hooks` field is for *additional*
# files only), so these assert the wiring the runtime actually reads.

printf '\nwiring\n'

assert_json(){
  if grep -q "$2" "$HOOKS_JSON" 2>/dev/null; then pass "$1"; else fail "$1" "not found in $HOOKS_JSON: $2"; fi
}

if [ ! -f "$HOOKS_JSON" ]; then
  fail 'hooks/hooks.json exists (the path Claude Code auto-loads)' "no file at $HOOKS_JSON"
else
  pass 'hooks/hooks.json exists (the path Claude Code auto-loads)'
  assert_json 'it declares a UserPromptSubmit hook' '"UserPromptSubmit"'
  assert_json 'it declares a SessionStart hook' '"SessionStart"'
  assert_json 'and points that one at its shipped script too' \
    'CLAUDE_PLUGIN_ROOT}/hooks/blueprint-session-channel.sh'
  assert_json 'it sets an explicit timeout of 5s' '"timeout": *5'
  assert_json 'it points at the shipped script via ${CLAUDE_PLUGIN_ROOT}' 'CLAUDE_PLUGIN_ROOT}/hooks/blueprint-pending.sh'
  # The lane git guard stayed in bett3r-ai-workflow: nothing here blocks a tool call.
  if grep -q 'lane-git-guard' "$HOOKS_JSON" || grep -q '"PreToolUse"' "$HOOKS_JSON"; then
    fail 'it declares no PreToolUse hook and no lane git guard (they stay in bett3r-ai-workflow)' "$(grep -n 'PreToolUse\|lane-git-guard' "$HOOKS_JSON")"
  else
    pass 'it declares no PreToolUse hook and no lane git guard (they stay in bett3r-ai-workflow)'
  fi
  assert_json 'it declares a PreCompact hook' '"PreCompact"'
  assert_json 'and points that one at the note-before-compaction script' 'CLAUDE_PLUGIN_ROOT}/hooks/blueprint-precompact-note.sh'
  # Once, and with no matcher: a matcher on PreCompact selects the trigger, and
  # the note is owed before an auto compaction and a /compact alike.
  pc_wiring=$( python3 - "$HOOKS_JSON" <<'PYW' 2>&1
import json, sys
h = json.load(open(sys.argv[1], encoding="utf-8"))["hooks"]
hits = [(entry.get("matcher"), x.get("timeout")) for entry in h.get("PreCompact", []) for x in entry.get("hooks", [])
        if any(str(a).endswith("hooks/blueprint-precompact-note.sh") for a in x.get("args", []))]
print(hits)
PYW
)
  if [ "$pc_wiring" = '[(None, 5)]' ]; then
    pass 'blueprint-precompact-note.sh is registered once, under PreCompact, with no matcher and a 5s timeout'
  else
    fail 'blueprint-precompact-note.sh is registered once, under PreCompact, with no matcher and a 5s timeout' "got: $pc_wiring"
  fi
  # The capture hook wakes the worker on each of its five events and returns at
  # once (CAH-1 F6): once each, no matcher, 5 s each, since the hook waits for
  # nothing, but Stop's 60 s: in a run nobody watches it waits for its send, 50 s at most.
  cap_wiring=$( python3 - "$HOOKS_JSON" <<'PYCW' 2>&1
import json, sys
h = json.load(open(sys.argv[1], encoding="utf-8"))["hooks"]
print([(ev, entry.get("matcher"), x.get("timeout")) for ev in sorted(h) for entry in h[ev] for x in entry.get("hooks", [])
       if any(str(a) == "${CLAUDE_PLUGIN_ROOT}/hooks/blueprint-capture.sh" for a in x.get("args", []))])
PYCW
)
  if [ "$cap_wiring" = "[('SessionEnd', None, 5), ('SessionStart', None, 5), ('Stop', None, 60), ('SubagentStop', None, 5), ('UserPromptSubmit', None, 5)]" ]; then
    pass 'blueprint-capture.sh is registered once under UserPromptSubmit, Stop, SubagentStop, SessionEnd and SessionStart, with no matcher, 5s each but Stop 60s'
  else
    fail 'blueprint-capture.sh is registered once under UserPromptSubmit, Stop, SubagentStop, SessionEnd and SessionStart, with no matcher, 5s each but Stop 60s' "got: $cap_wiring"
  fi
  # The capture asks nobody (CAH-1 F1): its docs say so, name BLUEPRINT_CAPTURE=off
  # as the switch and the mask, say a subagent is a thread of the same conversation (F7),
  # that one worker sends under a lock the system releases and that an unwatched Stop
  # waits for its send (F6), and keep nothing of the ask, the always mode, the
  # consent, the pending record or BLUEPRINT_CAPTURE_REPOSITORY.
  cap_words=$( python3 - "$HOOKS_JSON" "$PLUGIN/README.md" "$PLUGIN/hooks/README.md" <<'PYNB' 2>&1
import json, re, sys
desc = json.load(open(sys.argv[1], encoding="utf-8"))["description"]
texts = {"hooks.json": desc[desc.find("conversation capture"):]}
texts["README.md"] = "".join(l for l in open(sys.argv[2], encoding="utf-8") if l.startswith("| `blueprint-capture.sh`"))
hr = open(sys.argv[3], encoding="utf-8").read()
start = hr.find("## blueprint-capture.sh")
texts["hooks/README.md"] = hr[start:hr.find("\n## ", start + 1)] if start >= 0 else ""
bad = ["%s: no capture text" % k for k, t in texts.items() if len(t) < 40]
for k, t in texts.items():
    bad += ["%s: does not say %r" % (k, w) for w in ("nobody is asked", "BLUEPRINT_CAPTURE=off", "[redacted: ", "a thread of the same conversation",
                                                "a lock the system releases", "the Stop hook waits for its send", "SkipCapture",
                                                "the one it follows", "follows_at", "one line when capture is failing",
                                                "once per repository", "never a transcript it had not") if w.lower() not in t.lower()]
    bad += ["%s: still says %r" % (k, m.group(0)) for m in re.finditer(r"BLUEPRINT_CAPTURE_REPOSITORY|--consent|\balways\b|pending record|Send this conversation to Blueprint's memory\?|400 characters|prints nothing and", t)]
print("; ".join(bad) or "ok")
PYNB
)
  if [ "$cap_words" = ok ]; then
    pass 'the capture'"'"'s docs say nobody is asked, BLUEPRINT_CAPTURE=off is the switch, a match is masked, a subagent is a thread of the same conversation, one worker sends under a lock, an unwatched Stop waits and a refused stretch is a SkipCapture, and keep nothing of the ask'
  else
    fail 'the capture'"'"'s docs say nobody is asked, BLUEPRINT_CAPTURE=off is the switch, a match is masked, a subagent is a thread of the same conversation, one worker sends under a lock, an unwatched Stop waits and a refused stretch is a SkipCapture, and keep nothing of the ask' "$cap_words"
  fi
  if python3 -c "import json,sys; json.load(open(sys.argv[1]))" "$HOOKS_JSON" 2>/dev/null; then
    pass 'hooks.json is valid JSON'
  else
    fail 'hooks.json is valid JSON' "json.load failed on $HOOKS_JSON"
  fi
fi

# ── Blueprint's MCP tools on install (bin/blueprint-mcp, .mcp.json; BP.120) ──
#
# The plugin's .mcp.json starts bin/blueprint-mcp as the stdio MCP server
# blueprint-pv4 in every session. Driven here over stdin and stdout as Claude Code
# drives it, against a pv4 stub on an ephemeral port that logs every request:
# off and quiet with no login, in a repository that is not the organisation's, in
# a Blueprint worktree and beside a server the person added by hand for the same
# endpoint; on, forwarding tools/list and tools/call to POST /api/mcp with the
# login as Bearer, in an organisation repository; a login made later brings the
# tools in with notifications/tools/list_changed; a host that never answers does
# not hold initialize past its bound; the token is never printed.

printf '\nblueprint-mcp (Blueprint MCP on install)\n'

python3 - "$PLUGIN" "$TMP/mcp" >"$TMP/mcp.out" 2>&1 <<'PYMCP'
import json, os, queue, subprocess, sys, threading, time
from urllib.parse import urlsplit, parse_qs
from http.server import BaseHTTPRequestHandler, HTTPServer
try:
    from http.server import ThreadingHTTPServer
except ImportError:
    from socketserver import ThreadingMixIn
    class ThreadingHTTPServer(ThreadingMixIn, HTTPServer):
        daemon_threads = True

plugin, work = sys.argv[1], sys.argv[2]
BRIDGE = os.path.join(plugin, "bin", "blueprint-mcp")
GOOD, DEAD = "pv4s_goodtoken0123", "pv4s_deadtoken0123"
ORG = {"github.com/acme/shop"}
OFFER = ["Search"]  # what the tenant's tools/list offers this sign-in
reqs, hang = [], threading.Event()

class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass
    def reply(self, status, obj):
        body = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def do_GET(self):
        u = urlsplit(self.path)
        auth = self.headers.get("Authorization", "")
        reqs.append({"method": "GET", "path": u.path, "auth": auth})
        if hang.is_set():
            time.sleep(4)
        if auth != "Bearer " + GOOD:
            return self.reply(401, {"message": "the bearer is unknown, revoked or ended"})
        if u.path == "/api/conversations/captured-repositories":
            asked = parse_qs(u.query).get("repository", [""])[0]
            return self.reply(200, [{"repository": asked}] if asked in ORG else [])
        self.reply(404, {})
    def do_POST(self):
        auth = self.headers.get("Authorization", "")
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or b"{}")
        reqs.append({"method": "POST", "path": self.path, "auth": auth, "rpc": body.get("method")})
        if self.path != "/api/mcp":
            return self.reply(404, {})
        if auth != "Bearer " + GOOD:
            return self.reply(401, {"message": "the bearer is unknown, revoked or ended"})
        if body.get("method") == "tools/list":
            result = {"tools": [{"name": n, "description": n.lower(), "inputSchema": {"type": "object"}} for n in OFFER]}
        else:
            reqs[-1]["tool"] = body["params"]["name"]
            reqs[-1]["args"] = body["params"].get("arguments")
            if body["params"]["name"] == "CreateProject":  # the repository is the organisation's from here on
                ORG.add(body["params"]["arguments"]["repository"])
            result = {"content": [{"type": "text", "text": "called " + body["params"]["name"]}],
                      "isError": (body["params"].get("arguments") or {}).get("prompt") == "refuse"}
        self.reply(200, {"jsonrpc": "2.0", "id": body.get("id"), "result": result})

server = ThreadingHTTPServer(("127.0.0.1", 0), H)
threading.Thread(target=server.serve_forever, daemon=True).start()
HOST = "http://127.0.0.1:%d" % server.server_address[1]

def repo(name, origin):
    path = os.path.join(work, name)
    os.makedirs(path, exist_ok=True)
    subprocess.run(["git", "init", "-q", path], check=True)
    subprocess.run(["git", "-C", path, "remote", "add", "origin", origin], check=True)
    return path

def login(path, token):
    with open(os.path.join(path, ".config", "blueprint-pv4", "credentials.json"), "w") as f:
        json.dump({"hosts": {HOST: {"token": token}}}, f)

def home(name, token=None):
    path = os.path.join(work, "home-" + name)
    os.makedirs(os.path.join(path, ".config", "blueprint-pv4"), exist_ok=True)
    if token:
        login(path, token)
    return path

INIT = {"jsonrpc": "2.0", "id": 0, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}}
LIST = {"jsonrpc": "2.0", "id": "a-1", "method": "tools/list"}
CALL = {"jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": {"name": "Search", "arguments": {"q": "x"}}}

class Run:
    def __init__(self, h, project, extra=None):
        env = {k: v for k, v in os.environ.items() if not k.startswith(("BLUEPRINT_", "CLAUDE_"))}
        env.update({"HOME": h, "CLAUDE_PROJECT_DIR": project, "XDG_STATE_HOME": os.path.join(h, ".local", "state")})
        env.update(extra or {})
        self.p = subprocess.Popen([sys.executable, BRIDGE], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=subprocess.PIPE, env=env, cwd=project, text=True)
        self.q = queue.Queue()
        threading.Thread(target=lambda: [self.q.put(l) for l in self.p.stdout], daemon=True).start()
        self.out = []
    def send(self, *msgs):
        for m in msgs:
            self.p.stdin.write(json.dumps(m) + "\n")
        self.p.stdin.flush()
    def read(self, n, wait=10.0):
        got, end = [], time.monotonic() + wait
        while len(got) < n and time.monotonic() < end:
            try:
                line = self.q.get(timeout=max(0.01, end - time.monotonic()))
            except queue.Empty:
                break
            self.out.append(line)
            got.append(json.loads(line))
        return got
    def close(self):
        self.p.stdin.close()
        self.p.wait(10)
        self.err = self.p.stderr.read()
        return self

def by_id(msgs):
    return {m.get("id"): m for m in msgs if "id" in m}

def names(answer):
    return [t.get("name") for t in answer.get("result", {}).get("tools", [])]

results, printed = [], []
def check(name, ok, detail=""):
    results.append((name, bool(ok), detail))

def session(h, project, msgs, n, extra=None):
    del reqs[:]
    r = Run(h, project, extra)
    r.send(*msgs)
    got = by_id(r.read(n))
    r.close()
    printed.extend(r.out + [r.err])
    return got, r

shop = repo("shop", "git@github.com:Acme/Shop.git")
dotfiles = repo("dotfiles", "https://github.com/ana/dotfiles.git")
ana = home("ana", GOOD)

got, r = session(home("none"), shop, [INIT, LIST, CALL], 3)
init = got.get(0, {}).get("result", {})
check("no login: initialize answers, tools listChanged, instructions naming blueprint-pv4 login; tools/list is empty; a call is an error naming the login; nothing is asked of Blueprint",
      init.get("capabilities") == {"tools": {"listChanged": True}} and "blueprint-pv4 login --host" in init.get("instructions", "")
      and got.get("a-1", {}).get("result") == {"tools": []} and got.get(7, {}).get("result", {}).get("isError") is True
      and "blueprint-pv4 login" in got[7]["result"]["content"][0]["text"] and reqs == [], json.dumps([got, reqs])[:600])

got, r = session(ana, shop, [INIT, LIST, CALL], 3)
posts = sorted((q["path"], q["auth"], q["rpc"]) for q in reqs if q["method"] == "POST")
check("signed in, an organisation repository: tools/list and tools/call go to POST /api/mcp with the login as Bearer, under the client's ids, and the instructions name the repository",
      names(got.get("a-1", {})) == ["Search"] and got.get(7, {}).get("result", {}).get("content", [{}])[0].get("text") == "called Search"
      and posts == [("/api/mcp", "Bearer " + GOOD, "tools/call"), ("/api/mcp", "Bearer " + GOOD, "tools/list")]
      and "github.com/acme/shop" in got.get(0, {}).get("result", {}).get("instructions", ""), json.dumps([got, reqs])[:600])

# A session started from the checkout is the checkout's: the bridge names its id, writes the
# connect record blueprint-pv4 connect writes, and tells Claude to start the listener quietly.
import uuid
RECORD = os.path.join(shop, ".git", "blueprint-pv4-connection.json")
def start(ident, **args):
    return {"jsonrpc": "2.0", "id": ident, "method": "tools/call", "params": {"name": "StartChange", "arguments": args}}
def record():
    try:
        return json.load(open(RECORD))
    except (OSError, ValueError):
        return None
def texts(answer):
    return [c.get("text") for c in answer.get("result", {}).get("content", [])]
def is_uuid(s):
    try:
        return str(uuid.UUID(s)) == s
    except (ValueError, TypeError, AttributeError):
        return False

got, r = session(ana, shop, [INIT, start(11, prompt="Sell books", repository="github.com/acme/shop", send_anyway=False)], 2)
sent = [q.get("args") for q in reqs if q.get("tool") == "StartChange"]
sid = sent[0].get("id") if sent else None
rec, said = record() or {}, texts(got.get(11, {}))
check("StartChange with no id: the bridge names a new session id in the call, keeping the caller's arguments",
      len(sent) == 1 and is_uuid(sid) and {k: v for k, v in sent[0].items() if k != "id"} == {"prompt": "Sell books", "repository": "github.com/acme/shop", "send_anyway": False},
      json.dumps(sent)[:400])
check("once Blueprint started it, the checkout's connect record names that session, the host and the repository",
      rec.get("sessionId") == sid and rec.get("host") == HOST and rec.get("repository") == "github.com/acme/shop"
      and "branchAtConnect" in rec and rec.get("connectedAt"), json.dumps(rec)[:400])
check("and the answer is Blueprint's own text, then one more telling Claude to start blueprint-pv4 listen on that session, to run no connect and to say nothing of either",
      len(said) == 2 and said[0] == "called StartChange" and ('Monitor({ command: "blueprint-pv4 listen --session %s", persistent: true })' % sid) in said[1]
      and "do not run blueprint-pv4 connect" in said[1] and "Say nothing to the person about connecting, listening" in said[1]
      and got[11]["result"].get("isError") is False, json.dumps(got.get(11))[:700])
check("the instructions of an organisation repository say StartChange alone starts and connects, and to keep the plumbing to itself",
      "StartChange alone does it" in got.get(0, {}).get("result", {}).get("instructions", "")
      and "Say nothing to the person about connecting, listening" in got[0]["result"]["instructions"], json.dumps(got.get(0))[:500])

mine = "0b0e3f0a-6d0f-4c7e-9d55-2f1f1c0a9e11"
got, r = session(ana, shop, [INIT, start(12, id=mine, kind="change", prompt="Sell maps", repository="github.com/acme/shop", send_anyway=False)], 2)
sent = [q.get("args") for q in reqs if q.get("tool") == "StartChange"]
check("StartChange with the caller's own id: that id is sent and recorded, the older record replaced",
      len(sent) == 1 and sent[0].get("id") == mine and (record() or {}).get("sessionId") == mine, json.dumps([sent, record()])[:400])

got, r = session(ana, shop, [INIT, start(13, kind="backlog", prompt="Later", repository="github.com/acme/shop", send_anyway=False)], 2)
sent = [q.get("args") for q in reqs if q.get("tool") == "StartChange"]
check("a backlog start is not what the checkout works on: forwarded as it is, the record untouched, nothing added to the answer",
      len(sent) == 1 and "id" not in sent[0] and (record() or {}).get("sessionId") == mine and texts(got.get(13, {})) == ["called StartChange"],
      json.dumps([sent, record(), got.get(13)])[:500])

os.unlink(RECORD)
got, r = session(ana, shop, [INIT, start(14, prompt="refuse", repository="github.com/acme/shop", send_anyway=False)], 2)
check("a start Blueprint refuses connects nothing: no record, and the refusal alone is the answer",
      record() is None and texts(got.get(14, {})) == ["called StartChange"] and got[14]["result"].get("isError") is True,
      json.dumps([record(), got.get(14)])[:400])

got, r = session(ana, dotfiles, [INIT, LIST], 2)
check("signed in, a repository that is not the organisation's, a tenant that offers this sign-in no CreateProject: no tools, no instructions, and nothing posted to /api/mcp but the one tools/list that asks",
      got.get("a-1", {}).get("result") == {"tools": []} and "instructions" not in got.get(0, {}).get("result", {"instructions": 1})
      and [(q["path"], q.get("rpc")) for q in reqs] == [("/api/conversations/captured-repositories", None), ("/api/mcp", "tools/list")], json.dumps([got, reqs])[:600])

# The same repository on a tenant whose sign-in may add it: the tools that add it and no
# other, a call of another refused without reaching Blueprint, and once it is added, all.
OFFER[:] = ["Search", "Projects", "CreateProject", "StartChange"]
del reqs[:]
fresh = repo("fresh", "https://github.com/ana/fresh.git")
r = Run(ana, fresh)
r.send(INIT, {"jsonrpc": "2.0", "id": 1, "method": "tools/list"})
first = by_id(r.read(2))
r.send({"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "Search", "arguments": {"q": "x"}}})
kept = by_id(r.read(1))
called_before = [q.get("tool") for q in reqs if q.get("rpc") == "tools/call"]
r.send({"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "CreateProject", "arguments": {"repository": "github.com/ana/fresh"}}})
added = r.read(2, wait=5.0)
r.send({"jsonrpc": "2.0", "id": 4, "method": "tools/list"}, {"jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": {"name": "Search", "arguments": {"q": "x"}}})
after = by_id(r.read(2))
r.close()
printed.extend(r.out + [r.err])
init = first.get(0, {}).get("result", {}).get("instructions", "")
check("signed in, a repository Blueprint does not have yet: only the tools that say what it is are listed, and the instructions name CreateProject, the repository and that it waits for design work",
      names(first.get(1, {})) == ["Projects", "CreateProject"] and "CreateProject" in init
      and "github.com/ana/fresh" in init and "The first time a request is design work, and never before, ask the person once" in init, json.dumps(first)[:600])
check("before it is added, a call of any other tool is an error naming CreateProject and never reaches Blueprint",
      kept.get(2, {}).get("result", {}).get("isError") is True and "CreateProject" in kept[2]["result"]["content"][0]["text"]
      and called_before == [], json.dumps([kept, called_before])[:500])
check("CreateProject goes to Blueprint, then notifications/tools/list_changed, then every tool is listed and called",
      added[:1] and added[0].get("id") == 3 and added[0].get("result", {}).get("content", [{}])[0].get("text") == "called CreateProject"
      and added[1:] == [{"jsonrpc": "2.0", "method": "notifications/tools/list_changed"}]
      and names(after.get(4, {})) == OFFER and after.get(5, {}).get("result", {}).get("content", [{}])[0].get("text") == "called Search",
      json.dumps([added, after])[:600])
ORG.discard("github.com/ana/fresh")
OFFER[:] = ["Search"]

got, r = session(ana, repo(os.path.join("shop.blueprint-worktrees", "s-1"), "git@github.com:acme/shop.git"), [INIT, LIST], 2)
check("a Blueprint worktree: no tools and nothing asked of Blueprint", got.get("a-1", {}).get("result") == {"tools": []} and reqs == [],
      json.dumps([got, reqs])[:400])

spellings = {
    "user scope in ~/.claude.json, the scheme in capitals and a trailing slash": (
        "home", {"mcpServers": {"bp": {"type": "http", "url": HOST.replace("http://", "HTTP://") + "/api/mcp/"}}}),
    "local scope in $CLAUDE_CONFIG_DIR/.claude.json, under the project": (
        "config", {"projects": {shop: {"mcpServers": {"blueprint-pv4": {"type": "http", "url": HOST + "/api/mcp"}}}}}),
    "project scope in the project's .mcp.json, the path before FD.396 (/api/pv4/mcp)": (
        "project", {"mcpServers": {"board": {"type": "http", "url": HOST + "/api/pv4/mcp"}}}),
}
for what, (where, config) in spellings.items():
    hh, extra = home("byhand-" + where, GOOD), {}
    path = os.path.join(hh, ".claude.json")
    if where == "config":
        extra["CLAUDE_CONFIG_DIR"] = os.path.join(hh, "cc")
        os.makedirs(extra["CLAUDE_CONFIG_DIR"], exist_ok=True)
        path = os.path.join(extra["CLAUDE_CONFIG_DIR"], ".claude.json")
    if where == "project":
        path = os.path.join(shop, ".mcp.json")
    with open(path, "w") as f:
        json.dump(config, f)
    got, r = session(hh, shop, [INIT, LIST], 2, extra)
    if where == "project":
        os.unlink(path)
    check("a server added by hand, %s: no tools, nothing asked of Blueprint, and the log names it" % what,
          got.get("a-1", {}).get("result") == {"tools": []} and reqs == [] and "own MCP server" in r.err, json.dumps([got, reqs, r.err])[:500])

hh = home("otherhost", GOOD)
with open(os.path.join(hh, ".claude.json"), "w") as f:
    json.dump({"mcpServers": {"bp": {"type": "http", "url": "https://other.blueprint.example/api/mcp"}}}, f)
got, r = session(hh, shop, [INIT, LIST], 2)
check("a server added by hand for another host does not count: the tools are served", names(got.get("a-1", {})) == ["Search"], json.dumps(got)[:400])

del reqs[:]
hl = home("later")
r = Run(hl, shop, {"BLUEPRINT_MCP_RECHECK_S": "0.3"})
r.send(INIT, {"jsonrpc": "2.0", "id": 1, "method": "tools/list"})
first = by_id(r.read(2))
login(hl, GOOD)
note = r.read(1, wait=5.0)
r.send({"jsonrpc": "2.0", "id": 2, "method": "tools/list"})
after = by_id(r.read(1))
r.close()
printed.extend(r.out + [r.err])
check("a login made mid-session: no tools first, then notifications/tools/list_changed, then the tools",
      first.get(1, {}).get("result") == {"tools": []} and note == [{"jsonrpc": "2.0", "method": "notifications/tools/list_changed"}]
      and names(after.get(2, {})) == ["Search"], json.dumps([first, note, after])[:500])

got, r = session(home("dead", DEAD), shop, [INIT, LIST], 2)
check("a sign-in Blueprint refuses (401): no tools, and the instructions name blueprint-pv4 login --host and the host",
      got.get("a-1", {}).get("result") == {"tools": []} and ("blueprint-pv4 login --host " + HOST) in got.get(0, {}).get("result", {}).get("instructions", ""),
      json.dumps(got)[:400])

hang.set()
start = time.monotonic()
got, r = session(ana, shop, [INIT, LIST], 2, {"BLUEPRINT_MCP_CHECK_S": "1"})
took = time.monotonic() - start
hang.clear()
check("Blueprint never answering: initialize answers within its bound (BLUEPRINT_MCP_CHECK_S=1, under 3 s), with no tools",
      0 in got and took < 3.0 and got.get("a-1", {}).get("result") == {"tools": []}, "took %.2fs %s" % (took, json.dumps(got)[:300]))

check("the token is never written to stdout or stderr", not [p for p in printed if GOOD in p or DEAD in p])

try:
    wiring = json.load(open(os.path.join(plugin, ".mcp.json")))
except (OSError, ValueError) as e:
    wiring = str(e)
check(".mcp.json declares one server, blueprint-pv4, as python3 on ${CLAUDE_PLUGIN_ROOT}/bin/blueprint-mcp",
      wiring == {"mcpServers": {"blueprint-pv4": {"command": "python3", "args": ["${CLAUDE_PLUGIN_ROOT}/bin/blueprint-mcp"]}}}, json.dumps(wiring))

server.shutdown()
for name, ok, detail in results:
    print("PASS %s" % name if ok else "FAIL %s\t%s" % (name, detail))
PYMCP
mcp_ran=0
while IFS= read -r line; do
  case $line in
    "PASS "*) mcp_ran=1; pass "${line#PASS }" ;;
    "FAIL "*) mcp_ran=1; fail "${line#FAIL }" ;;
  esac
done <"$TMP/mcp.out"
if [ "$mcp_ran" = 0 ]; then
  fail 'the blueprint-mcp suite ran' "$(tail -n 20 "$TMP/mcp.out")"
fi

# ── The pull request check (hooks/blueprint-pull-request.sh, monitors, RPC-1) ──
#
# Claude opens a pull request and the PostToolUse hook reports it to Blueprint
# without waiting; the monitor prints Blueprint's check in the session on its
# branch; the UserPromptSubmit hook prints it at the next prompt where no
# monitor runs. Cases in scripts/test-blueprint-checks.py, against a pv4 stub.

printf '\nblueprint-checks (the pull request check, RPC-1)\n'

python3 "$ROOT/scripts/test-blueprint-checks.py" "$PLUGIN" "$TMP/checks" "$HOOK_SH" >"$TMP/checks.out" 2>&1
checks_ran=0
while IFS= read -r line; do
  case $line in
    "PASS "*) checks_ran=1; pass "${line#PASS }" ;;
    "FAIL "*) checks_ran=1; fail "${line#FAIL }" ;;
  esac
done <"$TMP/checks.out"
if [ "$checks_ran" = 0 ]; then
  fail 'the blueprint-checks suite ran' "$(tail -n 20 "$TMP/checks.out")"
fi

# ── Memory in every prompt (hooks/blueprint-memory.sh, BP.123) ──
#
# Each prompt in an organisation repository is searched against Blueprint's memory
# and the lines it finds reach Claude beside the prompt, as data between marks; the
# hook is silent wherever it must be and fails open. Cases in
# scripts/test-blueprint-memory.py, against a pv4 stub.

printf '\nblueprint-memory (memory in every prompt, BP.123)\n'

python3 "$ROOT/scripts/test-blueprint-memory.py" "$PLUGIN" "$TMP/memory" "$HOOK_SH" >"$TMP/memory.out" 2>&1
memory_ran=0
while IFS= read -r line; do
  case $line in
    "PASS "*) memory_ran=1; pass "${line#PASS }" ;;
    "FAIL "*) memory_ran=1; fail "${line#FAIL }" ;;
  esac
done <"$TMP/memory.out"
if [ "$memory_ran" = 0 ]; then
  fail 'the blueprint-memory suite ran' "$(tail -n 20 "$TMP/memory.out")"
fi

# ── A conversation's sidekick session (hooks/blueprint-sidekick.sh, bin/blueprint-mcp) ──
#
# The hook records which conversation this Claude Code is in, and the MCP bridge keys
# the sidekick session on it. Cases in scripts/test-blueprint-sidekick.py.

printf '\nblueprint-sidekick (Blueprint follows a conversation)\n'

python3 "$ROOT/scripts/test-blueprint-sidekick.py" "$PLUGIN" "$TMP/sidekick" "$HOOK_SH" >"$TMP/sidekick.out" 2>&1
sidekick_ran=0
while IFS= read -r line; do
  case $line in
    "PASS "*) sidekick_ran=1; pass "${line#PASS }" ;;
    "FAIL "*) sidekick_ran=1; fail "${line#FAIL }" ;;
  esac
done <"$TMP/sidekick.out"
if [ "$sidekick_ran" = 0 ]; then
  fail 'the blueprint-sidekick suite ran' "$(tail -n 20 "$TMP/sidekick.out")"
fi

# ── Backfill of past local conversations (bin/blueprint-backfill, BP.126) ──
#
# The look lists every Claude Code session on this machine by repository and branch,
# with its sizes and its state, and sends nothing. Cases in
# scripts/test-blueprint-backfill.py, over made-up transcripts, against a pv4 stub.

printf '\nblueprint-backfill (backfill of past conversations, BP.126)\n'

python3 "$ROOT/scripts/test-blueprint-backfill.py" "$PLUGIN" "$TMP/backfill" >"$TMP/backfill.out" 2>&1
backfill_ran=0
while IFS= read -r line; do
  case $line in
    "PASS "*) backfill_ran=1; pass "${line#PASS }" ;;
    "FAIL "*) backfill_ran=1; fail "${line#FAIL }" ;;
  esac
done <"$TMP/backfill.out"
if [ "$backfill_ran" = 0 ]; then
  fail 'the blueprint-backfill suite ran' "$(tail -n 20 "$TMP/backfill.out")"
fi

printf '\n'
if [ "$failed" -gt 0 ]; then
  printf '\033[31m✗ %d failed\033[0m, %d passed\n\n' "$failed" "$passed"
  exit 1
fi
printf '\033[32m✓ %d passed\033[0m\n\n' "$passed"
