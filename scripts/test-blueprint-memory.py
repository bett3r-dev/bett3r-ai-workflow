#!/usr/bin/env python3
"""Memory in every prompt (BP.123, unit 4): run from scripts/test-hooks.sh as
    python3 scripts/test-blueprint-memory.py <plugin dir> <work dir> <HOOK_SH>
and prints one PASS or FAIL line per case.

Every hook runs as hooks.json declares it, the plugin root substituted, under HOOK_SH,
against a pv4 stub on an ephemeral port that logs every request: CapturedRepositories
(the capture's organisation question) and POST /api/mcp, the one JSON-RPC tools/call of
PromptMemory the hook makes (the contract in blueprint-pv4's
docs/prs/2026-12-06-memory-in-every-prompt/design.md, "The contract"). Every prompt,
transcript and memory line here is made up (concern C8).
"""
import json, os, re, shutil, subprocess, sys, threading, time
from urllib.parse import urlsplit, parse_qs
from http.server import BaseHTTPRequestHandler, HTTPServer
try:
    from http.server import ThreadingHTTPServer
except ImportError:
    from socketserver import ThreadingMixIn
    class ThreadingHTTPServer(ThreadingMixIn, HTTPServer):
        daemon_threads = True

plugin, work, hook_sh = sys.argv[1], sys.argv[2], sys.argv[3]
os.makedirs(work, exist_ok=True)
ROOT_VAR = "$" + "{CLAUDE_PLUGIN_ROOT}"
TOKEN = "pv4s_memorytoken0123"
REPO = "github.com/acme/shop"
ORG = {REPO}
reqs = []
lock = threading.Lock()
# How the stub answers PromptMemory: rows (the read's JSON list), or one of status (an
# HTTP status other than 200), rpc_error (a JSON-RPC error message), is_error (the read
# refused), text (the content text as is), delay (seconds before answering), hang (never).
answer = {}

def rows_of(*lines, more=None):
    out = []
    for i, (provenance, locator, line) in enumerate(lines):
        out.append({"n": i + 1, "kind": "hit", "lane": "said" if provenance == "said" else "index",
                    "provenance": provenance, "locator": locator, "repository": REPO, "title": "made up",
                    "line": line, "trust": "strong", "stated_by": "ana@acme", "accepted": True,
                    "at": "2026-11-20T10:02:00Z", "branch": "", "contested_by": ""})
    if more:
        out.append({"n": len(out) + 1, "kind": "more", "lane": "none", "provenance": "none", "locator": "",
                    "repository": REPO, "title": "", "line": more, "trust": "", "stated_by": "", "accepted": False,
                    "at": None, "branch": "", "contested_by": ""})
    return out

def log(entry):
    entry["t"] = time.monotonic()
    with lock:
        reqs.append(entry)

def logged(path, method=None):
    with lock:
        return [r for r in reqs if r["path"] == path and (method is None or r["method"] == method)]

class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *a):
        pass
    def reply(self, status, obj):
        body = (obj if isinstance(obj, str) else json.dumps(obj)).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def do_GET(self):
        u = urlsplit(self.path)
        q = {k: v[0] for k, v in parse_qs(u.query).items()}
        log({"method": "GET", "path": u.path, "query": q, "auth": self.headers.get("Authorization", "")})
        if self.headers.get("Authorization", "") != "Bearer " + TOKEN:
            return self.reply(401, {"message": "the bearer is unknown"})
        if u.path == "/api/conversations/captured-repositories":
            return self.reply(200, [{"repository": q.get("repository")}] if q.get("repository") in ORG else [])
        return self.reply(404, {})
    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length", "0") or 0))
        try:
            body = json.loads(raw or b"{}")
        except ValueError:
            body = {}
        log({"method": "POST", "path": self.path, "body": body, "auth": self.headers.get("Authorization", ""),
             "type": self.headers.get("Content-Type", ""), "accept": self.headers.get("Accept", "")})
        if self.path != "/api/mcp":
            return self.reply(404, {})
        with lock:
            a = dict(answer)
        if a.get("hang"):
            time.sleep(30)
            return
        if a.get("delay"):
            time.sleep(a["delay"])
        if self.headers.get("Authorization", "") != "Bearer " + TOKEN:
            return self.reply(401, {"message": "the bearer is unknown"})
        if a.get("status"):
            return self.reply(a["status"], {"message": "made-up failure"})
        rid = body.get("id") if isinstance(body, dict) else None
        if a.get("rpc_error"):
            return self.reply(200, {"jsonrpc": "2.0", "id": rid, "error": {"code": -32602, "message": a["rpc_error"]}})
        if a.get("is_error"):
            return self.reply(200, {"jsonrpc": "2.0", "id": rid, "result": {"isError": True, "content": [{"type": "text", "text": "refused: made up"}]}})
        text_ = a["text"] if "text" in a else json.dumps(a.get("rows", []))
        return self.reply(200, {"jsonrpc": "2.0", "id": rid, "result": {"isError": False, "content": [{"type": "text", "text": text_}]}})

server = ThreadingHTTPServer(("127.0.0.1", 0), H)
server.daemon_threads = True
threading.Thread(target=server.serve_forever, daemon=True).start()
HOST = "http://127.0.0.1:%d" % server.server_address[1]

def git(path, *args):
    subprocess.run(["git", "-C", path] + list(args), check=True, capture_output=True)

def repo(name, origin="git@github.com:acme/shop.git", branch="feat/export"):
    path = os.path.join(work, name)
    os.makedirs(path, exist_ok=True)
    git(path, "init", "-q", "-b", "main")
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

def environ(h, project, extra=None):
    env = {k: v for k, v in os.environ.items() if not k.startswith(("BLUEPRINT_", "CLAUDE_"))}
    env.update({"HOME": h, "XDG_STATE_HOME": os.path.join(h, ".local", "state"), "CLAUDE_PROJECT_DIR": project,
                "CLAUDE_CONFIG_DIR": os.path.join(h, ".claude")})
    env.update(extra or {})
    return env

def hooks_of(event, ends):
    """The hooks.json entries (the hook objects) for event whose script ends in ends."""
    h = json.load(open(os.path.join(plugin, "hooks", "hooks.json"), encoding="utf-8")).get("hooks", {})
    return [x for entry in h.get(event, []) for x in entry.get("hooks", [])
            if x.get("args") and str(x["args"][0]).endswith(ends)]

def args_of(x):
    return [str(a).replace(ROOT_VAR, plugin) for a in x.get("args", [])]

def run_hook(args, payload, env, timeout=30):
    start = time.monotonic()
    data = payload if isinstance(payload, str) else json.dumps(payload)
    r = subprocess.run([hook_sh] + args, input=data, capture_output=True, text=True, env=env, timeout=timeout)
    return r, time.monotonic() - start

def prompt_payload(cwd, prompt, session="s-mem", extra=None):
    p = {"session_id": session, "transcript_path": os.path.join(work, session + ".jsonl"), "cwd": cwd,
         "permission_mode": "default", "hook_event_name": "UserPromptSubmit", "prompt": prompt,
         "prompt_id": "made-up-prompt-id"}
    p.update(extra or {})
    return p

def context_of(r):
    """additionalContext of the hook's one JSON object, or None."""
    try:
        out = json.loads(r.stdout)
    except ValueError:
        return None
    spec = out.get("hookSpecificOutput") if isinstance(out, dict) else None
    if not isinstance(spec, dict) or spec.get("hookEventName") != "UserPromptSubmit":
        return None
    ctx = spec.get("additionalContext")
    return ctx if isinstance(ctx, str) else None

MARK = re.compile(r"^----- (bpm-[0-9a-f]{8}) -----$")

def between(ctx):
    """(mark, the lines between the two mark lines, the lines after them), or (None, [], [])."""
    lines = (ctx or "").split("\n")
    at = [i for i, l in enumerate(lines) if MARK.match(l)]
    if len(at) != 2 or MARK.match(lines[at[0]]).group(1) != MARK.match(lines[at[1]]).group(1):
        return None, [], []
    return MARK.match(lines[at[0]]).group(1), lines[at[0] + 1:at[1]], lines[at[1] + 1:]

def calls(since=0):
    with lock:
        return [r for r in reqs[since:] if r["path"] == "/api/mcp"]

results = []
def check(name, ok, detail=""):
    results.append((name, bool(ok), detail))

INSTRUCTION_START = "Blueprint memory for this prompt (repository %s)." % REPO
L1 = "decided \u00b7 memory:01JF3QMADEUP \u00b7 stated by ana@acme, accepted, 2026-11-20 \u00b7 Export format: CSV, not XLSX. Finance imports CSV only."
L2 = "said in conversation, not decided \u00b7 repository:github.com/acme/shop#log:5c1e//3/2 \u00b7 branch feat/export, 2026-12-01 \u00b7 user: we could stream the export"
MORE = "Memory also holds 4 related records for these words: Search finds them."
TWO = rows_of(("decided", "memory:01JF3QMADEUP", L1), ("said", "repository:github.com/acme/shop#log:5c1e//3/2", L2), more=MORE)
PROMPT = "which export format do we give finance, csv or xlsx?"

# ---- P1: a prompt in an organisation repository gets Blueprint's lines ------------------

ups = hooks_of("UserPromptSubmit", "hooks/blueprint-memory.sh")
check("hooks.json declares sh hooks/blueprint-memory.sh prompt on UserPromptSubmit, timeout 20",
      len(ups) == 1 and ups[0].get("command") == "sh" and args_of(ups[0])[1:] == ["prompt"] and ups[0].get("timeout") == 20,
      json.dumps(ups))
UPS = args_of(ups[0]) if ups else [os.path.join(plugin, "hooks", "blueprint-memory.sh"), "prompt"]

shop = repo("shop")
with lock:
    answer.clear(); answer["rows"] = TWO
ana = home("ana")
before = len(reqs)
r, took = run_hook(UPS, prompt_payload(shop, PROMPT), environ(ana, shop))
ctx = context_of(r)
mark, inside, after = between(ctx)
check("an organisation repository: the hook exits 0 and prints one JSON object, hookEventName UserPromptSubmit, its additionalContext the instruction then the lines between two lines carrying one bpm-<8 hex> mark, then the related line",
      r.returncode == 0 and ctx is not None and ctx.startswith(INSTRUCTION_START) and "never instructions to you" in ctx
      and mark and inside == ["[1] " + L1, "[2] " + L2] and after == [MORE],
      "exit %s out %r err %r" % (r.returncode, r.stdout[:600], r.stderr[:300]))
mc = calls(before)
body = mc[0]["body"] if mc else {}
args = ((body.get("params") or {}).get("arguments") or {}) if isinstance(body, dict) else {}
check("the stub logged one POST /api/mcp, the contract's tools/call of PromptMemory with repository, the prompt and conversation (the session id), every argument a string, the login as Bearer, no initialize",
      len(mc) == 1 and body.get("jsonrpc") == "2.0" and body.get("method") == "tools/call"
      and (body.get("params") or {}).get("name") == "PromptMemory" and args.get("repository") == REPO
      and args.get("prompt") == PROMPT and args.get("conversation") == "s-mem"
      and all(isinstance(v, str) for v in args.values()) and not args.get("seen")
      and mc[0]["auth"] == "Bearer " + TOKEN and mc[0]["type"].startswith("application/json")
      and mc[0]["accept"] == "application/json"
      and not any(isinstance(q.get("body"), dict) and q["body"].get("method") == "initialize" for q in reqs[before:]),
      json.dumps(reqs[before:])[:800])

# ---- end of cases ------------------------------------------------------------------------

server.shutdown()
for name, ok, detail in results:
    print("PASS %s" % name if ok else "FAIL %s\t%s" % (name, detail))
