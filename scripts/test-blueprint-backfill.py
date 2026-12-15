#!/usr/bin/env python3
"""Backfill of past local conversations, the look and --send (BP.126 slices P1, P2):
    python3 scripts/test-blueprint-backfill.py [<plugin dir> <work dir>]
run alone or from scripts/test-hooks.sh, prints one PASS or FAIL line per case and exits 1
when one fails.

bin/blueprint-backfill runs with no flag (and --json) over a made-up Claude Code config
folder: transcripts in Claude Code's JSONL shape, written by this file, beside git
repositories with an origin remote, a folder that is gone, one that is no repository, a
design run, a /clear predecessor, a saved place, a backfill ledger and a transcript still
being written; against a pv4 stub on an ephemeral port that answers CapturedRepositories
and CaptureProgress and logs every request; for --send it also answers the secret check
(masking the made-up key sk-test-0000), the upload grant and its bucket, CaptureConversation
and SkipCapture as the server does (a capture after the thread's last line is taken; the
same one again is a no-op; any other is refused). Every line of every transcript here is
made up.

The proof's findings (BP.150): a transcript removed between the look's listing and its reading
is left out and counted, never unreadable; --send --session reads only the named sessions and
their /clear predecessors; and the secrets masked are the markers stored, a match cut at the
boundaries of the values it covers and each part masked, with no private key's BEGIN line stored (the stub's secret check answers
stand-ins of blueprint-pv4's three private-key rules too).
"""
import base64, email.parser, email.policy, hashlib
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
# --send: (conversation, thread) -> the last line taken; the captures taken, in order; the
# bucket's objects by sha; every body of a capture or skip; a conversation -> how many
# captures it takes before the next one fails with a 500 (an interrupted run).
LAST = {}
TAKEN = []
OBJECTS = {}
BODIES = []
FAIL_AFTER = {}
SECRET = "sk-test-0000"
# The stub's secret check: the made-up key, and stand-ins of blueprint-pv4's three private-key
# rules for a made-up key type (secretscan/rules.go), which overlap on one key: private-key
# and private-key-whole run across lines from a BEGIN line to an END line, private-key-open
# from a BEGIN line through the lines of 16 or more base64 characters after it.
PEM_BEGIN, PEM_END = "-----BEGIN INVENTED PRIVATE KEY-----", "-----END INVENTED PRIVATE KEY-----"
RULES = [("invented-key", re.compile(re.escape(SECRET))),
         ("private-key", re.compile(re.escape(PEM_BEGIN) + r"[\s\S-]{16,}?KEY-----")),
         ("private-key-whole", re.compile(re.escape(PEM_BEGIN) + r"(?:[^-]|-{1,4}[^-]){16,}?" + re.escape(PEM_END))),
         ("private-key-open", re.compile(re.escape(PEM_BEGIN) + r"(?:\n[A-Za-z0-9+/=]{16,})+"))]
# conversation -> whether its first capture or skip taken was backfilled (the Conversation's
# mark, BP.126 D8), which CaptureProgress answers as backfilled (BP.151).
MARK = {}
# conversation -> its transcript, touched (written now) when Blueprint is asked its progress.
TOUCH = {}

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
            conv = q.get("conversation")
            if conv in TOUCH:
                # The transcript is written to again between the look and the send.
                os.utime(TOUCH.pop(conv), None)
            if conv in progress:
                return self.reply(200, progress[conv])
            with lock:
                rows = [{"thread": t, "last": l, "backfilled": MARK.get(conv, False)}
                        for (c, t), l in sorted(LAST.items()) if c == conv]
            return self.reply(200, rows)
        return self.reply(404, {})
    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length", "0") or 0))
        if self.path == "/bucket":
            msg = email.parser.BytesParser(policy=email.policy.HTTP).parsebytes(
                b"Content-Type: " + self.headers["Content-Type"].encode() + b"\r\n\r\n" + raw)
            fields, data = {}, b""
            for part in msg.iter_parts():
                name = part.get_param("name", header="content-disposition")
                if name == "file":
                    data = part.get_payload(decode=True)
                else:
                    fields[name] = part.get_payload(decode=True).decode()
            log({"method": "POST", "path": self.path})
            if fields.get("x-amz-checksum-sha256") != base64.b64encode(hashlib.sha256(data).digest()).decode():
                return self.reply(400, {})
            with lock:
                OBJECTS[hashlib.sha256(data).hexdigest()] = data
            return self.reply(204, {})
        body = json.loads(raw or b"{}")
        log({"method": "POST", "path": self.path, "body": body})
        if self.headers.get("Authorization", "") != "Bearer " + TOKEN:
            return self.reply(401, {"message": "the bearer is unknown"})
        if self.path == "/secret-check":
            t = body.get("text", "")
            # ASCII text here, so a character offset is a UTF-16 one. Every rule's matches,
            # sorted by start and not merged, as the route answers them.
            return self.reply(200, {"spans": sorted(({"rule": rule, "start": m.start(), "end": m.end()}
                                                     for rule, rx in RULES for m in rx.finditer(t)),
                                                    key=lambda s: s["start"])})
        if self.path == "/documents/upload-grant":
            sha = body["sha"]
            port = self.server.server_address[1]
            return self.reply(200, {"url": "http://127.0.0.1:%d/bucket" % port,
                                    "fields": {"key": "acme/" + sha, "Content-Type": "text/plain",
                                               "x-amz-checksum-algorithm": "SHA256",
                                               "x-amz-checksum-sha256": base64.b64encode(bytes.fromhex(sha)).decode()},
                                    "object_url": "http://127.0.0.1:%d/bucket/acme/%s" % (port, sha)})
        if self.path in ("/api/conversations/capture-conversation", "/api/conversations/skip-capture"):
            conv, thread = body.get("conversation", ""), body.get("thread", "")
            with lock:
                BODIES.append((self.path, body))
                if body.get("repository") not in ORG:
                    return self.reply(422, {"message": "Only the organisation's repositories are captured."})
                if conv in FAIL_AFTER and sum(1 for p, b in TAKEN if b.get("conversation") == conv) >= FAIL_AFTER[conv]:
                    return self.reply(500, {"message": "made-up outage"})
                key = (conv, thread)
                if body.get("after", "") == LAST.get(key, ""):
                    LAST[key] = body.get("last", "")
                    MARK.setdefault(conv, body.get("backfilled") is True)
                    TAKEN.append((self.path, body))
                    return self.reply(200, {})
                if any(p == self.path and b.get("conversation") == conv and b.get("thread", "") == thread
                       and b.get("after", "") == body.get("after", "") and b.get("sha") == body.get("sha")
                       for p, b in TAKEN):
                    return self.reply(200, {})  # the same capture again: a no-op
                return self.reply(422, {"message": "This thread is captured through line %s: send what follows it."
                                        % LAST.get(key, "")})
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

def C_read(path):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}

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
# A made-up key in one line, for the secret check to mask before anything is uploaded.
with open(paths["s-main"], encoding="utf-8") as f:
    text = f.read().replace("made-up question 0", "made-up question 0, the key is %s" % SECRET)
with open(paths["s-main"], "w", encoding="utf-8") as f:
    f.write(text)
os.utime(paths["s-main"], (OLD, OLD))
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
write(state(h, "backfill", "s-ledger.json"), {"conversation": "s-ledger"})
paths["s-ledger-held"] = transcript(h, "s-ledger-held", shop, ["main"])
write(state(h, "backfill", "s-ledger-held.json"), {"conversation": "s-ledger-held", "fresh": True})
progress["s-ledger-held"] = [{"thread": "", "last": "s-ledger-held-a0"}]
# A ledger that does not say Blueprint held nothing when it started: Blueprint's rows win.
paths["s-ledger-stale"] = transcript(h, "s-ledger-stale", shop, ["main"])
write(state(h, "backfill", "s-ledger-stale.json"), {"conversation": "s-ledger-stale"})
progress["s-ledger-stale"] = [{"thread": "", "last": "s-ledger-stale-a0"}]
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
    "s-erased-here": "erased", "s-held": "held by Blueprint", "s-ledger-stale": "held by Blueprint", "s-erased": "erased", "s-open": "still open",
    "s-other": "not the organisation's", "s-gone": "folder gone", "s-plain": "no repository",
    "s-noorigin": "no repository", "s-design": "design run",
}
wrong = {c: (field(c, "state"), s) for c, s in want_states.items() if field(c, "state") != s}
check("each session's state: to send, captured live (a saved place), held by Blueprint (it holds lines and no ledger "
      "says it held none when the backfill started), backfilling (a ledger), erased (here or in Blueprint), still open, not the organisation's, folder gone, no repository, design run",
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
      re.search(r"1 session captured live, 2 held by Blueprint", out) and re.search(r"2 erased", out)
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

# ---- --send --------------------------------------------------------------------------------

TO_SEND = {"s-feat", "s-main", "s-mixed", "s1", "s2", "s3", "s-head", "s-head-lost", "s-nofield", "s-ledger", "s-ledger-held"}
NEVER = set(paths) - TO_SEND

def captures(path="/api/conversations/capture-conversation"):
    with lock:
        return [b for p, b in BODIES if p == path]

def posts():
    with lock:
        return [q for q in reqs if q["method"] == "POST"]

ledgers = lambda home_: sorted(os.listdir(state(home_, "backfill"))) if os.path.isdir(state(home_, "backfill")) else []

with lock:
    reqs.clear()
before_ledgers = ledgers(h)
r = run(h, "--send", extra={"BLUEPRINT_CAPTURE": "off"})
with lock:
    asked_off = list(reqs)
check("BLUEPRINT_CAPTURE=off: --send sends nothing, asks Blueprint nothing, writes no ledger, says why and exits non-zero",
      r.returncode != 0 and not asked_off and "BLUEPRINT_CAPTURE=off" in r.stdout and ledgers(h) == before_ledgers,
      "exit %d %s %s" % (r.returncode, r.stdout[-400:], [q["path"] for q in asked_off]))

h2_ledgers = ledgers(h2)
with lock:
    reqs.clear()
r = run(h2, "--send")
with lock:
    asked_nologin = list(reqs)
check("with no login --send says how to log in, sends nothing, writes no ledger and exits non-zero",
      r.returncode != 0 and "blueprint-pv4 login" in r.stdout and not asked_nologin and ledgers(h2) == h2_ledgers,
      "exit %d %s %s" % (r.returncode, r.stdout[-400:], [q["path"] for q in asked_nologin]))

r = run(h, "--send", "--session", "s-main")
check("--send --session sends only the session it names",
      r.returncode == 0 and {b["conversation"] for b in captures()} == {"s-main"}
      and re.search(r"^sent s-main ", r.stdout, re.M) and "blueprint-backfill: 1 sent, 0 failed, 0 skipped" in r.stdout,
      "exit %d %s %s" % (r.returncode, r.stdout[-800:], r.stderr[-400:]))

FAIL_AFTER["s-mixed"] = 1
r1 = run(h, "--send")
FAIL_AFTER.clear()
mixed_first = [b for b in captures() if b["conversation"] == "s-mixed"]
check("an interrupted session fails with its reason, the rest are sent, the run exits 1 with its count",
      r1.returncode == 1 and re.search(r"^failed s-mixed \(github.com/acme/shop, .*\): CaptureConversation was refused \(made-up outage\)", r1.stdout, re.M)
      and re.search(r"^skipped s-main: already backfilled", r1.stdout, re.M)
      and re.search(r"^blueprint-backfill: 9 sent, 1 failed, %d skipped$" % len(NEVER | {"s-main"}), r1.stdout, re.M)
      and re.search(r"^skipped s-live: captured live$", r1.stdout, re.M),
      "exit %d %s %s" % (r1.returncode, r1.stdout[-1500:], r1.stderr[-400:]))
check("the interrupted session's ledger says it is not done, the others' say done, and --send wrote no live place",
      C_read(state(h, "backfill", "s-mixed.json")).get("done") is False
      and not [c for c in TO_SEND if os.path.exists(state(h, "places", c + ".json"))]
      and all(C_read(state(h, "backfill", c + ".json")).get("done") is True for c in TO_SEND - {"s-mixed"})
      and C_read(state(h, "backfill", "s-feat.json")).get("repository") == SHOP
      and C_read(state(h, "backfill", "s-feat.json")).get("started_at"),
      json.dumps({c: C_read(state(h, "backfill", c + ".json")) for c in ("s-mixed", "s-feat")})[:800])

n_before = len(captures())
r2 = run(h, "--send")
rerun = captures()[n_before:]
check("a re-run resumes the interrupted session after its last captured line and sends no other",
      r2.returncode == 0 and {b["conversation"] for b in rerun} == {"s-mixed"} and rerun[0].get("after") == mixed_first[0]["last"]
      and re.search(r"^sent s-mixed ", r2.stdout, re.M) and "1 sent, 0 failed" in r2.stdout,
      "exit %d %s %s" % (r2.returncode, r2.stdout[-1500:], json.dumps(rerun)[:600]))

n_before = len(captures())
with lock:
    reqs.clear()
r3 = run(h, "--send")
check("a third run makes no capture-conversation call: every session is already backfilled",
      r3.returncode == 0 and len(captures()) == n_before and not posts()
      and all(re.search(r"^skipped %s: already backfilled" % c, r3.stdout, re.M) for c in TO_SEND)
      and "0 sent, 0 failed" in r3.stdout, r3.stdout[-1500:])
r = run(h, "--json")
check("the look then lists the sent sessions as backfilled",
      all(records(r).get(c, {}).get("state") == "backfilled" for c in TO_SEND), r.stdout[-800:])

every = captures() + captures("/api/conversations/skip-capture")
check("every capture and skip body says backfilled: true",
      every and all(b.get("backfilled") is True for b in every), json.dumps([b for b in every if b.get("backfilled") is not True])[:400])
by = lambda c, thread="": [b for b in captures() if b["conversation"] == c and b.get("thread", "") == thread]
check("each segment's branch is the line's own; a HEAD-only /clear successor takes its predecessor's; HEAD and a missing "
      "gitBranch are on no branch; git's current branch (today) is never sent",
      {b.get("branch") for b in by("s-feat")} == {"feat/invoices"} and {b.get("branch") for b in by("s2") + by("s3")} == {"feat/clear"}
      and [b.get("branch") for p, b in TAKEN if b["conversation"] == "s-mixed"] == ["feat/invoices", None, "main"]
      and all("branch" not in b for b in by("s-nofield") + by("s-head"))
      and not [b for b in captures() if b.get("branch") == "today"],
      json.dumps({c: [b.get("branch") for b in by(c)] for c in ("s-feat", "s2", "s3", "s-nofield", "s-head")})
      + json.dumps([b.get("branch") for p, b in TAKEN if b["conversation"] == "s-mixed"]))
check("a subagent's thread is sent with its thread id and agent type, on its line's branch",
      [(b.get("agent_type"), b.get("branch")) for b in by("s-feat", "a1")] == [("Explore", "feat/invoices")],
      json.dumps(by("s-feat", "a1")))
check("no session that is not to send is ever sent: captured live (a place here, or Blueprint's), erased, open, others",
      not {b["conversation"] for b in every} & NEVER, json.dumps(sorted({b["conversation"] for b in every} & NEVER)))
taken_lines = []
with lock:
    for p, b in TAKEN:
        data = OBJECTS.get(b.get("sha"), b"")
        taken_lines += [json.loads(l)["uuid"] for l in data.decode().splitlines() if l.strip()]
mixed_lines = {u for u in taken_lines if u.startswith("s-mixed-")}
check("no line is captured twice across the interrupted run and its resume, and the interrupted session is whole",
      len(taken_lines) == len(set(taken_lines)) and mixed_lines == {"s-mixed-%s%d" % (k, n) for n in range(3) for k in "ua"},
      "%d lines, %d distinct; s-mixed %s" % (len(taken_lines), len(set(taken_lines)), sorted(mixed_lines)))
with lock:
    blobs = list(OBJECTS.values())
check("the made-up key never reaches the uploaded bytes: the secret check masked it",
      blobs and not [x for x in blobs if SECRET.encode() in x] and any(b"[redacted: invented-key]" in x for x in blobs),
      "%d objects" % len(blobs))
order = [b["conversation"] for b in captures()]
first = lambda c: order.index(c) if c in order else -1
check("a /clear predecessor is sent before its successor, whose first capture names it in follows",
      0 <= first("s1") < first("s2") < first("s3") and by("s2")[0].get("follows") == "s1" and by("s3")[0].get("follows") == "s2"
      and all("follows" not in b for b in by("s2")[1:]) and "follows" not in by("s1")[0],
      json.dumps({c: [(b.get("follows"), b.get("after")) for b in by(c)] for c in ("s1", "s2", "s3")}))


# ---- the look's own defects (a P1 verifier's findings) --------------------------------------

h3 = home("verifier")
p3 = {}
# 1. A ledger never makes a gone folder or a folder with no repository sendable (D5).
p3["v-gone"] = transcript(h3, "v-gone", gone, ["main"])
write(state(h3, "backfill", "v-gone.json"), {"conversation": "v-gone"})
p3["v-plain"] = transcript(h3, "v-plain", plain, ["main"])
write(state(h3, "backfill", "v-plain.json"), {"conversation": "v-plain"})
# 2. A live place beats a ledger: the hook owns the session (D11).
p3["v-both"] = transcript(h3, "v-both", shop, ["main"])
write(state(h3, "places", "v-both.json"), {"transcript": p3["v-both"], "threads": {}})
write(state(h3, "backfill", "v-both.json"), {"conversation": "v-both"})
# 4. A transcript that cannot be read is listed as unreadable.
p3["v-locked"] = transcript(h3, "v-locked", shop, ["main"])
os.chmod(p3["v-locked"], 0)
# 5. The first /clear predecessor is a dead end (names no branch and has none before it):
# the next clear entry's branch is taken.
p3["v-dead"] = transcript(h3, "v-dead", shop, ["HEAD"], start=1)
p3["v-good"] = transcript(h3, "v-good", shop, ["feat/good"], start=2)
p3["v-multi"] = transcript(h3, "v-multi", shop, ["HEAD"], derived=[("v-dead", "clear"), ("v-good", "clear")], start=3)
# 6. Only subagents name branches: the session's row is the one named last in time.
p3["v-subs"] = transcript(h3, "v-subs", shop, [None], start=4)
subs_folder = os.path.join(os.path.splitext(p3["v-subs"])[0], "subagents")
os.makedirs(subs_folder, exist_ok=True)
for agent, branch, minute in (("a1", "feat/later", 40), ("a2", "feat/earlier", 30)):
    with open(os.path.join(subs_folder, "agent-%s.jsonl" % agent), "w") as f:
        f.write(json.dumps(user("v-subs", 60, shop, branch, minute, True, agent)) + "\n")
    with open(os.path.join(subs_folder, "agent-%s.meta.json" % agent), "w") as f:
        json.dump({"agentType": "Explore"}, f)
    os.utime(os.path.join(subs_folder, "agent-%s.jsonl" % agent), (OLD, OLD))

r = run(h3, "--json")
got3 = records(r)
st3 = lambda c: got3.get(c, {}).get("state")
check("a ledger does not make a gone folder or a folder with no repository sendable",
      st3("v-gone") == "folder gone" and st3("v-plain") == "no repository", json.dumps({c: st3(c) for c in ("v-gone", "v-plain")}))
check("a live place beats a ledger: the session is captured live, never backfilling",
      st3("v-both") == "captured live", str(st3("v-both")))
if os.geteuid() != 0:
    rt = run(h3)
    check("an unreadable transcript is listed as unreadable, and counted under Not sent",
          st3("v-locked") == "unreadable" and re.search(r"Not sent: .*1 session unreadable|Not sent: .*1 unreadable", rt.stdout),
          json.dumps(got3.get("v-locked")) + rt.stdout[-600:])
os.chmod(p3["v-locked"], 0o600)
check("a dead-end /clear predecessor is passed over for the next clear entry's branch",
      got3.get("v-multi", {}).get("branches") == ["feat/good"], json.dumps(got3.get("v-multi")))
rt = run(h3)
check("with only subagents naming branches, the session's row is the branch named last in time",
      re.search(r"^\s*feat/later\s+1 session\s+2 subagents", rt.stdout, re.M), rt.stdout[-1200:])

# 3. Memory: a large session is summed up as it is read, never held whole.
h4 = home("large")
big = transcript(h4, "v-big", shop, ["main"])
pad = "made-up padding " * 60
with open(big, "a", encoding="utf-8") as f:
    for n in range(1, 70001):
        f.write(json.dumps(dict(user("v-big", n, shop, "main", 5), message={"role": "user", "content": pad})) + "\n")
os.utime(big, (OLD, OLD))
mb_file = os.path.getsize(big) / 1e6
probe = ("import resource, subprocess, sys; subprocess.run(sys.argv[1:], stdout=subprocess.DEVNULL); "
         "k = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss; "
         "print(k / 1024 if sys.platform == 'darwin' else k)")
peak = subprocess.run([sys.executable, "-c", probe, "sh", LAUNCHER, "--json"], capture_output=True, text=True,
                      env=environ(h4), timeout=300).stdout.strip()
peak_mb = float(peak or 0) / 1024
check("a %.0f MB session is looked at in bounded memory (peak under 100 MB)" % mb_file,
      0 < peak_mb < 100, "peak %.0f MB" % peak_mb)

# ---- the send's own defects (a P2 verifier's and an integration run's findings) --------------

h5 = home("fixround")
with lock:
    reqs.clear()
NOW = time.time()
# 1. A leftover ledger and a transcript written seconds ago: still open, never sent.
transcript(h5, "f-open", shop, ["main"], mtime=NOW)
write(state(h5, "backfill", "f-open.json"), {"conversation": "f-open", "done": False, "fresh": True})
# 1b. Old at the look, written to between the look and the send: send_one checks again.
TOUCH["f-touched"] = transcript(h5, "f-touched", shop, ["main"])
# 2. A leftover ledger that does not say Blueprint held nothing, and Blueprint holds lines.
transcript(h5, "f-stale", shop, ["main", "main"])
write(state(h5, "backfill", "f-stale.json"), {"conversation": "f-stale", "done": False})
progress["f-stale"] = [{"thread": "", "last": "f-stale-a0"}]
# 2b. A run whose every capture fails (Blueprint down): it must leave no ledger.
transcript(h5, "f-down", shop, ["main", "main"])
FAIL_AFTER["f-down"] = 0
r = run(h5, "--send", "--session", "f-open", "--session", "f-touched", "--session", "f-stale", "--session", "f-down")
FAIL_AFTER.clear()
sent5 = {b["conversation"] for b in captures()}
check("a leftover ledger does not send a transcript that is still open; the look says still open",
      "f-open" not in sent5 and re.search(r"^skipped f-open: still open$", r.stdout, re.M), r.stdout[-1200:])
check("a transcript written between the look and the send is not sent: the send checks its age again under the lock",
      "f-touched" not in sent5 and re.search(r"^skipped f-touched .*still open", r.stdout, re.M), r.stdout[-1200:])
check("a leftover ledger that does not say Blueprint held nothing does not outrank Blueprint's lines: held by Blueprint, not sent",
      "f-stale" not in sent5 and re.search(r"^skipped f-stale: held by Blueprint$", r.stdout, re.M), r.stdout[-1200:])
check("a run with no capture accepted leaves no ledger",
      re.search(r"^failed f-down ", r.stdout, re.M) and not os.path.exists(state(h5, "backfill", "f-down.json")),
      r.stdout[-1200:] + json.dumps(C_read(state(h5, "backfill", "f-down.json"))))
progress["f-down"] = [{"thread": "", "last": "f-down-a0"}]
r = run(h5, "--json")
check("after that failed run, a session Blueprint now holds live is held by Blueprint, never backfilling",
      records(r).get("f-down", {}).get("state") == "held by Blueprint", json.dumps(records(r).get("f-down")))

# 3. Backfilled whole, then resumed while logged out: the new lines are listed and sent.
pg = transcript(h5, "f-grew", shop, ["main"])
r = run(h5, "--send", "--session", "f-grew")
done_first = C_read(state(h5, "backfill", "f-grew.json")).get("done")
with open(pg, "a", encoding="utf-8") as f:
    f.write(json.dumps(user("f-grew", 7, shop, "main", 40)) + "\n")
os.utime(pg, (OLD + 60, OLD + 60))
st_grew = records(run(h5, "--json")).get("f-grew", {}).get("state")
r = run(h5, "--send", "--session", "f-grew")
check("a backfilled session with lines added after it is backfilling again, and --send sends only those lines",
      done_first is True and st_grew == "backfilling" and LAST.get(("f-grew", "")) == "f-grew-u7"
      and [b.get("after") for b in captures() if b["conversation"] == "f-grew"][-1] == "f-grew-a0"
      and C_read(state(h5, "backfill", "f-grew.json")).get("done") is True,
      "done=%s state=%s last=%s %s" % (done_first, st_grew, LAST.get(("f-grew", "")), r.stdout[-600:]))
st_after = records(run(h5, "--json")).get("f-grew", {}).get("state")
check("once those lines are sent the session is backfilled again", st_after == "backfilled", str(st_after))

# 4. Every session placed by this machine: Blueprint is not asked, and no "Not signed in" line.
h6 = home("placed")
p6 = transcript(h6, "f-placed", shop, ["main"])
write(state(h6, "places", "f-placed.json"), {"transcript": p6, "threads": {}})
r = run(h6)
check("with a login and every session placed here, the look does not say it is not signed in",
      r.returncode == 0 and "Not signed in" not in r.stdout and "captured live" in r.stdout, r.stdout[-800:])
h7 = home("placed-nologin", token=None)
shutil.copytree(projects(h6), projects(h7))
shutil.copytree(state(h6, "places"), state(h7, "places"))
r = run(h7)
check("with no login and every session placed here, the look still says it is not signed in",
      "Not signed in" in r.stdout, r.stdout[-800:])

# ---- a backfill whose ledger is gone (BP.151, D15) -------------------------------------------

h8 = home("ledgerlost")
# A session this machine backfilled, its ledger then lost: Blueprint says its capture was backfilled.
transcript(h8, "g-lost", shop, ["main", "main"])
r = run(h8, "--send", "--session", "g-lost")
sent_lost = LAST.get(("g-lost", "")) == "g-lost-a1"
os.remove(state(h8, "backfill", "g-lost.json"))
# A leftover ledger that does not say Blueprint held nothing, and Blueprint says backfilled.
transcript(h8, "g-stale", shop, ["main"])
write(state(h8, "backfill", "g-stale.json"), {"conversation": "g-stale", "done": False})
progress["g-stale"] = [{"thread": "", "last": "g-stale-a0", "backfilled": True}]
# Captured live elsewhere: Blueprint says not backfilled.
transcript(h8, "g-live", shop, ["main"])
progress["g-live"] = [{"thread": "", "last": "g-live-a0", "backfilled": False}]
# An older server, whose CaptureProgress answers no backfilled: today's state.
transcript(h8, "g-older", shop, ["main"])
progress["g-older"] = [{"thread": "", "last": "g-older-a0"}]
r = run(h8, "--json")
got8 = {c: o.get("state") for c, o in records(r).items()}
check("a backfill whose ledger is gone is backfilled, not held by Blueprint, when CaptureProgress says its capture was "
      "backfilled; a leftover ledger Blueprint's rows outrank too",
      sent_lost and got8.get("g-lost") == "backfilled" and got8.get("g-stale") == "backfilled", json.dumps(got8))
check("a session Blueprint says was captured live, or an answer with no backfilled (an older server), is held by Blueprint",
      got8.get("g-live") == "held by Blueprint" and got8.get("g-older") == "held by Blueprint", json.dumps(got8))
r = run(h8)
check("the text look counts the backfill whose ledger is gone as backfilled",
      re.search(r"^  2 sessions held by Blueprint, 2 backfilled$", r.stdout, re.M), r.stdout[-800:])
before8 = len(TAKEN)
r = run(h8, "--send", "--session", "g-lost", "--session", "g-stale")
check("--send sends nothing of it and says it is already backfilled",
      len(TAKEN) == before8 and re.search(r"^skipped g-lost: already backfilled; nothing to send$", r.stdout, re.M)
      and re.search(r"^skipped g-stale: already backfilled; nothing to send$", r.stdout, re.M), r.stdout[-800:])

# ---- the proof's findings (BP.150, findings 1-3) ----------------------------------------------

# Runs the look in this process's own python with hooks/blueprint-backfill.py's module, so a
# test can stand between its listing and its reading: argv the look's, wrap one of
# "listed" (a transcript listed and removed before it is read) or "reads" (every path
# summary reads is printed to stderr as READ <path>).
HARNESS = r'''
import importlib.machinery, importlib.util, os, sys
path, wrap = sys.argv[1], sys.argv[2]
loader = importlib.machinery.SourceFileLoader("backfill", path)
B = importlib.util.module_from_spec(importlib.util.spec_from_loader("backfill", loader))
loader.exec_module(B)
if wrap == "listed":
    listed = B.transcripts
    B.transcripts = lambda env: listed(env) + [os.path.join(os.path.dirname(listed(env)[0]), "h-removed.jsonl")]
else:
    summary = B.summary
    def reading(p, conversation):
        print("READ " + p, file=sys.stderr)
        return summary(p, conversation)
    B.summary = reading
sys.exit(B.main(sys.argv[3:], dict(os.environ)))
'''

def harness(home_, wrap, *args):
    return subprocess.run([sys.executable, "-c", HARNESS, os.path.join(plugin, "hooks", "blueprint-backfill.py"), wrap,
                           "look"] + list(args), capture_output=True, text=True, env=environ(home_), timeout=120)

# 1. A transcript Claude Code removes after the look listed it and before the look read it.
h9 = home("removed")
transcript(h9, "h-kept", shop, ["main"])
r = harness(h9, "listed", "--json")
r_text = harness(h9, "listed")
check("a transcript removed between its listing and its reading is not listed, nor called unreadable; the look "
      "counts it in one line",
      r.returncode == 0 and set(records(r)) == {"h-kept"} and "unreadable" not in r_text.stdout
      and re.search(r"^1 session removed while the look ran: not listed$", r_text.stdout, re.M),
      r.stdout[-600:] + r_text.stdout[-800:] + r.stderr[-600:])

# 2. --send --session reads the named sessions and their /clear predecessors, no other.
h10 = home("named")
transcript(h10, "n-before", shop, ["feat/named", "HEAD"])
transcript(h10, "n-named", shop, ["HEAD"], derived=[("n-before", "clear")], start=2)
for k in range(3):
    transcript(h10, "n-other%d" % k, shop, ["main"], start=4 + k)
r = harness(h10, "reads", "--send", "--session", "n-named")
read = {os.path.splitext(os.path.basename(l[5:]))[0] for l in r.stderr.splitlines() if l.startswith("READ ")}
check("--send --session reads only the named session and its /clear predecessor (for its branch), never the "
      "machine's other sessions, and sends it on the predecessor's branch",
      r.returncode == 0 and read == {"n-named", "n-before"} and LAST.get(("n-named", "")) == "n-named-a0"
      and re.search(r"^sent n-named \(github.com/acme/shop, feat/named\)", r.stdout, re.M),
      "read %s; %s %s" % (sorted(read), r.stdout[-600:], r.stderr[-300:]))

# 3. The secrets masked are the markers stored, a match cut at the boundaries of the values it
# covers, each part masked, and no private key's BEGIN line stored.
h11 = home("masks")
body = "\n".join("INVENTEDBODYLINE%02dAAAAAAAAAAAAAAAA" % k for k in range(3))
pm = transcript(h11, "m-keys", shop, ["main", "main"])
with open(pm, encoding="utf-8") as f:
    mlines = [json.loads(l) for l in f]
# One key whole in one value: the three rules' overlapping spans are one marker.
mlines[2]["message"]["content"] = "made-up key: " + PEM_BEGIN + "\n" + body + "\n" + PEM_END + " (made up)"
# A key whose BEGIN line is one value and its body and END line the next: the match runs
# across both, each value's part is masked (one marker each), the words around it are kept.
mlines[3]["message"]["content"] = [{"type": "tool_use", "id": "made-up-call", "name": "Write", "input": {
    "head": "made-up words before it " + PEM_BEGIN, "tail": body + "\n" + PEM_END + " and the made-up words after it"}}]
# A BEGIN line in prose, the next value opening with a long word: the match takes that word
# (over-masking, as the server's rules do by design) and nothing past it.
mlines[4]["message"]["content"] = [{"type": "tool_use", "id": "made-up-call-2", "name": "Note", "input": {
    "note": "such a file starts with " + PEM_BEGIN, "next": "Neighbourhoodwatchers keep this made-up line"}}]
with open(pm, "w", encoding="utf-8") as f:
    f.write("".join(json.dumps(l) + "\n" for l in mlines))
os.utime(pm, (OLD, OLD))
r = run(h11, "--send", "--session", "m-keys")
stored = b"".join(OBJECTS.get(b.get("sha"), b"") for b in captures() if b["conversation"] == "m-keys").decode("utf-8")
said = re.search(r"; (\d+) secrets? masked", r.stdout)
markers = stored.count("[redacted: ")
check("the secrets masked are the markers stored: overlapping matches of one key are one, a match across two values "
      "one in each",
      r.returncode == 0 and said and int(said.group(1)) == markers == 5, "said %s, stored %d; %s" % (
          said and said.group(1), markers, r.stdout[-600:]))
check("a key whose BEGIN line is one value and its body and END line the next: nothing of the body is stored, the "
      "words outside the match are",
      "INVENTEDBODYLINE" not in stored and "made-up words before it [redacted: " in stored
      and "] and the made-up words after it" in stored and " keep this made-up line" in stored,
      "%d bytes stored" % len(stored))
check("no private key's BEGIN line and no key body is stored",
      stored and "BEGIN INVENTED PRIVATE KEY" not in stored and "INVENTEDBODYLINE" not in stored,
      "%d bytes stored" % len(stored))

# ---- end of cases ------------------------------------------------------------------------

server.shutdown()
failed = 0
for name, ok, detail in results:
    print("PASS %s" % name if ok else "FAIL %s\t%s" % (name, detail))
    failed += not ok
if len(sys.argv) <= 2:
    shutil.rmtree(work, ignore_errors=True)
sys.exit(1 if failed else 0)
