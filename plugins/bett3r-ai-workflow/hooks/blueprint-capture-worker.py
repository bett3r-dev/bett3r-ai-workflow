#!/usr/bin/env python3
"""The capture worker (CAH-1 F6), and the launcher that wakes it.

  blueprint-capture-worker.py hook             hooks/blueprint-capture.sh: reads the event
                                               on stdin, wakes the worker, returns
  blueprint-capture-worker.py run <payload>    the worker

On UserPromptSubmit, Stop, SubagentStop, SessionEnd and SessionStart the hook only wakes
the worker, in a session and process group of its own with stdin, stdout and stderr
closed, and returns: the session never waits for Blueprint, and nobody is asked.
BLUEPRINT_CAPTURE_FOREGROUND=1 runs the worker to its end before the hook returns, on the
hook's stdio; that is how the tests wait for it. BLUEPRINT_CAPTURE=off, the one personal
setting, wakes nothing. The worker gets only the payload keys in KEYS, the ones it logs or
its send reads (a prompt or a last message can be longer than an argument may be).

The worker sends what is new of the conversation (blueprint-capture.py's capture(): the
repository named from origin and asked about once a session, the lines after where each
thread stands, the main one's and each subagent's from its own file, every value through
the secret check, a match masked, then the upload and CaptureConversation of each segment:
one branch, under 1 MiB unless one line stays over it with its large values replaced, in
file order). It then appends one JSON line to <state>/blueprint/capture/worker.log
($XDG_STATE_HOME, else ~/.local/state): when it ended, the event that woke it, the session,
transcript_path, agent_transcript_path, source, reason, and the outcome, the send's one line.
"""

import datetime
import importlib.machinery
import importlib.util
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


def text(payload, key):
    return payload[key] if isinstance(payload.get(key), str) else ""


def send(env, payload):
    """The capture's one line for this wake."""
    try:
        sys.dont_write_bytecode = True
        loader = importlib.machinery.SourceFileLoader("blueprint_capture", os.path.join(HERE, "blueprint-capture.py"))
        capture = importlib.util.module_from_spec(importlib.util.spec_from_loader("blueprint_capture", loader))
        loader.exec_module(capture)
        cwd = text(payload, "cwd")
        _, line = capture.capture(env, env.get("CLAUDE_PROJECT_DIR") or cwd or os.getcwd(), cwd,
                                  text(payload, "transcript_path"), text(payload, "session_id"))
        return line
    except Exception as e:  # a worker has nobody to tell but its log
        return "the capture failed (%s: %s); nothing was sent" % (type(e).__name__, e)


def run(env, raw):
    payload = payload_of(raw)
    event = payload.get("hook_event_name")
    outcome = send(env, payload)
    line = {"at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z",
            "event": event if isinstance(event, str) else ""}
    for key in LOGGED:
        line[key] = text(payload, key)
    line["outcome"] = outcome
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
