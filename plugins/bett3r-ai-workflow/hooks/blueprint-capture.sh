#!/bin/sh
#
# UserPromptSubmit, Stop, SubagentStop, SessionEnd and SessionStart: wake the
# capture worker and return at once (CAH-1 F6). blueprint-capture-worker.py
# starts the worker in a session and process group of its own, stdio closed, so
# the session never waits for Blueprint and a worker woken at SessionEnd goes on
# after the session is gone. The worker sends what is new of the conversation
# (blueprint-capture.py): in a repository the organisation has in Blueprint,
# named from the clone's origin, every value through the secret check and a
# match masked; nobody is asked. BLUEPRINT_CAPTURE=off, the one personal
# setting, wakes nothing. A hook never blocks work and fails open: no `set -e`,
# every path exits 0 and prints nothing, without python3 too.

command -v python3 >/dev/null 2>&1 || exit 0
python3 "$(dirname -- "$0")/blueprint-capture-worker.py" hook
exit 0
