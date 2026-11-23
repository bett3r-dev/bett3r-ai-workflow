---
description: Show this checkout's pushed branch on a pv4 Blueprint tenant's eventstorming board - a code session opened on the branch, its new elements adopted - and print the board link.
disable-model-invocation: true
---

# /blueprint-show-branch: this branch's change on the board

The developer typed this, so it is their ask: run it once, now. It works on a blueprint-pv4 tenant (the `blueprint-pv4` skill; the TS board has no code session). `blueprint-pv4 show-branch` does the whole of it from the checkout: the plain repository (origin's host and path, lower case), the branch's upstream on origin, `OpenCodeSession` with a fresh uuid (or the branch's open session, which its refusal names), one `AdoptCodeChange`, and `SessionCodeChanges` read before and after to say what was adopted.

## Argument: $ARGUMENTS

Empty uses the host of this checkout's `blueprint-pv4 connect` record, else the one host this laptop is signed in to. `--host <url>` names another.

## Run it

If `command -v blueprint-pv4` finds nothing, the plugin is older than this command: say so and stop.

```sh
blueprint-pv4 show-branch $ARGUMENTS
```

Branch on the first word of its output:

| output | what you do |
|---|---|
| `Board: <url>` (exit 0) | Give the person the board link and the lines under it as printed: what was adopted, and what was not. Done. |
| `SHOW_NOT_PUSHED` | The branch has no upstream on origin, or holds commits its upstream lacks. Say so in one line: Blueprint reads pushed branches only, and an unpushed branch is not supported yet. The fix is the line it names (`git push -u origin <branch>`, or a push); pushing is the person's call. |
| `SHOW_NOT_READ` | The session is open (its board link is printed) and Blueprint has not read the branch's change against its merge-base yet. Quote the lines. The change is read with the branch's next extraction; the person runs `/blueprint-show-branch` again after it, and it adopts into the same session. Leave the retry to them: no loop, no sleep, no second run this turn. |
| `CONNECT_NOT_SIGNED_IN`, `CONNECT_HOST_REQUIRED` | Ask the person to run the fix the line names (`! blueprint-pv4 login --host <url>`, or `--host`), then `/blueprint-show-branch` again. |
| `SHOW_REFUSED`, `SHOW_NO_BRANCH`, `CONNECT_NO_ORIGIN`, `UNREACHABLE` | Quote the line and stop. A 403 means the signed-in member's role may not open a code session (a contributor may, a viewer may not). |

## Known limits

- Only new nodes and edges are adopted. Edited and removed elements are listed under "Not adopted" and stay off the board until Blueprint adopts them.
- A pv4-framework repository gets a board only once Steward has extracted the branch against its merge-base; the deployed Steward does not send that merge-base graph yet, so every such branch answers `SHOW_NOT_READ` until it does.
- The adopted elements land as the person's proposals, for the board to accept.
