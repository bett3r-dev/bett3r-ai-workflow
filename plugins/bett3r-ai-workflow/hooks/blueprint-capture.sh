#!/bin/sh
#
# UserPromptSubmit, Stop, SubagentStop, SessionEnd and SessionStart: wake the
# capture worker and return at once (CAH-1 F6). blueprint-capture-worker.py
# starts the worker in a session and process group of its own, stdio closed, so
# the session never waits for Blueprint and a worker woken at SessionEnd goes on
# after the session is gone. BLUEPRINT_CAPTURE=off wakes nothing.
#
# Beside it, until the next change removes them, the conversation capture of
# ML-1 F28 and F17 (blueprint-capture.py), where the repository's checked-in
# settings name BLUEPRINT_CAPTURE_REPOSITORY and per person BLUEPRINT_CAPTURE is
# off, ask (the default) or always:
#
#   ask     the first Stop of a session blocks once, with an instruction for the
#           agent to ask the person "Send this conversation to Blueprint's
#           memory?" with a one-line summary; a yes runs `blueprint-send
#           --consent`, and SessionEnd then sends the whole conversation; a no
#           sends nothing. Never asked in a run nobody answers (claude -p, an
#           SDK, a lane, a Steward design run).
#   always  SessionEnd sends the whole conversation, unasked.
#
# The ask (Stop) and a secret raised at SessionStart print to the session, so
# they run in the hook after the wake; the SessionEnd send runs in the worker.
# Every send is blueprint-capture.py's: the secret check first, then the upload
# and CaptureConversation. A hook never blocks work and fails open: no `set -e`,
# every path exits 0, and the one ask is its only block.

command -v python3 >/dev/null 2>&1 || {
  [ -z "${BLUEPRINT_CAPTURE_REPOSITORY:-}" ] || echo 'blueprint-send: python3 is not on PATH; nothing was sent' >&2
  exit 0
}
python3 "$(dirname -- "$0")/blueprint-capture-worker.py" hook
exit 0
