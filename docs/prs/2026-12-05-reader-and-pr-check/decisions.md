# Decisions: 2026-12-05-reader-and-pr-check, plugin half

Append-only; ids are never reused. Each technical fork decided on the recommendation and checked against the owner's rulings (memory developer-driven-blueprint-direction): Blueprint included by default, no developer discipline, no step the developer waits on, the check in code style, shown as part of creating the PR, never blocking, reader text treated as data.

## D1: a monitor line wakes an idle session, so the monitor is the main path
kind: fact · decidedBy: measured (Claude Code 2.1.337, hooks/README.md "Measured on a live session")
The design's risk ("a monitor line may not wake an idle session") did not happen: the line reached the idle session in 0.3 s and Claude answered in 2.6 s, printing each line as inline code. The UserPromptSubmit fallback (P3) stays for claude -p and refused monitors only.

## D2: the monitor never ends while the session runs
kind: fix · decidedBy: agent (measured)
rejected: exit at once in a repository Blueprint does not capture (the plan's wording)
A monitor that ends, with no output, became a notification and a model turn in the session ("ended without producing output"). Exiting would cost a turn in every session of every repository. Where there is nothing to watch the sh wrapper idles until CLAUDE_PID is gone (a sleeping sh, 30 s ticks).

## D3: the pull request comes from Claude Code's own gitOperation.pr first
kind: fork · decidedBy: agent on recommendation
sources: [measured payload: tool_response.gitOperation.pr {number, url, action: created}]
rejected: parse stdout only
Claude Code already reads the call; stdout's first pull request URL is the fallback, for other versions and for MCP tools. The command must still run gh pr create (or the tool be a *create_pull_request), so gh pr view or an echo of a URL reports nothing.

## D4: the repository is the checkout's origin, not the URL's
kind: fork · decidedBy: agent on recommendation
rejected: the pull request URL's owner/repo
The review is keyed by the repository the capture named, the clone's origin; from a fork the URL names the upstream. The branch is --head/-H or the MCP head, else git's branch.

## D5: the report worker is a sibling of the capture worker, logging to the same worker.log
kind: fork · decidedBy: agent on recommendation
rejected: a new mode inside blueprint-capture-worker.py
Same pattern (start_new_session, stdio closed, BLUEPRINT_CAPTURE_FOREGROUND for tests), same host, token and once-a-session organisation question, in hooks/blueprint-checks.py beside the monitor and the fallback that share its helpers. No retry: the Steward's poll (W1) reports a pull request the hook missed.

## D6: BLUEPRINT_CAPTURE=off and Blueprint worktrees turn the check off too
kind: fork · decidedBy: agent on recommendation
With capture off Blueprint has no conversation of the branch to read, so there is no check to report or show.

## D7: the check's tests live in scripts/test-blueprint-checks.py, run by test-hooks.sh
kind: fork · decidedBy: agent on recommendation
rejected: another heredoc in the 4,800-line test-hooks.sh
One python file that test-hooks.sh runs, as its BP.120 section runs its heredoc, PASS/FAIL lines counted by the suite; it can also be run alone. The gate's hooks step lists it and monitors/ in its surface.
