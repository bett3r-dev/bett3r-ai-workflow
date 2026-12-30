#!/usr/bin/env python3
"""A conversation's sidekick session: the local files, and the session's id.

  blueprint-sidekick.py hook    hooks/blueprint-sidekick.sh, on SessionStart and
                                UserPromptSubmit: the event on stdin, nothing printed

A sidekick session follows one Claude Code conversation (blueprint-pv4
docs/prs/2026-12-30-blueprint-follows-claude-code/contract.md, sections 1 and 7). Two files,
under the capture's <state> ($XDG_STATE_HOME/blueprint/capture, else ~/.local/state/...),
owner-only, each written whole by rename:

  sessions/<Claude Code's pid>.json   {conversation, transcript, cwd, at}: the conversation
      that Claude Code is in now. The hook writes it; bin/blueprint-mcp, its child, reads
      it. The folder also holds the capture's <conversation>.json files, never touched here.
  sidekick/<conversation>.json        {host, repository, sessionId, name, connectedAt,
      printed, rules, touching, commit, discarded}: the sidekick session the conversation
      has. bin/blueprint-mcp writes it when it starts or finds one; the hook hands it on to
      the conversation a /clear or a fork puts in the same Claude Code, since a conversation
      that follows another continues its session.

Nothing is written for a subagent or in one of Blueprint's own worktrees. At SessionStart
the files of Claude Codes that are gone are removed.
"""

import datetime
import hashlib
import importlib.machinery
import importlib.util
import json
import os
import sys
import uuid

HERE = os.path.dirname(os.path.abspath(__file__))
# pv4 dispatch.KeyID's namespace; the plugin and Blueprint derive the same id (section 1).
KEY_NAMESPACE = bytes.fromhex("8f3c5e0a6b2d4f719a14c27e05d8934b")
KEY_NAME = "ConversationSession"
LINEAGE_MAX = 50  # conversations back: no chain of /clear is that long, a loop would be


def _capture():
    """hooks/blueprint-capture.py as a module: its state folder, write by rename and lineage."""
    sys.dont_write_bytecode = True
    loader = importlib.machinery.SourceFileLoader("blueprint_capture", os.path.join(HERE, "blueprint-capture.py"))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader("blueprint_capture", loader))
    loader.exec_module(module)
    return module


CAPTURE = _capture()


def now():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


# ---- the id -----------------------------------------------------------------------

def key_id(*values):
    """pv4's dispatch.KeyID: a version 5 uuid over each value as "<byte length>:<value>;"."""
    digest = hashlib.sha1(KEY_NAMESPACE)
    for value in values:
        raw = value.encode("utf-8")
        digest.update(b"%d:%s;" % (len(raw), raw))
    return str(uuid.UUID(bytes=digest.digest()[:16], version=5))


def session_id(repository, conversation, n):
    """The id of the conversation's nth sidekick session in repository, n from 1."""
    return key_id(KEY_NAME, repository, conversation, *([str(n)] if n > 1 else []))


# ---- which conversation a Claude Code is in ---------------------------------------

def session_path(env, pid):
    return os.path.join(CAPTURE.state_dir(env), "sessions", "%d.json" % int(pid))


def current(env, pid):
    """{conversation, transcript, cwd, at} of the Claude Code at pid, or {}."""
    if not str(pid or "").isdigit():
        return {}
    record = CAPTURE.read_json(session_path(env, pid))
    return record if isinstance(record.get("conversation"), str) and record["conversation"] else {}


def ancestors(env, record):
    """The conversations record's conversation follows (a /clear, a fork), nearest first."""
    conversation, path = record["conversation"], record.get("transcript")
    seen = {conversation}
    while isinstance(path, str) and path and len(seen) < LINEAGE_MAX:
        line = CAPTURE.lineage(env, path, conversation)
        parent = line["follows"] if line else ""
        if not parent or parent in seen:
            return
        seen.add(parent)
        yield parent
        conversation, path = parent, CAPTURE.parent_transcript(env, os.path.dirname(path), parent)


# ---- the conversation's sidekick --------------------------------------------------

def sidekick_path(env, conversation):
    return os.path.join(CAPTURE.state_dir(env), "sidekick", CAPTURE.slug(conversation) + ".json")


def read_sidekick(env, conversation):
    """The conversation's record, or {} when it has none."""
    record = CAPTURE.read_json(sidekick_path(env, conversation))
    return record if isinstance(record.get("sessionId"), str) and record["sessionId"] else {}


def write_sidekick(env, conversation, record):
    CAPTURE.write_json(sidekick_path(env, conversation), record)


def keep_sidekick(env, conversation, host, repository, session, name, before=""):
    """The conversation's record says it is on session. What was already printed for that
    session is kept, from this conversation's record or from before's, the one it follows."""
    record = next((r for r in (read_sidekick(env, c) for c in (conversation, before) if c)
                   if r.get("sessionId") == session), None)
    if record is None:
        record = {"connectedAt": now(), "printed": {}, "rules": [], "touching": [], "commit": ""}
    record.update({"host": host, "repository": repository, "sessionId": session, "name": name, "discarded": False})
    write_sidekick(env, conversation, record)


def discard_sidekick(env, conversation, session):
    """Marks the conversation's record discarded, when it is on session."""
    record = read_sidekick(env, conversation)
    if record.get("sessionId") == session:
        write_sidekick(env, conversation, dict(record, discarded=True))


# ---- the hook ---------------------------------------------------------------------

def alive(pid):
    try:
        os.kill(pid, 0)
    except PermissionError:
        return True
    except OSError:
        return False
    return True


def sweep(env):
    """Removes sessions/<pid>.json of each Claude Code that is gone."""
    if os.name == "nt":  # os.kill(pid, 0) ends the process there
        return
    folder = os.path.join(CAPTURE.state_dir(env), "sessions")
    for name in os.listdir(folder):
        pid, ext = os.path.splitext(name)
        if ext == ".json" and pid.isdigit() and not alive(int(pid)):
            try:
                os.unlink(os.path.join(folder, name))
            except OSError:
                pass


def hook(env, payload):
    def text(key):
        return payload[key] if isinstance(payload.get(key), str) else ""

    conversation, cwd, pid = text("session_id"), text("cwd"), env.get("CLAUDE_PID") or ""
    project = env.get("CLAUDE_PROJECT_DIR") or cwd
    if not conversation or not pid.isdigit() or payload.get("agent_id"):
        return
    if any(CAPTURE.DESIGN_RUN.search(d.replace(os.sep, "/") + "/") for d in (project, cwd) if d):
        return
    before = current(env, pid).get("conversation")
    CAPTURE.write_json(session_path(env, pid), {
        "conversation": conversation, "transcript": text("transcript_path"), "cwd": cwd, "at": now()})
    if payload.get("hook_event_name") != "SessionStart":
        return
    if text("source") in ("clear", "fork") and before and before != conversation and not read_sidekick(env, conversation):
        record = read_sidekick(env, before)
        if record and not record.get("discarded"):
            write_sidekick(env, conversation, record)
    sweep(env)


def main(argv, env):
    try:
        if argv == ["hook"]:
            payload = json.loads(sys.stdin.read() or "{}")
            if isinstance(payload, dict):
                hook(env, payload)
    except Exception:  # a hook never blocks work and has nobody to tell
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:], dict(os.environ)))
