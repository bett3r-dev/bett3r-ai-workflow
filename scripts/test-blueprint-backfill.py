#!/usr/bin/env python3
"""Backfill of past local conversations, the look (BP.126 slice P1):
    python3 scripts/test-blueprint-backfill.py [<plugin dir> <work dir>]
run alone or from scripts/test-hooks.sh, prints one PASS or FAIL line per case and exits 1
when one fails.

bin/blueprint-backfill runs with no flag (and --json) over a made-up Claude Code config
folder: transcripts in Claude Code's JSONL shape, written by this file, beside git
repositories with an origin remote, a folder that is gone, one that is no repository, a
design run, a /clear predecessor, a saved place, a backfill ledger and a transcript still
being written; against a pv4 stub on an ephemeral port that answers CapturedRepositories
and CaptureProgress and logs every request. Every line of every transcript here is made up.
"""
import json, os, re, shutil, subprocess, sys, tempfile, threading, time
from urllib.parse import urlsplit, parse_qs
from http.server import BaseHTTPRequestHandler, HTTPServer
try:
    from http.server import ThreadingHTTPServer
except ImportError:
    from socketserver import ThreadingMixIn
    class ThreadingHTTPServer(ThreadingMixIn, HTTPServer):
        daemon_threads = True

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
plugin = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "plugins", "bett3r-ai-workflow")
work = sys.argv[2] if len(sys.argv) > 2 else tempfile.mkdtemp(prefix="blueprint-backfill-test.")
os.makedirs(work, exist_ok=True)
LAUNCHER = os.path.join(plugin, "bin", "blueprint-backfill")
TOKEN = "pv4s_backfilltoken0123"
SHOP = "github.com/acme/shop"
ORG = {SHOP}
OLD = time.time() - 3 * 86400  # every transcript but the open one was last written days ago

reqs = []
lock = threading.Lock()
# conversation -> CaptureProgress rows; a conversation not named has none (nothing captured).
progress = {}
failing = {"progress": 0}

def log(entry):
    with lock:
        reqs.append(entry)

class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *a):
        pass
    def reply(self, status, obj):
        body = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def do_GET(self):
        u = urlsplit(self.path)
        q = {k: v[0] for k, v in parse_qs(u.query).items()}
        log({"method": "GET", "path": u.path, "query": q})
        if self.headers.get("Authorization", "") != "Bearer " + TOKEN:
            return self.reply(401, {"message": "the bearer is unknown"})
        if u.path == "/api/conversations/captured-repositories":
            return self.reply(200, [{"repository": q.get("repository")}] if q.get("repository") in ORG else [])
        if u.path == "/api/conversations/capture-progress":
            if failing["progress"]:
                return self.reply(500, {"message": "made-up failure"})
            return self.reply(200, progress.get(q.get("conversation"), []))
        return self.reply(404, {})
    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length", "0") or 0))
        log({"method": "POST", "path": self.path})
        return self.reply(404, {})

server = ThreadingHTTPServer(("127.0.0.1", 0), H)
server.daemon_threads = True
threading.Thread(target=server.serve_forever, daemon=True).start()
HOST = "http://127.0.0.1:%d" % server.server_address[1]

def git(path, *args):
    subprocess.run(["git", "-C", path] + list(args), check=True, capture_output=True)

def repo(name, origin, branch="today"):
    """A clone on branch (git's current branch now, never a past session's)."""
    path = os.path.join(work, name)
    os.makedirs(path, exist_ok=True)
    git(path, "init", "-q")
    if origin:
        git(path, "remote", "add", "origin", origin)
    git(path, "-c", "user.email=a@b.c", "-c", "user.name=a", "commit", "-q", "--allow-empty", "-m", "init")
    git(path, "checkout", "-q", "-b", branch)
    return path

def home(name, token=TOKEN):
    """A person's home, signed in to HOST (blueprint-pv4 login's store) unless token is None."""
    path = os.path.join(work, "home-" + name)
    os.makedirs(os.path.join(path, ".config", "blueprint-pv4"), exist_ok=True)
    if token:
        with open(os.path.join(path, ".config", "blueprint-pv4", "credentials.json"), "w") as f:
            json.dump({"hosts": {HOST: {"token": token}}}, f)
    return path

def state(h, *parts):
    return os.path.join(h, ".local", "state", "blueprint", "capture", *parts)

def projects(h):
    return os.path.join(h, ".claude", "projects")

def folder_of(h, cwd):
    return os.path.join(projects(h), re.sub(r"[^A-Za-z0-9]", "-", cwd))

def user(session, n, cwd, branch, minute=0, sidechain=False, agent=None):
    line = {"type": "user", "uuid": "%s-u%d" % (session, n), "parentUuid": "%s-a%d" % (session, n - 1) if n else None,
            "sessionId": session, "timestamp": "2026-11-01T10:%02d:00.000Z" % minute, "cwd": cwd,
            "isSidechain": sidechain, "message": {"role": "user", "content": "made-up question %d" % n}}
    if branch is not None:
        line["gitBranch"] = branch
    if agent:
        line["agentId"] = agent
    return line

def assistant(session, n, cwd, branch, minute=0, sidechain=False, agent=None):
    line = {"type": "assistant", "uuid": "%s-a%d" % (session, n), "parentUuid": "%s-u%d" % (session, n),
            "sessionId": session, "timestamp": "2026-11-01T10:%02d:30.000Z" % minute, "cwd": cwd,
            "isSidechain": sidechain, "message": {"role": "assistant", "content": [{"type": "text", "text": "made-up answer %d" % n}]}}
    if branch is not None:
        line["gitBranch"] = branch
    if agent:
        line["agentId"] = agent
    return line

def transcript(h, session, cwd, branches, start=0, derived=None, extra_first=None, mtime=OLD):
    """<projects>/<cwd's folder>/<session>.jsonl: a mode line, a derived-from line when
    derived names (id, via) pairs, then a user and an assistant line per branch in
    branches (None leaves gitBranch out). Returns its path."""
    folder = folder_of(h, cwd)
    os.makedirs(folder, exist_ok=True)
    lines = [{"type": "mode", "mode": "normal", "sessionId": session}]
    if derived:
        lines.append({"type": "derived-from", "v": 1, "sessionId": session,
                      "sessions": [{"id": i, "type": "claude_code_session", "via": via} for i, via in derived]})
    for k, branch in enumerate(branches):
        lines.append(user(session, k, (extra_first if k == 0 and extra_first else cwd), branch, start + k))
        lines.append(assistant(session, k, cwd, branch, start + k))
    path = os.path.join(folder, session + ".jsonl")
    with open(path, "w", encoding="utf-8") as f:
        for line in lines:
            f.write(json.dumps(line) + "\n")
    os.utime(path, (mtime, mtime))
    return path

def subagent(h, path, session, agent, kind, cwd, branch, mtime=OLD):
    folder = os.path.join(os.path.splitext(path)[0], "subagents")
    os.makedirs(folder, exist_ok=True)
    sub = os.path.join(folder, "agent-%s.jsonl" % agent)
    with open(sub, "w", encoding="utf-8") as f:
        f.write(json.dumps(user(session, 50, cwd, branch, 20, True, agent)) + "\n")
        f.write(json.dumps(assistant(session, 50, cwd, branch, 21, True, agent)) + "\n")
    with open(os.path.join(folder, "agent-%s.meta.json" % agent), "w") as f:
        json.dump({"agentType": kind}, f)
    os.utime(sub, (mtime, mtime))
    return sub

def write(path, obj):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        json.dump(obj, f)

def environ(h, extra=None):
    env = {k: v for k, v in os.environ.items() if not k.startswith(("BLUEPRINT_", "CLAUDE_", "XDG_"))}
    env.update({"HOME": h, "XDG_STATE_HOME": os.path.join(h, ".local", "state"),
                "CLAUDE_CONFIG_DIR": os.path.join(h, ".claude"), "CLAUDE_PROJECT_DIR": work})
    env.update(extra or {})
    return env

def run(h, *args, extra=None):
    return subprocess.run(["sh", LAUNCHER] + list(args), capture_output=True, text=True, env=environ(h, extra), timeout=120)

def records(r):
    out = {}
    for line in r.stdout.splitlines():
        try:
            obj = json.loads(line)
        except ValueError:
            continue
        if isinstance(obj, dict) and "conversation" in obj:
            out[obj["conversation"]] = obj
    return out

def snapshot(folder):
    out = {}
    for base, _, names in os.walk(folder):
        for n in names:
            p = os.path.join(base, n)
            with open(p, "rb") as f:
                out[p] = f.read()
    return out

results = []
def check(name, ok, detail=""):
    results.append((name, bool(ok), detail))

# ---- the machine ------------------------------------------------------------------------

shop = repo("shop", "https://github.com/acme/shop.git")
other = repo("other", "https://github.com/other/lib.git")
plain = os.path.join(work, "plain")
os.makedirs(plain, exist_ok=True)
noorigin = repo("noorigin", "")
gone = os.path.join(work, "gone-folder")  # never made: the folder a session ran in is gone
design = os.path.join(work, "checkout", ".blueprint-worktrees", "run1")
os.makedirs(design, exist_ok=True)

h = home("main")
paths = {}
paths["s-feat"] = transcript(h, "s-feat", shop, ["feat/invoices", "feat/invoices"], extra_first=shop)
sub = subagent(h, paths["s-feat"], "s-feat", "a1", "Explore", shop, "feat/invoices")
paths["s-main"] = transcript(h, "s-main", shop, ["main"], start=5)
paths["s-mixed"] = transcript(h, "s-mixed", shop, ["feat/invoices", "HEAD", "main"])
# The first line's cwd is the session's folder, whatever the later lines say.
paths["s-first-cwd"] = transcript(h, "s-first-cwd", gone, ["main", "main"])
with open(paths["s-first-cwd"], "a", encoding="utf-8") as f:
    f.write(json.dumps(user("s-first-cwd", 9, shop, "main", 30)) + "\n")
os.utime(paths["s-first-cwd"], (OLD, OLD))
paths["s1"] = transcript(h, "s1", shop, ["feat/clear", "HEAD"])
paths["s2"] = transcript(h, "s2", shop, ["HEAD", "HEAD"], derived=[("s1", "clear")], start=10)
paths["s3"] = transcript(h, "s3", shop, ["HEAD"], derived=[("s2", "clear")], start=12)
paths["s-head"] = transcript(h, "s-head", shop, ["HEAD", "HEAD"])
paths["s-head-lost"] = transcript(h, "s-head-lost", shop, ["HEAD"], derived=[("s-not-here", "clear")])
paths["s-nofield"] = transcript(h, "s-nofield", shop, [None, None])
paths["s-live"] = transcript(h, "s-live", shop, ["main"])
write(state(h, "places", "s-live.json"), {"transcript": paths["s-live"], "threads": {"": {"last": "s-live-a0", "at": 0, "end": 10}}})
paths["s-ledger"] = transcript(h, "s-ledger", shop, ["main"])
write(state(h, "places", "s-ledger.json"), {"transcript": paths["s-ledger"], "threads": {}})
write(state(h, "backfill", "s-ledger.json"), {"conversation": "s-ledger"})
paths["s-ledger-held"] = transcript(h, "s-ledger-held", shop, ["main"])
write(state(h, "backfill", "s-ledger-held.json"), {"conversation": "s-ledger-held"})
progress["s-ledger-held"] = [{"thread": "", "last": "s-ledger-held-a0"}]
paths["s-erased-here"] = transcript(h, "s-erased-here", shop, ["main"])
write(state(h, "places", "s-erased-here.json"), {"transcript": paths["s-erased-here"], "threads": {}, "erased": True})
paths["s-held"] = transcript(h, "s-held", shop, ["main"])
progress["s-held"] = [{"thread": "", "last": "s-held-a0"}]
paths["s-erased"] = transcript(h, "s-erased", shop, ["main"])
progress["s-erased"] = [{"thread": "", "last": "", "erased": True}]
paths["s-open"] = transcript(h, "s-open", shop, ["main"], mtime=time.time() - 60)
paths["s-other"] = transcript(h, "s-other", other, ["main"])
paths["s-gone"] = transcript(h, "s-gone", gone, ["feat/old"])
paths["s-plain"] = transcript(h, "s-plain", plain, ["main"])
paths["s-noorigin"] = transcript(h, "s-noorigin", noorigin, ["main"])
paths["s-design"] = transcript(h, "s-design", design, ["main"])
# A session file with no line of its own (Claude Code leaves some): nothing to list.
empty_folder = folder_of(h, shop)
with open(os.path.join(empty_folder, "s-empty.jsonl"), "w") as f:
    f.write(json.dumps({"type": "mode", "mode": "normal", "sessionId": "s-empty"}) + "\n")

before = snapshot(os.path.join(h, ".local"))

# ---- red: the command exists --------------------------------------------------------------

check("bin/blueprint-backfill and hooks/blueprint-backfill.py exist",
      os.path.isfile(LAUNCHER) and os.path.isfile(os.path.join(plugin, "hooks", "blueprint-backfill.py")))

if not os.path.isfile(LAUNCHER):
    server.shutdown()
    for name, ok, detail in results:
        print("PASS %s" % name if ok else "FAIL %s\t%s" % (name, detail))
    sys.exit(1)

# ---- the look, --json ---------------------------------------------------------------------

with lock:
    reqs.clear()
r = run(h, "--json")
got = records(r)
check("--json exits 0 and prints one object per session, the empty session left out",
      r.returncode == 0 and set(got) == set(paths), "exit %d, %s; stderr %s" % (r.returncode, sorted(got), r.stderr[-400:]))
FIELDS = {"conversation", "repository", "folder", "state", "branches", "no_branch", "bytes", "subagents", "first_at", "last_at", "follows"}
check("each object carries conversation, repository, folder, state, branches, no_branch, bytes, subagents, first_at, last_at, follows",
      got and all(FIELDS <= set(o) for o in got.values()), json.dumps(next(iter(got.values()), {}))[:400])

def field(conv, key):
    return got.get(conv, {}).get(key)

want_states = {
    "s-feat": "to send", "s-main": "to send", "s-mixed": "to send", "s1": "to send", "s2": "to send", "s3": "to send",
    "s-head": "to send", "s-head-lost": "to send", "s-nofield": "to send", "s-first-cwd": "folder gone",
    "s-live": "captured live", "s-ledger": "backfilling", "s-ledger-held": "backfilling",
    "s-erased-here": "erased", "s-held": "captured live", "s-erased": "erased", "s-open": "still open",
    "s-other": "not the organisation's", "s-gone": "folder gone", "s-plain": "no repository",
    "s-noorigin": "no repository", "s-design": "design run",
}
wrong = {c: (field(c, "state"), s) for c, s in want_states.items() if field(c, "state") != s}
check("each session's state: to send, captured live (a saved place, or Blueprint holds it and no ledger), backfilling "
      "(a ledger), erased (here or in Blueprint), still open, not the organisation's, folder gone, no repository, design run",
      not wrong, json.dumps(wrong))

check("repository from the first line's cwd through origin; none for a gone folder, a plain one, a clone with no origin",
      field("s-feat", "repository") == SHOP and field("s-other", "repository") == "github.com/other/lib"
      and field("s-feat", "folder") == shop and field("s-first-cwd", "folder") == gone
      and all(field(c, "repository") == "" for c in ("s-gone", "s-plain", "s-noorigin", "s-first-cwd")),
      json.dumps({c: (field(c, "repository"), field(c, "folder")) for c in ("s-feat", "s-other", "s-gone", "s-plain", "s-noorigin", "s-first-cwd")}))

check("branches per line: gitBranch when it names one, HEAD names none, in the order they come",
      field("s-feat", "branches") == ["feat/invoices"] and field("s-mixed", "branches") == ["feat/invoices", "main"]
      and field("s-mixed", "no_branch") is False and field("s1", "branches") == ["feat/clear"],
      json.dumps({c: field(c, "branches") for c in ("s-feat", "s-mixed", "s1")}))

check("a HEAD-only session after a /clear takes the predecessor's last named branch, through a chain of clears too",
      field("s2", "branches") == ["feat/clear"] and field("s2", "no_branch") is False and field("s2", "follows") == "s1"
      and field("s3", "branches") == ["feat/clear"] and field("s3", "follows") == "s2",
      json.dumps({c: (field(c, "branches"), field(c, "no_branch"), field(c, "follows")) for c in ("s2", "s3")}))

check("a HEAD-only session with no predecessor, or one not on this machine, and one with no gitBranch, are on no branch "
      "(never git's current branch)",
      all(field(c, "branches") == [] and field(c, "no_branch") is True for c in ("s-head", "s-head-lost", "s-nofield"))
      and field("s-head-lost", "follows") == "s-not-here" and "today" not in r.stdout,
      json.dumps({c: (field(c, "branches"), field(c, "no_branch"), field(c, "follows")) for c in ("s-head", "s-head-lost", "s-nofield")}))

size = os.path.getsize(paths["s-feat"]) + os.path.getsize(sub)
check("sizes: bytes of the main file and its subagents', the subagent count, first and last timestamps",
      field("s-feat", "bytes") == size and field("s-feat", "subagents") == 1 and field("s-main", "subagents") == 0
      and field("s-main", "bytes") == os.path.getsize(paths["s-main"])
      and field("s-feat", "first_at") == "2026-11-01T10:00:00.000Z" and field("s-feat", "last_at") == "2026-11-01T10:21:30.000Z",
      json.dumps({k: field("s-feat", k) for k in ("bytes", "subagents", "first_at", "last_at")}) + " want %d" % size)

with lock:
    seen = list(reqs)
asked = [q["query"].get("repository") for q in seen if q["path"] == "/api/conversations/captured-repositories"]
check("the organisation question is asked once per repository for the run",
      sorted(asked) == sorted([SHOP, "github.com/other/lib"]), json.dumps(asked))
stood = {q["query"].get("conversation") for q in seen if q["path"] == "/api/conversations/capture-progress"}
check("capture-progress is asked only for sessions of the organisation's repositories with no local answer",
      not stood & {"s-other", "s-gone", "s-plain", "s-noorigin", "s-design", "s-live", "s-erased-here", "s-first-cwd"}
      and {"s-feat", "s-held", "s-erased", "s-ledger-held"} <= stood, json.dumps(sorted(stood)))
check("the look sends nothing: no POST, no file written under the state folder",
      not [q for q in seen if q["method"] != "GET"] and snapshot(os.path.join(h, ".local")) == before,
      json.dumps([q["path"] for q in seen if q["method"] != "GET"]))

# ---- the look, text ------------------------------------------------------------------------

r = run(h)
out = r.stdout
lines = out.splitlines()
row = lambda branch: next((l for l in lines if l.strip().startswith(branch + " ")), "")
check("the text look: its first line says nothing is sent, then the repository and a row per branch and state, "
      "a session under the branch its last named line is on",
      r.returncode == 0 and lines[:1] and lines[0].startswith("blueprint-backfill: what this machine holds (nothing sent")
      and SHOP in lines and re.search(r"^main\s+2 sessions\s+[0-9.]+ MB\s+to send$", row("main").strip())
      and re.search(r"^feat/clear\s+3 sessions\s+[0-9.]+ MB\s+to send$", row("feat/clear").strip())
      and any(re.search(r"^main\s+2 sessions\s+[0-9.]+ MB\s+backfilling", l.strip()) for l in lines) and re.search(r"feat/invoices\s+1 session\s+1 subagent\s+[0-9.]+ MB\s+to send$", row("feat/invoices")),
      out[-1500:] + r.stderr[-400:])
check("the text look: sessions on no branch have a row of their own, to send on no branch",
      re.search(r"\(no branch\)\s+3 sessions\s+[0-9.]+ MB\s+to send, on no branch$", row("(no branch)")), out[-1500:])
check("the text look: what is not sent is counted, and the total to send",
      re.search(r"2 sessions captured live", out) and re.search(r"2 erased", out)
      and re.search(r"Not sent: .*2 sessions in folders that are gone", out) and "1 not the organisation's" in out
      and "1 still open" in out and "2 in folders with no repository" in out and "1 design run" in out
      and re.search(r"^To send: 11 sessions \(2 resume a backfill\), [0-9.]+ MB\.", out, re.M), out[-1500:])

# ---- no login, capture off, Blueprint failing ---------------------------------------------

h2 = home("nologin", token=None)
shutil.copytree(projects(h), projects(h2))
for name in ("places", "backfill"):
    shutil.copytree(state(h, name), state(h2, name))
with lock:
    reqs.clear()
r = run(h2, "--json")
got2 = records(r)
r_text = run(h2)
with lock:
    none_asked = not reqs
check("with no login the look lists what this machine knows and says how to log in, asking Blueprint nothing",
      r.returncode == 0 and none_asked and got2.get("s-held", {}).get("state") == "to send"
      and got2.get("s-live", {}).get("state") == "captured live" and got2.get("s-ledger", {}).get("state") == "backfilling"
      and got2.get("s-gone", {}).get("state") == "folder gone" and "blueprint-pv4 login" in r_text.stdout,
      r_text.stdout[-800:] + r.stderr[-400:])

r = run(h, extra={"BLUEPRINT_CAPTURE": "off"})
check("with BLUEPRINT_CAPTURE=off the look still runs and says --send will send nothing while capture is off",
      r.returncode == 0 and "--send will send nothing while capture is off" in r.stdout and SHOP in r.stdout, r.stdout[-800:])

failing["progress"] = 1
r = run(h)
failing["progress"] = 0
check("when capture-progress fails the look still lists, and says which states Blueprint did not confirm",
      r.returncode == 0 and SHOP in r.stdout and re.search(r"CaptureProgress answered 500", r.stdout), r.stdout[-800:])

start = time.monotonic()
r = run(h, "--json", extra={"BLUEPRINT_HOST_URL": "http://127.0.0.1:9", "BLUEPRINT_ACCESS_TOKEN": TOKEN})
got3 = records(r)
check("with Blueprint unreachable the look lists from this machine at once, the states as with no login",
      r.returncode == 0 and got3.get("s-held", {}).get("state") == "to send" and time.monotonic() - start < 30,
      r.stdout[-400:] + r.stderr[-400:])

r = run(h, "--send")
check("P1 has no --send yet: an unknown argument exits 2 and sends nothing", r.returncode == 2, r.stdout + r.stderr)

# ---- end of cases ------------------------------------------------------------------------

server.shutdown()
failed = 0
for name, ok, detail in results:
    print("PASS %s" % name if ok else "FAIL %s\t%s" % (name, detail))
    failed += not ok
if len(sys.argv) <= 2:
    shutil.rmtree(work, ignore_errors=True)
sys.exit(1 if failed else 0)
