#!/bin/sh
#
# SessionStart, UserPromptSubmit and Stop: which conversation this Claude Code is in now.
# blueprint-sidekick.py writes <state>/sessions/<CLAUDE_PID>.json, which bin/blueprint-mcp
# reads: that server outlives a /clear and is told no session id. Claude Code spawns this
# script itself, so without CLAUDE_PID its parent is the session's Claude Code. At a prompt
# in a conversation with a sidekick session it also prints, for Claude, the forks no
# listener brought and the answers the person was not told: one or two reads, 1.5 s at
# most. At Stop in such a conversation a detached worker reports the newest commit made in
# the checkout to Blueprint. Anywhere else a local file, no request and nothing printed. A hook never blocks
# work and fails open: no `set -e`, every path exits 0, without python3 too.

command -v python3 >/dev/null 2>&1 || exit 0
CLAUDE_PID=${CLAUDE_PID:-$PPID} python3 "$(dirname -- "$0")/blueprint-sidekick.py" hook 2>/dev/null
exit 0
