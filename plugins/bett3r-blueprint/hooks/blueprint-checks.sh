#!/bin/sh
#
# monitors/monitors.json's blueprint-checks (RPC-1 F14). A monitor that ends wakes the
# session for a turn (Claude Code 2.1.337 reports "ended without producing output" to
# Claude, and Claude answers it), so this one never ends while the session runs: where
# blueprint-checks.py has nothing to watch (a repository Blueprint does not capture, no
# login, BLUEPRINT_CAPTURE=off, no python3) it returns, and the loop below idles until
# the session's Claude Code (CLAUDE_PID, else the parent) is gone. It prints nothing but
# what blueprint-checks.py prints.

mode=$1
if command -v python3 >/dev/null 2>&1; then
  python3 "$(dirname -- "$0")/blueprint-checks.py" "$mode" 2>/dev/null
fi
[ "$mode" = monitor ] || exit 0
claude=${CLAUDE_PID:-$PPID}
while kill -0 "$claude" 2>/dev/null; do
  sleep "${BLUEPRINT_CHECKS_IDLE_S:-30}"
done
exit 0
