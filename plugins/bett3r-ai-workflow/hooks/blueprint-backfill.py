#!/usr/bin/env python3
"""Backfill of past local conversations (BP.126, unit 7's first half): the look.

  blueprint-backfill.py look [--json]     bin/blueprint-backfill: what this machine holds

It only reads. Every Claude Code session on this machine (each <projects>/<folder>/<session
id>.jsonl under $CLAUDE_CONFIG_DIR/projects, else ~/.claude/projects, the folder
blueprint-capture.py's transcripts_folder names, with its subagents' files beside it) is
listed with its repository, its branches, its sizes and its state, grouped by repository
and branch; --json prints one JSON object per session instead. Nothing is sent and
nothing is written.

How a session is tied (design "How a session is tied to a repository and a branch"):

- Repository (D5): the cwd of its first line, when that folder still exists inside a git
  work tree, named from its origin by blueprint-pv4's repository_of, as the live capture
  does; else the session is "folder gone" or "no repository".
- Branch, per line (D6, D7): the line's own gitBranch when it names one; "HEAD" (a
  detached HEAD) and a missing one name none. A session whose lines, its subagents' too,
  name none at all takes the last branch its /clear predecessor named (derived-from, via
  clear), when that transcript is on this machine, through the predecessor's own
  predecessor when it named none either; else it is on no branch. Never git's current
  branch: that is today's, not the session's.

Its state (D11), the first that holds:

  design run              its folder is one of Blueprint's own worktrees (DESIGN_RUN)
  erased                  its saved place says so, or Blueprint does (CaptureProgress)
  backfilling             a backfill started it: <state>/backfill/<conversation>.json
  captured live           the hook has a saved place of it (<state>/places/), or
                          Blueprint holds lines of it and no backfill started it
  folder gone             its first line's folder is no longer there
  no repository           that folder is no git work tree, or has no origin
  not the organisation's  Blueprint's CapturedRepositories does not list its repository
  still open              its transcript was written in the last OPEN_S seconds
  to send                 the rest; on no branch when no line of it names one (OQ-331)

Blueprint is asked only with a login (blueprint-capture.py's target and token_of):
CapturedRepositories once per repository for the run, CaptureProgress once per session
of the organisation's repositories that this machine cannot place itself. Without one,
or with Blueprint unreachable or failing, the states are this machine's and a line says
so. BLUEPRINT_CAPTURE=off changes nothing here and adds a line that --send sends nothing
while capture is off (D3).

sessions(env) is the list the look prints, oldest first; a send walks the same list,
taking each line's branch from branch_of(entry, record["inherited"]).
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
# The states a send takes (D11): the rest are listed and never sent.
SENDABLE = ("to send", "backfilling")
NOT_SENT = (("folder gone", "%d session%s in folders that are gone", "%d in folders that are gone"),
            ("no repository", "%d session%s in folders with no repository", "%d in folders with no repository"),
            ("not the organisation's", "%d session%s not the organisation's", "%d not the organisation's"),
            ("still open", "%d session%s still open", "%d still open"),
            ("design run", "%d design run%s", "%d design run%s"))
FIELDS = ("conversation", "repository", "folder", "state", "branches", "no_branch", "bytes", "subagents",
          "first_at", "last_at", "follows", "lines")
LOGIN = "\x60blueprint-pv4 login --host <url>\x60"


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


def entries(path, conversation):
    """The lines of path that carry a uuid and the conversation's sessionId (what a capture
    sends), and the derived-from entries, in file order: ([entry], [{id, via}])."""
    lines, froms = [], []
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
                    froms += [s for s in entry["sessions"] if isinstance(s, dict) and isinstance(s.get("id"), str)
                              and s["id"] and s["id"] != conversation]
                elif isinstance(entry.get("uuid"), str) and entry["uuid"] and entry.get("sessionId") == conversation:
                    lines.append(entry)
    except OSError:
        pass
    return lines, froms


def predecessor_branch(env, path, conversation, seen=None):
    """The last branch named by the conversation's /clear predecessor whose transcript is on
    this machine (C.parent_transcript: beside it, else in any project folder), through its
    own predecessor when it named none; "" when there is none."""
    seen = (seen or set()) | {conversation}
    _, froms = entries(path, conversation)
    for s in froms:
        if s.get("via") != "clear" or s["id"] in seen:
            continue
        found = C.parent_transcript(env, os.path.dirname(path), s["id"])
        if not found:
            continue
        lines, _ = entries(found, s["id"])
        names = [named(e) for e in lines if named(e)]
        return names[-1] if names else predecessor_branch(env, found, s["id"], seen)
    return ""


_work_trees = {}


def repository_at(folder):
    """(repository, why not): the folder's origin as Blueprint names it (repository_of), or
    "" and "folder gone" or "no repository" (D5)."""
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
        remote = C.origin(folder) if inside else ""
        repository = C.repository_of(remote) if remote else ""
        got = (repository, "" if repository else "no repository")
    _work_trees[folder] = got
    return got


def look_at(env, path, now):
    """One session's record from this machine alone, or None when its file holds no line of
    its own: the public FIELDS, and transcript, threads ([(thread, agent type, path)] of
    its subagents), inherited (the branch a line naming none takes), branch (the one its
    last attributed line is on, where the look counts it) and open."""
    conversation = os.path.splitext(os.path.basename(path))[0]
    lines, froms = entries(path, conversation)
    subs = C.threads(path)
    sub_lines = [e for _, _, p in subs for e in entries(p, conversation)[0]]
    if not lines and not sub_lines:
        return None
    first = next((e for e in lines + sub_lines if isinstance(e.get("cwd"), str)), {})
    folder = first.get("cwd", "") if first else ""
    names = []
    for e in lines + sub_lines:
        if named(e) and named(e) not in names:
            names.append(named(e))
    inherited = "" if names else predecessor_branch(env, path, conversation)
    branches = names or ([inherited] if inherited else [])
    last_named = next((branch_of(e, inherited) for e in reversed(lines) if branch_of(e, inherited)), "") or (
        branches[-1] if branches else "")
    stamps = sorted((C.epoch(e.get("timestamp")), e["timestamp"]) for e in lines + sub_lines
                    if C.epoch(e.get("timestamp")) is not None)
    files = [path] + [p for _, _, p in subs]
    sizes, mtimes = [], []
    for p in files:
        try:
            st = os.stat(p)
        except OSError:
            continue
        sizes.append(st.st_size)
        mtimes.append(st.st_mtime)
    follows = ""
    if froms:
        lin = C.lineage(env, path, conversation)
        follows = lin["follows"] if lin else ""
    record = {
        "conversation": conversation, "repository": "", "folder": folder, "state": "", "branches": branches,
        "no_branch": not branches, "bytes": sum(sizes), "subagents": len(subs),
        "first_at": stamps[0][1] if stamps else "", "last_at": stamps[-1][1] if stamps else "",
        "follows": follows, "lines": len(lines) + len(sub_lines),
        "transcript": path, "threads": subs, "inherited": inherited, "branch": last_named,
        "open": bool(mtimes) and now - max(mtimes) < OPEN_S, "checked": False,
    }
    record["state"] = local_state(env, record)
    return record


def ledger_path(env, conversation):
    """<state>/backfill/<conversation>.json: a backfill started the session (--send writes it)."""
    return os.path.join(C.state_dir(env), "backfill", C.slug(conversation) + ".json")


def local_state(env, record):
    """The state this machine settles alone, else "" (Blueprint's to say, or to send)."""
    conversation = record["conversation"]
    if record["folder"] and C.DESIGN_RUN.search(record["folder"]):
        return "design run"
    record["repository"], why = repository_at(record["folder"])
    places = C.load_places(env, conversation)
    if places.get("erased") is True:
        return "erased"
    if os.path.isfile(ledger_path(env, conversation)):
        record["ledger"] = True
        return ""
    if places:
        return "captured live"
    return why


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
        """{thread: last line} Blueprint holds of the session, "erased", or None."""
        to = C.Target(self.env, record["folder"], host, token, record["repository"], record["conversation"], "", {},
                      {"repository": record["repository"], "diverged": {}, "captured": None, "masked": 0})
        try:
            stand = C.progress(to)
        except C.Erased:
            return "erased"
        except C.Unreachable as e:
            self.unreachable(host, e)
            return None
        if isinstance(stand, str):
            self.note(stand.replace("; nothing was sent", ": what it holds was not checked, the states are this "
                                    "machine's"))
            return None
        return stand

    def unreachable(self, host, e):
        self.down.add(host)
        self.note("Blueprint is unreachable at %s (%s): the states are this machine's" % (host, e.args[0]))


def check(blueprint, record):
    """The record's state, Blueprint asked what this machine cannot settle."""
    if record["state"]:
        return
    ledger = record.get("ledger") is True
    host, token = blueprint.login(record["folder"]) if record["repository"] else ("", "")
    if host:
        ours = blueprint.organisations(host, token, record["repository"])
        if ours is False:
            record["state"], record["checked"] = "not the organisation's", True
            return
        stand = blueprint.progress(host, token, record) if ours else None
        record["checked"] = stand is not None
        if stand == "erased":
            record["state"] = "erased"
            return
        if stand and not ledger:
            record["state"] = "captured live"
            return
    if ledger:
        record["state"] = "backfilling"
    elif record["open"]:
        record["state"] = "still open"
    else:
        record["state"] = "to send"


def sessions(env, blueprint=None):
    """(every session on this machine with its state, oldest first, so a /clear predecessor
    comes before its successor (D12); the Blueprint that was asked)."""
    C._request_s = C.PV4.seconds("BLUEPRINT_CAPTURE_REQUEST_S", C.REQUEST_S)
    now = time.time()
    blueprint = blueprint or Blueprint(env)
    out = [r for r in (look_at(env, p, now) for p in transcripts(env)) if r]
    for record in out:
        check(blueprint, record)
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
        if r["repository"] and r["state"] in SENDABLE + ("captured live", "erased"):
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
        erased = sum(r["state"] == "erased" for r in by_repo[repository])
        held = [s for s in (plural(live, "session") + " captured live" if live else "",
                            "%d erased" % erased if erased else "") if s]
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


def capture_off(env):
    return (env.get("BLUEPRINT_CAPTURE") or "").strip().lower() == "off"


def public(record):
    return {k: record[k] for k in FIELDS}


def main(argv, env):
    if argv[:1] != ["look"]:
        print("usage: blueprint-backfill [--json]", file=sys.stderr)
        return 2
    as_json = False
    for a in argv[1:]:
        if a == "--json":
            as_json = True
        else:
            print("blueprint-backfill: unknown argument %s" % a, file=sys.stderr)
            return 2
    records, blueprint = sessions(env)
    if as_json:
        for r in records:
            print(json.dumps(public(r)))
    else:
        print("\n".join(look(records, blueprint, env)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:], dict(os.environ)))
