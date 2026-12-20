#!/bin/sh
#
# UserPromptSubmit (prompt) and SessionStart (start): memory in every prompt (BP.123).
# blueprint-memory.py searches Blueprint's memory with the prompt and prints what it
# found for Claude, as hookSpecificOutput.additionalContext; at SessionStart it empties
# the session's seen set after a compaction. A hook never blocks work and fails open: no
# `set -e`, every path exits 0, without python3 too.

command -v python3 >/dev/null 2>&1 || exit 0
python3 "$(dirname -- "$0")/blueprint-memory.py" "$1" 2>/dev/null
exit 0
