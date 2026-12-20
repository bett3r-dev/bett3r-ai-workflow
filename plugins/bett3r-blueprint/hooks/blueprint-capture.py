#!/usr/bin/env python3
"""Send what is new of a Claude Code conversation to Blueprint (CAH-1).

  blueprint-capture.py send [--transcript PATH | --session-id ID]   bin/blueprint-send: send now, show status

The capture worker (blueprint-capture-worker.py run) calls capture() each time a hook wakes
it; bin/blueprint-send calls it for the conversation it names, or this project's newest.
Nobody is asked: BLUEPRINT_CAPTURE=off, the one personal setting, keeps the hook from waking
the worker at all (blueprint-capture-worker.py).

One capture, in this order, every failure one line and nothing captured:

1. Not in Blueprint's own worktrees (a path holding .blueprint-worktrees/). Then one send of
   a conversation at a time (fork CAH-1-F6): <state>/locks/<conversation>.lock, which the
   system releases if the holder dies, waited for within the send's lifetime; every
   request has a total deadline and none runs past the lifetime (LIFETIME_S, REQUEST_S).
2. The repository is named from the clone's origin remote by blueprint-pv4's repository_of
   (the rule Blueprint's reponame.Plain and Steward's normalizeRemoteUrl share: no scheme,
   user, port or .git; scripts/fixtures/plain-repository holds blueprint-pv4's table, byte
   for byte).
3. Host: BLUEPRINT_HOST_URL, else the /blueprint connect record in the git dir, else the
   blueprint-pv4 connect record, else the one host blueprint-pv4 login signed this laptop in
   to. The record's sessionId is the Blueprint session the capture is about. Token:
   BLUEPRINT_ACCESS_TOKEN, else the blueprint CLI's credentials file, else blueprint-pv4
   login's, for the host's origin.
4. Once a session it asks Blueprint whether the repository is the organisation's
   (CapturedRepositories); the answer is kept in <state>/sessions/<session>.json, and a
   repository that is not sends nothing more.
5. It asks where each thread stands (CaptureProgress; a conversation it says is erased is
   marked so in its saved places and never prepared or sent again, fork CAH-1-F14) and,
   from each thread's own file, takes the whole lines after that one (ending in a newline)
   that carry a uuid and the conversation's sessionId; the thread's saved place (the
   line's byte offsets) is where the read starts while it still holds that line, and a
   line the file does not hold marks the thread diverged in the status file. The threads (fork CAH-1-F7) are the main one, the transcript,
   and each subagent's, <transcript without .jsonl>/subagents/agent-<agent id>.jsonl,
   named by its agent id with the agentType of agent-<agent id>.meta.json; a subagent's
   lines carry the parent session's id. Steps 6-8 run per thread, the main one first;
   a thread that fails does not stop the next, and the line names it, except when
   Blueprint stops answering: the line keeps what was sent, names that thread and how
   many after it were not sent, and those wait for the next wake.
6. Binary content (a {"type": "base64", "data": ...} source) becomes "[binary: <n> bytes]";
   every string value goes to POST /secret-check, the values joined by newlines into pieces
   under 1 MiB, a match cut at the boundaries of the values it covers (value_spans), and
   each value's part masked as [redacted: <rule>], overlapping matches as one marker, as is
   a private key's BEGIN line no match covers (KEY_HEADER); the secrets masked are the
   markers written.
   Text the check refuses is checked again line by line, TRIES times a line, and a run of
   lines it still refuses is sent as SkipCapture with its answer (fork CAH-1-F7). A line
   neither changed is sent byte for byte; a changed one is written again as compact JSON.
7. The lines go in segments, in file order (fork CAH-1-F12): a new one where a line's branch
   differs or the object would reach 1 MiB. A line's branch is its gitBranch; one naming
   none takes git's current branch, else the segment has none; a line naming HEAD (written
   on a detached HEAD) has none. A line over 1 MiB has its largest values, largest first,
   replaced by "[too large: <n> bytes]" until it is under (fork CAH-1-F10), never a uuid,
   parentUuid, sessionId, gitBranch, type or timestamp nor a value no longer than its
   marker; one still over is sent so, alone in a segment over 1 MiB, unless it is over
   the 50 MB an upload may be (UPLOAD_BYTES): then it is sent as a SkipCapture naming
   its size and the limit, and the thread goes on after it.
8. Per segment, an upload grant, the bytes to the bucket as text/plain with their SHA-256
   checksum, then CaptureConversation names them, with the thread and agent type for a
   subagent's, each after the one before's last. A
   failure stops there; the segments before it stay captured, and the line says how many.
   A capture or skip Blueprint refuses has it ask once where the thread stands and, when
   that is another line, go on from it.
   The first capture of a conversation a /clear or a fork started names the one it
   follows (follows; a fork also follows_at, the last line it copied), and a fork's
   copied lines, its subagents' too, are never sent (lineage, thread_copies; D23).
9. The outcome goes to <state>/status/<conversation>.json (write_status) and the
   repository's record, <state>/repositories/<repository>.json (note_send), which
   SessionStart's lines (notices) and blueprint-send's status (status_line) read.

  blueprint-send prints its one line, then the status. At SessionStart the worker also
  finishes the conversations it had started (finish_started).
"""

import base64
import calendar
import datetime
import hashlib
import importlib.machinery
import importlib.util
import json
import os
import re
import socket
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid

try:
    import fcntl
except ImportError:  # Windows: msvcrt locks a byte of the file instead
    fcntl = None
    import msvcrt

HERE = os.path.dirname(os.path.abspath(__file__))
TIMEOUT = 5
# /secret-check reads at most 1 MiB of JSON; each request carries less. The text goes in
# blocks of BLOCK characters, and each piece repeats the last OVERLAP blocks of the one
# before, so a secret shorter than OVERLAP * BLOCK characters across the cut is found.
CHECK_BYTES = 900_000
BLOCK = 8_192
OVERLAP = 2
# A segment's object stays under 1 MiB (fork CAH-1-F10).
SEGMENT_BYTES = 1 << 20
# The most an upload may be: blueprint-pv4's grant refuses a size over objectsign.MaxSize,
# 50 << 20 bytes ("size is not 1 byte to 50 MB.", handroutes/document_upload_grant_serve.go:56).
# BLUEPRINT_CAPTURE_UPLOAD_BYTES lowers it in tests (upload_bytes).
UPLOAD_BYTES = 50 << 20
# Keys whose values fit never replaces, wherever they are: uuid, sessionId and gitBranch
# are read back (new_lines, segments, a capture's last); parentUuid, type and timestamp
# say where a line hangs, what it is and when it was written.
KEPT = frozenset(("uuid", "parentUuid", "sessionId", "gitBranch", "type", "timestamp"))
# blueprint-pv4's routes (modules/conversations/module.yaml: CapturedRepositories and
# CaptureProgress are read models served as JSON rows under /api, CaptureConversation a
# command taking a JSON body).
REPOSITORIES_PATH = "/api/conversations/captured-repositories"
PROGRESS_PATH = "/api/conversations/capture-progress"
CAPTURE_PATH = "/api/conversations/capture-conversation"
SKIP_PATH = "/api/conversations/skip-capture"
# The send's bounds, in seconds (blueprint-pv4's seconds(): BLUEPRINT_CAPTURE_LIFETIME_S and
# BLUEPRINT_CAPTURE_REQUEST_S shorten them in tests): a send, the wait for its lock
# included, ends LIFETIME_S after it started; one request gets REQUEST_S in all, and never
# past the send's end.
LIFETIME_S = 300.0
REQUEST_S = 30.0
_deadline, _request_s = float("inf"), REQUEST_S
# How many times the secret check is given a line it refused before the line is skipped.
TRIES = 3
# SessionStart says capture is failing after FAILING failed sends of the repository in a
# row, and behind once its sends have failed for BEHIND_S seconds (notices).
FAILING = 3
BEHIND_S = 2 * 3600
# A fork's SessionStart record (<state>/forks/<session>.json) goes once its first capture
# is accepted (forget_fork); one left longer than FORK_KEEP_S is swept by any wake.
FORK_KEEP_S = 30 * 86400
DESIGN_RUN = re.compile(r"\.blueprint-worktrees/.")

SENT, FAILED, SKIPPED, REFUSED = 0, 1, 2, 3


class Unreachable(Exception):
    pass


class TimedOut(Unreachable):
    """Unreachable because no answer came in time (the request's bound or the deadline)."""


class Erased(Exception):
    """Blueprint says the conversation is erased (CaptureProgress's erased)."""


class Busy(Exception):
    """Another send of the conversation still held its lock at the send's end."""


class Unprepared(Exception):
    """The secret check refused the text itself: a 4xx other than 401, 403, 408 or 429."""


def _blueprint_pv4():
    """bin/blueprint-pv4 as a module: its repository_of and signed_in_host are the capture's."""
    sys.dont_write_bytecode = True
    path = os.path.join(HERE, "..", "bin", "blueprint-pv4")
    loader = importlib.machinery.SourceFileLoader("blueprint_pv4", path)
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader("blueprint_pv4", loader))
    loader.exec_module(module)
    return module


PV4 = _blueprint_pv4()
repository_of = PV4.repository_of


# ---- where things are -------------------------------------------------------

def home(env):
    return env.get("HOME") or os.path.expanduser("~")


def state_dir(env):
    base = env.get("XDG_STATE_HOME") or os.path.join(home(env), ".local", "state")
    return os.path.join(base, "blueprint", "capture")


def slug(name):
    return re.sub(r"[^A-Za-z0-9._-]", "_", name)


def lock_file(env, conversation):
    folder = os.path.join(state_dir(env), "locks")
    os.makedirs(folder, mode=0o700, exist_ok=True)
    return open(os.path.join(folder, slug(conversation) + ".lock"), "a+b")


def wait_for(lock, deadline):
    """Takes the conversation's lock, one send of it at a time (fork CAH-1-F6): flock, or
    msvcrt on Windows, which the system releases when the holder exits or dies. Busy when
    another send still holds it at deadline."""
    while True:
        try:
            if fcntl:
                fcntl.flock(lock.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            else:
                lock.seek(0)
                msvcrt.locking(lock.fileno(), msvcrt.LK_NBLCK, 1)
            return
        except OSError:
            if time.monotonic() >= deadline:
                raise Busy()
            time.sleep(0.05)


def places_path(env, conversation):
    return os.path.join(state_dir(env), "places", slug(conversation) + ".json")


def load_places(env, conversation):
    """The conversation's saved places: {"transcript", "threads": {thread: {"last", "at",
    "end"}}, "erased"}, or {} when there are none."""
    try:
        with open(places_path(env, conversation), encoding="utf-8") as f:
            places = json.load(f)
    except (OSError, ValueError):
        return {}
    return places if isinstance(places, dict) and isinstance(places.get("threads", {}), dict) else {}


def save_places(env, conversation, places):
    write_json(places_path(env, conversation), places)


def write_status(env, conversation, code, line, report):
    """<state>/status/<conversation>.json, the conversation's last outcome: when it ended,
    the repository, whether it failed, its one line, and each diverged thread's line
    Blueprint stands at, which the transcript does not hold."""
    write_json(os.path.join(state_dir(env), "status", slug(conversation) + ".json"), {
        "at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "conversation": conversation,
        "repository": report["repository"], "failed": code == FAILED, "outcome": line, "diverged": report["diverged"]})


def read_json(path):
    """The JSON object in path, or {} when there is none."""
    try:
        with open(path, encoding="utf-8") as f:
            obj = json.load(f)
    except (OSError, ValueError):
        return {}
    return obj if isinstance(obj, dict) else {}


def repository_path(env, repository, kind="repositories"):
    return os.path.join(state_dir(env), kind, slug(repository) + ".json")


def note_send(env, code, line, report):
    """<state>/repositories/<repository>.json, the repository's record across its
    conversations, which SessionStart and blueprint-send read: captured (the last answer
    to whether it is the organisation's), failures (the failed sends in a row, any
    conversation) and failing_since (when the first of them ended), last_sent (when the
    last send that did not fail ended), outcome (the last send's line) and masked (the
    secrets masked in all). Updated under its own lock, one worker at a time."""
    repository = report["repository"]
    if not repository:
        return
    path = repository_path(env, repository)
    now = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    try:
        os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
        lock = open(path[:-len(".json")] + ".lock", "a+b")
    except OSError:
        return
    with lock:
        try:
            wait_for(lock, time.monotonic() + TIMEOUT)
        except Busy:
            return
        record = read_json(path)
        record["repository"] = repository
        if isinstance(report["captured"], bool):
            record["captured"] = report["captured"]
        if code == FAILED:
            if not record.get("failures"):
                record["failing_since"] = now
            record["failures"] = int(record.get("failures") or 0) + 1
        else:
            record["failures"], record["failing_since"], record["last_sent"] = 0, "", now
        record["outcome"] = line
        record["masked"] = int(record.get("masked") or 0) + report["masked"]
        write_json(path, record)


def trouble(record, now):
    """The line saying the repository's capture is failing (FAILING failed sends in a row)
    or hours behind (its sends failing for BEHIND_S), else ""."""
    failures, repository = int(record.get("failures") or 0), record.get("repository", "")
    outcome = str(record.get("outcome", "")).replace("\n", " ")
    if failures >= FAILING:
        return "capture of %s is failing: the last %d sends failed, the first at %s (%s)" % (
            repository, failures, record.get("failing_since", ""), outcome)
    try:
        since = calendar.timegm(time.strptime(record.get("failing_since", ""), "%Y-%m-%dT%H:%M:%SZ"))
    except (TypeError, ValueError):
        return ""
    if failures and now - since >= BEHIND_S:
        return "capture of %s is %d hours behind: no send has worked since %s (%s)" % (
            repository, (now - since) // 3600, record["failing_since"], outcome)
    return ""


MEMORY_FAILING_S = 600  # SessionStart says memory is failing once it has failed this long (BP.123 D21)
# The failures hooks/blueprint-memory.py names in status.json's outcome, the plugin's own
# words: only these reach Claude's context, never text a server wrote.
MEMORY_OUTCOME = re.compile(r"(not reached|timed out|not signed in|answered an error|refused the search|"
                            r"unreadable answer|refused: HTTP [0-9]{3})\Z")


def memory_trouble(env, now):
    """The line saying the prompt hook's memory (hooks/blueprint-memory.py) has failed for
    MEMORY_FAILING_S, from its <state>/memory/status.json, with the failing_since that
    identifies the failure, else ("", "")."""
    if (env.get("BLUEPRINT_MEMORY") or "").strip().lower() == "off":
        return "", ""
    status = read_json(os.path.join(state_dir(env), "memory", "status.json"))
    since = status.get("failing_since")
    if status.get("ok") is not False or not isinstance(since, str):
        return "", ""
    try:
        if now - calendar.timegm(time.strptime(since, "%Y-%m-%dT%H:%M:%SZ")) < MEMORY_FAILING_S:
            return "", ""
    except ValueError:
        return "", ""
    outcome = status.get("outcome")
    outcome = outcome if isinstance(outcome, str) and MEMORY_OUTCOME.match(outcome) else "failed"
    return ("memory has not been reached since %s (%s): Claude works without it; BLUEPRINT_MEMORY=off turns it off"
            % (status.get("last_success") or since, outcome), since)


def notices(env, project, cwd="", session_id=""):
    """(SessionStart's lines, keep) (design "The hook (plugin)"; user story 8, fork
    CAH-1-F1), read from the repository's record, no request made: one when capture is
    failing or hours behind; one, once per repository, once a send learned Blueprint
    captures it, saying its conversations go to Blueprint and how to turn that off; one
    when secrets were masked since the last one said so; one, once per session and
    failure, when memory in every prompt has failed for MEMORY_FAILING_S (memory_trouble,
    its mark in <state>/memory/told/<session>.json, a file of its own: the session's seen
    set, which the memory hook empties at a compaction, is never read or written here).
    keep() writes what they told to
    <state>/notices/<repository>.json; the caller calls it once the lines are printed
    (blueprint-capture-worker.py's session_start), so a line never printed is said later."""
    nothing = ([], lambda: None)
    if any(d and DESIGN_RUN.search(d) for d in (project, cwd)):
        return nothing
    remote = origin(project)
    repository = repository_of(remote) if remote else ""
    record = read_json(repository_path(env, repository)) if repository else {}
    if not record:
        return nothing
    told_path = repository_path(env, repository, "notices")
    told, out = read_json(told_path), []
    bad = trouble(record, time.time())
    if bad:
        out.append(bad + "; /blueprint-send shows the status")
    if record.get("captured") is True and told.get("captured") is not True:
        out.append("Claude Code conversations in %s go to Blueprint, secrets masked; BLUEPRINT_CAPTURE=off in your "
                   "own Claude Code settings turns that off" % repository)
        told["captured"] = True
    masked, said = int(record.get("masked") or 0), int(told.get("masked") or 0)
    if masked > said:
        out.append("capture masked %d secret%s in %s's conversations since this was last said; /blueprint-send shows "
                   "the status" % (masked - said, "" if masked - said == 1 else "s", repository))
        told["masked"] = masked
    memory, since = memory_trouble(env, time.time()) if record.get("captured") is True and session_id else ("", "")
    told_memory = os.path.join(state_dir(env), "memory", "told", slug(session_id or "unknown") + ".json")
    if memory and read_json(told_memory).get("told") != since:
        out.append(memory)
    else:
        memory = ""

    def keep():
        if len(out) > bool(bad) + bool(memory):
            write_json(told_path, told)
        if memory:
            write_json(told_memory, {"told": since})
    return ["Blueprint: " + line for line in out], keep


def status_line(env, project, conversation):
    """blueprint-send's status: the repository's record, and each thread of the
    conversation Blueprint stands at a line the transcript does not hold."""
    remote = origin(project)
    repository = repository_of(remote) if remote else ""
    if not repository:
        return "this clone has no origin remote; nothing of it is captured"
    record = read_json(repository_path(env, repository))
    if record.get("captured") is False:
        return "%s is not one of the organisation's repositories in Blueprint; nothing of it is sent" % repository
    if not record:
        return "no send of %s has run on this laptop yet" % repository
    failures = int(record.get("failures") or 0)
    if failures:
        line = "capture of %s is failing: the last %d send%s failed, the first at %s (%s)" % (
            repository, failures, "" if failures == 1 else "s", record.get("failing_since", ""), record.get("outcome", ""))
    else:
        line = "capture of %s works: the last send, at %s, did not fail" % (repository, record.get("last_sent", ""))
    masked = int(record.get("masked") or 0)
    line += "; %d secret%s masked in all" % (masked, "" if masked == 1 else "s")
    diverged = read_json(os.path.join(state_dir(env), "status", slug(conversation) + ".json")).get("diverged")
    for thread, last in sorted((diverged or {}).items()):
        line += "; Blueprint stands at line %s of %s%s, which the transcript does not hold" % (
            last, conversation, "'s thread " + thread if thread else "")
    return line


def write_json(path, obj):
    """obj written to path whole or not at all, through a temporary file of this write's
    own in the same folder renamed over it, so writers at once (two sessions, two hooks)
    never share one; a failure is the next send's to repair."""
    tmp = None
    try:
        os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
        tmp = "%s.%s.new" % (path, uuid.uuid4().hex)
        with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w", encoding="utf-8") as f:
            json.dump(obj, f)
        os.replace(tmp, path)
        tmp = None
    except OSError:
        pass
    finally:
        if tmp:
            try:
                os.unlink(tmp)
            except OSError:
                pass


def git_dir(env, project):
    gd = env.get("GIT_DIR") or ".git"
    if not os.path.isabs(gd):
        gd = os.path.join(project, gd)
    if os.path.isfile(gd):
        try:
            with open(gd, encoding="utf-8") as f:
                line = f.readline().strip()
        except OSError:
            return gd
        if line.startswith("gitdir: "):
            gd = line[len("gitdir: "):]
            if not os.path.isabs(gd):
                gd = os.path.join(project, gd)
    return gd


def origin(project):
    """The clone's origin remote URL, or ""."""
    try:
        out = subprocess.run(["git", "-C", project, "remote", "get-url", "origin"], capture_output=True,
                             text=True, check=False, timeout=TIMEOUT)
    except (OSError, subprocess.SubprocessError):
        return ""
    return out.stdout.strip() if out.returncode == 0 else ""


def target(env, project):
    """(host, the Blueprint session the checkout is connected to or ""): BLUEPRINT_HOST_URL,
    else the /blueprint connect record, else the blueprint-pv4 one, else the one host
    blueprint-pv4 login signed in to."""
    host = (env.get("BLUEPRINT_HOST_URL") or "").strip()
    if host:
        return host.rstrip("/"), ""
    gd = git_dir(env, project)
    for name in ("blueprint-connection.json", "blueprint-pv4-connection.json"):
        try:
            with open(os.path.join(gd, name), encoding="utf-8") as f:
                record = json.load(f)
        except (OSError, ValueError):
            continue
        if isinstance(record, dict) and isinstance(record.get("host"), str) and record["host"].strip():
            about = record.get("sessionId")
            return record["host"].strip().rstrip("/"), about if isinstance(about, str) else ""
    try:
        return PV4.signed_in_host("")[0], ""
    except PV4.Refused:
        return "", ""


def token_of(env, host):
    if env.get("BLUEPRINT_ACCESS_TOKEN"):
        return env["BLUEPRINT_ACCESS_TOKEN"]
    parts = urllib.parse.urlsplit(host)
    origin_ = "%s://%s" % (parts.scheme, parts.netloc)
    try:
        with open(os.path.join(home(env), ".config", "blueprint", "credentials.json"), encoding="utf-8") as f:
            secret = json.load(f)["accounts"][origin_]
        token = json.loads(secret)["token"]
    except (OSError, ValueError, KeyError, TypeError):
        token = ""
    if isinstance(token, str) and token:
        return token
    # blueprint-pv4 login's store: {"hosts": {"<scheme://host[:port]>": {"token": "pv4s_..."}}}.
    try:
        with open(os.path.join(home(env), ".config", "blueprint-pv4", "credentials.json"), encoding="utf-8") as f:
            token = json.load(f)["hosts"][origin_]["token"]
    except (OSError, ValueError, KeyError, TypeError):
        return ""
    return token if isinstance(token, str) else ""


def threads(transcript):
    """[(thread, agent type, path)] of the subagents beside the transcript: each
    <transcript without .jsonl>/subagents/agent-<agent id>.jsonl, in name order, a thread
    named by its agent id, its agent type the agentType of agent-<agent id>.meta.json
    beside it, else ""."""
    folder = os.path.join(os.path.splitext(transcript)[0], "subagents")
    try:
        names = sorted(n for n in os.listdir(folder) if n.startswith("agent-") and n.endswith(".jsonl"))
    except OSError:
        return []
    out = []
    for name in names:
        agent = name[len("agent-"):-len(".jsonl")]
        try:
            with open(os.path.join(folder, "agent-%s.meta.json" % agent), encoding="utf-8") as f:
                kind = json.load(f).get("agentType")
        except (OSError, ValueError, AttributeError):
            kind = ""
        out.append((agent, kind if isinstance(kind, str) else "", os.path.join(folder, name)))
    return out


def transcripts_folder(env, project):
    """Where Claude Code keeps this project's transcripts."""
    config = env.get("CLAUDE_CONFIG_DIR") or os.path.join(home(env), ".claude")
    return os.path.join(config, "projects", re.sub(r"[^A-Za-z0-9]", "-", os.path.realpath(project)))


def find_transcript(env, project, session_id):
    """This project's transcript for session_id, else its newest one, else ""."""
    folder = transcripts_folder(env, project)
    if session_id:
        path = os.path.join(folder, session_id + ".jsonl")
        return path if os.path.isfile(path) else ""
    try:
        names = [n for n in os.listdir(folder) if n.endswith(".jsonl")]
    except OSError:
        return ""
    if not names:
        return ""
    return max((os.path.join(folder, n) for n in names), key=os.path.getmtime)


# ---- what is sent -----------------------------------------------------------

def new_lines(path, conversation, after, place=None, copied=frozenset()):
    """([(raw line, entry)], [their (start, end) byte offsets], the (start, end) of the line
    after or None, the offset the read reached: the end of the last whole line, one with no
    uuid too): the whole lines after the one whose uuid is after (all, with after ""),
    that carry a uuid, none of copied, and whose sessionId is the conversation; None when no line carries
    after. The thread's saved place ({last, at, end}) is a shortcut: when the bytes at it
    are still the line after, the read starts past it; else the file is read from its start."""
    here = None
    with open(path, "rb") as f:
        if after and isinstance(place, dict) and place.get("last") == after and holds(f, place, after):
            here = (place["at"], place["end"])
        f.seek(here[1] if here else 0)
        data = f.read()
    out, spans, found, at = [], [], here is not None or not after, here[1] if here else 0
    for raw in data.split(b"\n")[:-1]:  # what follows the last newline is not a whole line yet
        start, at = at, at + len(raw) + 1
        try:
            entry = json.loads(raw.decode("utf-8"))
        except ValueError:
            continue
        if not isinstance(entry, dict) or not isinstance(entry.get("uuid"), str) or not entry["uuid"]:
            continue
        if not found:
            found = entry["uuid"] == after
            here = (start, at) if found else None
        elif entry.get("sessionId") == conversation and entry["uuid"] not in copied:
            out.append((raw, entry))
            spans.append((start, at))
    return (out, spans, here, at) if found else None


def uuids_of(path):
    """The uuids of the lines of the transcript at path (none when it cannot be read)."""
    out = set()
    try:
        with open(path, "rb") as f:
            for raw in f:
                try:
                    entry = json.loads(raw.decode("utf-8"))
                except ValueError:
                    continue
                if isinstance(entry, dict) and isinstance(entry.get("uuid"), str):
                    out.add(entry["uuid"])
    except OSError:
        pass
    return out


def parent_transcript(env, folder, parent):
    """The transcript of the conversation parent: beside the fork's (folder), else in any
    project folder of Claude Code's (<CLAUDE_CONFIG_DIR, else ~/.claude>/projects/*/, where
    a fork made in another directory or worktree finds it), else ""."""
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", parent):
        return ""
    here = os.path.join(folder, parent + ".jsonl")
    if os.path.isfile(here):
        return here
    projects = os.path.join(env.get("CLAUDE_CONFIG_DIR") or os.path.join(home(env), ".claude"), "projects")
    try:
        names = sorted(os.listdir(projects))
    except OSError:
        return ""
    return next((p for p in (os.path.join(projects, n, parent + ".jsonl") for n in names) if os.path.isfile(p)), "")


def forks_path(env, conversation):
    return os.path.join(state_dir(env), "forks", slug(conversation) + ".json")


def forget_fork(env, conversation):
    """Removes the fork's SessionStart record (forks_path): once its first capture is
    accepted its lineage is kept in its saved place and send_thread reads the start no
    more (only while Blueprint holds nothing of the main thread)."""
    try:
        os.remove(forks_path(env, conversation))
    except OSError:
        pass


def sweep_forks(env):
    """Removes each file in <state>/forks/ last written more than FORK_KEEP_S ago: a fork
    never captured (a session ended before its first turn, a Blueprint design run) leaves
    its record."""
    folder = os.path.join(state_dir(env), "forks")
    now = time.time()
    try:
        names = os.listdir(folder)
    except OSError:
        return
    for name in names:
        path = os.path.join(folder, name)
        try:
            if now - os.lstat(path).st_mtime > FORK_KEEP_S:
                os.remove(path)
        except OSError:
            pass


def fork_started(env, conversation):
    """When the hook saw the SessionStart (source fork) of conversation, in seconds since
    the epoch (blueprint-capture-worker.py writes it), else None."""
    started = read_json(forks_path(env, conversation)).get("started")
    return float(started) if isinstance(started, (int, float)) and not isinstance(started, bool) else None


def epoch(stamp):
    """A transcript line's timestamp ("2026-12-05T14:48:51.762Z") in seconds, else None."""
    try:
        return datetime.datetime.fromisoformat(stamp.replace("Z", "+00:00")).timestamp()
    except (AttributeError, TypeError, ValueError):
        return None


def lineage(env, path, conversation):
    """{"follows", "follows_at", "through", "parent"} of a conversation a /clear or a fork
    started, read from its derived-from lines (D5: {"type": "derived-from", "sessions":
    [{"id", "via"}, ...]}); every field "" for one neither started; None while the file
    holds none of the conversation's lines (Claude Code 2.1.337 writes a fork's file only
    at its first turn, hooks/README.md), so nothing is decided yet.
    A fork (via fork, D4, D23) copies its parent's lines under its own sessionId, uuids
    kept, mostly ahead of its own (an own line, such as a SessionStart hook's attachment,
    may come before them): "through" and follows_at are the last copy in file order. The
    parent is the fork entry whose transcript (parent_transcript) holds the most of this conversation's uuids (the later one on a
    tie), and the copies are those lines; "parent" is its path. With no transcript of it
    that shares a line, the parent is the last fork entry (the list names the parent's own
    first) and the copies are the lines stamped before the fork's SessionStart, wherever
    they sit in the file (fork_started, copied_before; a copy keeps its parent's
    timestamp, and an own line stamped later may come ahead of them); with that not
    seen either, every line the file holds now is taken as copied and follows_at is "":
    a fork's first turn may go unsent, a parent's line is never sent twice.
    Else a clear (via clear) follows the first clear entry whose transcript is here (an
    empty session's never is), else the first; follows_at is "", the whole conversation."""
    froms, mine = [], []
    try:
        with open(path, "rb") as f:
            for raw in f:
                try:
                    entry = json.loads(raw.decode("utf-8"))
                except ValueError:
                    continue
                if not isinstance(entry, dict):
                    continue
                if entry.get("type") == "derived-from" and isinstance(entry.get("sessions"), list):
                    froms += [s for s in entry["sessions"] if isinstance(s, dict) and s.get("via") in ("clear", "fork")
                              and isinstance(s.get("id"), str) and s["id"] and s["id"] != conversation]
                elif isinstance(entry.get("uuid"), str) and entry["uuid"] and entry.get("sessionId") == conversation:
                    mine.append((entry["uuid"], entry.get("timestamp")))
    except OSError:
        return None
    if not mine:
        return None
    folder = os.path.dirname(path)
    best = None
    forks = [s["id"] for s in froms if s["via"] == "fork"]
    for parent in forks:
        found = parent_transcript(env, folder, parent)
        theirs = uuids_of(found) if found else set()
        shared = [u for u, _ in mine if u in theirs]
        if shared and (best is None or len(shared) >= len(best[1])):
            best = (parent, shared, found)
    if best:
        return {"follows": best[0], "follows_at": best[1][-1], "through": best[1][-1], "parent": best[2]}
    if forks:
        started = fork_started(env, conversation)
        copies = [u for u, stamp in mine if copied_before(stamp, started)]
        through = copies[-1] if copies else ""
        return {"follows": forks[-1], "follows_at": through if started is not None else "", "through": through, "parent": ""}
    clears = [s["id"] for s in froms if s["via"] == "clear"]
    here = [i for i in clears if os.path.isfile(os.path.join(folder, i + ".jsonl"))]
    return {"follows": (here + clears + [""])[0], "follows_at": "", "through": "", "parent": ""}


def copied_before(stamp, started):
    """True when a fork's line stamped stamp is taken as a copy of its parent's: the fork's
    SessionStart time (started) was not seen, the line has no readable stamp, or it is
    stamped before started (lineage)."""
    at = epoch(stamp)
    return started is None or at is None or at < started


def copied_through(path, conversation, through, started=None, theirs=frozenset()):
    """The uuids of the conversation's lines in path up to and including the one whose
    uuid is through, in file order: a fork's copies (lineage). With theirs (the uuids of
    the parent's transcript, when it was found), only the lines it holds; else with
    started (the fork's SessionStart time, for a fork whose parent's transcript is
    nowhere), only the lines copied_before it; so an own line ahead of the copies is not
    among them."""
    out = set()
    if not through:
        return frozenset()
    try:
        with open(path, "rb") as f:
            for raw in f:
                try:
                    entry = json.loads(raw.decode("utf-8"))
                except ValueError:
                    continue
                if isinstance(entry, dict) and isinstance(entry.get("uuid"), str) and entry.get("sessionId") == conversation:
                    if entry["uuid"] in theirs if theirs else copied_before(entry.get("timestamp"), started):
                        out.add(entry["uuid"])
                    if entry["uuid"] == through:
                        break
    except OSError:
        pass
    return frozenset(out)


def thread_copies(parent, thread, path):
    """The uuids a fork's subagent thread (its file at path) shares with the same agent's
    file of the parent (parent: the parent's transcript): lines a fork would have copied.
    Claude Code 2.1.337 copies no subagent file into a fork (hooks/README.md); this keeps
    one that a later version copies from being sent twice."""
    if not parent:
        return frozenset()
    theirs = uuids_of(os.path.join(os.path.splitext(parent)[0], "subagents", "agent-%s.jsonl" % thread))
    return frozenset(theirs & uuids_of(path)) if theirs else frozenset()


def holds(f, place, after):
    """True when the bytes of f at the saved place are a whole line whose uuid is after."""
    at, end = place.get("at"), place.get("end")
    if not isinstance(at, int) or not isinstance(end, int) or not 0 <= at < end:
        return False
    f.seek(at)
    raw = f.read(end - at)
    try:
        entry = json.loads(raw[:-1].decode("utf-8")) if raw.endswith(b"\n") else None
    except ValueError:
        return False
    return isinstance(entry, dict) and entry.get("uuid") == after


def unbinary(node):
    """Each base64 source's data in node replaced by "[binary: <n> bytes]"; True when one was."""
    changed = False
    if isinstance(node, dict):
        if node.get("type") == "base64" and isinstance(node.get("data"), str):
            data = node["data"].strip()
            node["data"] = "[binary: %d bytes]" % (len(data) * 3 // 4 - (len(data) - len(data.rstrip("="))))
            changed = True
        for value in node.values():
            changed = unbinary(value) or changed
    elif isinstance(node, list):
        for value in node:
            changed = unbinary(value) or changed
    return changed


def strings(node, out):
    """Each string value in node as (container, key), in order."""
    items = node.items() if isinstance(node, dict) else enumerate(node) if isinstance(node, list) else ()
    for key, value in items:
        if isinstance(value, str):
            out.append((node, key))
        elif isinstance(value, (dict, list)):
            strings(value, out)
    return out


def chunks(text):
    """(offset, piece) pairs whose JSON stays under CHECK_BYTES: blocks of BLOCK characters
    (at most 12 JSON bytes each), each piece after the first starting OVERLAP blocks
    before the end of the one before."""
    sizes = [len(json.dumps(text[k:k + BLOCK])) - 2 for k in range(0, len(text), BLOCK)]
    out, first = [], 0
    while True:
        last, size = first, 0
        while last < len(sizes) and (last == first or size + sizes[last] <= CHECK_BYTES):
            size += sizes[last]
            last += 1
        out.append((first * BLOCK, text[first * BLOCK:last * BLOCK]))
        if last >= len(sizes):
            return out
        first = max(first + 1, last - OVERLAP)


def from_utf16(piece, units):
    """The index in piece of each UTF-16 offset in units (the route counts as JavaScript does)."""
    want, at, u = sorted(set(units)), {}, 0
    k = 0
    for index, ch in enumerate(piece):
        while k < len(want) and want[k] <= u:
            at[want[k]] = index
            k += 1
        u += 2 if ord(ch) > 0xFFFF else 1
    for w in want[k:]:
        at[w] = len(piece)
    return at


def secret_spans(host, token, text):
    """[(start, end, rule)] in text, or a string saying why the check could not run."""
    spans = []
    for offset, piece in chunks(text):
        status, answer = post_json(host, token, "/secret-check", {"text": piece})
        if 400 <= status < 500 and status not in (401, 403, 408, 429):
            said = answer.get("error") or answer.get("message") if isinstance(answer, dict) else ""
            raise Unprepared("the secret check refused it: %s" % (said or status))
        if status != 200 or not isinstance(answer, dict) or not isinstance(answer.get("spans"), list):
            return "the secret check answered %d; nothing was sent" % status
        found = [s for s in answer["spans"] if isinstance(s, dict)]
        at = from_utf16(piece, [s.get("start", 0) for s in found] + [s.get("end", 0) for s in found])
        spans += [(offset + at[s.get("start", 0)], offset + at[s.get("end", 0)], str(s.get("rule", "secret"))) for s in found]
    return sorted(set(spans))  # a match in the overlap of two pieces comes back from both


# A private key's BEGIN line (gitleaks' private-key opening). The secret check spans a key
# whose body it can see; a BEGIN line whose key it cannot (prose after it, the body cut off
# or in another value) is masked too, so no BEGIN line is ever stored.
KEY_HEADER = re.compile(r"(?i)-----BEGIN[ A-Z0-9_-]{0,100}PRIVATE KEY(?: BLOCK)?-----")


def redact(text, spans):
    """(text with each span replaced by a marker, how many markers): a span that starts
    inside the one before extends that marker to its own end, so overlapping matches (the
    check answers every rule's) are one marker and counted once."""
    out, last, markers = [], 0, 0
    for start, end, rule in spans:
        if start < last:
            last = max(last, end)
            continue
        out.append(text[last:start])
        out.append("[redacted: %s]" % rule)
        markers += 1
        last = end
    out.append(text[last:])
    return "".join(out), markers


def value_spans(host, token, values):
    """[[(start, end, rule)] of each value, in the value's own offsets], or a string saying
    why the check could not run. The values go joined by newlines, so a few requests check
    many values; a match is cut at the boundaries of the values it covers, each value
    masking its own part of it: a key whose BEGIN line is one value and its body the next
    is masked in both, and no text outside the match is masked."""
    spans = secret_spans(host, token, "\n".join(values))
    if isinstance(spans, str):
        return spans
    out, start = [], 0
    for value in values:
        end = start + len(value)
        out.append([(max(s, start) - start, min(e, end) - start, rule) for s, e, rule in spans if s < end and start < e])
        start = end + 1
    return out


def key_headers(value, spans):
    """The private-key BEGIN lines in value no span covers whole, as spans of their own."""
    return [(m.start(), m.end(), "private-key") for m in KEY_HEADER.finditer(value)
            if not any(s <= m.start() and m.end() <= e for s, e, _ in spans)]


def fit(entry):
    """entry's compact JSON line, its largest string values replaced, largest first, by
    "[too large: <n> bytes]" (n the value's UTF-8 bytes) until the line is under
    SEGMENT_BYTES; None only when its compact JSON is already under SEGMENT_BYTES (a line
    written with escapes can be over as written and under compact: the caller then sends
    it as written). A value under a KEPT key, and one no longer than its marker, is never
    replaced, so a line still over after the fit (mostly numbers, say) is returned
    re-serialized, every replaceable value replaced, and sent alone in a segment over
    SEGMENT_BYTES."""
    def size(value):
        return len(json.dumps(value, ensure_ascii=False).encode("utf-8", "backslashreplace"))
    over = len(json.dumps(entry, ensure_ascii=False, separators=(",", ":")).encode("utf-8", "backslashreplace")) + 1 - SEGMENT_BYTES
    if over < 0:
        return None
    for c, k in sorted(strings(entry, []), key=lambda slot: -size(slot[0][slot[1]])):
        if k in KEPT:
            continue
        marker = "[too large: %d bytes]" % len(c[k].encode("utf-8", "surrogatepass"))
        if size(marker) >= size(c[k]):
            continue
        over -= size(c[k]) - size(marker)
        c[k] = marker
        if over < 0:
            break
    return json.dumps(entry, ensure_ascii=False, separators=(",", ":")).encode("utf-8", "backslashreplace")


def upload_bytes(env):
    """The upload bound: BLUEPRINT_CAPTURE_UPLOAD_BYTES when it is a positive whole number no
    over UPLOAD_BYTES, else UPLOAD_BYTES: the env only lowers it, since a line over the
    grant's bound would be refused on every wake."""
    try:
        value = int(env.get("BLUEPRINT_CAPTURE_UPLOAD_BYTES", ""))
    except ValueError:
        return UPLOAD_BYTES
    return min(value, UPLOAD_BYTES) if value > 0 else UPLOAD_BYTES


def oversized(runs, limit):
    """runs with each line whose bytes (after the size fit) are over limit taken out of its
    send run as a skip of its own, its reason naming its size and the limit: the upload
    grant would refuse it on every wake, so it is skipped and the thread goes on after it."""
    out = []
    for run in runs:
        if run[0] != "send":
            out.append(run)
            continue
        for line, raw in zip(run[1], run[2]):
            if len(raw) > limit:
                out.append(("skip", [line], "the line is %d bytes, over the %d bytes an upload may be" % (len(raw), limit)))
                continue
            if not out or out[-1][0] != "send":
                out.append(("send", [], []))
            out[-1][1].append(line)
            out[-1][2].append(raw)
    return out


def masked(host, token, lines):
    """([each line's bytes], how many secrets were masked) for lines, or a string saying why
    the secret check could not run. A line over SEGMENT_BYTES has its largest values
    replaced by a marker with their size (fit)."""
    entries = [entry for _, entry in lines]
    changed = [unbinary(entry) for entry in entries]
    slots = [(i, c, k) for i, entry in enumerate(entries) for c, k in strings(entry, [])]
    values = [c[k] for _, c, k in slots]
    spans = value_spans(host, token, values)
    if isinstance(spans, str):
        return spans
    secrets = 0
    for (i, c, k), value, mine in zip(slots, values, spans):
        mine = sorted(set(mine + key_headers(value, mine)))
        if mine:
            c[k], markers = redact(value, mine)
            secrets += markers
            changed[i] = True
    # A lone surrogate (JSON "\\udXXX", as JavaScript writes half an emoji) is written back as that escape.
    out = [json.dumps(entry, ensure_ascii=False, separators=(",", ":")).encode("utf-8", "backslashreplace") if changed[i]
           else raw for i, ((raw, _), entry) in enumerate(zip(lines, entries))]
    out = [line if len(line) + 1 < SEGMENT_BYTES else fit(entry) or line for line, entry in zip(out, entries)]
    return [line + b"\n" for line in out], secrets


def current_branch(project):
    """The branch git is on in project, or "" (a detached HEAD, no git)."""
    try:
        out = subprocess.run(["git", "-C", project, "symbolic-ref", "-q", "--short", "HEAD"], capture_output=True,
                             text=True, check=False, timeout=TIMEOUT)
    except (OSError, subprocess.SubprocessError):
        return ""
    return out.stdout.strip() if out.returncode == 0 else ""


def segments(project, lines, data, branch_of=None):
    """[(branch, [(raw line, entry)], bytes)] in file order (fork CAH-1-F12): a new segment
    where the line's branch differs from the segment's or its bytes would reach
    SEGMENT_BYTES. A line's branch is its gitBranch; one naming none takes git's current
    branch, else "". A line naming HEAD, as Claude Code writes one on a detached HEAD, has
    "": git's branch at send time is not the one it was written on (fork CAH-1-F12).
    branch_of(entry), when given (a backfill, BP.126 D6), names every line's branch
    instead, and git's current branch is never asked."""
    out, here = [], None
    for line, raw in zip(lines, data):
        branch = line[1].get("gitBranch")
        if branch_of is not None:
            branch = branch_of(line[1])
        elif branch == "HEAD":
            branch = ""
        elif not isinstance(branch, str) or branch == "":
            if here is None:
                here = current_branch(project)
            branch = here
        if out and out[-1][0] == branch and len(out[-1][2]) + len(raw) < SEGMENT_BYTES:
            out[-1][1].append(line)
            out[-1][2].extend(raw)
        else:
            out.append((branch, [line], bytearray(raw)))
    return [(branch, part, bytes(raw)) for branch, part, raw in out]


def captured(n, of):
    """What a send that stopped at segment n (from 0) of of has captured: the ones before it."""
    if n == 0:
        return "nothing was captured"
    return "the first %d of %d segments are captured, the rest are not" % (n, of)


# ---- Blueprint --------------------------------------------------------------

def request(url, body, headers, method="POST"):
    """(status, body): one request, given _request_s in all and never past _deadline; a
    request that has no answer by then is Unreachable, for the one reason late names
    whether the join or the socket's own timeout ends it first."""
    left = _deadline - time.monotonic()
    if left <= 0:
        raise TimedOut("the send's lifetime ran out")
    limit = min(_request_s, left)
    late = "the send's lifetime ran out" if limit < _request_s else "no answer in %gs" % limit
    got = []

    def call():
        req = urllib.request.Request(url, data=body, headers=headers, method=method)
        try:
            try:
                with urllib.request.urlopen(req, timeout=limit) as res:
                    got.append((res.status, res.read()))
            except urllib.error.HTTPError as e:
                got.append((e.code, e.read()))
        except (urllib.error.URLError, OSError, ValueError) as e:
            reason = getattr(e, "reason", e)
            got.append(TimedOut(late) if isinstance(reason, socket.timeout) else Unreachable(str(reason)))

    worker = threading.Thread(target=call, daemon=True)
    worker.start()
    worker.join(limit)
    if not got:
        raise TimedOut(late)
    if isinstance(got[0], Exception):
        raise got[0]
    return got[0]


def answer_of(raw):
    try:
        return json.loads(raw or b"{}")
    except ValueError:
        return {}


def post_json(host, token, path, obj):
    status, raw = request(host + path, json.dumps(obj).encode(), {
        "Content-Type": "application/json", "Accept": "application/json", "Authorization": "Bearer " + token})
    return status, answer_of(raw)


def get_rows(host, token, path, query):
    """(status, rows) of a read model's /api read."""
    status, raw = request(host + path + "?" + urllib.parse.urlencode(query), None, {
        "Accept": "application/json", "Authorization": "Bearer " + token}, method="GET")
    rows = answer_of(raw)
    return status, [r for r in rows if isinstance(r, dict)] if isinstance(rows, list) else None


def organisations(env, host, token, conversation, repository):
    """True when the repository is one of the organisation's, asked once a session; False
    when not; a string saying why Blueprint could not answer."""
    captured, status = organisations_asked(env, host, token, conversation, repository)
    if captured is None:
        return "Blueprint's CapturedRepositories answered %d; nothing was sent" % status
    return captured


def organisations_asked(env, host, token, conversation, repository):
    """(organisations' True or False, the status), or (None, the status) when Blueprint
    could not answer: the status, 200 when kept from earlier in the session."""
    path = os.path.join(state_dir(env), "sessions", slug(conversation) + ".json")
    try:
        with open(path, encoding="utf-8") as f:
            kept = json.load(f)
        if kept.get("repository") == repository and isinstance(kept.get("captured"), bool):
            return kept["captured"], 200
    except (OSError, ValueError, AttributeError):
        pass
    status, rows = get_rows(host, token, REPOSITORIES_PATH, {"repository": repository})
    if status != 200 or rows is None:
        return None, status
    captured = any(r.get("repository") == repository for r in rows)
    try:
        os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
        with open(path, "w", encoding="utf-8") as f:
            json.dump({"repository": repository, "captured": captured}, f)
    except OSError:
        pass
    return captured, status


def multipart(fields, data):
    boundary = uuid.uuid4().hex
    out = []
    for k, v in fields:
        out.append(('--%s\r\nContent-Disposition: form-data; name="%s"\r\n\r\n%s\r\n' % (boundary, k, v)).encode())
    out.append(('--%s\r\nContent-Disposition: form-data; name="file"; filename="segment.jsonl"\r\n'
                'Content-Type: text/plain\r\n\r\n' % boundary).encode())
    out.append(data)
    out.append(("\r\n--%s--\r\n" % boundary).encode())
    return b"".join(out), "multipart/form-data; boundary=" + boundary


def upload(host, token, data):
    """(object url, "") once the bytes are in the bucket, else ("", why)."""
    digest = hashlib.sha256(data).digest()
    status, grant = post_json(host, token, "/documents/upload-grant", {"sha": digest.hex(), "size": len(data), "type": "text/plain"})
    if status != 200 or not isinstance(grant, dict) or not isinstance(grant.get("fields"), dict) or not grant.get("url"):
        why = grant.get("error") if isinstance(grant, dict) and grant.get("error") else "answered %d" % status
        return "", "the upload was not granted (%s)" % why
    fields = [(str(k), str(v)) for k, v in grant["fields"].items()]
    names = {k for k, _ in fields}
    if "Content-Type" not in names:
        fields.append(("Content-Type", "text/plain"))
    if "x-amz-checksum-sha256" not in names:
        fields += [("x-amz-checksum-algorithm", "SHA256"), ("x-amz-checksum-sha256", base64.b64encode(digest).decode())]
    body, kind = multipart(fields, data)
    status, _ = request(grant["url"], body, {"Content-Type": kind})
    if not 200 <= status < 300:
        return "", "the store refused the upload (%d)" % status
    return str(grant.get("object_url", "")), ""


# ---- the capture --------------------------------------------------------------

def no_login():
    """The status line when no host was found: several sign-ins with none chosen is told
    apart from no sign-in at all, since the cure differs (name one, or sign out of the
    one no longer used)."""
    try:
        PV4.signed_in_host("")
    except PV4.Refused as refused:
        said = str(refused)
        if said.startswith("CONNECT_HOST_REQUIRED") and "signed in to " in said:
            hosts = said.split("signed in to ", 1)[1].split(";", 1)[0]
            return ("this laptop is signed in to several Blueprint hosts (%s) and this checkout names none: "
                    "set BLUEPRINT_HOST_URL, run /blueprint connect here, or `blueprint-pv4 logout --host <url>` "
                    "for one no longer used; nothing was sent" % hosts)
    except Exception:
        pass
    return "no Blueprint login on this laptop: run `blueprint-pv4 login --host <url>`; nothing was sent"


def no_token(host):
    return "no Blueprint sign-in for %s: run `blueprint-pv4 login --host %s`; nothing was sent" % (host, host)


def erased_line(conversation):
    return "Blueprint says %s was erased; nothing of it is prepared or sent again" % conversation


def capture(env, project, cwd, transcript, session_id):
    """(SENT, FAILED or SKIPPED, one line): what is new of the conversation, sent, one send
    of a conversation at a time, within the send's lifetime."""
    global _deadline, _request_s
    if any(d and DESIGN_RUN.search(d) for d in (project, cwd)):
        return SKIPPED, "a Blueprint design run (.blueprint-worktrees/) is not captured"
    if not transcript:
        transcript = find_transcript(env, project, session_id)
    if not transcript or not os.path.isfile(transcript):
        return FAILED, "no transcript of this conversation was found; nothing was sent"
    conversation = session_id or os.path.splitext(os.path.basename(transcript))[0]
    lifetime = PV4.seconds("BLUEPRINT_CAPTURE_LIFETIME_S", LIFETIME_S)
    _deadline, _request_s = time.monotonic() + lifetime, PV4.seconds("BLUEPRINT_CAPTURE_REQUEST_S", REQUEST_S)
    try:
        lock = lock_file(env, conversation)
    except OSError as e:
        return FAILED, "could not open the lock of %s (%s); nothing was sent" % (conversation, e)
    with lock:
        try:
            wait_for(lock, _deadline)
        except Busy:
            return FAILED, "another send of %s still held its lock after %gs; nothing was sent" % (conversation, lifetime)
        report = {"repository": "", "diverged": {}, "captured": None, "masked": 0}
        code, line = send_conversation(env, project, transcript, conversation, report)
        write_status(env, conversation, code, line, report)
        note_send(env, code, line, report)
        return code, line


def finish_started(env, project, cwd, transcript, session_id):
    """[one line per conversation] of SessionStart's second pass (design "The hook
    (plugin)"): each other conversation of the project's transcripts (the folder of
    transcript, else the project's) that the worker had started, its saved places holding
    a thread whose file now holds a whole line with a uuid past where its last read
    reached ("read", set when the read left nothing unsent; else the end of the line
    saved), captured: lines with no uuid written after it (cost-state, queue-operation)
    are nothing to send. A transcript with no saved place is never sent here: backfill
    is unit 7."""
    folder = os.path.realpath(os.path.dirname(transcript) if transcript else transcripts_folder(env, project))
    own = session_id or os.path.splitext(os.path.basename(transcript))[0]
    try:
        names = sorted(os.listdir(os.path.join(state_dir(env), "places")))
    except OSError:
        return []
    out = []
    for name in names:
        places = read_json(os.path.join(state_dir(env), "places", name)) if name.endswith(".json") else {}
        path = places.get("transcript")
        if not isinstance(path, str) or os.path.realpath(os.path.dirname(path)) != folder or places.get("erased") is True:
            continue
        conversation = os.path.splitext(os.path.basename(path))[0]
        files = dict([("", path)] + [(t, p) for t, _, p in threads(path)])
        saved = places.get("threads") if isinstance(places.get("threads"), dict) else {}
        try:
            longer = any(isinstance(p, dict) and isinstance(p.get("end"), int) and t in files
                         and unsent_after(files[t], p["read"] if isinstance(p.get("read"), int) else p["end"])
                         for t, p in saved.items())
        except OSError:
            longer = False
        if conversation != own and longer:
            out.append("%s: %s" % (conversation, capture(env, project, cwd, path, conversation)[1]))
    return out


def unsent_after(path, offset):
    """True when the file at path holds a whole line carrying a uuid past byte offset."""
    with open(path, "rb") as f:
        f.seek(offset)
        for raw in f.read().split(b"\n")[:-1]:
            try:
                entry = json.loads(raw.decode("utf-8"))
            except ValueError:
                continue
            if isinstance(entry, dict) and isinstance(entry.get("uuid"), str) and entry["uuid"]:
                return True
    return False


def send_conversation(env, project, transcript, conversation, report, backfill=None):
    """capture() under the conversation's lock: (SENT, FAILED or SKIPPED, one line). With
    backfill (Target's), a past session sent by blueprint-backfill.py: its places are the
    backfill's, and no Blueprint session the checkout is connected to today is named."""
    remote = origin(project)
    repository = repository_of(remote) if remote else ""
    report["repository"] = repository
    if not repository:
        return SKIPPED, "this clone has no origin remote; nothing was sent"
    host, about = target(env, project)
    if not host:
        return FAILED, no_login()
    token = token_of(env, host)
    if not token:
        return FAILED, no_token(host)
    places = load_places(env, conversation)
    if places.get("erased") is True:
        return SKIPPED, erased_line(conversation)
    if backfill is not None:
        places, about = backfill.places, ""
    places["transcript"] = transcript
    to = Target(env, project, host, token, repository, conversation, about, places, report, backfill)
    try:
        ours = organisations(env, host, token, conversation, repository)
        if isinstance(ours, str):
            return FAILED, ours
        report["captured"] = ours
        if not ours:
            return SKIPPED, "%s is not one of the organisation's repositories in Blueprint; nothing was sent" % repository
        stand = progress(to)
        if isinstance(stand, str):
            return FAILED, stand
        # The main thread, then each subagent's (fork CAH-1-F7): a thread of the same
        # conversation, its lines carrying the parent session's id, sent from its own file.
        code, line = SENT, ""
        todo = [("", "", transcript)] + threads(transcript)
        for i, (thread, kind, path) in enumerate(todo):
            try:
                got, said = send_thread(to, thread, kind, path, stand.get(thread, ""))
            except Unreachable as e:
                # Blueprint stopped answering: what was sent stays in the line, this
                # thread is named, and the threads after it wait for the next wake.
                got, said = FAILED, "Blueprint is unreachable at %s (%s); %s" % (
                    host, e.args[0], e.args[1] if len(e.args) > 1 else "nothing was captured")
                rest = len(todo) - i - 1
                if rest:
                    said += "; the %d thread%s after it %s not sent" % (rest, "" if rest == 1 else "s", "was" if rest == 1 else "were")
            code = FAILED if FAILED in (code, got) else code
            if not thread:
                line = said
            elif got == FAILED and "thread " + thread not in said:
                line += "; %s's thread %s: %s" % (conversation, thread, said)
            elif not said.startswith("nothing new"):
                line += "; " + said
            if said.startswith("Blueprint is unreachable"):
                break
    except Erased:
        # Fork CAH-1-F14: an erased conversation is not prepared or uploaded again.
        places["erased"] = True
        save_places(env, conversation, places)
        return SKIPPED, erased_line(conversation)
    except Unreachable as e:
        return FAILED, "Blueprint is unreachable at %s (%s); nothing was sent" % (host, e.args[0])
    return code, line


class Target:
    """Where one conversation's capture goes, and what it keeps on the way."""

    def __init__(self, env, project, host, token, repository, conversation, about, places, report, backfill=None):
        self.env, self.project, self.host, self.token = env, project, host, token
        self.repository, self.conversation, self.about = repository, conversation, about
        self.places, self.report = places, report
        # A backfill (blueprint-backfill.py, BP.126): its branch(entry) names each line's
        # branch, its save(places) keeps the places in its ledger, not in <state>/places/
        # (so finish_started never takes it for a live one), and every capture and skip
        # says backfilled. None for the live capture.
        self.backfill = backfill

    def save(self):
        if self.backfill is not None:
            self.backfill.save(self.places)
        else:
            save_places(self.env, self.conversation, self.places)

    def keep(self, thread, last, span):
        """The thread's saved place: Blueprint holds it through line last, at span in its file."""
        if last and span:
            self.places.setdefault("threads", {})[thread] = {"last": last, "at": span[0], "end": span[1]}
            self.save()

    def read_to(self, thread, offset):
        """The thread's saved place also says its file was read to offset with nothing left
        to send there (finish_started compares the file's size with it)."""
        place = self.places.get("threads", {}).get(thread)
        if isinstance(place, dict) and place.get("read") != offset:
            place["read"] = offset
            self.save()

    def lineage(self, path):
        """The conversation's lineage (lineage()), worked out once, from the first file that
        holds its lines, and kept in its saved places."""
        kept = self.places.get("lineage")
        if isinstance(kept, dict) and all(isinstance(kept.get(k), str) for k in ("follows", "follows_at", "through", "parent")):
            return kept
        got = lineage(self.env, path, self.conversation)
        if got is None:
            return {"follows": "", "follows_at": "", "through": "", "parent": ""}
        self.places["lineage"] = got
        self.save()
        return got


def progress_rows(to):
    """CaptureProgress's rows for the conversation, one per thread ({repository, conversation,
    thread, last, erased, backfilled}; an older server answers no backfilled), or a string
    saying why Blueprint could not answer; Erased when it says the conversation is erased."""
    status, rows = get_rows(to.host, to.token, PROGRESS_PATH, {"repository": to.repository, "conversation": to.conversation})
    if status != 200 or rows is None:
        return "Blueprint's CaptureProgress answered %d; nothing was sent" % status
    if any(r.get("erased") is True for r in rows):
        raise Erased()
    return rows


def progress(to):
    """{thread: the last line Blueprint holds of it} (CaptureProgress), or a string saying
    why Blueprint could not answer; Erased when it says the conversation is erased."""
    rows = progress_rows(to)
    if isinstance(rows, str):
        return rows
    return {(r.get("thread") or ""): str(r.get("last") or "") for r in rows}


def prepare(host, token, lines):
    """([("send", lines, their bytes) or ("skip", lines, why)] in file order, how many secrets
    were masked), or a string saying why the secret check could not run. Text the check
    refuses (Unprepared) is checked again line by line, TRIES times a line; a line it still
    refuses is skipped with the check's answer (fork CAH-1-F7)."""
    try:
        got = masked(host, token, lines)
        return got if isinstance(got, str) else ([("send", lines, got[0])], got[1])
    except Unprepared:
        pass
    runs, secrets = [], 0
    for line in lines:
        why = ""
        for _ in range(TRIES):
            try:
                got = masked(host, token, [(line[0], json.loads(line[0].decode("utf-8")))])
            except Unprepared as e:
                why = e.args[0]
                continue
            if isinstance(got, str):
                return got
            secrets += got[1]
            why = ""
            break
        kind, item = ("skip", why) if why else ("send", got[0][0])
        if runs and runs[-1][0] == kind:
            runs[-1][1].append(line)
            if kind == "send":
                runs[-1][2].append(item)
        else:
            runs.append((kind, [line], [item] if kind == "send" else item))
    return runs, secrets


def send_thread(to, thread, kind, path, after):
    """(SENT or FAILED, one line): what is new of one thread (the main one, "", or a
    subagent's, its agent id) after the line after, sent. A capture or skip Blueprint
    refuses has it asked once where the thread stands; when that is another line, the
    send starts again from it."""
    name = "%s's thread %s" % (to.conversation, thread) if thread else to.conversation
    asked = False
    # The main thread's first accepted capture names the conversation a /clear or fork
    # started it from (until then places hold no "linked"), and a fork's copied lines, of
    # the main thread and of a subagent's, are never sent (lineage; D23).
    lin = to.lineage(to.places.get("transcript") or path)
    while True:
        link = (lin["follows"], lin["follows_at"]) if not thread and to.places.get("linked") is not True else ("", "")
        if after:
            copied = frozenset()
        elif thread:
            copied = thread_copies(lin["parent"], thread, path)
        else:
            theirs = uuids_of(lin["parent"]) if lin["through"] and lin["parent"] else frozenset()
            started = fork_started(to.env, to.conversation) if lin["through"] and not lin["parent"] else None
            copied = copied_through(path, to.conversation, lin["through"], started, theirs)
        try:
            found = new_lines(path, to.conversation, after, to.places.get("threads", {}).get(thread), copied)
        except OSError as e:
            return FAILED, "could not read %s (%s); nothing was sent" % (name, e)
        if found is None:
            to.report["diverged"][thread] = after
            return FAILED, "Blueprint has captured %s through line %s, which the transcript does not hold; nothing was sent" % (
                name, after)
        lines, spans, here, reached = found
        to.keep(thread, after, here)
        if not lines:
            to.read_to(thread, reached)
            return SENT, "nothing new in %s" % name
        got = send_lines(to, thread, kind, name, lines, spans, after, link)
        if got[0] == SENT:
            to.read_to(thread, reached)
        if got[0] != REFUSED:
            return got
        if asked:
            return FAILED, got[1]
        asked = True
        stand = progress(to)
        if isinstance(stand, str):
            return FAILED, "%s; %s" % (got[1], stand)
        if stand.get(thread, "") == got[2]:
            return FAILED, got[1]
        after = stand.get(thread, "")


def send_lines(to, thread, kind, name, lines, spans, after, link=("", "")):
    """(SENT, line), (FAILED, line) or (REFUSED, line, the after Blueprint refused):
    lines (each at its span) sent after the line after, segment by segment, a stretch
    the secret check refuses, and a line over the upload bound, as SkipCapture. link,
    (follows, follows_at), goes on the first capture; "" leaves a field out."""
    at = {id(line): span for line, span in zip(lines, spans)}
    n, units = 0, []
    try:
        prepared = prepare(to.host, to.token, lines)
        if isinstance(prepared, str):
            return FAILED, prepared
        runs, secrets = prepared
        for run in oversized(runs, upload_bytes(to.env)):
            if run[0] == "skip":
                units.append(run)
            else:
                units += [("segment",) + part for part in segments(
                    to.project, run[1], run[2], to.backfill.branch if to.backfill is not None else None)]
        sent, skipped = 0, []
        for n, unit in enumerate(units):
            body = {"repository": to.repository, "conversation": to.conversation}
            if unit[0] == "skip":
                # SkipCapture's fields (blueprint-pv4 modules/conversations/module.yaml:242-256):
                # thread and after optional, left out when blank as a capture's are.
                part = unit[1]
                body.update({"last": part[-1][1]["uuid"], "lines": len(part), "reason": unit[2]})
                route = SKIP_PATH
            else:
                _, branch, part, raw = unit
                url, why = upload(to.host, to.token, raw)
                if why:
                    return FAILED, "%s; %s" % (why, captured(n, len(units)))
                # CaptureConversation's fields (blueprint-pv4 modules/conversations/module.yaml:221-241);
                # thread, agent_type, after and branch are optional there, and left out when blank: the
                # main thread, a subagent with no agent type, the thread's first segment, a segment on
                # no branch (which tracks none: the server records CaptureReachedBranch only for a
                # branch != "", capture_conversation_handle.go:54).
                body.update({"last": part[-1][1]["uuid"], "lines": len(part), "url": url,
                             "sha": hashlib.sha256(raw).hexdigest(), "size": len(raw)})
                if kind:
                    body["agent_type"] = kind
                if branch:
                    body["branch"] = branch
                if to.about:
                    body["session"] = to.about
                # follows (blueprint-pv4 modules/conversations/module.yaml, CaptureConversation)
                # names the conversation this one follows; follows_at, the shared contract of
                # D23, the last line of it this one holds, left out for the whole of it.
                if link[0]:
                    body["follows"] = link[0]
                if link[1]:
                    body["follows_at"] = link[1]
                route = CAPTURE_PATH
            if thread:
                body["thread"] = thread
            if after:
                body["after"] = after
            if to.backfill is not None:
                body["backfilled"] = True
            status, answer = post_json(to.host, to.token, route, body)
            if not 200 <= status < 300:
                said = answer.get("message") or answer.get("error") if isinstance(answer, dict) else ""
                what = "SkipCapture" if route == SKIP_PATH else "CaptureConversation"
                return REFUSED, "%s was refused (%s); %s" % (what, said or status, captured(n, len(units))), after
            after = body["last"]
            if route == CAPTURE_PATH:
                link = ("", "")
                if not thread:
                    to.places["linked"] = True
            to.keep(thread, after, at[id(part[-1])])
            if route == CAPTURE_PATH and not thread:
                forget_fork(to.env, to.conversation)
            if unit[0] == "skip":
                skipped.append("%d line%s skipped (%s)" % (len(part), "" if len(part) == 1 else "s", unit[2]))
            else:
                sent += len(part)
        to.report["masked"] += secrets
        return SENT, "sent %d lines of %s to Blueprint's capture of %s; %s%d secret%s masked" % (
            sent, name, to.repository, "".join(s + "; " for s in skipped), secrets, "" if secrets == 1 else "s")
    except Unreachable as e:
        # n is the segment it stopped at: the ones before it are captured.
        raise Unreachable(e.args[0], captured(n, len(units)))


def main(argv, env):
    if argv[:1] != ["send"]:
        print("usage: blueprint-send [--transcript PATH | --session-id ID]", file=sys.stderr)
        return 2
    opts, args = {}, argv[1:]
    while args:
        a = args.pop(0)
        if a in ("--transcript", "--session-id") and args:
            opts[a] = args.pop(0)
        else:
            print("blueprint-send: unknown argument %s" % a, file=sys.stderr)
            return 2
    project = env.get("CLAUDE_PROJECT_DIR") or os.getcwd()
    transcript = opts.get("--transcript", "") or find_transcript(env, project, opts.get("--session-id", ""))
    code, line = capture(env, project, "", transcript, opts.get("--session-id", ""))
    print("blueprint-send: " + line)
    conversation = opts.get("--session-id", "") or os.path.splitext(os.path.basename(transcript))[0]
    print("blueprint-send: status: " + status_line(env, project, conversation))
    return 0 if code == SENT else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:], dict(os.environ)))
