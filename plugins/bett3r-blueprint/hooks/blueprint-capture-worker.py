#!/usr/bin/env python3
"""The capture worker (CAH-1 F6), and the launcher that wakes it.

  blueprint-capture-worker.py hook             hooks/blueprint-capture.sh: reads the event
                                               on stdin, wakes the worker, returns
  blueprint-capture-worker.py run <payload>    the worker

On UserPromptSubmit, Stop, SubagentStop, SessionEnd and SessionStart the hook wakes
the worker, in a session and process group of its own with stdin, stdout and stderr
closed, and returns: the session never waits for Blueprint, and nobody is asked. In a run
nobody watches (claude -p or an SDK, or a lane: unwatched()), whose processes may be killed
when it ends, the Stop hook waits for that worker, BLUEPRINT_CAPTURE_STOP_WAIT_S (50 s) at
most.
BLUEPRINT_CAPTURE_FOREGROUND=1 runs the worker to its end before the hook returns, on the
hook's stdio; that is how the tests wait for it. BLUEPRINT_CAPTURE=off, the one personal
setting, wakes nothing. The worker gets only the payload keys in KEYS, the ones it logs or
its send reads (a prompt or a last message can be longer than an argument may be).
At SessionStart, before the wake, it prints blueprint-capture.py's notices(): a line when
capture is failing or hours behind, once per repository that it goes to Blueprint, and
once after a masked secret, read from local files; it prints nothing else on any event.
At SessionStart the worker also finishes the conversations it had started. At a
SessionStart whose source is fork the hook first writes when it saw it, which
blueprint-capture.py's lineage reads when the parent's transcript is nowhere to be read.
That work runs beside the hook, which waits START_S for it at most (session_start): a slow
disk, a stuck git or a record nobody can read makes it print nothing, never wait.

The worker sends what is new of the conversation (blueprint-capture.py's capture(): the
repository named from origin and asked about once a session, the lines after where each
thread stands, the main one's and each subagent's from its own file, every value through
the secret check, a match masked, then the upload and CaptureConversation of each segment:
one branch, under 1 MiB unless one line stays over it with its large values replaced, in
file order; one send of a conversation at a time, under a lock the system releases if
the worker dies, a later worker waiting for it and sending only what it did not). It then appends one JSON line to <state>/blueprint/capture/worker.log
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
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
KEYS = ("hook_event_name", "session_id", "transcript_path", "agent_transcript_path", "source", "reason",
        "cwd")
LOGGED = ("session_id", "transcript_path", "agent_transcript_path", "source", "reason")
# CLAUDE_CODE_ENTRYPOINT of a run nobody watches: claude -p and the SDKs, the GitHub action.
UNWATCHED = ("sdk-cli", "sdk-ts", "sdk-py", "claude-code-github-action")
STOP_WAIT_S = 50.0
# SessionStart's own work, the part the session waits for (the module load, the fork's start
# written, notices()'s git call and local reads), gets START_S in all (concern C3, D26):
# lines found later are not printed.
START_S = 1.0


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


def capture_module():
    """hooks/blueprint-capture.py as a module (no bytecode written)."""
    sys.dont_write_bytecode = True
    loader = importlib.machinery.SourceFileLoader("blueprint_capture", os.path.join(HERE, "blueprint-capture.py"))
    capture = importlib.util.module_from_spec(importlib.util.spec_from_loader("blueprint_capture", loader))
    loader.exec_module(capture)
    return capture


def unwatched(env, payload):
    """True in a run nobody watches, whose processes may be killed when it ends: claude -p or
    an SDK (CLAUDE_CODE_ENTRYPOINT in UNWATCHED), or a lane (a project dir or cwd holding
    .work/lane.yaml). Both are captured; a Blueprint design run is not captured at all
    (blueprint-capture.py's DESIGN_RUN)."""
    if (env.get("CLAUDE_CODE_ENTRYPOINT") or "") in UNWATCHED:
        return True
    return any(d and os.path.isfile(os.path.join(d, ".work", "lane.yaml"))
               for d in (env.get("CLAUDE_PROJECT_DIR") or "", text(payload, "cwd")))


def send(env, payload):
    """The capture's one line for this wake; at SessionStart, then the line of each
    conversation it had started and finishes (blueprint-capture.py's finish_started).
    Every wake first sweeps the forks' old SessionStart records (sweep_forks)."""
    try:
        capture = capture_module()
        capture.sweep_forks(env)
        cwd = text(payload, "cwd")
        project = env.get("CLAUDE_PROJECT_DIR") or cwd or os.getcwd()
        _, line = capture.capture(env, project, cwd, text(payload, "transcript_path"), text(payload, "session_id"))
        if payload.get("hook_event_name") == "SessionStart":
            for said in capture.finish_started(env, project, cwd, text(payload, "transcript_path"), text(payload, "session_id")):
                line += "; finished " + said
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


def session_start(env, payload):
    """SessionStart's own work, in a thread the hook waits START_S for at most: the fork's
    start written, then notices()'s lines, printed only when they were found in time; what
    they told is kept (notices()'s keep) only once they are printed, so a line not printed
    is said at a later SessionStart. A thread still working at the deadline is left behind
    (a daemon: the hook exits without it), and so is a keep not done by then: that line
    may be said again."""
    started, found, printed = time.time(), [], threading.Event()
    done = threading.Event()

    def work():
        try:
            capture = capture_module()
            if payload.get("source") == "fork" and text(payload, "session_id"):
                # When a fork started, before Claude Code writes its file (at its first turn,
                # the parent's lines copied ahead of its own): a line stamped before it is a
                # copy when the parent's transcript is nowhere to read (capture's lineage).
                capture.write_json(capture.forks_path(env, text(payload, "session_id")), {"started": started})
            # SessionStart's lines (capture failing or behind, the first time in a
            # repository, a masked secret), read from local files, no request made: the
            # session's only output.
            cwd = text(payload, "cwd")
            lines, keep = capture.notices(env, env.get("CLAUDE_PROJECT_DIR") or cwd or os.getcwd(), cwd,
                                          text(payload, "session_id"))
            found.append(lines)
            done.set()
            if printed.wait(START_S):
                keep()
        except Exception:  # nobody to tell: the session's lines are not worth an error
            pass
        finally:
            done.set()

    deadline = time.monotonic() + START_S
    worker = threading.Thread(target=work, daemon=True)
    worker.start()
    if not done.wait(START_S) or not found:
        return
    for line in found[0]:
        sys.stdout.write(line + "\n")
    sys.stdout.flush()
    printed.set()
    worker.join(max(0.0, deadline - time.monotonic()))


def hook(env, raw):
    if (env.get("BLUEPRINT_CAPTURE") or "").strip().lower() == "off":
        return
    payload = payload_of(raw)
    if payload.get("hook_event_name") == "SessionStart":
        try:
            session_start(env, payload)
        except Exception:
            pass
    kept = json.dumps({k: payload[k] for k in KEYS if k in payload})
    if env.get("BLUEPRINT_CAPTURE_FOREGROUND") == "1":
        run(env, kept)
    else:
        worker = subprocess.Popen([sys.executable, os.path.abspath(__file__), "run", kept], stdin=subprocess.DEVNULL,
                                  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        if payload.get("hook_event_name") == "Stop" and unwatched(env, payload):
            # The run may be killed when it ends (fork CAH-1-F6): its Stop waits for the send,
            # STOP_WAIT_S at most (under hooks.json's 60 s for Stop), and the worker goes on after.
            try:
                worker.wait(timeout=capture_module().PV4.seconds("BLUEPRINT_CAPTURE_STOP_WAIT_S", STOP_WAIT_S))
            except subprocess.TimeoutExpired:
                pass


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
