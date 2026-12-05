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
PLUGIN="$ROOT/plugins/bett3r-ai-workflow"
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
  printf '%s\n' 'blueprint: this checkout is connected to Blueprint session s-pv4-7 at https://acme.blueprint.example, and no listener of this checkout holds it, so your Asks go to the hosted agent instead of here. Start the listener now, and let the turn end: Monitor({ command: "blueprint-pv4 listen --session s-pv4-7", persistent: true }). If it says this laptop is not signed in, ask the user to run ! blueprint-pv4 login --host https://acme.blueprint.example; blueprint-pv4 status says more.' \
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

# ── The lane git guard (hooks/lane-git-guard.sh) ─────────────────────────────
#
# A PreToolUse(Bash) hook, so it runs before every Bash call in every repo
# where the plugin is enabled. It reads the payload (line 2), exits on a glob
# match when no `git` is in it, and otherwise looks for `.work/lane.yaml` in
# the checkouts the command can act on: the payload's cwd, the project dir,
# and every path after `cd`, `-C` or `--work-tree`. The attended fast path is
# asserted silent on both streams. Where a brief is found this is the one hook
# in the plugin that MAY exit 2: that blocks the tool call and hands stderr to
# the model. So the positive cases assert the block (exit 2, exactly one
# stderr line naming the alternative), the negative cases assert exit 0 and
# silence, and stdout is asserted empty on every path, because a PreToolUse
# hook's stdout is injected into the session.

printf '\nlane-git-guard hook (PreToolUse Bash)\n'

GUARD_HOOK="$PLUGIN/hooks/lane-git-guard.sh"

# guard_payload <command> — a PreToolUse(Bash) event. Built with python3, as the
# sibling plugin's suite builds its payloads, so the suite is not testing its
# own JSON escaping of a shell line full of quotes.
guard_payload(){
  python3 -c '
import json, sys
print(json.dumps({
    "session_id": "s1",
    "transcript_path": "/tmp/t.jsonl",
    "cwd": sys.argv[2],
    "hook_event_name": "PreToolUse",
    "tool_name": "Bash",
    "tool_input": {"command": sys.argv[1], "description": "run a command", "timeout": 120000},
}))' "$1" "$gcwd"
}

# run_guard <lane|no-lane> <command> — a fresh work dir per case, with or
# without the lane brief, the payload on stdin as the harness sends it. The
# project dir and the payload's cwd are that work dir unless GUARD_PROJECT /
# GUARD_CWD point elsewhere (the cross-checkout cases).
GUARD_PROJECT=''
GUARD_CWD=''
run_guard(){
  gwork="$TMP/gwork"
  rm -rf "$gwork"; mkdir -p "$gwork/.work"
  if [ "$1" = lane ]; then
    printf 'ticket: XL-1\nworktree: %s\nbranch: xl-1-guard\ngateDeferred: true\n' "$gwork" >"$gwork/.work/lane.yaml"
  fi
  gproject=${GUARD_PROJECT:-$gwork}
  gcwd=${GUARD_CWD:-$gwork}
  # Built first, then piped by printf, so a python3 writing straight into a
  # pipe the hook has already left would not print an EPIPE traceback into the
  # suite's own output.
  gpayload=$( guard_payload "$2" )
  printf '%s' "$gpayload" | CLAUDE_PROJECT_DIR="$gproject" "$HOOK_SH" "$GUARD_HOOK" >"$TMP/gout" 2>"$TMP/gerr"
  guard_status=$?
}

# assert_guard <lane|no-lane> <command> <allow|block> <description>
assert_guard(){
  run_guard "$1" "$2"
  gout=$( cat "$TMP/gout" )
  gerr=$( cat "$TMP/gerr" )
  if [ -n "$gout" ]; then
    fail "$4" "wrote to stdout — a PreToolUse hook's stdout is injected into the session" "stdout: $gout"
    return
  fi
  if [ "$3" = allow ]; then
    if [ "$guard_status" -ne 0 ]; then
      fail "$4" "exit status $guard_status — this command must pass through" "stderr: $gerr"
    elif [ -n "$gerr" ]; then
      fail "$4" "wrote to stderr on a command it let through" "stderr: $gerr"
    else
      pass "$4"
    fi
    return
  fi
  if [ "$guard_status" -ne 2 ]; then
    fail "$4" "exit status $guard_status — expected 2, the PreToolUse block" "stderr: $gerr"
    return
  fi
  glines=$( wc -l <"$TMP/gerr" | tr -d ' ' )
  if [ "$glines" != '1' ]; then
    fail "$4" "expected exactly 1 line on stderr, got $glines" "stderr: $gerr"
    return
  fi
  case $gerr in
    *'git stash create'*'git diff <object>'* ) pass "$4" ;;
    * ) fail "$4" 'the stderr line must name the alternative: git stash create + git diff <object>' "stderr: $gerr" ;;
  esac
}

if [ ! -f "$GUARD_HOOK" ]; then
  fail 'hooks/lane-git-guard.sh ships' "no file at $GUARD_HOOK"
elif ! command -v python3 >/dev/null 2>&1; then
  fail 'the lane-git-guard cases need python3' 'python3 is missing on this machine'
else
  pass 'hooks/lane-git-guard.sh ships'

  # The attended fast path: no brief, a command it would otherwise block.
  assert_guard no-lane 'git stash' allow \
    'no .work/lane.yaml: git stash passes through, silent on both streams'

  # The four shapes the design names.
  assert_guard lane 'git stash' block 'lane: git stash is blocked, one stderr line'
  assert_guard lane 'git stash create' allow 'lane: git stash create passes through'
  assert_guard lane 'git stash list' allow 'lane: git stash list passes through'
  assert_guard lane 'git status' allow 'lane: git status passes through'

  # The rest of the blocked set, and its allowed neighbours.
  assert_guard lane 'git stash push -m wip' block 'lane: git stash push is blocked'
  assert_guard lane 'git stash pop' block 'lane: git stash pop is blocked'
  assert_guard lane 'git reset --hard HEAD~1' block 'lane: git reset --hard is blocked'
  assert_guard lane 'git reset --soft HEAD~1' allow 'lane: git reset --soft passes through (inline-fix squashes with it)'
  assert_guard lane 'git checkout -- src/a.ts' block 'lane: git checkout -- <path> is blocked'
  assert_guard lane 'git checkout .' block 'lane: git checkout . is blocked'
  assert_guard lane 'git checkout -b feature/x' allow 'lane: git checkout -b passes through'
  assert_guard lane 'git restore src/a.ts' block 'lane: git restore is blocked'
  assert_guard lane 'git clean -fd' block 'lane: git clean -fd is blocked'
  assert_guard lane 'git clean -n' allow 'lane: git clean -n (dry run) passes through'

  # Compound and wrapped spellings.
  assert_guard lane 'cd /tmp/x && git stash' block 'lane: a blocked command behind cd … && is still blocked'
  assert_guard lane 'git -C /tmp/x stash' block 'lane: git -C <path> stash is blocked'
  assert_guard lane 'git status; git stash' block 'lane: a blocked command after ; is still blocked'
  assert_guard lane 'obj=$(git stash create) && git diff "$obj"' allow \
    'lane: the sanctioned pair, git stash create + git diff <object>, passes through'

  # Tokens, not substrings: the words inside a quoted string are not a command.
  assert_guard lane 'git commit -m "never git stash in a lane"' allow \
    'lane: git stash inside a quoted commit message is not a match'

  # Multi-line commands: a newline is a command separator, like `;`.
  nl=$( printf '\n.' ); nl=${nl%.}
  assert_guard lane "git add .${nl}git stash" block \
    'lane: git stash on the second line of a command is blocked'
  assert_guard lane "git status${nl}git reset --hard HEAD" block \
    'lane: git reset --hard on the second line of a command is blocked'

  # The rest of the tree-discarding forms, and their allowed neighbours.
  assert_guard lane 'git reset --merge' block 'lane: git reset --merge is blocked'
  assert_guard lane 'git reset --keep HEAD~1' block 'lane: git reset --keep is blocked'
  assert_guard lane 'git switch -f main' block 'lane: git switch -f is blocked'
  assert_guard lane 'git switch --discard-changes main' block 'lane: git switch --discard-changes is blocked'
  assert_guard lane 'git switch main' allow 'lane: a plain git switch passes through'
  assert_guard lane 'git checkout -f main' block 'lane: git checkout -f is blocked'
  assert_guard lane 'x=`git stash`' block 'lane: git stash inside a backtick substitution is blocked'
  assert_guard lane 'git stash show' allow 'lane: git stash show passes through'

  # The lane is the checkout the command acts on, not necessarily the project
  # dir: a fleet lane is a subagent of the orchestrator's session and reaches
  # its worktree through cd or git -C, so the brief is looked for in the
  # payload's cwd, the project dir, and every path the command names.
  glane="$TMP/glane"; rm -rf "$glane"; mkdir -p "$glane/.work"
  printf 'ticket: XL-2\nworktree: %s\nbranch: xl-2-guard\n' "$glane" >"$glane/.work/lane.yaml"
  gplain="$TMP/gplain"; rm -rf "$gplain"; mkdir -p "$gplain"
  GUARD_PROJECT="$gplain"; GUARD_CWD="$gplain"
  assert_guard no-lane "git -C $glane stash" block \
    'no lane at the project dir or the cwd: git -C <lane worktree> stash is blocked'
  assert_guard no-lane "cd $glane && git stash" block \
    'no lane at the project dir or the cwd: cd <lane worktree> && git stash is blocked'
  assert_guard no-lane "cd $gplain && git stash" allow \
    'no lane anywhere the command reaches: cd <plain dir> && git stash passes through'
  GUARD_PROJECT="$gplain"; GUARD_CWD="$glane"
  assert_guard no-lane 'git stash' block \
    "lane at the payload's cwd only: git stash is blocked"
  GUARD_PROJECT="$glane"; GUARD_CWD="$gplain"
  assert_guard no-lane 'git stash' block \
    'lane at the project dir only: git stash is blocked'
  GUARD_PROJECT="$TMP"; GUARD_CWD="$TMP"
  assert_guard no-lane 'cd glane && git stash' block \
    'a relative cd into a lane worktree resolves against the cwd and is blocked'
  GUARD_PROJECT=''; GUARD_CWD=''

  # An empty payload: nothing to read, nothing to say.
  gwork="$TMP/gwork"
  rm -rf "$gwork"; mkdir -p "$gwork/.work"
  printf 'branch: xl-1-guard\n' >"$gwork/.work/lane.yaml"
  CLAUDE_PROJECT_DIR="$gwork" "$HOOK_SH" "$GUARD_HOOK" >"$TMP/gout" 2>"$TMP/gerr" </dev/null
  guard_status=$?
  if [ "$guard_status" -ne 0 ] || [ -s "$TMP/gout" ] || [ -s "$TMP/gerr" ]; then
    fail 'lane: an empty payload passes through silently' "exit $guard_status" \
      "stdout: [$( cat "$TMP/gout" )]" "stderr: [$( cat "$TMP/gerr" )]"
  else
    pass 'lane: an empty payload passes through silently'
  fi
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
# ML-1 F28 (opt-in ask) and F17 (warn and choose). A repository opts in from its
# checked-in settings (`env.BLUEPRINT_CAPTURE_REPOSITORY`, the repository's name
# in Blueprint); each person sets BLUEPRINT_CAPTURE to off, ask (the default) or
# always. In `ask` the Stop hook asks the agent, once a session, to ask the
# person "Send this conversation to Blueprint's memory?" with a one-line
# summary, and only a yes runs `blueprint-send`; in `always` the SessionEnd hook
# sends. Every send runs Blueprint's secret check first, and a match stops it
# with "This looks like a secret" and the three ways on. The Blueprint server,
# its upload grant and its bucket are one python stub on an ephemeral port that
# logs every request, so "nothing left the machine" is an empty request log.

printf '\nblueprint-capture hook (Stop, SessionStart, SessionEnd) and blueprint-send\n'

SEND_BIN="$PLUGIN/bin/blueprint-send"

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
# A Blueprint stub: /secret-check answers spans as the real route does (every
# rule's matches, sorted by start and not merged, in UTF-16 units) for five
# rules: GitHub tokens (the shape of gitleaks' github-pat), private-key
# (gitleaks' pattern, which runs across lines), private-key-whole (Blueprint's
# own, a key from its header through its END line), private-key-open (Blueprint's
# own, a key with no END line) and a generic-api-key stand-in
# whose match ends inside a token after `api_key=`, so two spans overlap;
# /documents/upload-grant a presigned POST at its own /bucket with the D44
# checksum fields, /bucket refuses bytes whose SHA-256 is not the checksum (as
# MinIO does) and keeps them, /api/conversations/capture-conversation answers 200.
# A third argument delays every answer, and its log line, by that many seconds.
import base64, email.parser, email.policy, hashlib, json, re, sys, time
from http.server import BaseHTTPRequestHandler, HTTPServer
log_path, upload_path = sys.argv[1], sys.argv[2]
DELAY = float(sys.argv[3]) if len(sys.argv) > 3 else 0  # seconds before every answer
RULES = [("github-pat", re.compile(r"ghp_[0-9a-zA-Z]{36}")),
         ("generic-api-key", re.compile(r"api_key=\S{12}")),
         ("private-key", re.compile(r"(?i)-----BEGIN[ A-Z0-9_-]{0,100}PRIVATE KEY(?: BLOCK)?-----[\s\S-]{64,}?KEY(?: BLOCK)?-----")),
         ("private-key-whole", re.compile(r"(?i)-----BEGIN[ A-Z0-9_-]{0,100}PRIVATE KEY(?: BLOCK)?-----(?:[^-]|-{1,4}[^-]){64,}?-----END[ A-Z0-9_-]{0,100}PRIVATE KEY(?: BLOCK)?-----")),
         ("private-key-open", re.compile(r"(?i)-----BEGIN[ A-Z0-9_-]{0,100}PRIVATE KEY(?: BLOCK)?-----(?:(?:\r?\n|\\r\\n|\\n)[ \t]*(?:\d+(?:\t|→)[ \t]*)?[A-Za-z][A-Za-z0-9-]*:[^\r\n\\]*)*(?:(?:\r?\n|\\r\\n|\\n)[ \t]*(?:\d+(?:\t|→)[ \t]*)?)?(?:\r?\n|\\r\\n|\\n)[ \t]*(?:\d+(?:\t|→)[ \t]*)?[A-Za-z0-9+/=]{16,}(?:(?:\r?\n|\\r\\n|\\n)[ \t]*(?:\d+(?:\t|→)[ \t]*)?[A-Za-z0-9+/=]{16,})*(?:(?:\r?\n|\\r\\n|\\n)[ \t]*(?:\d+(?:\t|→)[ \t]*)?[A-Za-z0-9+/=]+)?"))]
def u16(s): return len(s.encode("utf-16-le")) // 2
class H(BaseHTTPRequestHandler):
    def reply(self, status, obj):
        body = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def do_POST(self):
        time.sleep(DELAY)
        raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        entry = {"path": self.path, "auth": self.headers.get("Authorization", "")}
        if self.path == "/bucket":
            msg = email.parser.BytesParser(policy=email.policy.HTTP).parsebytes(
                b"Content-Type: " + self.headers["Content-Type"].encode() + b"\r\n\r\n" + raw)
            fields, data = {}, b""
            for part in msg.iter_parts():
                name = part.get_param("name", header="content-disposition")
                if name == "file":
                    data = part.get_payload(decode=True)
                else:
                    fields[name] = part.get_payload(decode=True).decode()
            entry["fields"] = fields
            ok = fields.get("x-amz-checksum-sha256") == base64.b64encode(hashlib.sha256(data).digest()).decode()
            entry["checksum_ok"] = ok
            open(log_path, "a").write(json.dumps(entry) + "\n")
            if not ok:
                self.send_response(400); self.end_headers(); return
            open(upload_path, "wb").write(data)
            self.send_response(204); self.end_headers(); return
        body = json.loads(raw or b"{}")
        entry["body"] = body
        open(log_path, "a").write(json.dumps(entry) + "\n")
        if self.path == "/secret-check":
            if len(raw) > 1 << 20:  # the route's own cap: over 1 MiB is a 400
                self.reply(400, {}); return
            t = body.get("text", "")
            spans = [{"rule": rule, "start": u16(t[:m.start()]), "end": u16(t[:m.end()])} for rule, rx in RULES for m in rx.finditer(t)]
            self.reply(200, {"spans": sorted(spans, key=lambda x: x["start"])})
        elif self.path == "/documents/upload-grant":
            sha = body["sha"]
            self.reply(200, {"url": "http://127.0.0.1:%d/bucket" % self.server.server_port,
                             "fields": {"key": "acme/" + sha, "Content-Type": "text/plain",
                                        "x-amz-checksum-algorithm": "SHA256",
                                        "x-amz-checksum-sha256": base64.b64encode(bytes.fromhex(sha)).decode()},
                             "object_url": "http://127.0.0.1:%d/bucket/acme/%s" % (self.server.server_port, sha)})
        elif self.path == "/api/conversations/capture-conversation":
            if body.get("repository") == "github.com/acme/refused":
                self.reply(422, {"message": "The file's URL is under another org's prefix: upload it again from this org."})
            else:
                self.reply(200, {})
        else:
            self.reply(404, {"error": "no such route"})
    def log_message(self, *a):
        pass
srv = HTTPServer(("127.0.0.1", 0), H)
sys.stdout.write("%d\n" % srv.server_port)
sys.stdout.flush()
srv.serve_forever()
PYSRV

capture_server_pid=''
# start_capture_server [delay in seconds]
start_capture_server(){
  rm -f "$TMP/cport" "$TMP/creq" "$TMP/cupload"
  : >"$TMP/creq"
  python3 "$TMP/capture-server.py" "$TMP/creq" "$TMP/cupload" "${1:-0}" >"$TMP/cport" 2>/dev/null &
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

# A transcript as Claude Code writes it: a 1,500-character prompt and reply
# (sent in full), a tool call and a 600-character tool output (cut to 400),
# thinking and a meta line (not the conversation). $2 = 'key' puts a GitHub
# token in the prompt, 'overlap' the token after `api_key=` (two rules' spans
# overlap), 'big' the token after 1.5 million characters, 'pem' a private key
# that runs across the first cut of the secret check's pieces (chunks() ends
# the first piece at character 892,928, 109 blocks of 8,192; the key spans
# characters 891,006 to 893,668 of the rendered text, and 12,000 characters
# follow it so the text needs a second piece).
CAP_KEY='ghp_0123456789abcdefghijklmnopqrstuvwxyz'
write_transcript(){
  python3 - "$1" "$2" "$CAP_KEY" <<'PYTR'
import json, sys
path, kind, key = sys.argv[1:4]
prompt = "Why do retries stop at three? " + "p" * 1500 + " END-OF-PROMPT"
if kind == "key":
    prompt = "my token \U0001F600 is " + key + " — " + prompt
if kind == "big":
    prompt = "q" * 1_500_000 + " then \U0001F600 " + key + " at the end"
if kind == "overlap":
    prompt = "set api_key=" + key + " in the env — " + prompt
if kind == "pem":
    pem = "-----BEGIN RSA PRIVATE KEY-----\n" + ("K" * 64 + "\n") * 40 + "-----END RSA PRIVATE KEY-----\n"
    prompt = ("f" * 999 + "\n") * 891 + pem + "is this key still valid? " + "g" * 12000
lines = [
    {"type": "user", "message": {"role": "user", "content": prompt}},
    {"type": "assistant", "message": {"role": "assistant", "content": [{"type": "thinking", "thinking": "PRIVATE-THINKING"}]}},
    {"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": "Because the broker " + "r" * 1500 + " END-OF-REPLY"}]}},
    {"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "id": "t1", "name": "Bash", "input": {"command": "cat retries.log " + "c" * 400 + "TOOLIN-TAIL"}}]}},
    {"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "t1", "content": "o" * 400 + "TAIL-BEYOND-400" + "x" * 185}]}},
    {"type": "user", "isMeta": True, "message": {"role": "user", "content": [{"type": "text", "text": "META-LINE"}]}},
    {"type": "system", "content": "SYSTEM-LINE"},
]
with open(path, "w", encoding="utf-8") as f:
    for l in lines:
        f.write(json.dumps(l) + "\n")
PYTR
}

# The person's machine: a home with a Blueprint sign-in for the stub, and a
# checkout connected to session s-42 on it, in an interactive Claude Code
# (CLAUDE_CODE_ENTRYPOINT=cli; `claude -p` runs hooks with sdk-cli). Ambient
# Blueprint and Claude state is scrubbed so the verdict is not a property of
# who runs the suite, or of whether a headless lane runs it.
capture_setup(){
  chome="$TMP/chome"; cwork="$TMP/cwork"
  rm -rf "$chome" "$cwork"
  mkdir -p "$chome/.config/blueprint" "$cwork/.git"
  python3 - "$chome/.config/blueprint/credentials.json" "http://127.0.0.1:$CAPTURE_PORT" <<'PYCR'
import json, sys
rec = {"v": 1, "host": sys.argv[2], "token": "pv4k_test", "userId": "u1", "email": "a@b.c", "displayName": "A",
       "expiresAt": "2099-01-01T00:00:00Z", "createdAt": "2026-10-26T00:00:00Z", "store": "file"}
json.dump({"v": 1, "accounts": {sys.argv[2]: json.dumps(rec)}}, open(sys.argv[1], "w"))
PYCR
  printf '{"host":"http://127.0.0.1:%s","sessionId":"s-42","branchAtConnect":"main","connectedAt":"2026-10-26T00:00:00Z"}\n' \
    "$CAPTURE_PORT" >"$cwork/.git/blueprint-connection.json"
  write_transcript "$TMP/claude-7f3a.jsonl" plain
  write_transcript "$TMP/claude-key.jsonl" key
}

# cap_env NAME=VALUE... -- command...: the command in the person's environment.
cap_env(){
  set -- HOME="$chome" CLAUDE_PROJECT_DIR="$cwork" BLUEPRINT_CAPTURE_REPOSITORY=github.com/acme/shop \
    CLAUDE_CODE_ENTRYPOINT=cli BLUEPRINT_CAPTURE_FOREGROUND=1 "$@"
  env -u BLUEPRINT_ACCESS_TOKEN -u BLUEPRINT_HOST_URL -u BLUEPRINT_CAPTURE -u XDG_STATE_HOME \
      -u CLAUDE_CONFIG_DIR -u GIT_DIR -u CLAUDE_CODE_ENTRYPOINT "$@"
}

# capture_hook <event> <session id> <transcript> <stop_hook_active> [NAME=VALUE...]:
# every script hooks.json declares for the event, under HOOK_SH, the payload on
# stdin; stdout, stderr and status in $TMP (status 'missing' when none is declared).
capture_hook(){
  ev=$1 sid=$2 tp=$3 active=$4
  shift 4
  : >"$TMP/cout"; : >"$TMP/cerr"; cstatus=0
  cscripts=$( capture_args "$ev" )
  if [ -z "$cscripts" ]; then cstatus=missing; return; fi
  for cscript in $cscripts; do
    printf '{"session_id":"%s","transcript_path":"%s","cwd":"%s","hook_event_name":"%s","stop_hook_active":%s,"reason":"prompt_input_exit"}' \
      "$sid" "$tp" "$cwork" "$ev" "$active" |
      cap_env "$@" "$HOOK_SH" "$cscript" >>"$TMP/cout" 2>>"$TMP/cerr"
    crc=$?
    [ "$crc" -eq 0 ] || cstatus=$crc
  done
}

# capture_send [NAME=VALUE...] -- [blueprint-send args...]
capture_send(){
  cenv=''
  while [ $# -gt 0 ] && [ "$1" != -- ]; do cenv="$cenv $1"; shift; done
  [ $# -gt 0 ] && shift
  # shellcheck disable=SC2086
  cap_env $cenv "$HOOK_SH" "$SEND_BIN" "$@" >"$TMP/cout" 2>"$TMP/cerr" </dev/null
  cstatus=$?
}

creq_paths(){ python3 -c 'import json,sys; print(" ".join(json.loads(l)["path"] for l in open(sys.argv[1]) if l.strip()))' "$TMP/creq"; }

if ! command -v python3 >/dev/null 2>&1; then
  fail 'the capture cases need python3' 'python3 is missing on this machine'
else
  start_capture_server
  if [ -z "$CAPTURE_PORT" ]; then
    fail 'the capture stub server starts' 'no port'
  else
    capture_setup

    # ── on no nothing leaves the machine (F28, the opt-in ask) ──
    capture_hook Stop claude-7f3a "$TMP/claude-7f3a.jsonl" false
    cout=$( cat "$TMP/cout" )
    creason=$( printf '%s' "$cout" | python3 -c 'import json,sys
try:
    d = json.load(sys.stdin)
    print(d.get("decision", ""), "|", d.get("reason", ""))
except Exception:
    print("NOT-JSON")' )
    if [ "$cstatus" != 0 ]; then
      fail 'ask (the default): the Stop hook blocks once to have the agent ask "Send this conversation to Blueprint'"'"'s memory?"' "exit status $cstatus, expected 0" "stderr: $( cat "$TMP/cerr" )"
    else
      cmiss=''
      for w in 'block |' "Send this conversation to Blueprint's memory?" 'one-line summary' 'blueprint-send --consent --session-id claude-7f3a' 'when this session ends' 'If they say no, send nothing'; do
        case $creason in *"$w"*) ;; *) cmiss="$cmiss [$w]" ;; esac
      done
      if [ -z "$cmiss" ]; then
        pass 'ask (the default): the Stop hook blocks once to have the agent ask "Send this conversation to Blueprint'"'"'s memory?"'
      else
        fail 'ask (the default): the Stop hook blocks once to have the agent ask "Send this conversation to Blueprint'"'"'s memory?"' "missing:$cmiss" "stdout: [$cout]"
      fi
    fi
    capture_hook Stop claude-7f3a "$TMP/claude-7f3a.jsonl" false
    if [ "$cstatus" = 0 ] && [ ! -s "$TMP/cout" ]; then
      pass 'ask: the next Stop of the same session asks nothing again'
    else
      fail 'ask: the next Stop of the same session asks nothing again' "exit $cstatus" "stdout: [$( cat "$TMP/cout" )]"
    fi
    # The person answered no: the agent runs nothing, and the session ends.
    capture_hook SessionEnd claude-7f3a "$TMP/claude-7f3a.jsonl" false
    creqs=$( creq_paths )
    if [ "$cstatus" = 0 ] && [ -z "$creqs" ] && [ ! -s "$TMP/cupload" ] && [ ! -s "$TMP/cout" ]; then
      pass 'on no nothing leaves the machine: after the ask and the session end, Blueprint received no request'
    else
      fail 'on no nothing leaves the machine: after the ask and the session end, Blueprint received no request' \
        "exit $cstatus; expected requests: none; actual: [$creqs]" "stdout: [$( cat "$TMP/cout" )]"
    fi

    # ── on yes the whole conversation lands, at the session's end (F28, D64) ──
    # The yes comes at the first Stop; the session goes on, and SessionEnd sends
    # the transcript as it is then, every later turn included.
    cp "$TMP/claude-7f3a.jsonl" "$TMP/claude-yes.jsonl"
    : >"$TMP/creq"; rm -f "$TMP/cupload"
    capture_hook Stop claude-yes "$TMP/claude-yes.jsonl" false
    case $( cat "$TMP/cout" ) in *'"decision": "block"'*) cyask=asked ;; *) cyask=silent ;; esac
    capture_send -- --consent --session-id claude-yes
    cyes="$cstatus:$( creq_paths )"
    printf '%s\n' '{"type": "user", "message": {"role": "user", "content": "LATER-TURN after the yes"}}' >>"$TMP/claude-yes.jsonl"
    capture_hook Stop claude-yes "$TMP/claude-yes.jsonl" false
    cyagain="$cstatus:$( cat "$TMP/cout" )"
    capture_hook SessionEnd claude-yes "$TMP/claude-yes.jsonl" false
    creqs=$( creq_paths )
    cexpect='/secret-check /documents/upload-grant /bucket /api/conversations/capture-conversation'
    if [ "$cyask" = asked ] && [ "$cyes" = '0:' ] && [ "$cyagain" = '0:' ] && [ "$cstatus" = 0 ] && [ "$creqs" = "$cexpect" ] \
       && grep -q 'END-OF-PROMPT' "$TMP/cupload" 2>/dev/null && grep -q 'LATER-TURN after the yes' "$TMP/cupload" 2>/dev/null; then
      pass 'on yes the conversation lands: the yes is remembered (nothing sent yet), and the session end sends the whole transcript, later turns included'
    else
      fail 'on yes the conversation lands: the yes is remembered (nothing sent yet), and the session end sends the whole transcript, later turns included' \
        "ask [$cyask]; consent exit:requests [$cyes] (expected 0:); next Stop [$cyagain]; end exit $cstatus; requests [$creqs] (expected [$cexpect]); later turn sent: $( grep -c 'LATER-TURN' "$TMP/cupload" 2>/dev/null )" \
        "stdout: [$( cat "$TMP/cout" )] stderr: [$( cat "$TMP/cerr" )]"
    fi

    # ── headless and unattended runs are never asked (F2): the ask would replace
    # the run's final answer. `claude -p` and the SDKs run hooks with
    # CLAUDE_CODE_ENTRYPOINT sdk-*; a lane holds .work/lane.yaml; a Steward
    # design run is a <repo>.blueprint-worktrees/<id> checkout. Each is followed
    # by the same session, interactive, which is asked: the skip is the only
    # reason it was silent. ──
    : >"$TMP/creq"
    chead=''
    for cep in sdk-cli sdk-ts sdk-py claude-code-github-action; do
      capture_hook Stop "claude-$cep" "$TMP/claude-7f3a.jsonl" false CLAUDE_CODE_ENTRYPOINT=$cep
      chead="$chead $cep=$cstatus:$( wc -c <"$TMP/cout" | tr -d ' ' )"
      capture_hook Stop "claude-$cep" "$TMP/claude-7f3a.jsonl" false
      case $( cat "$TMP/cout" ) in *'"decision": "block"'*) chead="$chead/then-asked" ;; *) chead="$chead/then-silent" ;; esac
    done
    mkdir -p "$cwork/.work"; : >"$cwork/.work/lane.yaml"
    capture_hook Stop claude-lane "$TMP/claude-7f3a.jsonl" false
    chead="$chead lane=$cstatus:$( wc -c <"$TMP/cout" | tr -d ' ' )"
    rm -rf "$cwork/.work"
    capture_hook Stop claude-lane "$TMP/claude-7f3a.jsonl" false
    case $( cat "$TMP/cout" ) in *'"decision": "block"'*) chead="$chead/then-asked" ;; *) chead="$chead/then-silent" ;; esac
    cstew="$TMP/shop.blueprint-worktrees/s-9"
    mkdir -p "$cstew/.git"; cp "$cwork/.git/blueprint-connection.json" "$cstew/.git/"
    capture_hook Stop claude-steward "$TMP/claude-7f3a.jsonl" false CLAUDE_PROJECT_DIR="$cstew"
    chead="$chead steward=$cstatus:$( wc -c <"$TMP/cout" | tr -d ' ' )"
    mv "$cstew" "$TMP/shop-s-9"
    capture_hook Stop claude-steward "$TMP/claude-7f3a.jsonl" false CLAUDE_PROJECT_DIR="$TMP/shop-s-9"
    case $( cat "$TMP/cout" ) in *'"decision": "block"'*) chead="$chead/then-asked" ;; *) chead="$chead/then-silent" ;; esac
    cwant=' sdk-cli=0:0/then-asked sdk-ts=0:0/then-asked sdk-py=0:0/then-asked claude-code-github-action=0:0/then-asked lane=0:0/then-asked steward=0:0/then-asked'
    if [ "$chead" = "$cwant" ] && [ -z "$( creq_paths )" ]; then
      pass 'ask: claude -p and the SDKs, a lane and a Steward design run are not asked (the ask would replace their answer); the same session interactive is'
    else
      fail 'ask: claude -p and the SDKs, a lane and a Steward design run are not asked (the ask would replace their answer); the same session interactive is' \
        "expected [$cwant]" "actual   [$chead]; requests [$( creq_paths )]"
    fi

    capture_hook Stop claude-other "$TMP/claude-7f3a.jsonl" true
    if [ "$cstatus" = 0 ] && [ ! -s "$TMP/cout" ]; then
      pass 'ask: a Stop already continuing from a Stop hook asks nothing (no loop)'
    else
      fail 'ask: a Stop already continuing from a Stop hook asks nothing (no loop)' "exit $cstatus" "stdout: [$( cat "$TMP/cout" )]"
    fi

    # ── off, and a repository that has not opted in ──
    capture_hook Stop claude-off "$TMP/claude-7f3a.jsonl" false BLUEPRINT_CAPTURE=off
    coff1="$cstatus:$( cat "$TMP/cout" )"
    capture_hook SessionEnd claude-off "$TMP/claude-7f3a.jsonl" false BLUEPRINT_CAPTURE=off
    coff2="$cstatus:$( cat "$TMP/cout" )"
    capture_hook SessionEnd claude-noopt "$TMP/claude-7f3a.jsonl" false BLUEPRINT_CAPTURE=always BLUEPRINT_CAPTURE_REPOSITORY=
    coff3="$cstatus:$( cat "$TMP/cout" )"
    creqs=$( creq_paths )
    if [ "$coff1|$coff2|$coff3" = '0:|0:|0:' ] && [ -z "$creqs" ]; then
      pass 'off, or a repository whose settings do not opt in: silent, exit 0, no request'
    else
      fail 'off, or a repository whose settings do not opt in: silent, exit 0, no request' "got [$coff1|$coff2|$coff3], requests [$creqs]"
    fi

    # ── always: the session's end sends it, the secret check first ──
    capture_hook SessionEnd claude-7f3a "$TMP/claude-7f3a.jsonl" false BLUEPRINT_CAPTURE=always
    creqs=$( creq_paths )
    cexpect='/secret-check /documents/upload-grant /bucket /api/conversations/capture-conversation'
    if [ "$cstatus" = 0 ] && [ "$creqs" = "$cexpect" ]; then
      pass 'always: at the session end the hook checks for secrets, takes the grant, uploads, then captures, in that order'
    else
      fail 'always: at the session end the hook checks for secrets, takes the grant, uploads, then captures, in that order' \
        "exit $cstatus; expected [$cexpect]; actual [$creqs]" "stderr: $( cat "$TMP/cerr" )"
    fi
    cverdict=$( python3 - "$TMP/creq" "$TMP/cupload" <<'PYCV'
import base64, hashlib, json, sys
reqs = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
by = {r["path"]: r for r in reqs}
bad = []
try:
    data = open(sys.argv[2], "rb").read()
except OSError:
    data = b""
sha = hashlib.sha256(data).hexdigest()
g = by.get("/documents/upload-grant", {}).get("body", {})
if g != {"sha": sha, "size": len(data), "type": "text/plain"}:
    bad.append("grant body %r, expected sha/size/type of the upload and no session" % g)
b = by.get("/bucket", {})
if not b.get("checksum_ok"):
    bad.append("upload checksum not the bytes' SHA-256: %r" % b.get("fields"))
c = by.get("/api/conversations/capture-conversation", {}).get("body", {})
want = {"repository": "github.com/acme/shop", "conversation": "claude-7f3a", "sha": sha, "size": len(data),
        "session": "s-42"}
for k, v in want.items():
    if c.get(k) != v:
        bad.append("capture %s = %r, expected %r" % (k, c.get(k), v))
if not str(c.get("url", "")).endswith("/bucket/acme/" + sha):
    bad.append("capture url %r is not the grant's object_url" % c.get("url"))
for r in reqs:
    if r["path"] != "/bucket" and r["auth"] != "Bearer pv4k_test":
        bad.append("%s sent Authorization %r" % (r["path"], r["auth"]))
print("; ".join(bad) or "ok")
PYCV
)
    if [ "$cverdict" = ok ]; then
      pass 'always: the grant names the sha, size and text/plain; the bucket gets its checksum; the capture names repository, conversation, url, sha, size and the connected session'
    else
      fail 'always: the grant names the sha, size and text/plain; the bucket gets its checksum; the capture names repository, conversation, url, sha, size and the connected session' "$cverdict"
    fi
    cbody=$( python3 - "$TMP/cupload" <<'PYCB'
import sys
try:
    t = open(sys.argv[1], encoding="utf-8").read()
except OSError:
    print("nothing was uploaded")
    sys.exit()
bad = []
prompt = "Why do retries stop at three? " + "p" * 1500 + " END-OF-PROMPT"
reply = "Because the broker " + "r" * 1500 + " END-OF-REPLY"
if prompt not in t: bad.append("the prompt is not there in full")
if reply not in t: bad.append("the reply is not there in full")
if "o" * 400 not in t: bad.append("the tool output's first 400 characters are not there")
if "TAIL-BEYOND-400" in t: bad.append("the tool output past 400 characters was sent")
if "tool call Bash: " not in t: bad.append("the tool call is not there")
if "TOOLIN-TAIL" in t: bad.append("the tool call's input past 400 characters was sent")
for w in ("PRIVATE-THINKING", "META-LINE", "SYSTEM-LINE"):
    if w in t: bad.append(w + " was sent")
print("; ".join(bad) or "ok")
PYCB
)
    if [ "$cbody" = ok ]; then
      pass 'what is sent: prompts and replies in full, tool output cut to 400 characters, no thinking, meta or system lines'
    else
      fail 'what is sent: prompts and replies in full, tool output cut to 400 characters, no thinking, meta or system lines' "$cbody"
    fi

    # ── a pasted key (F17): the hook blocks with 'This looks like a secret' ──
    : >"$TMP/creq"; rm -f "$TMP/cupload"
    capture_hook SessionEnd claude-key "$TMP/claude-key.jsonl" false BLUEPRINT_CAPTURE=always
    creqs=$( creq_paths ); cerr=$( cat "$TMP/cerr" )
    clines=$( printf '%s\n' "$cerr" | grep -c . )
    case $cerr in *'This looks like a secret'*'The next session in this repository raises it.'*) csaid=1 ;; *) csaid=0 ;; esac
    if [ "$cstatus" = 0 ] && [ "$creqs" = /secret-check ] && [ "$csaid" = 1 ] && [ "$clines" = 1 ]; then
      pass 'a pasted key, always: nothing but the secret check is sent, and one line says "This looks like a secret"'
    else
      fail 'a pasted key, always: nothing but the secret check is sent, and one line says "This looks like a secret"' \
        "exit $cstatus; expected requests [/secret-check]; actual [$creqs]; stderr lines $clines" "stderr: [$cerr]"
    fi

    # The person is not there at SessionEnd: the next session in this
    # repository raises the found secret, once, so they can redact, edit or send
    # anyway (F17, D64). A headless run or a person with capture off keeps it
    # for later; another repository's session is not told.
    cpend=''
    capture_hook SessionStart claude-next "$TMP/claude-key.jsonl" false CLAUDE_CODE_ENTRYPOINT=sdk-cli
    cpend="$cpend headless=$cstatus:$( wc -c <"$TMP/cout" | tr -d ' ' )"
    capture_hook SessionStart claude-next "$TMP/claude-key.jsonl" false BLUEPRINT_CAPTURE=off
    cpend="$cpend off=$cstatus:$( wc -c <"$TMP/cout" | tr -d ' ' )"
    capture_hook SessionStart claude-next "$TMP/claude-key.jsonl" false BLUEPRINT_CAPTURE_REPOSITORY=github.com/acme/other
    cpend="$cpend other=$cstatus:$( wc -c <"$TMP/cout" | tr -d ' ' )"
    capture_hook SessionStart claude-next "$TMP/claude-key.jsonl" false
    cout=$( cat "$TMP/cout" )
    cmiss=''
    for w in 'This looks like a secret' 'claude-key' 'github-pat' "blueprint-send --transcript $TMP/claude-key.jsonl --redact" '--text' '--anyway'; do
      case $cout in *"$w"*) ;; *) cmiss="$cmiss [$w]" ;; esac
    done
    case $cout in *"$CAP_KEY"*) cmiss="$cmiss [it prints the key itself]" ;; esac
    capture_hook SessionStart claude-after "$TMP/claude-key.jsonl" false
    cpend="$cpend again=$cstatus:$( wc -c <"$TMP/cout" | tr -d ' ' )"
    if [ "$cpend" = ' headless=0:0 off=0:0 other=0:0 again=0:0' ] && [ -z "$cmiss" ] && [ "$( creq_paths )" = /secret-check ]; then
      pass 'a pasted key, always: the next session in the repository raises it once, with redact, edit or send anyway (not headless, not off, not another repository)'
    else
      fail 'a pasted key, always: the next session in the repository raises it once, with redact, edit or send anyway (not headless, not off, not another repository)' \
        "silent runs [$cpend] (expected [ headless=0:0 off=0:0 other=0:0 again=0:0]); missing in the raise:$cmiss; requests [$( creq_paths )]" "stdout: [$cout]"
    fi

    : >"$TMP/creq"; rm -f "$TMP/cupload"
    capture_send -- --transcript "$TMP/claude-key.jsonl"
    creqs=$( creq_paths ); cout=$( cat "$TMP/cout" )
    cmiss=''
    for w in 'This looks like a secret' 'Redact and send' '--redact' 'Edit' '--text' 'Send anyway' '--anyway' 'cannot be erased'; do
      case $cout in *"$w"*) ;; *) cmiss="$cmiss [$w]" ;; esac
    done
    case $cout in *"$CAP_KEY"*) cmiss="$cmiss [the warning prints the key itself]" ;; esac
    if [ "$cstatus" = 3 ] && [ "$creqs" = /secret-check ] && [ -z "$cmiss" ]; then
      pass 'a pasted key, blueprint-send: it blocks (exit 3) with "This looks like a secret" and offers redact, edit or send anyway'
    else
      fail 'a pasted key, blueprint-send: it blocks (exit 3) with "This looks like a secret" and offers redact, edit or send anyway' \
        "exit $cstatus (expected 3); requests [$creqs] (expected [/secret-check]); missing:$cmiss" "stdout: [$cout]"
    fi

    : >"$TMP/creq"; rm -f "$TMP/cupload"
    capture_send -- --transcript "$TMP/claude-key.jsonl" --redact
    # The route counts in UTF-16 units, so the emoji before the key moves the
    # span one unit past a code-point count: the marker lands exactly on the key.
    if [ "$cstatus" = 0 ] && [ -s "$TMP/cupload" ] && ! grep -q "$CAP_KEY" "$TMP/cupload" \
       && grep -q 'my token 😀 is \[redacted: github-pat\] — Why' "$TMP/cupload" && grep -q 'END-OF-PROMPT' "$TMP/cupload"; then
      pass 'redact and send: the key is replaced by a marker and the rest is sent'
    else
      fail 'redact and send: the key is replaced by a marker and the rest is sent' "exit $cstatus" "stdout: [$( cat "$TMP/cout" )] stderr: [$( cat "$TMP/cerr" )]"
    fi

    # Its own conversation: the one above was redacted, a choice a later one
    # never re-decides.
    cp "$TMP/claude-key.jsonl" "$TMP/claude-key-anyway.jsonl"
    : >"$TMP/creq"; rm -f "$TMP/cupload"
    capture_send -- --transcript "$TMP/claude-key-anyway.jsonl" --anyway
    if [ "$cstatus" = 0 ] && grep -q "$CAP_KEY" "$TMP/cupload" 2>/dev/null; then
      pass 'send anyway: the text goes as it is'
    else
      fail 'send anyway: the text goes as it is' "exit $cstatus" "stdout: [$( cat "$TMP/cout" )] stderr: [$( cat "$TMP/cerr" )]"
    fi

    # A tool output is never cut inside a private key. `cat ~/.ssh/id_ed25519`
    # prints a 432-character file: cut at 400 it would keep the whole body and
    # drop the END line the private-key rule closes on, so nothing would match
    # and the key would go. A synthetic PEM of that shape (never a real key),
    # nothing after it; its body lines are KEYBODY1..KEYBODY5 and KEYB6.
    python3 - "$TMP/claude-sshkey.jsonl" <<'PYSSH'
import json, sys
body = ["KEYBODY%d" % i + "A" * 62 for i in range(1, 6)] + ["KEYB6A"]
pem = "-----BEGIN OPENSSH PRIVATE KEY-----\n" + "".join(l + "\n" for l in body) + "-----END OPENSSH PRIVATE KEY-----\n"
assert len(pem) == 432, len(pem)
lines = [
    {"type": "user", "message": {"role": "user", "content": "which key does this box use?"}},
    {"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "id": "t9", "name": "Bash", "input": {"command": "cat ~/.ssh/id_ed25519"}}]}},
    {"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "t9", "content": pem}]}},
]
with open(sys.argv[1], "w", encoding="utf-8") as f:
    for l in lines:
        f.write(json.dumps(l) + "\n")
PYSSH
    : >"$TMP/creq"; rm -f "$TMP/cupload"
    capture_send -- --transcript "$TMP/claude-sshkey.jsonl"
    creqs=$( creq_paths ); cout=$( cat "$TMP/cout" )
    case $cout in *'This looks like a secret: 3 matches of private-key, private-key-open, private-key-whole, '*) csaid=1 ;; *) csaid=0 ;; esac
    if [ "$cstatus" = 3 ] && [ "$creqs" = /secret-check ] && [ ! -e "$TMP/cupload" ] && [ "$csaid" = 1 ]; then
      pass 'a tool output that is a whole private key file (432 characters) is not cut inside the key: the send blocks'
    else
      fail 'a tool output that is a whole private key file (432 characters) is not cut inside the key: the send blocks' \
        "exit $cstatus (expected 3); requests [$creqs] (expected [/secret-check]); uploaded: $( [ -e "$TMP/cupload" ] && echo "yes, key body lines $( grep -c 'KEYBODY\|KEYB6' "$TMP/cupload" )" || echo no ) (expected no)" \
        "stdout: [$cout]"
    fi
    : >"$TMP/creq"; rm -f "$TMP/cupload"
    capture_send -- --transcript "$TMP/claude-sshkey.jsonl" --redact
    if [ "$cstatus" = 0 ] && grep -q 'tool output: \[redacted: private-key-open\]' "$TMP/cupload" 2>/dev/null \
       && ! grep -q 'KEYBODY\|KEYB6' "$TMP/cupload" && grep -q 'which key does this box use?' "$TMP/cupload"; then
      pass 'redact and send: the private key a tool printed is replaced by a marker, no line of its body sent'
    else
      fail 'redact and send: the private key a tool printed is replaced by a marker, no line of its body sent' \
        "exit $cstatus (expected 0); private-key-open marker: $( grep -c 'redacted: private-key-open' "$TMP/cupload" 2>/dev/null ) (expected 1); key body lines sent: $( grep -c 'KEYBODY\|KEYB6' "$TMP/cupload" 2>/dev/null ) (expected 0)" \
        "stdout: [$( cat "$TMP/cout" )]"
    fi

    # Only a private key's header keeps the rest: a public PEM block (a
    # certificate) in a 600-character tool output is cut at 400 as any other.
    python3 - "$TMP/claude-cert.jsonl" <<'PYCERT'
import json, sys
out = "-----BEGIN CERTIFICATE-----\n" + "M" * 372 + "CERT-BEYOND-400" + "N" * 185 + "\n-----END CERTIFICATE-----\n"
with open(sys.argv[1], "w", encoding="utf-8") as f:
    f.write(json.dumps({"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "t8", "content": out}]}}) + "\n")
PYCERT
    : >"$TMP/creq"; rm -f "$TMP/cupload"
    capture_send -- --transcript "$TMP/claude-cert.jsonl"
    if [ "$cstatus" = 0 ] && grep -q "tool output: -----BEGIN CERTIFICATE-----" "$TMP/cupload" 2>/dev/null \
       && grep -qx "M* \[cut: 227 more characters\]" "$TMP/cupload" && ! grep -q 'CERT-BEYOND-400' "$TMP/cupload"; then
      pass 'a tool output with no private key header is still cut at 400 characters'
    else
      fail 'a tool output with no private key header is still cut at 400 characters' \
        "exit $cstatus (expected 0); past 400 sent: $( grep -c 'CERT-BEYOND-400' "$TMP/cupload" 2>/dev/null ) (expected 0)" \
        "upload: [$( cat "$TMP/cupload" 2>/dev/null )]"
    fi

    # Where the cut falls around keys, read from the text the secret check
    # gets: a short key inside the first 400 characters leaves the cut at 400
    # (WITHIN-400 kept, PAST-400 not), and a key whose header lies past the cut
    # is cut away (LATEKEY); a key with no END line moves the cut back to its
    # header's start, so nothing of it is kept (NOEND-TAIL, 543 characters
    # cut), nor of an EC key's scalar whose header starts at 360 with 10
    # characters left before 400 (ECSCALAR, 226 characters cut); of two keys
    # back to back, the
    # first crossing the cut is kept through its END line (FIRSTKEY5) and the
    # second, whose header then lies past the cut, is cut away whole (SECONDKEY)
    # with the 532 characters after; a header named in prose, without its
    # closing dashes, leaves the cut at 400 though an END line follows
    # (PROSE-TAIL); a lowercase key is kept through its END line (lckey5) and
    # nothing after it (LC-AFTER); a header with no END line of its own,
    # another key's header before the next END line, moves the cut back to
    # its start though a public key block (KEY----- markers) and that later
    # key follow: nothing of it (PARTIAL01), of the text between (MIDDLE-TEXT)
    # nor of the later key (UNCLOSEDK) is kept, 3246 characters cut; and an
    # unclosed header at 100 before a complete key whose header starts at 300
    # moves the cut back to 100: the complete key goes with it, whole
    # (UNCLOSEDHEAD, SECONDCOMPLETE, 644 characters cut); a 150-character
    # output, under 400, whose header at 50 has no END line is cut there too
    # (SHORTBODY, 100 characters cut).
    python3 - "$TMP/claude-keycuts.jsonl" <<'PYKC'
import json, sys
def key(word):
    return ("-----BEGIN OPENSSH PRIVATE KEY-----\n" + "".join(word + "%d" % i + "A" * (70 - len(word) - 1) + "\n" for i in range(1, 6))
            + "KEYB6A\n-----END OPENSSH PRIVATE KEY-----\n")
small = "-----BEGIN EC PRIVATE KEY-----\n" + "E" * 64 + "\n-----END EC PRIVATE KEY-----\n"
a = small + "w" * (400 - len(small) - len("WITHIN-400")) + "WITHIN-400" + "PAST-400 " + "v" * 50 + "\n" + key("LATEKEY")
b = "-----BEGIN OPENSSH PRIVATE KEY-----\n" + ("N" * 70 + "\n") * 7 + "NOEND-TAIL"
c = key("FIRSTKEY") + key("SECONDKEY") + "AFTER-KEYS" + "z" * 89
d = "docs/keys.md:3: keys start with -----BEGIN OPENSSH PRIVATE KEY\n" + "p" * 400 + "PROSE-TAIL\n-----END OPENSSH PRIVATE KEY-----\n"
e = key("lckey").lower() + "LC-AFTER" + "y" * 40
partial = "-----BEGIN RSA PRIVATE KEY-----\n" + "".join("PARTIAL%02d" % i + "Q" * 55 + "\n" for i in range(1, 6))
g = partial + "-----BEGIN PUBLIC KEY-----\nMFkw\n-----END PUBLIC KEY-----\n" + "MIDDLE-TEXT " * 200 + key("UNCLOSEDK")
h = "j" * 360 + "-----BEGIN EC PRIVATE KEY-----\n" + "".join("ECSCALAR%d" % i + "Z" * 55 + "\n" for i in range(1, 4))
i2 = "u" * 100 + "-----BEGIN RSA PRIVATE KEY-----\n" + "UNCLOSEDHEAD" + "Q" * 55 + "\n" + "s" * 100 + key("SECONDCOMPLETE") + "AFTER-SECOND"
k = "k" * 50 + "-----BEGIN DSA PRIVATE KEY-----\n" + "SHORTBODY" + "D" * 59
assert len(key("X")) == 432 and len(b) == 543 and len(k) == 150 and e.startswith("-----begin openssh private key-----")
assert g.index("MIDDLE-TEXT") > 400 and len(g) == 3246
assert h.index("-----BEGIN EC") == 360 and len(h) == 586
assert i2.index("-----BEGIN RSA") == 100 and i2.index("-----BEGIN OPENSSH") == 300 and i2.index("-----END OPENSSH") > 400 and len(i2) == 744
with open(sys.argv[1], "w", encoding="utf-8") as f:
    for i, out in enumerate((a, b, c, d, e, g, h, i2, k)):
        f.write(json.dumps({"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "k%d" % i, "content": out}]}}) + "\n")
PYKC
    : >"$TMP/creq"; rm -f "$TMP/cupload"
    capture_send -- --transcript "$TMP/claude-keycuts.jsonl"
    ccuts=$( python3 - "$TMP/creq" <<'PYKV'
import json, sys
t = "".join(json.loads(l)["body"]["text"] for l in open(sys.argv[1]) if l.strip() and json.loads(l)["path"] == "/secret-check")
if not t: print("the secret check got no text"); sys.exit()
bad = []
if "WITHIN-400" not in t: bad.append("a short key inside the first 400 characters moved the cut before 400")
if "PAST-400" in t: bad.append("text past 400 after a short key was kept")
if "LATEKEY" in t: bad.append("a key whose header lies past the cut was kept")
if "NOEND-TAIL" in t or "NNNN" in t or "tool output:  [cut: 543 more characters]" not in t: bad.append("a key with no END line was not cut at its header's start")
if "ECSCALAR" in t or "jjj [cut: 226 more characters]" not in t: bad.append("an EC key with no END line, its header at 360, was not cut at the header's start (%d ECSCALAR)" % t.count("ECSCALAR"))
if "FIRSTKEY5" not in t: bad.append("the first of two back-to-back keys was cut inside")
if "SECONDKEY" in t or "-----END OPENSSH PRIVATE KEY----- [cut: 532 more characters]" not in t:
    bad.append("two back-to-back keys were not cut at the first's END line")
if "PROSE-TAIL" in t: bad.append("a header named in prose, without its closing dashes, moved the cut")
if "lckey5" not in t or "LC-AFTER" in t or "-----end openssh private key----- [cut: 49 more characters]" not in t:
    bad.append("a lowercase key was not cut at its END line")
if "PARTIAL01" in t or "MIDDLE-TEXT" in t or "UNCLOSEDK" in t or "tool output:  [cut: 3246 more characters]" not in t:
    bad.append("a header with no END line of its own, another key's header before the next END line, was not cut at its start (PARTIAL01 %d, MIDDLE-TEXT %d, UNCLOSEDK %d)" % (t.count("PARTIAL01"), t.count("MIDDLE-TEXT"), t.count("UNCLOSEDK")))
if "UNCLOSEDHEAD" in t or "SECONDCOMPLETE" in t or "uuu [cut: 644 more characters]" not in t:
    bad.append("an unclosed header at 100 before a complete key at 300 was not cut at 100 (UNCLOSEDHEAD %d, SECONDCOMPLETE %d)" % (t.count("UNCLOSEDHEAD"), t.count("SECONDCOMPLETE")))
if "SHORTBODY" in t or "kkk [cut: 100 more characters]" not in t:
    bad.append("a 150-character output with an unclosed header at 50 was not cut at the header (%d SHORTBODY)" % t.count("SHORTBODY"))
print("; ".join(bad) or "ok")
PYKV
)
    if [ "$ccuts" = ok ]; then
      pass 'the cut around keys: a short key leaves it at 400, a key past it is cut away, a key with no END line is cut at its header, back-to-back keys are cut between them, a prose header leaves it at 400, a lowercase key is kept to its END line, an unclosed header before another key is cut at its start, an output under 400 is cut at its unclosed header'
    else
      fail 'the cut around keys: a short key leaves it at 400, a key past it is cut away, a key with no END line is cut at its header, back-to-back keys are cut between them, a prose header leaves it at 400, a lowercase key is kept to its END line, an unclosed header before another key is cut at its start, an output under 400 is cut at its unclosed header' "$ccuts"
    fi

    # A tool call's input is one line of JSON (its newlines escaped), so the
    # cut after a key ends at the key's END marker, not at a newline: a Write
    # of a key followed by 14 KB of other content keeps nothing past the
    # marker (TRAILING-CONTENT), so --redact never sends that content whole.
    python3 - "$TMP/claude-writekey.jsonl" <<'PYWK'
import json, sys
pem = "-----BEGIN OPENSSH PRIVATE KEY-----\n" + "".join("WKEYBODY%d" % i + "A" * 61 + "\n" for i in range(1, 6)) + "-----END OPENSSH PRIVATE KEY-----\n"
inp = {"file_path": "/repo/fixtures/deploy_key", "content": pem + "TRAILING-CONTENT " * 840}
with open(sys.argv[1], "w", encoding="utf-8") as f:
    f.write(json.dumps({"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "id": "w1", "name": "Write", "input": inp}]}}) + "\n")
PYWK
    : >"$TMP/creq"; rm -f "$TMP/cupload"
    capture_send -- --transcript "$TMP/claude-writekey.jsonl"
    cwk=$( python3 - "$TMP/creq" <<'PYWV'
import json, re, sys
t = "".join(json.loads(l)["body"]["text"] for l in open(sys.argv[1]) if l.strip() and json.loads(l)["path"] == "/secret-check")
if not t: print("the secret check got no text"); sys.exit()
bad = []
if "WKEYBODY5" not in t: bad.append("the key was cut inside")
if not re.search(r"-----END OPENSSH PRIVATE KEY----- \[cut: \d+ more characters\]", t): bad.append("the cut is not at the key's END marker")
n = t.count("TRAILING-CONTENT")
if n: bad.append("%d characters past the END marker kept (%d TRAILING-CONTENT)" % (len(t.split("PRIVATE KEY-----")[-1].split(" [cut:")[0]), n))
print("; ".join(bad) or "ok")
PYWV
)
    if [ "$cwk" = ok ] && [ "$cstatus" = 3 ]; then
      pass 'a tool call that writes a key and more is cut at the key'"'"'s END marker: nothing past it goes to the secret check'
    else
      fail 'a tool call that writes a key and more is cut at the key'"'"'s END marker: nothing past it goes to the secret check' "$cwk; exit $cstatus (expected 3)"
    fi

    printf 'user: my token is %s\n' "$CAP_KEY" >"$TMP/cedit-still.txt"
    printf 'user: my token is [removed by hand]\n' >"$TMP/cedit.txt"
    : >"$TMP/creq"; rm -f "$TMP/cupload"
    capture_send -- --transcript "$TMP/claude-key.jsonl" --text "$TMP/cedit-still.txt"
    cstill="$cstatus:$( creq_paths )"
    : >"$TMP/creq"; rm -f "$TMP/cupload"
    capture_send -- --transcript "$TMP/claude-key.jsonl" --text "$TMP/cedit.txt"
    if [ "$cstill" = '3:/secret-check' ] && [ "$cstatus" = 0 ] && cmp -s "$TMP/cedit.txt" "$TMP/cupload"; then
      pass 'edit: the edited text is checked again, and sent as edited once it holds no secret'
    else
      fail 'edit: the edited text is checked again, and sent as edited once it holds no secret' \
        "edited-but-still-a-key: [$cstill] (expected 3:/secret-check); clean edit: exit $cstatus" "stdout: [$( cat "$TMP/cout" )]"
    fi

    # An edit is new text the person was shown no warning about: --anyway or
    # --redact beside --text covers none of it, so a key left in it blocks.
    cedits=''
    for cway in anyway redact; do
      : >"$TMP/creq"; rm -f "$TMP/cupload"
      capture_send -- --transcript "$TMP/claude-key.jsonl" --text "$TMP/cedit-still.txt" --$cway
      cedits="$cedits $cway=$cstatus:$( creq_paths ):$( [ -e "$TMP/cupload" ] && echo uploaded || echo none )"
    done
    if [ "$cedits" = ' anyway=3:/secret-check:none redact=3:/secret-check:none' ]; then
      pass 'edit: a choice beside --text covers none of the edit, so a key left in it blocks'
    else
      fail 'edit: a choice beside --text covers none of the edit, so a key left in it blocks' \
        "[$cedits] (expected [ anyway=3:/secret-check:none redact=3:/secret-check:none])" "stdout: [$( cat "$TMP/cout" )]"
    fi

    # The person's choice covers the messages they were shown (F17, F9, F10):
    # the session's end sends those messages the way they chose (redacted, or as
    # they are) and checks every later message again, a secret there blocking
    # and leaving a pending record as with no choice (a later --consent keeps the
    # choice); an edited send is final, and the session's end sends nothing again.
    cpending="$chome/.local/state/blueprint/capture/pending/github.com_acme_shop"
    cexpect='/secret-check /documents/upload-grant /bucket /api/conversations/capture-conversation'
    cp "$TMP/claude-key.jsonl" "$TMP/claude-redact.jsonl"
    capture_send -- --transcript "$TMP/claude-redact.jsonl" --redact
    csent=$cstatus
    capture_send -- --consent --session-id claude-redact
    csent="$csent$cstatus"
    printf '%s\n' '{"type": "user", "message": {"role": "user", "content": "LATER-TURN after the redact"}}' >>"$TMP/claude-redact.jsonl"
    : >"$TMP/creq"; rm -f "$TMP/cupload"
    capture_hook SessionEnd claude-redact "$TMP/claude-redact.jsonl" false
    creqs=$( creq_paths )
    if [ "$csent" = 00 ] && [ "$cstatus" = 0 ] && [ ! -e "$cpending/claude-redact.json" ] && [ "$creqs" = "$cexpect" ] \
       && ! grep -q "$CAP_KEY" "$TMP/cupload" 2>/dev/null && grep -q '\[redacted: github-pat\]' "$TMP/cupload" 2>/dev/null \
       && grep -q 'LATER-TURN after the redact' "$TMP/cupload" 2>/dev/null; then
      pass 'redact sticks: the session end sends the conversation redacted, later turns included, and leaves nothing pending'
    else
      fail 'redact sticks: the session end sends the conversation redacted, later turns included, and leaves nothing pending' \
        "send exit $csent; end exit $cstatus; pending record: $( [ -e "$cpending/claude-redact.json" ] && echo yes || echo no ) (expected no); requests [$creqs] (expected [$cexpect]); key sent: $( grep -c "$CAP_KEY" "$TMP/cupload" 2>/dev/null ); later turn sent: $( grep -c 'LATER-TURN' "$TMP/cupload" 2>/dev/null )" \
        "stderr: [$( cat "$TMP/cerr" )]"
    fi

    cp "$TMP/claude-key.jsonl" "$TMP/claude-anyway.jsonl"
    capture_send -- --transcript "$TMP/claude-anyway.jsonl" --anyway
    csent=$cstatus
    printf '%s\n' '{"type": "user", "message": {"role": "user", "content": "LATER-TURN after the anyway"}}' >>"$TMP/claude-anyway.jsonl"
    : >"$TMP/creq"; rm -f "$TMP/cupload"
    capture_hook SessionEnd claude-anyway "$TMP/claude-anyway.jsonl" false
    creqs=$( creq_paths )
    if [ "$csent" = 0 ] && [ "$cstatus" = 0 ] && [ ! -e "$cpending/claude-anyway.json" ] && [ "$creqs" = "$cexpect" ] \
       && grep -q "$CAP_KEY" "$TMP/cupload" 2>/dev/null && grep -q 'LATER-TURN after the anyway' "$TMP/cupload" 2>/dev/null; then
      pass 'send anyway sticks for the messages shown: the session end checks again and sends them as they are, later turns included, nothing pending'
    else
      fail 'send anyway sticks for the messages shown: the session end checks again and sends them as they are, later turns included, nothing pending' \
        "send exit $csent; end exit $cstatus; pending record: $( [ -e "$cpending/claude-anyway.json" ] && echo yes || echo no ) (expected no); requests [$creqs] (expected [$cexpect]); approved key sent: $( grep -c "$CAP_KEY" "$TMP/cupload" 2>/dev/null ); later turn sent: $( grep -c 'LATER-TURN' "$TMP/cupload" 2>/dev/null )" \
        "stderr: [$( cat "$TMP/cerr" )]"
    fi

    # A key pasted after the choice is not covered by it (F10): sent anyway or
    # redacted, a later message holding a second token makes the session's end
    # send nothing but the check, and leave a pending record whose warning names
    # only the new match (one match, on the new message's line of the text).
    CAP_KEY2='ghp_ZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZ'
    cstate="$chome/.local/state/blueprint/capture"
    for cway in anyway redact; do
      cp "$TMP/claude-key.jsonl" "$TMP/claude-later-$cway.jsonl"
      capture_send -- --transcript "$TMP/claude-later-$cway.jsonl" --$cway
      csent=$cstatus
      printf '{"type": "user", "message": {"role": "user", "content": "LATER-TURN %s"}}\n' "$CAP_KEY2" >>"$TMP/claude-later-$cway.jsonl"
      : >"$TMP/creq"; rm -f "$TMP/cupload"
      capture_hook SessionEnd "claude-later-$cway" "$TMP/claude-later-$cway.jsonl" false
      creqs=$( creq_paths )
      cline=$( grep -n "$CAP_KEY2" "$cstate/claude-later-$cway.txt" 2>/dev/null | cut -d: -f1 )
      cwarn=$( python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["lines"][0])' "$cpending/claude-later-$cway.json" 2>/dev/null )
      case $cwarn in *"This looks like a secret: 1 match of github-pat, the first on line $cline of the conversation."*) csaid=1 ;; *) csaid=0 ;; esac
      if [ "$csent" = 0 ] && [ "$cstatus" = 0 ] && [ "$creqs" = /secret-check ] && [ ! -e "$TMP/cupload" ] \
         && [ -n "$cline" ] && [ "$cline" != 1 ] && [ "$csaid" = 1 ]; then
        pass "a key after --$cway: the session end checks the later message, sends nothing and leaves a pending record naming only the new match"
      else
        fail "a key after --$cway: the session end checks the later message, sends nothing and leaves a pending record naming only the new match" \
          "send exit $csent; end exit $cstatus; requests [$creqs] (expected [/secret-check]); uploaded: $( [ -e "$TMP/cupload" ] && echo yes || echo no ) (expected no); new key on line [$cline]; pending warning: [$cwarn]" \
          "stderr: [$( cat "$TMP/cerr" )]"
      fi
    done

    # The choice covers what the warning showed: a key pasted between the
    # warning and the --anyway is checked by that send, which blocks again.
    cp "$TMP/claude-key.jsonl" "$TMP/claude-shown.jsonl"
    capture_send -- --transcript "$TMP/claude-shown.jsonl"
    csent=$cstatus
    printf '{"type": "user", "message": {"role": "user", "content": "LATER-TURN %s"}}\n' "$CAP_KEY2" >>"$TMP/claude-shown.jsonl"
    : >"$TMP/creq"; rm -f "$TMP/cupload"
    capture_send -- --transcript "$TMP/claude-shown.jsonl" --anyway
    creqs=$( creq_paths ); cout=$( cat "$TMP/cout" )
    cline=$( grep -n "$CAP_KEY2" "$cstate/claude-shown.txt" 2>/dev/null | cut -d: -f1 )
    case $cout in *"This looks like a secret: 1 match of github-pat, the first on line $cline of the conversation."*) csaid=1 ;; *) csaid=0 ;; esac
    if [ "$csent" = 3 ] && [ "$cstatus" = 3 ] && [ "$creqs" = /secret-check ] && [ ! -e "$TMP/cupload" ] \
       && [ -n "$cline" ] && [ "$cline" != 1 ] && [ "$csaid" = 1 ]; then
      pass 'send anyway covers the messages the warning showed: a key pasted after the warning blocks the --anyway, naming only the new match'
    else
      fail 'send anyway covers the messages the warning showed: a key pasted after the warning blocks the --anyway, naming only the new match' \
        "warning exit $csent (expected 3); anyway exit $cstatus (expected 3); requests [$creqs] (expected [/secret-check]); uploaded: $( [ -e "$TMP/cupload" ] && echo yes || echo no ) (expected no); new key on line [$cline]" \
        "stdout: [$cout]"
    fi

    # A match covered by a choice lies wholly inside the messages it covers
    # (F11). A message sent anyway that only mentions a private key's header is
    # harmless alone; a key pasted later makes the private-key rule (which runs
    # across lines to the first KEY-----) match from that mention into the new
    # message. That match is not the old choice's: the session's end blocks, and
    # its warning counts it beside private-key-whole's match of the new key.
    CAP_PEM_LINE='b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW'
    printf '{"type": "user", "message": {"role": "user", "content": "my token is %s and my deploy keys are PEM files; they start with -----BEGIN OPENSSH PRIVATE KEY----- and I keep them in ~/.ssh. Why do retries stop at three?"}}\n' "$CAP_KEY" >"$TMP/claude-mention.jsonl"
    printf '%s\n' '{"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": "Because the broker caps them."}]}}' >>"$TMP/claude-mention.jsonl"
    capture_send -- --transcript "$TMP/claude-mention.jsonl"
    csent=$cstatus
    capture_send -- --transcript "$TMP/claude-mention.jsonl" --anyway
    csent="$csent$cstatus"
    printf '{"type": "user", "message": {"role": "user", "content": "here is the one that fails:\\n-----BEGIN OPENSSH PRIVATE KEY-----\\n%s\\n%s\\n%s\\n-----END OPENSSH PRIVATE KEY-----"}}\n' \
      "$CAP_PEM_LINE" "$CAP_PEM_LINE" "$CAP_PEM_LINE" >>"$TMP/claude-mention.jsonl"
    : >"$TMP/creq"; rm -f "$TMP/cupload"
    capture_hook SessionEnd claude-mention "$TMP/claude-mention.jsonl" false
    creqs=$( creq_paths )
    cwarn=$( python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["lines"][0])' "$cpending/claude-mention.json" 2>/dev/null )
    case $cwarn in *'This looks like a secret: 3 matches of private-key, private-key-open, private-key-whole, '*) csaid=1 ;; *) csaid=0 ;; esac
    if [ "$csent" = 30 ] && [ "$cstatus" = 0 ] && [ "$creqs" = /secret-check ] && [ ! -e "$TMP/cupload" ] && [ "$csaid" = 1 ]; then
      pass 'a match that runs from a message sent anyway into a later one is not covered: the session end blocks on the pasted key'
    else
      fail 'a match that runs from a message sent anyway into a later one is not covered: the session end blocks on the pasted key' \
        "warning, anyway exits $csent (expected 30); end exit $cstatus; requests [$creqs] (expected [/secret-check]); uploaded: $( [ -e "$TMP/cupload" ] && echo "yes, key body lines $( grep -c "$CAP_PEM_LINE" "$TMP/cupload" )" || echo no ) (expected no); pending warning: [$cwarn]" \
        "stderr: [$( cat "$TMP/cerr" )]"
    fi

    # The same shape redacted first: the person answers the session end's
    # warning with --anyway, which covers only the pasted key's message. The
    # match runs through text chosen to be redacted (the mention), the "\n\n"
    # between messages included, so it is redacted, not sent as it is.
    sed -n 1,2p "$TMP/claude-mention.jsonl" >"$TMP/claude-mention-r.jsonl"
    capture_send -- --transcript "$TMP/claude-mention-r.jsonl"
    csent=$cstatus
    capture_send -- --transcript "$TMP/claude-mention-r.jsonl" --redact
    csent="$csent$cstatus"
    sed -n 3p "$TMP/claude-mention.jsonl" >>"$TMP/claude-mention-r.jsonl"
    capture_hook SessionEnd claude-mention-r "$TMP/claude-mention-r.jsonl" false
    [ -e "$cpending/claude-mention-r.json" ] && csent="${csent}p" || csent="${csent}-"
    rm -f "$TMP/cupload"
    capture_send -- --transcript "$TMP/claude-mention-r.jsonl" --anyway
    csent="$csent$cstatus"
    if [ "$csent" = 30p0 ] && grep -q '\[redacted: private-key\]' "$TMP/cupload" 2>/dev/null \
       && ! grep -q 'they start with -----BEGIN' "$TMP/cupload" && ! grep -q "$CAP_KEY" "$TMP/cupload"; then
      pass 'a match that runs from a redacted message into one sent anyway is redacted'
    else
      fail 'a match that runs from a redacted message into one sent anyway is redacted' \
        "warning, redact, pending, anyway: [$csent] (expected [30p0]); private-key marker: $( grep -c '\[redacted: private-key\]' "$TMP/cupload" 2>/dev/null ) (expected 1); mention sent: $( grep -c 'they start with -----BEGIN' "$TMP/cupload" 2>/dev/null ) (expected 0)" \
        "stdout: [$( cat "$TMP/cout" )]"
    fi

    # A choice is by message (F12): a later choice applies only to the messages
    # no earlier choice covers, and never re-decides one. Redact a key, paste a
    # second, answer the session end's warning with --anyway: the first stays
    # redacted, the second goes as it is; and the other way round. The session's
    # end after that sends each message the way its own choice says.
    for cways in redact:anyway anyway:redact; do
      cfirst=${cways%%:*} csecond=${cways#*:}
      ct="$TMP/claude-two-$cfirst.jsonl"
      printf '{"type": "user", "message": {"role": "user", "content": "FIRST %s"}}\n' "$CAP_KEY" >"$ct"
      capture_send -- --transcript "$ct"
      csent=$cstatus
      capture_send -- --transcript "$ct" --$cfirst
      csent="$csent$cstatus"
      printf '{"type": "user", "message": {"role": "user", "content": "SECOND %s"}}\n' "$CAP_KEY2" >>"$ct"
      capture_hook SessionEnd "claude-two-$cfirst" "$ct" false
      [ -e "$cpending/claude-two-$cfirst.json" ] && csent="${csent}p" || csent="${csent}-"
      rm -f "$TMP/cupload"
      capture_send -- --transcript "$ct" --$csecond
      csent="$csent$cstatus"
      cgot=$( python3 - "$TMP/cupload" "$CAP_KEY" "$CAP_KEY2" <<'PYTWO'
import sys
try:
    t = open(sys.argv[1], encoding="utf-8").read()
except OSError:
    print("nothing"); sys.exit()
def shown(word, key):
    line = [l for l in t.split("\n") if word in l]
    return "%s=%s" % (word, "raw" if line and key in line[0] else "redacted" if line and "[redacted: github-pat]" in line[0] else "?")
print(shown("FIRST", sys.argv[2]), shown("SECOND", sys.argv[3]))
PYTWO
)
      rm -f "$TMP/cupload"
      capture_hook SessionEnd "claude-two-$cfirst" "$ct" false
      cend=$cstatus
      cgot2=$( python3 -c 'import sys; t=open(sys.argv[1]).read(); print(("K1" if sys.argv[2] in t else "-") + ("K2" if sys.argv[3] in t else "-"))' "$TMP/cupload" "$CAP_KEY" "$CAP_KEY2" 2>/dev/null )
      if [ "$cfirst" = redact ]; then cwant='FIRST=redacted SECOND=raw' cwant2=-K2; else cwant='FIRST=raw SECOND=redacted' cwant2=K1-; fi
      if [ "$csent" = 30p0 ] && [ "$cgot" = "$cwant" ] && [ "$cend" = 0 ] && [ "$cgot2" = "$cwant2" ]; then
        pass "--$csecond after --$cfirst covers only the new message: the first key stays as --$cfirst left it, at the send and at the session end"
      else
        fail "--$csecond after --$cfirst covers only the new message: the first key stays as --$cfirst left it, at the send and at the session end" \
          "warning, $cfirst, pending, $csecond: [$csent] (expected [30p0]); sent [$cgot] (expected [$cwant]); session end exit $cend, keys sent [$cgot2] (expected [$cwant2])" \
          "stdout: [$( cat "$TMP/cout" )] stderr: [$( cat "$TMP/cerr" )]"
      fi
    done

    cp "$TMP/claude-key.jsonl" "$TMP/claude-edited.jsonl"
    capture_send -- --transcript "$TMP/claude-edited.jsonl" --text "$TMP/cedit.txt"
    csent=$cstatus
    printf '%s\n' '{"type": "user", "message": {"role": "user", "content": "LATER-TURN after the edit"}}' >>"$TMP/claude-edited.jsonl"
    : >"$TMP/creq"; rm -f "$TMP/cupload"
    capture_hook SessionEnd claude-edited "$TMP/claude-edited.jsonl" false BLUEPRINT_CAPTURE=always
    creqs=$( creq_paths )
    if [ "$csent" = 0 ] && [ "$cstatus" = 0 ] && [ ! -e "$cpending/claude-edited.json" ] && [ -z "$creqs" ]; then
      pass 'edit is final: the session end, even in always, sends an edited conversation nothing again and leaves nothing pending'
    else
      fail 'edit is final: the session end, even in always, sends an edited conversation nothing again and leaves nothing pending' \
        "send exit $csent; end exit $cstatus; pending record: $( [ -e "$cpending/claude-edited.json" ] && echo yes || echo no ) (expected no); requests [$creqs] (expected none)" \
        "stderr: [$( cat "$TMP/cerr" )]"
    fi

    # A conversation over the route's 1 MiB is checked in pieces, and a key in
    # the second piece is still found where it is.
    write_transcript "$TMP/claude-big.jsonl" big
    : >"$TMP/creq"; rm -f "$TMP/cupload"
    capture_send -- --transcript "$TMP/claude-big.jsonl" --redact
    cchecks=$( creq_paths | tr ' ' '\n' | grep -c '^/secret-check$' )
    if [ "$cstatus" = 0 ] && [ "$cchecks" -ge 2 ] && ! grep -q "$CAP_KEY" "$TMP/cupload" && grep -q 'then 😀 \[redacted: github-pat\] at the end' "$TMP/cupload"; then
      pass 'a conversation over 1 MiB is checked in pieces, and a key in a later piece is redacted where it is'
    else
      fail 'a conversation over 1 MiB is checked in pieces, and a key in a later piece is redacted where it is' "exit $cstatus; secret checks $cchecks (expected >= 2)" "stdout: [$( cat "$TMP/cout" )]"
    fi

    # Two rules' spans overlap (the route returns every rule's matches, sorted
    # by start, not merged): the redaction runs to the furthest end, so no tail
    # of the key goes out (F5).
    write_transcript "$TMP/claude-overlap.jsonl" overlap
    : >"$TMP/creq"; rm -f "$TMP/cupload"
    capture_send -- --transcript "$TMP/claude-overlap.jsonl" --redact
    if [ "$cstatus" = 0 ] && [ -s "$TMP/cupload" ] && ! grep -q 'klmnopqrstuvwxyz' "$TMP/cupload" \
       && grep -q 'set \[redacted: generic-api-key\] in the env' "$TMP/cupload"; then
      pass 'redact: overlapping spans of two rules are redacted to the furthest end, no tail of the key sent'
    else
      fail 'redact: overlapping spans of two rules are redacted to the furthest end, no tail of the key sent' \
        "exit $cstatus; sent: [$( grep -o 'set .\{0,80\}in the env' "$TMP/cupload" 2>/dev/null )] (expected [set [redacted: generic-api-key] in the env])"
    fi

    # A private key that runs across the first piece's end (character 892,928)
    # is still found: the second piece starts OVERLAP blocks before that cut,
    # so it holds the whole key (F6). With no overlap neither piece holds it.
    write_transcript "$TMP/claude-pem.jsonl" pem
    : >"$TMP/creq"; rm -f "$TMP/cupload"
    capture_send -- --transcript "$TMP/claude-pem.jsonl"
    cchecks=$( creq_paths | tr ' ' '\n' | grep -c '^/secret-check$' )
    case $( cat "$TMP/cout" ) in *'This looks like a secret'*private-key*) csaid=1 ;; *) csaid=0 ;; esac
    if [ "$cstatus" = 3 ] && [ "$cchecks" -ge 2 ] && [ "$csaid" = 1 ] && [ ! -s "$TMP/cupload" ]; then
      pass 'a private key across the boundary between two pieces of the secret check is found (the pieces overlap)'
    else
      fail 'a private key across the boundary between two pieces of the secret check is found (the pieces overlap)' \
        "exit $cstatus (expected 3); secret checks $cchecks (expected >= 2); private-key named: $csaid; uploaded: $( [ -s "$TMP/cupload" ] && echo yes || echo no )" "stdout: [$( cat "$TMP/cout" )]"
    fi

    # Sent once by blueprint-send, the session is not asked again at its Stop;
    # the send was its person's yes, so its end sends it again, whole.
    : >"$TMP/creq"
    capture_send -- --transcript "$TMP/claude-7f3a.jsonl" --session-id claude-sent
    csent=$cstatus
    capture_hook Stop claude-sent "$TMP/claude-7f3a.jsonl" false
    csentstop="$cstatus:$( cat "$TMP/cout" )"
    : >"$TMP/creq"
    capture_hook SessionEnd claude-sent "$TMP/claude-7f3a.jsonl" false
    creqs=$( creq_paths )
    cexpect='/secret-check /documents/upload-grant /bucket /api/conversations/capture-conversation'
    if [ "$csent" = 0 ] && [ "$csentstop" = '0:' ] && [ "$creqs" = "$cexpect" ]; then
      pass 'ask: a session already sent with blueprint-send is not asked at its Stop, and its end sends it again, whole'
    else
      fail 'ask: a session already sent with blueprint-send is not asked at its Stop, and its end sends it again, whole' \
        "send exit $csent; Stop [$csentstop] (expected 0:); session end requests [$creqs] (expected [$cexpect])"
    fi

    # Any value but off, ask and always reads as ask, which sends nothing unasked.
    : >"$TMP/creq"
    capture_hook Stop claude-bogus "$TMP/claude-7f3a.jsonl" false BLUEPRINT_CAPTURE=yes-please
    case $( cat "$TMP/cout" ) in *'"decision": "block"'*"Send this conversation to Blueprint's memory?"*) cbog=asks ;; *) cbog=silent ;; esac
    if [ "$cstatus" = 0 ] && [ "$cbog" = asks ] && [ -z "$( creq_paths )" ]; then
      pass 'an unknown BLUEPRINT_CAPTURE value reads as ask: it asks and sends nothing'
    else
      fail 'an unknown BLUEPRINT_CAPTURE value reads as ask: it asks and sends nothing' "exit $cstatus; $cbog; requests [$( creq_paths )]"
    fi

    # No Blueprint host, or no token the hook can read (the blueprint CLI keeps
    # a sign-in in the OS keychain unless `--store file`): no ask (F3, D64).
    # Without a token it says once a session, in one line, how to give it one,
    # and blueprint-send says the same.
    mv "$cwork/.git/blueprint-connection.json" "$TMP/conn.keep"
    capture_hook Stop claude-nohost "$TMP/claude-7f3a.jsonl" false
    cnohost="$cstatus:$( cat "$TMP/cout" )"
    mv "$TMP/conn.keep" "$cwork/.git/blueprint-connection.json"
    mv "$chome/.config/blueprint/credentials.json" "$TMP/cred.keep"
    capture_hook Stop claude-nosign "$TMP/claude-7f3a.jsonl" false
    cnosign="$cstatus:$( cat "$TMP/cout" )"
    cnosignerr=$( cat "$TMP/cerr" )
    capture_hook Stop claude-nosign "$TMP/claude-7f3a.jsonl" false
    cnosign2="$cstatus:$( cat "$TMP/cout" )$( cat "$TMP/cerr" )"
    capture_send -- --transcript "$TMP/claude-7f3a.jsonl"
    cnosendout="$cstatus:$( cat "$TMP/cout" )"
    cmiss=''
    for w in 'blueprint login --host' '--store file' 'BLUEPRINT_ACCESS_TOKEN'; do
      case $cnosignerr in *"$w"*) ;; *) cmiss="$cmiss [hook: $w]" ;; esac
      case $cnosendout in *"$w"*) ;; *) cmiss="$cmiss [send: $w]" ;; esac
    done
    [ "$( printf '%s\n' "$cnosignerr" | grep -c . )" = 1 ] || cmiss="$cmiss [hook: not one line]"
    case $cnosendout in 1:*) ;; *) cmiss="$cmiss [send: exit not 1]" ;; esac
    if [ "$cnosign|$cnosign2" = '0:|0:' ] && [ -z "$cmiss" ]; then
      pass 'no readable token: ask stays silent and says once, in one line, to sign in with --store file or set BLUEPRINT_ACCESS_TOKEN; blueprint-send says the same'
    else
      fail 'no readable token: ask stays silent and says once, in one line, to sign in with --store file or set BLUEPRINT_ACCESS_TOKEN; blueprint-send says the same' \
        "first Stop [$cnosign] (expected 0:), second Stop [$cnosign2] (expected 0:); missing:$cmiss" "hook stderr: [$cnosignerr] send: [$cnosendout]"
    fi
    # BLUEPRINT_HOST_URL and BLUEPRINT_ACCESS_TOKEN stand in for the record and
    # the credentials file, and the env host attaches no connected session.
    : >"$TMP/creq"; rm -f "$TMP/cupload"
    capture_send BLUEPRINT_HOST_URL="http://127.0.0.1:$CAPTURE_PORT" BLUEPRINT_ACCESS_TOKEN=pv4k_env -- --transcript "$TMP/claude-7f3a.jsonl"
    cenv=$( python3 -c 'import json,sys
r = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
c = [x for x in r if x["path"].endswith("capture-conversation")]
print(sorted({x["auth"] for x in r if x["path"] != "/bucket"}), c and ("session" in c[0]["body"]))' "$TMP/creq" )
    mv "$TMP/cred.keep" "$chome/.config/blueprint/credentials.json"
    if [ "$cnohost|$cnosign" = '0:|0:' ] && [ "$cstatus" = 0 ] && [ "$cenv" = "['Bearer pv4k_env'] False" ]; then
      pass 'no host or no sign-in: no ask; BLUEPRINT_HOST_URL and BLUEPRINT_ACCESS_TOKEN stand in, with no connected session attached'
    else
      fail 'no host or no sign-in: no ask; BLUEPRINT_HOST_URL and BLUEPRINT_ACCESS_TOKEN stand in, with no connected session attached' \
        "no host [$cnohost]; no sign-in [$cnosign]; env send exit $cstatus, auth and session [$cenv]"
    fi

    # Blueprint refuses the capture: one line carrying its message.
    capture_send BLUEPRINT_CAPTURE_REPOSITORY=github.com/acme/refused -- --transcript "$TMP/claude-7f3a.jsonl"
    cout=$( cat "$TMP/cout" ); clines=$( printf '%s\n' "$cout" | grep -c . )
    case $cout in *"under another org's prefix"*) csaid=1 ;; *) csaid=0 ;; esac
    if [ "$cstatus" = 1 ] && [ "$clines" = 1 ] && [ "$csaid" = 1 ]; then
      pass 'a refused capture: exit 1 and one line with Blueprint'"'"'s message'
    else
      fail 'a refused capture: exit 1 and one line with Blueprint'"'"'s message' "exit $cstatus; lines $clines" "stdout: [$cout]"
    fi

    # ── /blueprint-send any time: this session's transcript, found by its project ──
    cconf="$TMP/cconfig"
    # Claude Code names a project's folder by its resolved path, each other
    # character a dash (/tmp is /private/tmp on macOS).
    cslug=$( python3 -c 'import os,re,sys; print(re.sub(r"[^A-Za-z0-9]", "-", os.path.realpath(sys.argv[1])))' "$cwork" )
    rm -rf "$cconf"; mkdir -p "$cconf/projects/$cslug"
    cp "$TMP/claude-7f3a.jsonl" "$cconf/projects/$cslug/claude-old.jsonl"
    touch -t 202601010000 "$cconf/projects/$cslug/claude-old.jsonl"
    cp "$TMP/claude-7f3a.jsonl" "$cconf/projects/$cslug/claude-now.jsonl"
    : >"$TMP/creq"; rm -f "$TMP/cupload"
    capture_send CLAUDE_CONFIG_DIR="$cconf" --
    cconv=$( python3 -c 'import json,sys
for l in open(sys.argv[1]):
    r = json.loads(l)
    if r["path"].endswith("capture-conversation"): print(r["body"]["conversation"])' "$TMP/creq" )
    if [ "$cstatus" = 0 ] && [ "$cconv" = claude-now ]; then
      pass 'blueprint-send with no arguments sends this session: the newest transcript of this project'
    else
      fail 'blueprint-send with no arguments sends this session: the newest transcript of this project' \
        "exit $cstatus; expected conversation claude-now; actual [$cconv]" "stderr: [$( cat "$TMP/cerr" )]"
    fi
    : >"$TMP/creq"
    capture_send CLAUDE_CONFIG_DIR="$cconf" -- --session-id claude-old
    cconv=$( python3 -c 'import json,sys
for l in open(sys.argv[1]):
    r = json.loads(l)
    if r["path"].endswith("capture-conversation"): print(r["body"]["conversation"])' "$TMP/creq" )
    if [ "$cstatus" = 0 ] && [ "$cconv" = claude-old ]; then
      pass 'blueprint-send --session-id sends that conversation of this project'
    else
      fail 'blueprint-send --session-id sends that conversation of this project' "exit $cstatus; expected claude-old; actual [$cconv]" "stdout: [$( cat "$TMP/cout" )]"
    fi

    # ── a checkout connected by blueprint-pv4 (1.12): its record and its token ──
    # No TS record and no blueprint CLI sign-in; the pv4 record names the stub and
    # session s-pv4-9, and ~/.config/blueprint-pv4/credentials.json holds the
    # device sign-in's pv4s_ token for it, as `blueprint-pv4 login` writes it.
    cmain_home=$chome cmain_work=$cwork
    chome="$TMP/chome-pv4"; cwork="$TMP/cwork-pv4"
    rm -rf "$chome" "$cwork"
    mkdir -p "$chome/.config/blueprint-pv4" "$cwork/.git"
    printf '{"hosts": {"http://127.0.0.1:%s": {"token": "pv4s_laptop"}}}\n' "$CAPTURE_PORT" \
      >"$chome/.config/blueprint-pv4/credentials.json"
    printf '{"host":"http://127.0.0.1:%s","sessionId":"s-pv4-9","branchAtConnect":"main","connectedAt":"2026-11-09T00:00:00+00:00","repository":"github.com/acme/shop"}\n' \
      "$CAPTURE_PORT" >"$cwork/.git/blueprint-pv4-connection.json"
    : >"$TMP/creq"
    capture_hook SessionEnd claude-pv4 "$TMP/claude-7f3a.jsonl" false BLUEPRINT_CAPTURE=always
    cpv4=$( python3 -c 'import json,sys
reqs = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
print(" ".join(r["path"] for r in reqs))
print(" ".join(sorted(set(r["auth"] for r in reqs if r["path"] != "/bucket"))))
print(" ".join(r["body"].get("session", "-") for r in reqs if r["path"].endswith("capture-conversation")))' "$TMP/creq" )
    cexpect='/secret-check /documents/upload-grant /bucket /api/conversations/capture-conversation
Bearer pv4s_laptop
s-pv4-9'
    if [ "$cstatus" = 0 ] && [ "$cpv4" = "$cexpect" ]; then
      pass 'a pv4 record and a blueprint-pv4 sign-in: capture posts to the record'"'"'s host as Bearer pv4s_, attached to its session'
    else
      fail 'a pv4 record and a blueprint-pv4 sign-in: capture posts to the record'"'"'s host as Bearer pv4s_, attached to its session' \
        "exit $cstatus; expected [$cexpect]" "actual [$cpv4] stderr: [$( cat "$TMP/cerr" )]"
    fi
    # Both records and both sign-ins, for the same host: the TS record and the
    # blueprint CLI's token keep their place (design R3), the pv4 ones are the
    # fallback only.
    mkdir -p "$chome/.config/blueprint"
    cp "$cmain_home/.config/blueprint/credentials.json" "$chome/.config/blueprint/credentials.json"
    cp "$cmain_work/.git/blueprint-connection.json" "$cwork/.git/blueprint-connection.json"
    : >"$TMP/creq"
    capture_hook SessionEnd claude-both "$TMP/claude-7f3a.jsonl" false BLUEPRINT_CAPTURE=always
    cboth=$( python3 -c 'import json,sys
reqs = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
print(" ".join(sorted(set(r["auth"] for r in reqs if r["path"] != "/bucket"))))
print(" ".join(r["body"].get("session", "-") for r in reqs if r["path"].endswith("capture-conversation")))' "$TMP/creq" )
    cexpect='Bearer pv4k_test
s-42'
    if [ "$cstatus" = 0 ] && [ "$cboth" = "$cexpect" ]; then
      pass 'a TS record beside a pv4 one: capture keeps the TS record and the blueprint CLI token'
    else
      fail 'a TS record beside a pv4 one: capture keeps the TS record and the blueprint CLI token' \
        "exit $cstatus; expected [$cexpect]" "actual [$cboth] stderr: [$( cat "$TMP/cerr" )]"
    fi
    chome=$cmain_home cwork=$cmain_work

    # ── Blueprint unreachable: fail open, one line ──
    stop_capture_server
    capture_hook SessionEnd claude-7f3a "$TMP/claude-7f3a.jsonl" false BLUEPRINT_CAPTURE=always
    cerr=$( cat "$TMP/cerr" ); clines=$( printf '%s\n' "$cerr" | grep -c . )
    case $cerr in *unreachable*) csaid=1 ;; *) csaid=0 ;; esac
    if [ "$cstatus" = 0 ] && [ "$clines" = 1 ] && [ "$csaid" = 1 ] && [ ! -s "$TMP/cout" ]; then
      pass 'Blueprint unreachable at the session end: exit 0 and one line saying so'
    else
      fail 'Blueprint unreachable at the session end: exit 0 and one line saying so' "exit $cstatus; stderr lines $clines" "stderr: [$cerr]"
    fi
    capture_send -- --transcript "$TMP/claude-7f3a.jsonl"
    cout=$( cat "$TMP/cout" ); clines=$( printf '%s\n' "$cout" | grep -c . )
    case $cout in *unreachable*) csaid=1 ;; *) csaid=0 ;; esac
    if [ "$cstatus" = 1 ] && [ "$clines" = 1 ] && [ "$csaid" = 1 ]; then
      pass 'blueprint-send with Blueprint unreachable: one line, exit 1, nothing sent'
    else
      fail 'blueprint-send with Blueprint unreachable: one line, exit 1, nothing sent' "exit $cstatus; lines $clines" "stdout: [$cout] stderr: [$( cat "$TMP/cerr" )]"
    fi

    # Never blocks, whatever arrives: no payload, garbage, no project dir.
    cbad=''
    for ev in UserPromptSubmit Stop SubagentStop SessionEnd SessionStart; do
      for cscript in $( capture_args "$ev" ); do
        cap_env BLUEPRINT_CAPTURE=always "$HOOK_SH" "$cscript" >/dev/null 2>&1 </dev/null || cbad="$cbad $ev-empty"
        printf 'not json' | cap_env "$HOOK_SH" "$cscript" >/dev/null 2>&1 || cbad="$cbad $ev-garbage"
        env -u CLAUDE_PROJECT_DIR -u XDG_STATE_HOME HOME="$chome" BLUEPRINT_CAPTURE_FOREGROUND=1 BLUEPRINT_CAPTURE_REPOSITORY=x "$HOOK_SH" "$cscript" >/dev/null 2>&1 </dev/null || cbad="$cbad $ev-no-project"
      done
    done
    if [ -z "$cbad" ] && [ -n "$( capture_args Stop )" ]; then
      pass 'an empty payload, garbage and no CLAUDE_PROJECT_DIR all exit 0'
    else
      fail 'an empty payload, garbage and no CLAUDE_PROJECT_DIR all exit 0' "non-zero on:$cbad"
    fi
  fi
  stop_capture_server
fi

# ── The hook wakes a detached worker and returns at once (CAH-1 F6, concern C3) ──
#
# On UserPromptSubmit, Stop, SubagentStop, SessionEnd and SessionStart the hook
# only wakes hooks/blueprint-capture-worker.py in a session and process group of
# its own, stdio closed, and exits; the worker appends one line to
# <state>/blueprint/capture/worker.log naming the event, the session, the
# transcript, agent_transcript_path, source and reason. Two things prove the
# order, not a clock: the stub answers every request after 3 s, and the log is a
# FIFO nobody reads while the hook runs, so a worker writing in the foreground
# blocks the hook, and a line read afterwards was written after it returned.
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
  start_capture_server 3
  if [ -z "$CAPTURE_PORT" ]; then
    fail 'the delayed capture stub server starts' 'no port'
  else
    capture_setup
    cstate="$chome/.local/state/blueprint/capture"
    clog="$cstate/worker.log"
    mkdir -p "$cstate"
    for ev in UserPromptSubmit Stop SubagentStop SessionEnd SessionStart; do
      cscript=$( capture_args "$ev" )
      if [ -z "$cscript" ]; then
        fail "$ev: hooks.json runs blueprint-capture.sh" 'no blueprint-capture.sh entry under it'
        continue
      fi
      rm -f "$clog"; mkfifo "$clog"
      : >"$TMP/creq"
      cap_payload "$ev" claude-wake >"$TMP/cpay"
      ctimed=$( cap_env BLUEPRINT_CAPTURE=always BLUEPRINT_CAPTURE_FOREGROUND= \
        python3 "$TMP/cap-timed.py" "$TMP/cpay" "$TMP/ctimed" -- "$HOOK_SH" "$cscript" )
      crc=${ctimed%% *} crest=${ctimed#* }
      cms=${crest%% *} cpid=${crest#* }
      cat_return=$( creq_paths )
      cdet=$( python3 "$TMP/cap-detached.py" "$cpid" "$TMP/claude-7f3a.jsonl" )
      cline=$( python3 "$TMP/cap-fifo.py" "$clog" 30 )
      cverdict=$( cap_line_ok "$ev" claude-wake "$cline" )
      if [ "$crc" = 0 ] && [ "$cms" -lt 500 ] && [ ! -s "$TMP/ctimed.out" ] && [ ! -s "$TMP/ctimed.err" ] && [ "$cverdict" = ok ]; then
        pass "$ev, Blueprint answering after 3 s: the hook exits 0 in under 500 ms printing nothing, and the worker writes its line naming $ev after it returned"
      else
        fail "$ev, Blueprint answering after 3 s: the hook exits 0 in under 500 ms printing nothing, and the worker writes its line naming $ev after it returned" \
          "exit $crc in $cms ms (expected 0 in under 500)" "stdout: [$( cat "$TMP/ctimed.out" )] stderr: [$( cat "$TMP/ctimed.err" )]" "line: [$cline] $cverdict"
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
        cexpect='/secret-check /documents/upload-grant /bucket /api/conversations/capture-conversation'
        cafter=$( creq_paths )
        if [ "$crc" = 0 ] && [ "$cms" -lt 500 ] && [ -z "$cat_return" ] && [ "$cafter" = "$cexpect" ]; then
          pass 'Ana ends the session right after a turn: the SessionEnd hook returns before Blueprint gets a request, and the worker it woke sends the turn after it'
        else
          fail 'Ana ends the session right after a turn: the SessionEnd hook returns before Blueprint gets a request, and the worker it woke sends the turn after it' \
            "exit $crc in $cms ms; requests when it returned: [$cat_return]" "requests after: [$cafter], expected [$cexpect]"
        fi
      fi
      rm -f "$clog"
    done

    # Foreground (BLUEPRINT_CAPTURE_FOREGROUND=1): the line is there when the hook returns.
    cscript=$( capture_args Stop )
    cap_payload Stop claude-fg | cap_env BLUEPRINT_CAPTURE=always "$HOOK_SH" "$cscript" >"$TMP/cout" 2>"$TMP/cerr"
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
    # No python3 on PATH: silent, except one line where the repository opted in to
    # the capture beside the worker.
    cshabs=$( command -v "$HOOK_SH" )
    cscript=$( capture_args Stop )
    cap_payload Stop claude-nopy | cap_env PATH=/nonexistent "$cshabs" "$cscript" >"$TMP/cout" 2>"$TMP/cerr"
    cstatus=$?
    cerr=$( cat "$TMP/cerr" )
    cap_payload Stop claude-nopy | cap_env PATH=/nonexistent BLUEPRINT_CAPTURE_REPOSITORY= "$cshabs" "$cscript" >"$TMP/cout2" 2>"$TMP/cerr2"
    cstatus2=$?
    if [ "$cstatus" = 0 ] && [ "$cerr" = 'blueprint-send: python3 is not on PATH; nothing was sent' ] && [ ! -s "$TMP/cout" ] \
      && [ "$cstatus2" = 0 ] && [ ! -s "$TMP/cerr2" ] && [ ! -s "$TMP/cout2" ]; then
      pass 'no python3 on PATH: exit 0, one line where the repository opted in, nothing elsewhere'
    else
      fail 'no python3 on PATH: exit 0, one line where the repository opted in, nothing elsewhere' "opted in: exit $cstatus, stderr [$cerr]" "not: exit $cstatus2, stderr [$( cat "$TMP/cerr2" )]"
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
# A pv4 tenant stub. POST /_pv4/device/code answers a code to the declared
# client blueprint-cli only; POST /_pv4/device/token answers authorization_pending
# once, then the pv4s_ token (approved at once); GET /_pv4/session answers who the
# bearer is; POST /_pv4/sign-out ends it; GET /api/session_engine/hub-cards
# answers the cards in the file argv[2] filtered by repository, discarded and id,
# as pv4's /api read does. Every request is a JSON line in argv[1].
#
# The laptop listener's half (1.12 slice 9) follows the JSON script in argv[3],
# re-read on each request: POST /api/session_engine/session/<id>/<command>
# (attach-laptop, detach-laptop, answer-laptop-ring, as JSON, the shape pv4's /api
# commands take) answers 200 {}, an answer-laptop-ring taking the script's
# "answer"["<run>"] replies in turn ([status, body], the last repeated); GET
# /pv4/live/session_engine/session-boards is the script's "streams"[n] for the n-th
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
        if u.path == "/_pv4/device/code":
            if form.get("client_id") != "blueprint-cli":
                self.reply(400, {"error": "invalid_client", "error_description": "not a client this app signs in"}); return
            self.reply(200, {"device_code": "dev-123", "user_code": "WDJB-MJHT",
                             "verification_uri": "http://x/_pv4/device",
                             "verification_uri_complete": "http://x/_pv4/device?user_code=WDJB-MJHT",
                             "expires_in": 600, "interval": 0})
        elif u.path == "/_pv4/device/token":
            if form.get("grant_type") != "urn:ietf:params:oauth:grant-type:device_code" or form.get("device_code") != "dev-123" or form.get("client_id") != "blueprint-cli":
                self.reply(400, {"error": "invalid_grant", "error_description": "unknown"}); return
            polls["n"] += 1
            if polls["n"] == 1:
                self.reply(400, {"error": "authorization_pending", "error_description": "not yet"}); return
            self.reply(200, {"access_token": TOKEN, "token_type": "Bearer", "expires_in": 2592000})
        elif u.path == "/_pv4/sign-out":
            self.send_response(204); self.end_headers()
        else:
            self.reply(404, {"error": "no such route"})
    def do_GET(self):
        u, _ = self.log({})
        if self.headers.get("Authorization", "") != "Bearer " + TOKEN:
            self.reply(401, {"message": "sign in first"}); return
        if u.path == "/_pv4/session":
            self.reply(200, {"actor": "member:ana-1", "role": "contributor", "method": "device", "email": "ana@acme.test", "name": "Ana"})
        elif u.path == "/pv4/live/session_engine/session-boards":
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
        elif u.path == "/api/session_engine/hub-cards":
            q = dict(urllib.parse.parse_qsl(u.query))
            rows = json.load(open(cards_path))
            if "repository" in q: rows = [r for r in rows if r["repository"] == q["repository"]]
            if "discarded" in q: rows = [r for r in rows if str(r["discarded"]).lower() == q["discarded"]]
            if "id" in q: rows = [r for r in rows if r["id"] == q["id"]]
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
PV4_CARD_X='{"id":"11111111-1111-4111-8111-111111111111","name":"Checkout flow","repository":"github.com/acme/shop","branch":"feat/x","column":"designing","discarded":false}'
PV4_CARD_X2='{"id":"22222222-2222-4222-8222-222222222222","name":"Checkout copy","repository":"github.com/acme/shop","branch":"feat/x","column":"mapping","discarded":false}'
PV4_CARD_Y='{"id":"33333333-3333-4333-8333-333333333333","name":"Refunds","repository":"github.com/acme/shop","branch":"feat/y","column":"designing","discarded":false}'
PV4_CARD_GONE='{"id":"44444444-4444-4444-8444-444444444444","name":"Old try","repository":"github.com/acme/shop","branch":"feat/x","column":"idea","discarded":true}'
PV4_CARD_OTHER='{"id":"55555555-5555-4555-8555-555555555555","name":"Elsewhere","repository":"github.com/acme/other","branch":"feat/x","column":"designing","discarded":false}'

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
code = [r for r in reqs if r["path"] == "/_pv4/device/code"]
tokens = [r for r in reqs if r["path"] == "/_pv4/device/token"]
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
      *WDJB-MJHT*'/_pv4/device?user_code=WDJB-MJHT'*|*'/_pv4/device?user_code=WDJB-MJHT'*WDJB-MJHT*)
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
print(r[0]["path"] == "/api/session_engine/hub-cards" and r[0]["query"] == {"repository": "github.com/acme/shop", "discarded": "false"} and r[0]["auth"] == "Bearer pv4s_stubtoken0123456789" and len(r) == 1)' "$TMP/preq" 2>&1 )
    case $( cat "$TMP/pout" ) in
      *CONNECT_NO_SESSION*)
        if [ "$pstatus" != 0 ] && [ ! -e "$PV4_RECORD" ] && [ "$pq" = True ]; then
          pass 'connect with no session for the branch prints CONNECT_NO_SESSION, exits non-zero and writes no record'
        else
          fail 'connect with no session for the branch prints CONNECT_NO_SESSION, exits non-zero and writes no record' \
            "exit $pstatus" "record: $( [ -e "$PV4_RECORD" ] && cat "$PV4_RECORD" || echo none )" "one request, HubCards read as asked (repository, discarded=false, bearer), nothing started: $pq"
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

    # ── the repository as Blueprint keys it (PlainRepository: lower case, port kept) ──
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
      '[{"id":"66666666-6666-4666-8666-666666666666","name":"On a port","repository":"git.acme.test:2222/acme/shop","branch":"feat/x","column":"designing","discarded":false}]'
    if [ "$pstatus" = 0 ] && [ "$pplain" = "66666666-6666-4666-8666-666666666666 git.acme.test:2222/acme/shop ['git.acme.test:2222/acme/shop']" ]; then
      pass 'connect from an ssh:// origin with a port keeps the port, drops the user, .git and trailing slash'
    else
      fail 'connect from an ssh:// origin with a port keeps the port, drops the user, .git and trailing slash' \
        "exit $pstatus" "expected: 66666666-6666-4666-8666-666666666666 git.acme.test:2222/acme/shop ['git.acme.test:2222/acme/shop']" "actual: $pplain" "stdout: [$( cat "$TMP/pout" )]"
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
    if [ "$pstatus" = 0 ] && [ "$plo" = False ] && grep -q '"path": "/_pv4/sign-out", "query": {}, "auth": "Bearer pv4s_stubtoken0123456789"' "$TMP/preq"; then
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
# again on its interval), holds GET /pv4/live/session_engine/session-boards with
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
streams = [r for r in reqs if r["path"] == "/pv4/live/session_engine/session-boards"]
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
  assert_json 'it declares a PreToolUse hook' '"PreToolUse"'
  assert_json 'matched on the Bash tool' '"matcher": *"Bash"'
  assert_json 'and points that one at the lane git guard' 'CLAUDE_PLUGIN_ROOT}/hooks/lane-git-guard.sh'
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
  # The capture hook: the ask is a Stop hook (the only one that gives the agent
  # a turn), the always send a SessionEnd hook; once each, no matcher, and a
  # timeout that covers the send's four requests (SessionEnd only).
  cap_wiring=$( python3 - "$HOOKS_JSON" <<'PYCW' 2>&1
import json, sys
h = json.load(open(sys.argv[1], encoding="utf-8"))["hooks"]
print([(ev, entry.get("matcher"), x.get("timeout")) for ev in sorted(h) for entry in h[ev] for x in entry.get("hooks", [])
       if any(str(a) == "${CLAUDE_PLUGIN_ROOT}/hooks/blueprint-capture.sh" for a in x.get("args", []))])
PYCW
)
  if [ "$cap_wiring" = "[('SessionEnd', None, 5), ('SessionStart', None, 5), ('Stop', None, 5), ('SubagentStop', None, 5), ('UserPromptSubmit', None, 5)]" ]; then
    pass 'blueprint-capture.sh is registered once under UserPromptSubmit, Stop, SubagentStop, SessionEnd and SessionStart, 5s each, with no matcher'
  else
    fail 'blueprint-capture.sh is registered once under UserPromptSubmit, Stop, SubagentStop, SessionEnd and SessionStart, 5s each, with no matcher' "got: $cap_wiring"
  fi
  # The capture's Stop hook does block once (the ask), so its docs say what is
  # true: it never blocks work. A bare "never blocks" about it is false (F7).
  cap_words=$( python3 - "$HOOKS_JSON" "$PLUGIN/README.md" "$PLUGIN/hooks/README.md" <<'PYNB' 2>&1
import json, re, sys
desc = json.load(open(sys.argv[1], encoding="utf-8"))["description"]
texts = {"hooks.json": desc[desc.find("conversation capture"):]}
texts["README.md"] = "".join(l for l in open(sys.argv[2], encoding="utf-8") if l.startswith("| `blueprint-capture.sh`"))
hr = open(sys.argv[3], encoding="utf-8").read()
start = hr.find("## blueprint-capture.sh")
texts["hooks/README.md"] = hr[start:hr.find("\n## ", start + 1)] if start >= 0 else ""
bad = ["%s: no capture text" % k for k, t in texts.items() if len(t) < 40]
bad += ["%s: %r" % (k, m.group(0)) for k, t in texts.items() for m in re.finditer(r"(?i)never blocks(?! work)\W{0,2}\w*", t)]
print("; ".join(bad) or "ok")
PYNB
)
  if [ "$cap_words" = ok ]; then
    pass 'the capture'"'"'s docs say it never blocks work, not that it never blocks'
  else
    fail 'the capture'"'"'s docs say it never blocks work, not that it never blocks' "$cap_words"
  fi
  if python3 -c "import json,sys; json.load(open(sys.argv[1]))" "$HOOKS_JSON" 2>/dev/null; then
    pass 'hooks.json is valid JSON'
  else
    fail 'hooks.json is valid JSON' "json.load failed on $HOOKS_JSON"
  fi
fi

printf '\n'
if [ "$failed" -gt 0 ]; then
  printf '\033[31m✗ %d failed\033[0m, %d passed\n\n' "$failed" "$passed"
  exit 1
fi
printf '\033[32m✓ %d passed\033[0m\n\n' "$passed"
