#!/usr/bin/env python3
"""The pull request check (RPC-1): run from scripts/test-hooks.sh as
    python3 scripts/test-blueprint-checks.py <plugin dir> <work dir> <HOOK_SH>
and prints one PASS or FAIL line per case.

Every hook and the monitor run as hooks.json and monitors/monitors.json declare them,
the plugin root substituted, under HOOK_SH, against a pv4 stub on an ephemeral port that
logs every request: CapturedRepositories, ReportPullRequestOpened, ChecksDue (rows and its
live stream, pushing CheckReadyShown, closing, or answering 503 with Retry-After) and
PullRequestCheck. Every check line here is made up (concern C6). The server contract is
assumed from blueprint-pv4 docs/prs/2026-12-05-reader-and-pr-check/design.md, not yet built.
"""
import json, os, queue, re, shutil, signal, subprocess, sys, threading, time
from urllib.parse import urlsplit, parse_qs
from http.server import BaseHTTPRequestHandler, HTTPServer
try:
    from http.server import ThreadingHTTPServer
except ImportError:
    from socketserver import ThreadingMixIn
    class ThreadingHTTPServer(ThreadingMixIn, HTTPServer):
        daemon_threads = True

plugin, work, hook_sh = sys.argv[1], sys.argv[2], sys.argv[3]
ROOT_VAR = "$" + "{CLAUDE_PLUGIN_ROOT}"
TOKEN = "pv4s_checkstoken0123"
ORG = {"github.com/acme/shop"}
reqs = []
lock = threading.Lock()
hold = threading.Event()
release = threading.Event()
due = []          # ChecksDue rows: {repository, branch, number, url}
checks = {}       # (repository, number) -> [line, ...] (PullRequestCheck)
streams = []      # (repository, queue) of the open ChecksDue live streams
stream_503 = []   # Retry-After values, one per next stream request answered 503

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
    def reply(self, status, obj, headers=None):
        body = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        for k, v in (headers or {}).items():
            self.send_header(k, v)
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
        if u.path == "/api/branch_review/checks-due":
            with lock:
                rows = [dict(r) for r in due if r["repository"] == q.get("repository")]
            return self.reply(200, rows)
        if u.path == "/api/branch_review/pull-request-check":
            key = (q.get("repository"), int(q.get("number", "0") or 0))
            with lock:
                lines = list(checks.get(key, []))
            return self.reply(200, [{"repository": key[0], "number": key[1], "n": i + 1, "line": l} for i, l in enumerate(lines)])
        if u.path == "/live/branch_review/checks-due":
            with lock:
                ra = stream_503.pop(0) if stream_503 else None
            if ra is not None:
                return self.reply(503, {"message": "too many streams"}, {"Retry-After": str(ra)})
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-cache")
            self.end_headers()
            self.close_connection = True
            mine = queue.Queue()
            with lock:
                streams.append((q.get("repository"), mine))
            try:
                self.wfile.write(b": open\n\n"); self.wfile.flush()
                while True:
                    try:
                        item = mine.get(timeout=0.5)
                    except queue.Empty:
                        self.wfile.write(b": ping\n\n"); self.wfile.flush()
                        continue
                    if item == "close":
                        return
                    frame = "event: CheckReadyShown\ndata: %s\n\n" % json.dumps({"data": item, "actor": "system"})
                    self.wfile.write(frame.encode()); self.wfile.flush()
            except (OSError, ValueError):
                return
            finally:
                with lock:
                    if (q.get("repository"), mine) in streams:
                        streams.remove((q.get("repository"), mine))
        return self.reply(404, {})
    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length", "0") or 0))
        try:
            body = json.loads(raw or b"{}")
        except ValueError:
            body = {}
        log({"method": "POST", "path": self.path, "body": body, "auth": self.headers.get("Authorization", ""), "held": hold.is_set()})
        if hold.is_set():
            release.wait(10)
        if self.path == "/api/branch_overrides/report-pull-request-opened":
            return self.reply(200, {})
        return self.reply(404, {})

server = ThreadingHTTPServer(("127.0.0.1", 0), H)
server.daemon_threads = True
threading.Thread(target=server.serve_forever, daemon=True).start()
HOST = "http://127.0.0.1:%d" % server.server_address[1]

def push(repository, data):
    with lock:
        for r, q in streams:
            if r == repository:
                q.put(data)

def close_streams():
    with lock:
        for _, q in streams:
            q.put("close")

def wait_for(cond, limit=10.0):
    end = time.monotonic() + limit
    while time.monotonic() < end:
        if cond():
            return True
        time.sleep(0.05)
    return bool(cond())

def git(path, *args):
    subprocess.run(["git", "-C", path] + list(args), check=True, capture_output=True)

def repo(name, branch, origin="git@github.com:acme/shop.git"):
    path = os.path.join(work, name)
    os.makedirs(path, exist_ok=True)
    git(path, "init", "-q", "-b", "main")
    git(path, "remote", "add", "origin", origin)
    git(path, "-c", "user.email=a@b.c", "-c", "user.name=a", "commit", "-q", "--allow-empty", "-m", "init")
    git(path, "checkout", "-q", "-b", branch)
    return path

def home(name, token=TOKEN, captured=None):
    """A person's home: signed in to HOST (blueprint-pv4 login's store) unless token is None;
    captured, a repository the capture already learned is the organisation's."""
    path = os.path.join(work, "home-" + name)
    os.makedirs(os.path.join(path, ".config", "blueprint-pv4"), exist_ok=True)
    if token:
        with open(os.path.join(path, ".config", "blueprint-pv4", "credentials.json"), "w") as f:
            json.dump({"hosts": {HOST: {"token": token}}}, f)
    if captured:
        folder = os.path.join(path, ".local", "state", "blueprint", "capture", "repositories")
        os.makedirs(folder, exist_ok=True)
        with open(os.path.join(folder, re.sub(r"[^A-Za-z0-9._-]", "_", captured) + ".json"), "w") as f:
            json.dump({"captured": True}, f)
    return path

def environ(h, project, extra=None):
    env = {k: v for k, v in os.environ.items() if not k.startswith(("BLUEPRINT_", "CLAUDE_"))}
    env.update({"HOME": h, "XDG_STATE_HOME": os.path.join(h, ".local", "state"), "CLAUDE_PROJECT_DIR": project,
                "CLAUDE_CONFIG_DIR": os.path.join(h, ".claude")})
    env.update(extra or {})
    return env

def hook_args(event, ends, matcher=None):
    """The args of the hooks.json entries for event whose script ends in ends (and whose
    matcher is matcher, when given), the plugin root resolved."""
    h = json.load(open(os.path.join(plugin, "hooks", "hooks.json"), encoding="utf-8")).get("hooks", {})
    out = []
    for entry in h.get(event, []):
        if matcher is not None and entry.get("matcher") != matcher:
            continue
        for x in entry.get("hooks", []):
            args = [str(a).replace(ROOT_VAR, plugin) for a in x.get("args", [])]
            if args and args[0].endswith(ends):
                out.append(args)
    return out

def run_hook(args, payload, env, timeout=20):
    start = time.monotonic()
    data = payload if isinstance(payload, str) else json.dumps(payload)
    r = subprocess.run([hook_sh] + args, input=data, capture_output=True, text=True, env=env, timeout=timeout)
    return r, time.monotonic() - start

def worker_log(h):
    try:
        return [json.loads(l) for l in open(os.path.join(h, ".local", "state", "blueprint", "capture", "worker.log"), encoding="utf-8") if l.strip()]
    except OSError:
        return []

results, printed = [], []
def check(name, ok, detail=""):
    results.append((name, bool(ok), detail))

# ---- P1: Claude opens the pull request; the hook reports it without waiting ----------

shop = repo("shop", "feat/x")
other = repo("other", "feat/z", origin="git@github.com:someone/else.git")
PR_URL = "https://github.com/acme/shop/pull/12"

def bash_payload(command, stdout, cwd, git_pr=True, session="s-pr"):
    response = {"stdout": stdout, "stderr": "", "interrupted": False, "isImage": False, "noOutputExpected": False}
    found = re.search(r"https://\S+/pull/(\d+)", stdout)
    if git_pr and found:
        response["gitOperation"] = {"pr": {"number": int(found.group(1)), "url": found.group(0), "action": "created"}}
    return {"session_id": session, "transcript_path": os.path.join(work, session + ".jsonl"), "cwd": cwd,
            "permission_mode": "auto", "hook_event_name": "PostToolUse", "tool_name": "Bash",
            "tool_input": {"command": command, "description": "made up"}, "tool_response": response,
            "tool_use_id": "toolu_made_up", "duration_ms": 900}

pr_bash = hook_args("PostToolUse", "hooks/blueprint-pull-request.sh", "Bash")
pr_mcp = [a for e in json.load(open(os.path.join(plugin, "hooks", "hooks.json"))).get("hooks", {}).get("PostToolUse", [])
          if re.fullmatch(e.get("matcher", ""), "mcp__plugin_github_github__create_pull_request")
          and not re.fullmatch(e.get("matcher", ""), "Bash")
          for x in e.get("hooks", []) for a in [[str(y).replace(ROOT_VAR, plugin) for y in x.get("args", [])]]
          if a and a[0].endswith("hooks/blueprint-pull-request.sh")]
check("hooks.json declares hooks/blueprint-pull-request.sh on PostToolUse for Bash and for a GitHub MCP tool named *create_pull_request",
      len(pr_bash) == 1 and len(pr_mcp) == 1, json.dumps([pr_bash, pr_mcp]))
pr_args = (pr_bash or [[os.path.join(plugin, "hooks", "blueprint-pull-request.sh")]])[0]

ana = home("ana")
hold.set(); release.clear()
r, took = run_hook(pr_args, bash_payload("gh pr create --fill", PR_URL, shop), environ(ana, shop))
answered_before = not release.is_set()
reported = wait_for(lambda: logged("/api/branch_overrides/report-pull-request-opened"), 10)
release.set(); hold.clear()
rep = logged("/api/branch_overrides/report-pull-request-opened")
body = rep[0]["body"] if rep else {}
check("gh pr create: the hook exits 0 at once (under 1.5 s) while Blueprint still holds every request, printing nothing",
      r.returncode == 0 and took < 1.5 and r.stdout == "" and answered_before, "exit %s took %.2fs out %r" % (r.returncode, took, r.stdout[:200]))
check("gh pr create: the stub logs one report of PR 12 for feat/x of github.com/acme/shop, with its url, a time and the login as Bearer",
      reported and len(rep) == 1 and body.get("number") == 12 and body.get("branch") == "feat/x" and body.get("repository") == "github.com/acme/shop"
      and body.get("url") == PR_URL and re.match(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$", body.get("opened_at", "")) and rep[0]["auth"] == "Bearer " + TOKEN,
      json.dumps(rep)[:400])
check("the worker logs its one line to the capture's worker.log",
      wait_for(lambda: any("reported pull request #12 of feat/x" in l.get("outcome", "") for l in worker_log(ana)), 5), json.dumps(worker_log(ana))[-400:])

fg = {"BLUEPRINT_CAPTURE_FOREGROUND": "1"}
for cmd, out, what in (("gh pr list", PR_URL, "gh pr list printing a pull request URL"),
                       ("echo " + PR_URL, PR_URL, "an echo of a pull request URL"),
                       ("gh pr view 12 --json url", PR_URL, "gh pr view")):
    before = len(logged("/api/branch_overrides/report-pull-request-opened"))
    r, _ = run_hook(pr_args, bash_payload(cmd, out, shop, git_pr=False), environ(ana, shop, fg))
    check("another command reports nothing: " + what, r.returncode == 0 and r.stdout == ""
          and len(logged("/api/branch_overrides/report-pull-request-opened")) == before)

before = len(logged("/api/branch_overrides/report-pull-request-opened"))
r, _ = run_hook(pr_args, bash_payload("cd /tmp && gh pr create --title 'x' --head feat/y --body done", "Creating pull request\n" + PR_URL.replace("12", "13") + "\n", shop, git_pr=False), environ(ana, shop, fg))
rep = logged("/api/branch_overrides/report-pull-request-opened")[before:]
check("gh pr create --head feat/y, its URL only in stdout: reported as PR 13 of feat/y",
      r.returncode == 0 and len(rep) == 1 and rep[0]["body"].get("number") == 13 and rep[0]["body"].get("branch") == "feat/y", json.dumps(rep)[:300])

before = len(logged("/api/branch_overrides/report-pull-request-opened"))
mcp = {"session_id": "s-mcp", "cwd": shop, "hook_event_name": "PostToolUse", "tool_name": "mcp__plugin_github_github__create_pull_request",
       "tool_input": {"owner": "acme", "repo": "shop", "title": "made up", "head": "feat/m", "base": "main"},
       "tool_response": [{"type": "text", "text": json.dumps({"number": 14, "html_url": "https://github.com/acme/shop/pull/14"})}]}
r, _ = run_hook(pr_mcp[0] if pr_mcp else pr_args, mcp, environ(ana, shop, fg))
rep = logged("/api/branch_overrides/report-pull-request-opened")[before:]
check("a GitHub MCP create_pull_request: reported as PR 14 of its head, feat/m",
      r.returncode == 0 and len(rep) == 1 and rep[0]["body"].get("number") == 14 and rep[0]["body"].get("branch") == "feat/m", json.dumps(rep)[:300])

before = len(reqs)
r, _ = run_hook(pr_args, bash_payload("gh pr create --fill", "https://github.com/someone/else/pull/3", other), environ(ana, other, fg))
check("a repository that is not the organisation's: only the organisation question is asked, nothing reported",
      r.returncode == 0 and [q["path"] for q in reqs[before:]] == ["/api/conversations/captured-repositories"], json.dumps(reqs[before:])[:300])

before = len(reqs)
r, _ = run_hook(pr_args, bash_payload("gh pr create --fill", PR_URL, shop), environ(ana, shop, dict(fg, BLUEPRINT_CAPTURE="off")))
check("BLUEPRINT_CAPTURE=off: nothing is asked or reported", r.returncode == 0 and len(reqs) == before)

dead = environ(home("dead-host"), shop, dict(fg, BLUEPRINT_HOST_URL="http://127.0.0.1:9", BLUEPRINT_ACCESS_TOKEN=TOKEN))
r, took = run_hook(pr_args, bash_payload("gh pr create --fill", PR_URL, shop), dict(dead, BLUEPRINT_CAPTURE_FOREGROUND=""))
check("Blueprint down: the hook exits 0 at once and prints nothing", r.returncode == 0 and took < 1.5 and r.stdout == "" and r.stderr == "", "took %.2fs" % took)
r, _ = run_hook(pr_args, bash_payload("gh pr create --fill", PR_URL, shop), dead)
check("Blueprint down: the worker's line says it is unreachable and the PR was not reported",
      any("unreachable" in l.get("outcome", "") and "not reported" in l.get("outcome", "") for l in worker_log(dead["HOME"])), json.dumps(worker_log(dead["HOME"]))[-300:])

for raw, what in (("", "empty stdin"), ("not json /pull/1", "garbage"), ('{"tool_name": "Bash", "tool_input": "x", "tool_response": 5, "x": "/pull/"}', "a payload of the wrong shapes")):
    r, took = run_hook(pr_args, raw, environ(ana, shop))
    check("the hook exits 0 and prints nothing on " + what, r.returncode == 0 and r.stdout == "" and r.stderr == "" and took < 1.5)

try:
    mons = json.load(open(os.path.join(plugin, "monitors", "monitors.json"), encoding="utf-8"))
except (OSError, ValueError) as e:
    mons = str(e)
mon = [m for m in mons if isinstance(m, dict) and m.get("name") == "blueprint-checks"] if isinstance(mons, list) else []
check("monitors/monitors.json declares blueprint-checks: sh on the plugin's hooks/blueprint-checks.sh monitor, a description, no other keys",
      len(mon) == 1 and set(mon[0]) <= {"name", "command", "description", "when"} and mon[0].get("description")
      and mon[0].get("command") == 'sh "' + ROOT_VAR + '/hooks/blueprint-checks.sh" monitor', json.dumps(mons)[:300])
MONITOR = (mon[0]["command"] if mon else 'sh "' + ROOT_VAR + '/hooks/blueprint-checks.sh" monitor').replace(ROOT_VAR, plugin)
if hook_sh != "sh" and MONITOR.startswith("sh "):
    MONITOR = hook_sh + MONITOR[2:]

server.shutdown()
for name, ok, detail in results:
    print("PASS %s" % name if ok else "FAIL %s\t%s" % (name, detail))
