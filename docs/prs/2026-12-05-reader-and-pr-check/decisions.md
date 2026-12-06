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


## D8: the check's lines are data between two lines carrying a mark made for this print
kind: fork · decidedBy: agent on recommendation (owner's ruling: reader text is data, quoted so it cannot instruct Claude)
rejected: a prefix on each line (it would be printed in the code span); trusting the server's quoting alone
The instruction line is a constant in the script, filled only with the local branch, the origin's repository and the check's number as an integer. Each server line is one line of at most 240 characters, controls and line breaks a space, a backtick a quote (it would close the inline code span); the fence carries 8 random hex digits per print, so no server text can close it. Claude Code also frames a monitor's event as a system notification, not user input (measured).

## D9: a CheckReadyShown push only triggers a read of ChecksDue
kind: fork · decidedBy: agent on recommendation
rejected: print from the push's fields
The push's payload is the least settled part of the server contract; ChecksDue already filters ready, unanswered checks of the repository, and the branch comparison is the monitor's. A missed push is caught at the next reconnect, which reads ChecksDue again.

## D10: per-session record keyed by CLAUDE_PID
kind: fork · decidedBy: agent (measured)
rejected: CLAUDE_CODE_SESSION_ID (a monitor keeps the id it started with across /clear, hooks see the new one)
<state>/checks/<CLAUDE_PID>.json holds the monitor's pid and the checks printed; the prompt fallback (P3) reads it.


## D11: the prompt fallback asks Blueprint only where the capture learned the repository is the organisation's
kind: fork · decidedBy: agent on recommendation (C2: the developer never waits)
rejected: ask captured-repositories at every prompt
The capture keeps that answer in <state>/repositories/<repository>.json; every other repository costs the prompt a file read. Where it asks, the two reads share a 1.5 s bound. In an interactive session the live monitor's pid in the session record makes it ask nothing.


## D12: "the MCP server is in the session" is read from configuration, not asked of Claude Code
kind: fork · decidedBy: agent on recommendation
rejected: always name the plugin's tools (a disabled server, or a hand-added one under another name, makes them wrong); ask Claude Code (no interface for a monitor to)
Since BP.120 the plugin declares its own server, so "not installed" means disabled or replaced: a hand-added server for the host (the bridge's added_by_hand, its tools mcp__<name>__*), else the plugin's server unless disabledMcpServers names plugin:bett3r-ai-workflow:blueprint-pv4. The spelling of that list entry is from the docs (mcp.md "disabledMcpServers"), not measured.

## D13: no new manifest field; the check's text lives in the script and the skill
kind: fork · decidedBy: agent on recommendation
The skill section maps "ok" and "dN: ..." onto the tools with ids and the person's words only; the monitor's answer line repeats the mapping, so a session that never loads the skill still answers right.

## D14: the answer line follows the landed server contract; a fix never closes the check
kind: deviation · decidedBy: coordinator ruling (owner question on fix-and-close), server D37/D38
supersedes: D13's "each followed by AnswerCheck"
The server half landed (blueprint-pv4 feat/reader-and-pr-check 9db6f925e). FixGoal, FixDecision, StrikeDecision, AddDecision and AnswerCheck each take repository, branch and generation (int; 1 until a branch name is reused, D38), AnswerCheck also number (int); FixDecision takes decision, choice, question?; StrikeDecision decision; AddDecision question, choice; FixGoal goal. Answering never accepts an open question and FixDecision alone leaves the check ready. The answer line and the skill now name those arguments, pass generation 1, and say AnswerCheck runs only when the person accepts the list ("ok" or the like), never as a side effect of a fix. The test stub serves the landed row shapes: ChecksDue rows carry id and ready_at, PullRequestCheck rows carry repository and number as text; the plugin reads neither extra field and sorts check lines by n only.

## D15: after a fix Claude says the check stays open and what "ok" does
kind: shipped-finding · decidedBy: agent, from the integrated run
In the integrated run (real server at 9db6f925e, Haiku) the person fixed d1, Claude recorded FixDecision and ended with "d2 and d5 are still open"; the person's next "ok" read as an acknowledgement of that reply and no AnswerCheck ran. Root cause: after a fix nothing in the conversation said what "ok" would now mean. The answer line and the skill now tell Claude, after recording a fix, strike or addition, to say the check stays open and that "ok" accepts the rest. Rerun in a fresh session: fix of d5 (FixDecision only, the check stayed ready), Claude said the check stays open and "ok" accepts the rest, the next "ok" ran AnswerCheck once.

## D16: the pull request's local record names the branch it reported
kind: shipped-finding · decidedBy: agent, from the integrated run
The report resolved the branch (--head, else git's current branch) inside report() and the worker wrote its record from --head alone, so a plain gh pr create left "branch": "" in <state>/pull-requests/<repo>-<n>.json while the outcome named the branch. The worker now resolves the branch once and hands it to both.
