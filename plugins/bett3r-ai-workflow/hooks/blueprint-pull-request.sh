#!/bin/sh
#
# PostToolUse on Bash and on a GitHub MCP tool named *create_pull_request (RPC-1 F12):
# when Claude opened a pull request, hand it to the report worker and return at once.
# blueprint-checks.py finds the pull request in the call's result and starts its worker
# in a session and process group of its own, stdio closed, so the session never waits
# for Blueprint. A payload with no pull request URL in it exits on the glob below, the
# fast path every other Bash call takes. Every path exits 0 and prints nothing, without
# python3 too: a PostToolUse hook's stdout reaches Claude.

payload=$(cat)
case $payload in
  */pull/*) ;;
  *) exit 0 ;;
esac
command -v python3 >/dev/null 2>&1 || exit 0
printf '%s' "$payload" | python3 "$(dirname -- "$0")/blueprint-checks.py" pull-request >/dev/null 2>&1
exit 0
