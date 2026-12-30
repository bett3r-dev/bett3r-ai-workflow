#!/usr/bin/env python3
"""Backfill of past local conversations (BP.126, unit 7's first half): the look.

  blueprint-backfill.py look [--json]     bin/blueprint-backfill: what this machine holds
  blueprint-backfill.py look --send [--session ID ...]   bin/blueprint-backfill --send: send them

The look only reads. Every Claude Code session on this machine (each <projects>/<folder>/<session
id>.jsonl under $CLAUDE_CONFIG_DIR/projects, else ~/.claude/projects, the folder
blueprint-capture.py's transcripts_folder names, with its subagents' files beside it) is
listed with its repository, its branches, its sizes and its state, grouped by repository
and branch; --json prints one JSON object per session instead. Nothing is sent and
nothing is written.

How a session is tied (design "How a session is tied to a repository and a branch"):

- Repository (D5): the cwd of its first line, when that folder still exists inside a git
  work tree, named by blueprint-pv4's project_of, as the live capture does; else the
  session is "folder gone", "no repository" or "turned off".
- Branch, per line (D6, D7): the line's own gitBranch when it names one; "HEAD" (a
  detached HEAD) and a missing one name none. A session whose lines, its subagents' too,
  name none at all takes the last branch its /clear predecessor named (derived-from, via
  clear), when that transcript is on this machine, through the predecessor's own
  predecessor when it named none either; else it is on no branch. Never git's current
  branch: that is today's, not the session's.

Its state (D11), the first that holds:

  design run              its folder is one of Blueprint's own worktrees (DESIGN_RUN)
  erased                  its saved place says so, or Blueprint does (CaptureProgress)
  folder gone             its first line's folder is no longer there (a ledger too, D5)
  no repository           that folder is no git work tree, or has no origin nor project
  turned off              the person turned Blueprint off there (blueprint-pv4 off)
  captured live           the hook has a saved place of it (<state>/places/; it beats a
                          ledger: --send keeps its places in the ledger)
  held by Blueprint       Blueprint holds lines of it (CaptureProgress), no ledger says
                          Blueprint held nothing of it when its backfill started (fresh),
                          and CaptureProgress does not say its capture was backfilled
                          (an older server's answer carries no backfilled)
  backfilled              a backfill sent it whole: its ledger says done, and no file of it
                          holds a line past what the backfill read (unsent); or, with no
                          ledger trusted, CaptureProgress says its capture was backfilled
                          (a backfill whose ledger is gone, BP.151)
  not the organisation's  Blueprint's CapturedRepositories does not list its repository
  still open              its transcript was written in the last OPEN_S seconds (a
                          ledger notwithstanding; --send checks it again under the lock)
  backfilling             a backfill started it: <state>/backfill/<conversation>.json
  unreadable              its transcript cannot be read
  to send                 the rest; on no branch when no line of it names one (OQ-331)

Blueprint is asked only with a login (blueprint-capture.py's target and token_of):
CapturedRepositories once per repository for the run, CaptureProgress once per session
of the organisation's repositories that this machine cannot place itself. Without one,
or with Blueprint unreachable or failing, the states are this machine's and a line says
so. BLUEPRINT_CAPTURE=off changes nothing here and adds a line that --send sends nothing
while capture is off (D3).

sessions(env) is the list the look prints, oldest first; a send walks the same list,
taking each line's branch from branch_of(entry, record["inherited"]).

--send (design "Key flow", D11, D12) sends the sessions to send or backfilling (SENDABLE),
only those --session names when it is given (and then looks at those alone), oldest first, a session's /clear predecessor
before it, one at a time, each under the conversation's lock the hook takes. Before a
session's first capture or skip is accepted its ledger is written ({conversation,
started_at, repository, fresh, done: false}, the places the send keeps beside them); once
every thread is sent through its last line, done is true, with each file's size. Each goes through the capture's own path (send_conversation:
the organisation check, CaptureProgress, the secret check and masking, the upload, the
per-thread capture and skip, a refusal asking once where the thread stands, the /clear
link on the first capture) with a Backfill as its Target's backfill: every capture and
skip says backfilled, each line's branch is branch_of's, never git's current branch, and
no Blueprint session of today's checkout is named. A run stopped half way resumes where
Blueprint stands (CaptureProgress). It prints one line per session (sent, failed and why,
skipped and why) and the count; exit 0 when none failed, else 1. BLUEPRINT_CAPTURE=off,
or no login, sends nothing, says why and exits 1 (D3).
"""

import importlib.machinery
import importlib.util
import json
import os
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
OPEN_S = 600  # a transcript written in the last 10 minutes is still open (D11)
# A session's send may run this long (BLUEPRINT_CAPTURE_LIFETIME_S overrides it): a past
# session can be far larger than one turn's lines, which the hook's LIFETIME_S bounds.
BACKFILL_LIFETIME_S = 3600.0
# The states a send takes (D11): the rest are listed and never sent.
SENDABLE = ("to send", "backfilling")
NOT_SENT = (("folder gone", "%d session%s in folders that are gone", "%d in folders that are gone"),
            ("no repository", "%d session%s in folders with no repository", "%d in folders with no repository"),
            ("turned off", "%d session%s in folders where Blueprint is off", "%d in folders where Blueprint is off"),
            ("not the organisation's", "%d session%s not the organisation's", "%d not the organisation's"),
            ("still open", "%d session%s still open", "%d still open"),
            ("design run", "%d design run%s", "%d design run%s"),
            ("unreadable", "%d session%s unreadable", "%d unreadable"))
FIELDS = ("conversation", "repository", "folder", "state", "branches", "no_branch", "bytes", "subagents",
          "first_at", "last_at", "follows", "lines")
LOGIN = "\x60blueprint-pv4 login --host <url>\x60"
# A transcript listed, then removed before it was read (Claude Code removes sessions all
# the time): no session of this machine any more, so it is left out of the look and counted.
GONE = "gone"


def capture_module():
    """hooks/blueprint-capture.py as a module (no bytecode written)."""
    sys.dont_write_bytecode = True
    loader = importlib.machinery.SourceFileLoader("blueprint_capture", os.path.join(HERE, "blueprint-capture.py"))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader("blueprint_capture", loader))
    loader.exec_module(module)
    return module


C = capture_module()


# ---- what this machine holds ----------------------------------------------------

def projects_root(env):
    """Claude Code's projects folder: the parent of transcripts_folder's."""
    return os.path.dirname(C.transcripts_folder(env, "/"))


def transcripts(env):
    """Every session transcript on this machine: <projects>/<folder>/<session>.jsonl."""
    root = projects_root(env)
    out = []
    try:
        folders = sorted(os.listdir(root))
    except OSError:
        return []
    for folder in folders:
        try:
            names = sorted(os.listdir(os.path.join(root, folder)))
        except OSError:
            continue
        out += [os.path.join(root, folder, n) for n in names
                if n.endswith(".jsonl") and os.path.isfile(os.path.join(root, folder, n))]
    return out


def named(entry):
    """The branch a transcript line names: its gitBranch, "" for HEAD or none."""
    branch = entry.get("gitBranch")
    return branch if isinstance(branch, str) and branch and branch != "HEAD" else ""


def branch_of(entry, inherited):
    """The branch a line is sent on (D6): the one it names, else inherited (the /clear
    predecessor's, for a session naming none at all, else ""). Never git's current one."""
    return named(entry) or inherited


def summary(path, conversation):
    """What the look needs of one file, read line by line and never held whole (a session
    can be hundreds of MB): {"names": the branches its lines name, in the order they first
    come; "last": the one named last in file order, and "last_at" that line's timestamp;
    "cwd": the first line's; "first", "last_stamp": the earliest and latest (epoch,
    timestamp); "lines": how many; "froms": the derived-from entries [{id, via}]}. Only the
    lines that carry a uuid and the conversation's sessionId count (what a capture sends).
    GONE when the file is no longer there (Claude Code removed it after it was listed),
    None when it is there and cannot be read."""
    out = {"names": [], "last": "", "last_at": None, "cwd": None, "first": None, "last_stamp": None, "lines": 0,
           "froms": []}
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
                    out["froms"] += [s for s in entry["sessions"] if isinstance(s, dict) and isinstance(s.get("id"), str)
                                     and s["id"] and s["id"] != conversation]
                    continue
                if not (isinstance(entry.get("uuid"), str) and entry["uuid"] and entry.get("sessionId") == conversation):
                    continue
                out["lines"] += 1
                at = C.epoch(entry.get("timestamp"))
                name = named(entry)
                if name:
                    if name not in out["names"]:
                        out["names"].append(name)
                    out["last"], out["last_at"] = name, at
                if out["cwd"] is None and isinstance(entry.get("cwd"), str):
                    out["cwd"] = entry["cwd"]
                if at is not None:
                    stamp = (at, entry["timestamp"])
                    out["first"] = stamp if out["first"] is None or stamp < out["first"] else out["first"]
                    out["last_stamp"] = stamp if out["last_stamp"] is None or stamp > out["last_stamp"] else out["last_stamp"]
    except FileNotFoundError:
        return GONE
    except OSError:
        return None
    return out


def predecessor_branch(env, path, conversation, seen=None, froms=None):
    """The last branch named by the conversation's /clear predecessor whose transcript is on
    this machine (C.parent_transcript: beside it, else in any project folder), through its
    own predecessor when it named none; a predecessor that leads to none is passed over for
    the next clear entry; "" when none leads to one. froms: the conversation's derived-from
    entries, when already read."""
    seen = (seen or set()) | {conversation}
    if froms is None:
        got = summary(path, conversation)
        froms = got["froms"] if isinstance(got, dict) else []
    for s in froms:
        if s.get("via") != "clear" or s["id"] in seen:
            continue
        found = C.parent_transcript(env, os.path.dirname(path), s["id"])
        if not found:
            continue
        theirs = summary(found, s["id"])
        if not isinstance(theirs, dict):
            continue
        branch = theirs["last"] or predecessor_branch(env, found, s["id"], seen | {s["id"]}, theirs["froms"])
        if branch:
            return branch
    return ""


_work_trees = {}


def repository_at(folder):
    """(repository, why not): the project the folder is of (project_of), or "" and "folder
    gone", "no repository" (D5) or "turned off"."""
    if folder in _work_trees:
        return _work_trees[folder]
    if not folder or not os.path.isdir(folder):
        got = ("", "folder gone" if folder else "no repository")
    else:
        try:
            out = subprocess.run(["git", "-C", folder, "rev-parse", "--is-inside-work-tree"], capture_output=True,
                                 text=True, check=False, timeout=C.TIMEOUT)
            inside = out.returncode == 0 and out.stdout.strip() == "true"
        except (OSError, subprocess.SubprocessError):
            inside = False
        repository = C.project_of(folder) if inside else ""
        got = (repository, "" if repository else "no repository")
        if repository and C.turned_off(folder):
            got = ("", "turned off")
    _work_trees[folder] = got
    return got


def look_at(env, path, now):
    """One session's record from this machine alone, or None when its file holds no line of
    its own: the public FIELDS, and transcript, threads ([(thread, agent type, path)] of
    its subagents), inherited (the branch a line naming none takes), branch (the one its
    last attributed line is on, where the look counts it) and open. A transcript that
    cannot be read is "unreadable"; one gone since it was listed is GONE (not listed)."""
    conversation = os.path.splitext(os.path.basename(path))[0]
    main = summary(path, conversation)
    if main is None or main is GONE:
        return main if main is GONE else unreadable(path, conversation)
    subs = C.threads(path)
    parts = [main] + [p for p in (summary(sp, conversation) for _, _, sp in subs) if isinstance(p, dict)]
    if not sum(p["lines"] for p in parts):
        return None
    folder = next((p["cwd"] for p in parts if p["cwd"] is not None), "")
    names = []
    for p in parts:
        names += [n for n in p["names"] if n not in names]
    inherited = "" if names else predecessor_branch(env, path, conversation, froms=main["froms"])
    branches = names or ([inherited] if inherited else [])
    if main["lines"] and (main["last"] or inherited):
        last_named = main["last"] or inherited
    else:
        # No main line names one: the branch a subagent named last in time.
        named_subs = [(p["last_at"] if p["last_at"] is not None else float("-inf"), k, p["last"])
                      for k, p in enumerate(parts[1:]) if p["last"]]
        last_named = max(named_subs)[2] if named_subs else (branches[-1] if branches else "")
    firsts = [p["first"] for p in parts if p["first"]]
    lasts = [p["last_stamp"] for p in parts if p["last_stamp"]]
    files = [path] + [p for _, _, p in subs]
    sizes, mtimes = [], []
    for p in files:
        try:
            st = os.stat(p)
        except OSError:
            continue
        sizes.append(st.st_size)
        mtimes.append(st.st_mtime)
    record_open = bool(mtimes) and now - max(mtimes) < OPEN_S
    follows = ""
    if main["froms"]:
        lin = C.lineage(env, path, conversation)
        follows = lin["follows"] if lin else ""
    record = {
        "conversation": conversation, "repository": "", "folder": folder, "state": "", "branches": branches,
        "no_branch": not branches, "bytes": sum(sizes), "subagents": len(subs),
        "first_at": min(firsts)[1] if firsts else "", "last_at": max(lasts)[1] if lasts else "",
        "follows": follows, "lines": sum(p["lines"] for p in parts),
        "transcript": path, "threads": subs, "inherited": inherited, "branch": last_named,
        "open": record_open, "checked": False,
    }
    record["state"] = local_state(env, record)
    return record


def unreadable(path, conversation):
    """The record of a transcript this machine cannot read: listed, counted, never sent."""
    try:
        size = os.stat(path).st_size
    except OSError:
        size = 0
    return {"conversation": conversation, "repository": "", "folder": "", "state": "unreadable", "branches": [],
            "no_branch": True, "bytes": size, "subagents": 0, "first_at": "", "last_at": "", "follows": "",
            "lines": 0, "transcript": path, "threads": [], "inherited": "", "branch": "", "open": False,
            "checked": False}


def ledger_path(env, conversation):
    """<state>/backfill/<conversation>.json: a backfill started the session (--send writes it)."""
    return os.path.join(C.state_dir(env), "backfill", C.slug(conversation) + ".json")


def local_state(env, record):
    """The state this machine settles alone, else "" (Blueprint's to say, or to send). A
    live place beats a ledger (the hook owns the session, D11: --send keeps its places in
    the ledger, never in places/), and a gone folder or no repository beats both (D5)."""
    conversation = record["conversation"]
    if record["folder"] and C.DESIGN_RUN.search(record["folder"]):
        return "design run"
    record["repository"], why = repository_at(record["folder"])
    places = C.load_places(env, conversation)
    if places.get("erased") is True:
        return "erased"
    if why:
        return why
    if places:
        return "captured live"
    if os.path.isfile(ledger_path(env, conversation)):
        ledger = C.read_json(ledger_path(env, conversation))
        if ledger.get("done") is True and not unsent(record, ledger):
            return "backfilled"
        record["ledger"] = True
        # Trusted over Blueprint's rows only when it says Blueprint held nothing of the
        # session when the backfill started (the rows are then the backfill's own).
        record["fresh"] = ledger.get("fresh") is True
        return ""
    return ""


def is_open(transcript, now):
    """True when the transcript or a subagent's file beside it was written in the last OPEN_S."""
    mtimes = []
    for p in [transcript] + [p for _, _, p in C.threads(transcript)]:
        try:
            mtimes.append(os.stat(p).st_mtime)
        except OSError:
            continue
    return bool(mtimes) and now - max(mtimes) < OPEN_S


def unsent(record, ledger):
    """True when a file of the session holds a line with a uuid past what the backfill read
    (C.unsent_after): each thread from its place's "read" (else its "end"), a thread with no
    place from the size the ledger kept of it at done, a thread the ledger never saw from 0."""
    saved = ledger.get("places", {}).get("threads", {}) if isinstance(ledger.get("places"), dict) else {}
    saved = saved if isinstance(saved, dict) else {}
    sizes = ledger.get("sizes") if isinstance(ledger.get("sizes"), dict) else {}
    for thread, path in [("", record["transcript"])] + [(t, p) for t, _, p in record["threads"]]:
        place = saved.get(thread) if isinstance(saved.get(thread), dict) else {}
        offset = next((v for v in (place.get("read"), place.get("end"), sizes.get(thread)) if isinstance(v, int)), 0)
        try:
            if C.unsent_after(path, offset):
                return True
        except OSError:
            continue
    return False


# ---- what Blueprint says ----------------------------------------------------------

class Blueprint:
    """Blueprint as the look asks it: per host its token, CapturedRepositories once per
    repository for the run, and what went wrong (notes), each said once."""

    def __init__(self, env):
        self.env, self.tokens, self.ours, self.notes, self.down = env, {}, {}, [], set()
        self.signed_in = False

    def note(self, line):
        if line not in self.notes:
            self.notes.append(line)

    def login(self, folder):
        """(host, token) for the session's folder (C.target: the connect record of its clone,
        else the one host signed in to), or ("", "")."""
        host, _ = C.target(self.env, folder if folder and os.path.isdir(folder) else C.home(self.env))
        if not host:
            return "", ""
        if host not in self.tokens:
            self.tokens[host] = C.token_of(self.env, host)
        if self.tokens[host]:
            self.signed_in = True
        return (host, self.tokens[host]) if self.tokens[host] and host not in self.down else ("", "")

    def organisations(self, host, token, repository):
        """True or False, or None when Blueprint could not answer."""
        key = (host, repository)
        if key not in self.ours:
            try:
                status, rows = C.get_rows(host, token, C.REPOSITORIES_PATH, {"repository": repository})
            except C.Unreachable as e:
                self.unreachable(host, e)
                return None
            if status != 200 or rows is None:
                self.note("Blueprint's CapturedRepositories answered %d for %s: its sessions' states are this "
                          "machine's" % (status, repository))
                self.ours[key] = None
            else:
                self.ours[key] = any(r.get("repository") == repository for r in rows)
        return self.ours[key]

    def progress(self, host, token, record):
        """({thread: last line} Blueprint holds of the session, whether its capture was
        backfilled: CaptureProgress's backfilled, the Conversation's mark set by its first
        capture or skip, False from an older server that does not answer it), "erased", or
        None."""
        to = C.Target(self.env, record["folder"], host, token, record["repository"], record["conversation"], "", {},
                      {"repository": record["repository"], "diverged": {}, "captured": None, "masked": 0})
        try:
            rows = C.progress_rows(to)
        except C.Erased:
            return "erased"
        except C.Unreachable as e:
            self.unreachable(host, e)
            return None
        if isinstance(rows, str):
            self.note(rows.replace("; nothing was sent", ": what it holds was not checked, the states are this "
                                    "machine's"))
            return None
        return ({(r.get("thread") or ""): str(r.get("last") or "") for r in rows},
                any(r.get("backfilled") is True for r in rows))

    def unreachable(self, host, e):
        self.down.add(host)
        self.note("Blueprint is unreachable at %s (%s): the states are this machine's" % (host, e.args[0]))


def check(blueprint, record):
    """The record's state, Blueprint asked what this machine cannot settle."""
    if record["state"]:
        return
    ledger = record.get("ledger") is True
    trusted = ledger and record.get("fresh") is True
    host, token = blueprint.login(record["folder"]) if record["repository"] else ("", "")
    if host:
        ours = blueprint.organisations(host, token, record["repository"])
        if ours is False:
            record["state"], record["checked"] = "not the organisation's", True
            return
        answer = blueprint.progress(host, token, record) if ours else None
        record["checked"] = answer is not None
        if answer == "erased":
            record["state"] = "erased"
            return
        stand, backfilled = answer or ({}, False)
        record["held"] = bool(stand)
        if stand and not trusted:
            # Blueprint holds lines of it and no backfill that found it empty started it: a
            # backfill whose ledger is gone (or not trusted) when Blueprint says its capture
            # was backfilled (BP.151), else captured live elsewhere (an older server, which
            # does not say who, lands here too).
            record["state"] = "backfilled" if backfilled else "held by Blueprint"
            return
    if record["open"]:
        record["state"] = "still open"
    elif ledger:
        record["state"] = "backfilling"
    else:
        record["state"] = "to send"


def sessions(env, blueprint=None, only=()):
    """(every session on this machine with its state, oldest first, so a /clear predecessor
    comes before its successor (D12); the Blueprint that was asked). With only, the
    sessions of those ids alone: a /clear predecessor is read where a successor needs it
    (its branch, follows), and no other transcript is read. A transcript removed between
    its listing and its reading is left out, and a note counts it."""
    C._request_s = C.PV4.seconds("BLUEPRINT_CAPTURE_REQUEST_S", C.REQUEST_S)
    now = time.time()
    blueprint = blueprint or Blueprint(env)
    paths = transcripts(env)
    if only:
        paths = [p for p in paths if os.path.splitext(os.path.basename(p))[0] in only]
    looked = [look_at(env, p, now) for p in paths]
    gone = sum(r is GONE for r in looked)
    if gone:
        blueprint.note("%s removed while the look ran: not listed" % plural(gone, "session"))
    out = [r for r in looked if r and r is not GONE]
    for record in out:
        check(blueprint, record)
    if not blueprint.signed_in:
        # Every session placed here asks Blueprint nothing: whether there is a login is
        # still this machine's to say (no request is made).
        for folder in [""] + sorted({r["folder"] for r in out if r["repository"]}):
            blueprint.login(folder)
    out.sort(key=lambda r: (C.epoch(r["first_at"]) or 0, r["conversation"]))
    return out, blueprint


# ---- the look ------------------------------------------------------------------------

def mb(n):
    return "%.1f MB" % (n / 1e6)


def plural(n, word):
    return "%d %s%s" % (n, word, "" if n == 1 else "s")


def look(records, blueprint, env):
    """The look's lines (design "What it shows before sending")."""
    out = ['blueprint-backfill: what this machine holds (nothing sent; --send sends the sessions marked "to send")']
    by_repo = {}
    for r in records:
        if r["repository"] and r["state"] in SENDABLE + ("captured live", "held by Blueprint", "backfilled", "erased"):
            by_repo.setdefault(r["repository"], []).append(r)
    for repository in sorted(by_repo):
        out.append(repository)
        rows = {}
        for r in by_repo[repository]:
            if r["state"] in SENDABLE:
                rows.setdefault((r["branch"], r["state"]), []).append(r)
        width = max([len(b or "(no branch)") for b, _ in rows] + [13])
        for branch, state in sorted(rows, key=lambda k: (k[0] == "", k[0], k[1] != "to send")):
            group = rows[(branch, state)]
            subs = sum(r["subagents"] for r in group)
            said = state if branch else state + ", on no branch"
            if state == "backfilling":
                said += " (--send resumes it)"
            out.append("  %-*s  %-12s  %-12s  %8s   %s" % (width, branch or "(no branch)", plural(len(group), "session"),
                                                          plural(subs, "subagent") if subs else "",
                                                          mb(sum(r["bytes"] for r in group)), said))
        live = sum(r["state"] == "captured live" for r in by_repo[repository])
        theirs = sum(r["state"] == "held by Blueprint" for r in by_repo[repository])
        erased = sum(r["state"] == "erased" for r in by_repo[repository])
        done = sum(r["state"] == "backfilled" for r in by_repo[repository])
        held = []
        for n, what in ((live, "captured live"), (theirs, "held by Blueprint"), (done, "backfilled"), (erased, "erased")):
            if n:
                lead = plural(n, "session") if not held and what in ("captured live", "held by Blueprint") else str(n)
                held.append("%s %s" % (lead, what))
        if held:
            out.append("  " + ", ".join(held))
    parts = []
    for state, first, then in NOT_SENT:
        n = sum(r["state"] == state for r in records)
        if n:
            fmt = then if parts else first
            parts.append(fmt % ((n, "" if n == 1 else "s") if fmt.count("%") == 2 else (n,)))
    if parts:
        out.append("Not sent: " + ", ".join(parts))
    todo = [r for r in records if r["state"] in SENDABLE]
    resume = sum(r["state"] == "backfilling" for r in todo)
    out.append("To send: %s%s, %s. Blueprint stores, masks and indexes them; nothing is read by the reader until a "
               "branch gets new work or a pull request." % (
                   plural(len(todo), "session"),
                   " (%d resume%s a backfill)" % (resume, "s" if resume == 1 else "") if resume else "",
                   mb(sum(r["bytes"] for r in todo))))
    if not blueprint.signed_in:
        out.append("Not signed in to Blueprint: which repositories are the organisation's and what Blueprint already "
                   "holds were not checked; run " + LOGIN)
    out += blueprint.notes
    if capture_off(env):
        out.append("BLUEPRINT_CAPTURE=off: --send will send nothing while capture is off")
    return out


# ---- the send ---------------------------------------------------------------------------

class Backfill:
    """A session's backfill, as its capture's Target sees it (Target.backfill): branch(entry)
    names each line's branch (branch_of, D6), places are kept in the ledger
    (<state>/backfill/<conversation>.json) and never in <state>/places/, which is the live
    hook's."""

    def __init__(self, env, record):
        self.path = ledger_path(env, record["conversation"])
        self.inherited = record["inherited"]
        self.transcript = record["transcript"]
        kept = C.read_json(self.path)
        # fresh: Blueprint held nothing of the session when this backfill started, so the
        # rows it holds later are this backfill's own (check trusts the ledger over them).
        fresh = kept.get("fresh") is True or (record["checked"] and not record.get("held"))
        self.data = {"conversation": record["conversation"], "repository": record["repository"],
                     "started_at": kept.get("started_at") or time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                     "fresh": fresh, "done": False}
        places = kept.get("places")
        self.places = places if isinstance(places, dict) and isinstance(places.get("threads", {}), dict) else {}
        self.data["places"] = self.places

    def branch(self, entry):
        return branch_of(entry, self.inherited)

    def save(self, places):
        """Kept in the ledger once Blueprint has accepted a capture or skip of the session
        (a thread has a place) or the ledger is already there: a run that sent nothing
        leaves no ledger."""
        self.places = self.data["places"] = places
        if places.get("threads") or os.path.isfile(self.path):
            self.write()

    def write(self):
        C.write_json(self.path, self.data)
        if not os.path.isfile(self.path):
            raise OSError("could not write %s" % self.path)

    def finish(self):
        # What was read of each file, for a thread with no place (unsent: lines added later).
        sizes = {}
        for thread, path in [("", self.transcript)] + [(t, p) for t, _, p in C.threads(self.transcript)]:
            try:
                sizes[thread] = os.path.getsize(path)
            except OSError:
                continue
        self.data["sizes"] = sizes
        self.data["done"] = True
        self.data["done_at"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        self.write()


def send_one(env, record):
    """(C.SENT, C.FAILED or C.SKIPPED, one line): one session sent through the capture's path,
    under the conversation's lock, its ledger written once Blueprint accepts its first capture
    or skip and marked done once every thread is sent through its last line."""
    conversation = record["conversation"]
    try:
        lock = C.lock_file(env, conversation)
    except OSError as e:
        return C.FAILED, "could not open the lock of %s (%s); nothing was sent" % (conversation, e)
    with lock:
        C._deadline = time.monotonic() + C.PV4.seconds("BLUEPRINT_CAPTURE_LIFETIME_S", C.LIFETIME_S)
        try:
            C.wait_for(lock, C._deadline)
        except C.Busy:
            return C.FAILED, "another send of %s still held its lock; nothing was sent" % conversation
        C._deadline = time.monotonic() + C.PV4.seconds("BLUEPRINT_CAPTURE_LIFETIME_S", BACKFILL_LIFETIME_S)
        # The hook may have started it since the look (a session resumed meanwhile): it is the hook's.
        if C.load_places(env, conversation):
            return C.SKIPPED, "captured live (the hook started it); not sent"
        # Written to since the look (resumed meanwhile): still open, D11.
        if is_open(record["transcript"], time.time()):
            return C.SKIPPED, "still open (written in the last %d minutes); not sent" % (OPEN_S // 60)
        if not record["checked"] and not (record.get("ledger") and record.get("fresh")):
            return C.FAILED, "what Blueprint holds of it could not be checked; nothing was sent"
        backfill = Backfill(env, record)
        report = {"repository": "", "diverged": {}, "captured": None, "masked": 0}
        try:
            code, line = C.send_conversation(env, record["folder"], record["transcript"], conversation, report, backfill)
        except OSError as e:
            # The ledger could not be written (Backfill.write): what Blueprint accepted stays,
            # and the next run resumes where it stands.
            return C.FAILED, "%s; the rest was not sent" % e.args[0]
        if code == C.SENT:
            try:
                backfill.finish()
            except OSError as e:
                return C.FAILED, "%s; could not mark it done (%s)" % (line, e.args[0])
        return code, line


def in_order(todo, by_id):
    """todo, each session after its /clear predecessor when that one is sent too (D12)."""
    out, placed = [], set()

    def place(r, seen):
        if r["conversation"] in placed or r["conversation"] in seen:
            return
        before = by_id.get(r["follows"])
        if before is not None:
            place(before, seen | {r["conversation"]})
        placed.add(r["conversation"])
        out.append(r)

    for r in todo:
        place(r, set())
    return out


def send(env, records, blueprint, only):
    """--send: the per-session lines and the count, and the exit code."""
    out = []
    if capture_off(env):
        return ["blueprint-backfill: BLUEPRINT_CAPTURE=off: capture is off, so nothing was sent; "
                "run it with BLUEPRINT_CAPTURE unset to send"], 1
    if not blueprint.signed_in:
        return ["blueprint-backfill: no Blueprint login on this laptop: run %s, then --send again; "
                "nothing was sent" % LOGIN], 1
    by_id = {r["conversation"]: r for r in records}
    wanted = [r for r in records if not only or r["conversation"] in only]
    counts = {"sent": 0, "failed": 0, "skipped": 0}
    for conversation in only:
        if conversation not in by_id:
            out.append("failed %s: no session of that id on this machine" % conversation)
            counts["failed"] += 1
    sendable = {r["conversation"]: r for r in wanted if r["state"] in SENDABLE}
    for r in wanted:
        if r["conversation"] not in sendable:
            why = "already backfilled; nothing to send" if r["state"] == "backfilled" else r["state"]
            out.append("skipped %s: %s" % (r["conversation"], why))
            counts["skipped"] += 1
    for r in in_order(list(sendable.values()), sendable):
        code, line = send_one(env, r)
        word = {C.SENT: "sent", C.SKIPPED: "skipped"}.get(code, "failed")
        where = ", ".join(x for x in (r["repository"], r["branch"] or "no branch") if x)
        out.append("%s %s (%s): %s" % (word, r["conversation"], where, line))
        counts[word] += 1
    out += blueprint.notes
    out.append("blueprint-backfill: %d sent, %d failed, %d skipped" % (counts["sent"], counts["failed"], counts["skipped"]))
    return out, 1 if counts["failed"] else 0


def capture_off(env):
    return (env.get("BLUEPRINT_CAPTURE") or "").strip().lower() == "off"


def public(record):
    return {k: record[k] for k in FIELDS}


def main(argv, env):
    if argv[:1] != ["look"]:
        print("usage: blueprint-backfill [--json | --send [--session ID ...]]", file=sys.stderr)
        return 2
    as_json, sending, only, args = False, False, [], argv[1:]
    while args:
        a = args.pop(0)
        if a == "--json":
            as_json = True
        elif a == "--send":
            sending = True
        elif a == "--session" and args:
            only.append(args.pop(0))
        else:
            print("blueprint-backfill: unknown argument %s" % a, file=sys.stderr)
            return 2
    if only and not sending:
        print("blueprint-backfill: --session names what --send sends", file=sys.stderr)
        return 2
    if sending:
        if capture_off(env):
            print("blueprint-backfill: BLUEPRINT_CAPTURE=off: capture is off, so nothing was sent; "
                  "run it with BLUEPRINT_CAPTURE unset to send")
            return 1
        blueprint = Blueprint(env)
        blueprint.login("")
        records, blueprint = sessions(env, blueprint, only)
        lines, code = send(env, records, blueprint, only)
        print("\n".join(lines))
        return code
    records, blueprint = sessions(env)
    if as_json:
        for r in records:
            print(json.dumps(public(r)))
    else:
        print("\n".join(look(records, blueprint, env)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:], dict(os.environ)))
