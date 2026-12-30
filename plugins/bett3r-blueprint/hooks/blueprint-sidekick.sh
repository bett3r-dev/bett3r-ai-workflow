#!/bin/sh
#
# SessionStart and UserPromptSubmit: which conversation this Claude Code is in now.
# blueprint-sidekick.py writes <state>/sessions/<CLAUDE_PID>.json, which bin/blueprint-mcp
# reads: that server outlives a /clear and is told no session id. Claude Code spawns this
# script itself, so without CLAUDE_PID its parent is the session's Claude Code. A local
# file and no request; a hook never blocks work and fails open: no `set -e`, every path
# exits 0 and prints nothing, without python3 too.

command -v python3 >/dev/null 2>&1 || exit 0
CLAUDE_PID=${CLAUDE_PID:-$PPID} python3 "$(dirname -- "$0")/blueprint-sidekick.py" hook >/dev/null 2>&1
exit 0
