---
description: Send what is new of this conversation to Blueprint now, the secret check first and every secret masked, then show the capture's status in this repository. The capture hook already sends each turn; this sends without waiting for the next one and says whether capture is working.
disable-model-invocation: true
---

# /blueprint-send — send this conversation to Blueprint now, show status

The capture hook sends each turn to Blueprint by itself, nobody asked, in a repository the organisation has in Blueprint; this command is the same send, now. It sends the lines of the conversation Blueprint does not have yet: the repository is named from the clone's `origin` and must be one of the organisation's, every value goes through Blueprint's secret check first and a match is masked as `[redacted: <rule>]`, and the lines land on the conversation, attached to the Blueprint session the checkout is connected to, if any. It then prints the status: whether capture of this repository is working or failing (and since when, with the last outcome), the secrets masked in all, and any thread whose line Blueprint holds that the transcript does not.

## Argument: $ARGUMENTS

Empty sends this project's newest conversation, which is this session's. `--transcript <path>` or `--session-id <id>` names another of this project's conversations.

## Run it

```sh
blueprint-send $ARGUMENTS
```

Branch on its exit status:

| exit | what you do |
|---|---|
| `0` | Say its two lines: what it sent and how many secrets it masked (or that nothing was new), then the status. Done. |
| `1` | Say its two lines: what failed (Blueprint unreachable, no sign-in, not one of the organisation's repositories, refused), then the status. With no sign-in, the line names the fix: `! blueprint-pv4 login --host <url>`. Do not retry in a loop; the person runs `/blueprint-send` again when it is fixed. |

If `blueprint-send` is not on `PATH`, the plugin is older than this command: say so and stop.
