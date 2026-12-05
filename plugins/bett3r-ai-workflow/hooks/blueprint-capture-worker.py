#!/usr/bin/env python3
"""The capture worker (CAH-1 F6), and the launcher that wakes it.

  blueprint-capture-worker.py hook             hooks/blueprint-capture.sh: reads the event
                                               on stdin, wakes the worker, returns
  blueprint-capture-worker.py run <payload>    the worker

On UserPromptSubmit, Stop, SubagentStop, SessionEnd and SessionStart the hook only wakes
the worker, in a session and process group of its own with stdin, stdout and stderr
closed, and returns: the session never waits for Blueprint. BLUEPRINT_CAPTURE_FOREGROUND=1
runs the worker to its end before the hook returns, on the hook's stdio; that is how the
tests wait for it. BLUEPRINT_CAPTURE=off wakes nothing. The worker gets only the payload
keys in KEYS, the ones it logs or its SessionEnd send reads (a prompt or a last message can be
longer than an argument may be).

The worker appends one JSON line to <state>/blueprint/capture/worker.log ($XDG_STATE_HOME,
else ~/.local/state): when it ended, the event that woke it, the session, transcript_path,
agent_transcript_path, source and reason. At SessionEnd it first runs blueprint-capture.py's
own SessionEnd hook (the send of `always`, and of a yes to the ask), so that send outlives
the session. That file's Stop (the ask) and SessionStart (a pending secret raised) print to
the session, so they stay in the hook, after the wake.
"""

import datetime
import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
KEYS = ("hook_event_name", "session_id", "transcript_path", "agent_transcript_path", "source", "reason",
        "cwd")
LOGGED = ("session_id", "transcript_path", "agent_transcript_path", "source", "reason")


def state_dir(env):
    home = env.get("HOME") or os.path.expanduser("~")
    base = env.get("XDG_STATE_HOME") or os.path.join(home, ".local", "state")
    return os.path.join(base, "blueprint", "capture")


def payload_of(raw):
    try:
        payload = json.loads(raw or "{}")
    except ValueError:
        payload = {}
    return payload if isinstance(payload, dict) else {}


def capture_hook(env, raw):
    """blueprint-capture.py's hook on the same payload, where the repository opts in."""
    if (env.get("BLUEPRINT_CAPTURE_REPOSITORY") or "").strip():
        subprocess.run([sys.executable, os.path.join(HERE, "blueprint-capture.py"), "hook"],
                       input=raw.encode("utf-8"), env=env, check=False)


def run(env, raw):
    payload = payload_of(raw)
    event = payload.get("hook_event_name")
    if event == "SessionEnd":
        capture_hook(env, raw)
    line = {"at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z",
            "event": event if isinstance(event, str) else ""}
    for key in LOGGED:
        line[key] = payload[key] if isinstance(payload.get(key), str) else ""
    os.makedirs(state_dir(env), mode=0o700, exist_ok=True)
    with open(os.path.join(state_dir(env), "worker.log"), "a", encoding="utf-8") as f:
        f.write(json.dumps(line) + "\n")


def hook(env, raw):
    if (env.get("BLUEPRINT_CAPTURE") or "").strip().lower() == "off":
        return
    payload = payload_of(raw)
    kept = json.dumps({k: payload[k] for k in KEYS if k in payload})
    if env.get("BLUEPRINT_CAPTURE_FOREGROUND") == "1":
        run(env, kept)
    else:
        subprocess.Popen([sys.executable, os.path.abspath(__file__), "run", kept], stdin=subprocess.DEVNULL,
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    if payload.get("hook_event_name") in ("Stop", "SessionStart"):
        capture_hook(env, raw)


def main(argv, env):
    try:
        if argv[:1] == ["hook"]:
            hook(env, sys.stdin.read())
        elif argv[:1] == ["run"] and len(argv) == 2:
            run(env, argv[1])
    except Exception:  # a hook never blocks work, and a worker has nobody to tell
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:], dict(os.environ)))
