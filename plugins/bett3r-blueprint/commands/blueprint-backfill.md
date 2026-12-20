---
description: Look at the Claude Code conversations this machine holds from before capture, by repository and branch, and send the ones the organisation's repositories own to Blueprint only after you say so, every secret masked. Sends nothing by itself.
disable-model-invocation: true
---

# /blueprint-backfill — look at this machine's past conversations, send them only when asked

The capture hook sends a conversation from the moment the plugin is installed and the person is signed in; everything said to Claude Code before that sits only on this machine, under `~/.claude/projects/`. `blueprint-backfill` looks at every session there and ties each to a repository (the `origin` of the folder its first line ran in, when that folder still exists) and to branches (each line's own `gitBranch`, never git's current branch). With no flag it only reads and sends nothing. `--send` sends the sessions the look marked "to send" through the very path the live capture uses (the organisation check, the secret check with every match masked as `[redacted: <rule>]`, the upload, the capture), each marked as backfilled.

## Argument: $ARGUMENTS

Empty sends, once the person says so, every session the look marked "to send". `--session <id>`, repeated, sends only those sessions; the ids are the `conversation` of `blueprint-backfill --json`, one JSON object per session. The arguments go to the send only, never to the look.

## 1. Look

```sh
blueprint-backfill
```

Show its output to the person whole, as it printed it: each repository with a row per branch (sessions, subagents, size, state), what is not sent and why (folder gone, no repository, not the organisation's, still open, captured live, held by Blueprint, already backfilled, erased), and the total to send. If she wants the session ids, run `blueprint-backfill --json` and show them. Then say, in your own words:

- Nothing has been sent. Sending stores, masks and indexes these conversations in Blueprint's memory, readable by everybody in the organisation.
- Backfilled branches are not read by the reader and not tracked: a branch is read only when new live work reaches it (a new conversation on it, or its pull request), and that read covers the backfilled text too. A session on no branch is stored under its repository and never read.
- `--session <id>` sends only some sessions.
- The send can take long; it can be stopped at any time and run again: it resumes where Blueprint stands and never sends a line twice.
- With `BLUEPRINT_CAPTURE=off` (the capture switch) it sends nothing; to send, she runs it with the switch unset.

Then ask whether to send, and stop. Wait for her answer.

## 2. Send, only when she says to

Run this only after the person, in this conversation, explicitly says to send. Never add `--send` on your own: not because the look showed sessions to send, not to "finish" the command, not on a vague answer. If she does not say to send, nothing is sent and you are done.

```sh
blueprint-backfill --send $ARGUMENTS
```

It prints one line per session (sent, failed and why, or skipped and why) and the count.

| exit | what you do |
|---|---|
| `0` | Say the count and any session it skipped. Done. |
| `1` | Say which sessions failed and why, and the count. With no sign-in, the line names the fix: `! blueprint-pv4 login --host <url>`. With `BLUEPRINT_CAPTURE=off`, say capture is off and nothing was sent. Do not retry in a loop; running `/blueprint-backfill` again resumes. |
| `2` | A wrong argument (`--session` with no id, an unknown flag): say so, quoting its line. |

If `blueprint-backfill` is not on `PATH`, the plugin is older than this command: say so and stop.
