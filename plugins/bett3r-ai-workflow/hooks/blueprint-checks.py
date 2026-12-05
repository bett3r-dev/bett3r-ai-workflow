#!/usr/bin/env python3
"""The pull request check in the developer's Claude Code session (RPC-1, units 2 and 3).

  blueprint-checks.py pull-request          hooks/blueprint-pull-request.sh (PostToolUse): reads
                                            the event on stdin, wakes the report worker, returns
  blueprint-checks.py run-pull-request <job> the report worker
  blueprint-checks.py monitor               monitors/monitors.json's blueprint-checks

When Claude opens a pull request (a Bash call running gh pr create, or a GitHub MCP tool
whose name ends in create_pull_request), the PostToolUse hook finds the pull request in the
tool's result (Claude Code's own tool_response.gitOperation.pr, else the first
https://<host>/<owner>/<repo>/pull/<n> in it), hands {repository, branch, number, url} to a
detached worker, in a session and process group of its own with stdio closed, and returns:
the session never waits for Blueprint. The worker asks Blueprint once a session whether the
repository is the organisation's (the capture's question and its kept answer), then posts
ReportPullRequestOpened (POST /api/branch_overrides/report-pull-request-opened: repository,
branch, number, url, opened_at), its requests and lifetime bounded as the capture's, and
logs its one line to the capture's worker.log and the pull request's status file,
<state>/pull-requests/<repository>-<number>.json. It never retries: a report that fails is
reported by the Steward's poll of open pull requests. BLUEPRINT_CAPTURE=off wakes nothing.

Host, token and repository are the capture's (hooks/blueprint-capture.py: target, token_of,
origin, repository_of): the repository is the checkout's origin, as Blueprint names the
branch's captured conversation; the branch is the call's --head (-H) or the MCP call's head,
else the branch git is on.
"""

import datetime
import importlib.machinery
import importlib.util
import json
import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
REPORT_PATH = "/api/branch_overrides/report-pull-request-opened"
LIFETIME_S = 60.0  # one report, every request in it included
GH_PR_CREATE = re.compile(r"(?:^|[\s;&|(\x60])gh\s+(?:-R\s+\S+\s+|--repo[=\s]\S+\s+)?pr\s+create\b")
HEAD_FLAG = re.compile(r"(?:^|\s)(?:-H|--head)[=\s]+(['\"]?)([^\s'\"]+)\1")
PULL_URL = re.compile(r"https?://[A-Za-z0-9.-]+(?::\d+)?/[^/\s\"']+/[^/\s\"']+/pull/(\d+)")
MCP_CREATE = re.compile(r"^mcp__.+__create_pull_request$")
DESIGN_RUN = re.compile(r"\.blueprint-worktrees/.")


def capture_module():
    """hooks/blueprint-capture.py as a module (no bytecode written): its target, token_of,
    origin, repository_of, request and state_dir are the check's."""
    sys.dont_write_bytecode = True
    loader = importlib.machinery.SourceFileLoader("blueprint_capture", os.path.join(HERE, "blueprint-capture.py"))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader("blueprint_capture", loader))
    loader.exec_module(module)
    return module


def off(env):
    return (env.get("BLUEPRINT_CAPTURE") or "").strip().lower() == "off"


def design_run(path):
    return bool(DESIGN_RUN.search(path.replace(os.sep, "/") + "/"))


def payload_of(raw):
    try:
        payload = json.loads(raw or "{}")
    except ValueError:
        return {}
    return payload if isinstance(payload, dict) else {}


def text(obj, key):
    return obj[key] if isinstance(obj, dict) and isinstance(obj.get(key), str) else ""


def utc_now():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"


def log_line(env, capture, event, session_id, line):
    """One line in the capture's worker.log, in its shape."""
    entry = {"at": utc_now(), "event": event, "session_id": session_id, "transcript_path": "",
             "agent_transcript_path": "", "source": "", "reason": "", "outcome": line}
    os.makedirs(capture.state_dir(env), mode=0o700, exist_ok=True)
    with open(os.path.join(capture.state_dir(env), "worker.log"), "a", encoding="utf-8") as f:
        f.write(json.dumps(entry) + "\n")


# ---- the pull request Claude opened ---------------------------------------------

def pull_request_of(payload):
    """{"number", "url", "head"} of the pull request the tool call created, else None.
    A Bash call counts when its command runs gh pr create; a GitHub MCP tool when its
    name ends in create_pull_request. The pull request is Claude Code's own reading of
    the call (tool_response.gitOperation.pr, action created), else the first pull
    request URL in the result."""
    name, call = text(payload, "tool_name"), payload.get("tool_input")
    call = call if isinstance(call, dict) else {}
    result = payload.get("tool_response")
    if name == "Bash":
        command = text(call, "command")
        if not GH_PR_CREATE.search(command):
            return None
        flag = HEAD_FLAG.search(command)
        head = flag.group(2) if flag else ""
    elif MCP_CREATE.match(name):
        head = text(call, "head")
    else:
        return None
    pr = ((result.get("gitOperation") or {}).get("pr") if isinstance(result, dict) else None) or {}
    if isinstance(pr, dict) and isinstance(pr.get("url"), str) and pr.get("action", "created") == "created":
        found = PULL_URL.search(pr["url"])
        if found:
            return {"number": int(found.group(1)), "url": found.group(0), "head": head}
    try:
        said = result if isinstance(result, str) else json.dumps(result)
    except (TypeError, ValueError):
        return None
    found = PULL_URL.search(said or "")
    if not found:
        return None
    return {"number": int(found.group(1)), "url": found.group(0), "head": head}


def report(env, project, pr, session_id):
    """(failed, one line): ReportPullRequestOpened for pr, bounded, failing open."""
    capture = capture_module()
    capture._deadline = time.monotonic() + capture.PV4.seconds("BLUEPRINT_CHECKS_REPORT_LIFETIME_S", LIFETIME_S)
    capture._request_s = capture.PV4.seconds("BLUEPRINT_CAPTURE_REQUEST_S", capture.REQUEST_S)
    remote = capture.origin(project)
    repository = capture.repository_of(remote) if remote else ""
    if not repository:
        return False, "this clone has no origin remote; pull request #%d was not reported" % pr["number"]
    branch = pr.get("head") or capture.current_branch(project)
    if not branch:
        return False, "pull request #%d was opened from no branch git names; it was not reported" % pr["number"]
    host = capture.target(env, project)[0]
    if not host:
        return True, capture.no_login()
    token = capture.token_of(env, host)
    if not token:
        return True, capture.no_token(host)
    try:
        ours = capture.organisations(env, host, token, session_id or "pull-request", repository)
        if isinstance(ours, str):
            return True, ours
        if not ours:
            return False, "%s is not one of the organisation's repositories in Blueprint; pull request #%d was not reported" % (repository, pr["number"])
        opened = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        status, answer = capture.post_json(host, token, REPORT_PATH, {
            "repository": repository, "branch": branch, "number": pr["number"], "url": pr["url"], "opened_at": opened})
    except capture.Unreachable as e:
        return True, "Blueprint is unreachable at %s (%s); pull request #%d of %s was not reported" % (host, e.args[0], pr["number"], branch)
    if status == 200:
        return False, "reported pull request #%d of %s to Blueprint" % (pr["number"], branch)
    why = (answer.get("message") or answer.get("error") or "") if isinstance(answer, dict) else ""
    return True, "Blueprint answered %d to pull request #%d of %s%s" % (status, pr["number"], branch, ": " + why if why else "")


def run_pull_request(env, raw):
    """The report worker: reports, then logs its line to worker.log and the status file."""
    job = payload_of(raw)
    pr = job.get("pr") if isinstance(job.get("pr"), dict) else {}
    project = text(job, "project")
    try:
        failed, line = report(env, project, pr, text(job, "session_id"))
    except Exception as e:  # a worker has nobody to tell but its log
        failed, line = True, "the pull request report failed (%s: %s)" % (type(e).__name__, e)
    capture = capture_module()
    log_line(env, capture, "PostToolUse", text(job, "session_id"), line)
    remote = capture.origin(project)
    name = "%s-%s" % (capture.repository_of(remote) if remote else "no-origin", pr.get("number", ""))
    capture.write_json(os.path.join(capture.state_dir(env), "pull-requests", capture.slug(name) + ".json"), {
        "at": utc_now()[:19] + "Z", "number": pr.get("number"), "url": pr.get("url"), "branch": pr.get("head") or "",
        "failed": failed, "outcome": line})


def pull_request_hook(env, raw):
    """PostToolUse: hands the pull request the call created to the report worker and returns."""
    if off(env):
        return
    payload = payload_of(raw)
    pr = pull_request_of(payload)
    if not pr:
        return
    project = text(payload, "cwd") or env.get("CLAUDE_PROJECT_DIR") or os.getcwd()
    if design_run(project):
        return  # Blueprint's own worktrees are not captured, so not reported either
    job = json.dumps({"pr": pr, "project": project, "session_id": text(payload, "session_id")})
    if env.get("BLUEPRINT_CAPTURE_FOREGROUND") == "1":
        run_pull_request(env, job)
        return
    subprocess.Popen([sys.executable, os.path.abspath(__file__), "run-pull-request", job], stdin=subprocess.DEVNULL,
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)


# ---- the monitor ------------------------------------------------------------------

def monitor(env):
    """monitors/monitors.json's blueprint-checks. Prints nothing yet; the sh wrapper then
    idles until the session's Claude Code is gone, because a monitor that ends wakes the
    session for a turn (measured on Claude Code 2.1.337)."""
    return


def main(argv, env):
    try:
        if argv[:1] == ["pull-request"]:
            pull_request_hook(env, sys.stdin.read())
        elif argv[:1] == ["run-pull-request"] and len(argv) == 2:
            run_pull_request(env, argv[1])
        elif argv[:1] == ["monitor"]:
            monitor(env)
    except Exception:  # a hook never blocks work, and a worker or monitor has nobody to tell
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:], dict(os.environ)))
