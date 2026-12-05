#!/usr/bin/env python3
"""Send what is new of a Claude Code conversation to Blueprint (CAH-1).

  blueprint-capture.py send [--transcript PATH | --session-id ID]   bin/blueprint-send: send now

The capture worker (blueprint-capture-worker.py run) calls capture() each time a hook wakes
it; bin/blueprint-send calls it for the conversation it names, or this project's newest.
Nobody is asked: BLUEPRINT_CAPTURE=off, the one personal setting, keeps the hook from waking
the worker at all (blueprint-capture-worker.py).

One capture, in this order, every failure one line and nothing captured:

1. Not in Blueprint's own worktrees (a path holding .blueprint-worktrees/).
2. The repository is named from the clone's origin remote by blueprint-pv4's repository_of
   (Blueprint's PlainRepository rules; scripts/fixtures/plain-repository holds the server's
   vectors, byte for byte).
3. Host: BLUEPRINT_HOST_URL, else the /blueprint connect record in the git dir, else the
   blueprint-pv4 connect record, else the one host blueprint-pv4 login signed this laptop in
   to. The record's sessionId is the Blueprint session the capture is about. Token:
   BLUEPRINT_ACCESS_TOKEN, else the blueprint CLI's credentials file, else blueprint-pv4
   login's, for the host's origin.
4. Once a session it asks Blueprint whether the repository is the organisation's
   (CapturedRepositories); the answer is kept in <state>/sessions/<session>.json, and a
   repository that is not sends nothing more.
5. It asks where the main thread stands (CaptureProgress) and takes the whole lines after
   that one (ending in a newline) that carry a uuid and the conversation's sessionId.
6. Binary content (a {"type": "base64", "data": ...} source) becomes "[binary: <n> bytes]";
   every string value goes to POST /secret-check, the values joined by newlines into pieces
   under 1 MiB, and a match is masked as [redacted: <rule>] in the values it covers. A line
   neither changed is sent byte for byte; a changed one is written again as compact JSON.
7. An upload grant, the bytes to the bucket as text/plain with their SHA-256 checksum, then
   CaptureConversation names them.
"""

import base64
import hashlib
import importlib.machinery
import importlib.util
import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
import uuid

HERE = os.path.dirname(os.path.abspath(__file__))
TIMEOUT = 5
# /secret-check reads at most 1 MiB of JSON; each request carries less. The text goes in
# blocks of BLOCK characters, and each piece repeats the last OVERLAP blocks of the one
# before, so a secret shorter than OVERLAP * BLOCK characters across the cut is found.
CHECK_BYTES = 900_000
BLOCK = 8_192
OVERLAP = 2
# blueprint-pv4's routes (modules/conversations/module.yaml: CapturedRepositories and
# CaptureProgress are read models served as JSON rows under /api, CaptureConversation a
# command taking a JSON body).
REPOSITORIES_PATH = "/api/conversations/captured-repositories"
PROGRESS_PATH = "/api/conversations/capture-progress"
CAPTURE_PATH = "/api/conversations/capture-conversation"
DESIGN_RUN = re.compile(r"\.blueprint-worktrees/.")

SENT, FAILED, SKIPPED = 0, 1, 2


class Unreachable(Exception):
    pass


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


def find_transcript(env, project, session_id):
    """This project's transcript for session_id, else its newest one, else ""."""
    config = env.get("CLAUDE_CONFIG_DIR") or os.path.join(home(env), ".claude")
    folder = os.path.join(config, "projects", re.sub(r"[^A-Za-z0-9]", "-", os.path.realpath(project)))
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

def new_lines(path, conversation, after):
    """[(raw line, entry)]: the whole lines after the one whose uuid is after (all, with
    after ""), that carry a uuid and whose sessionId is the conversation; None when no
    line carries after."""
    with open(path, "rb") as f:
        data = f.read()
    out, found = [], not after
    for raw in data.split(b"\n")[:-1]:  # what follows the last newline is not a whole line yet
        try:
            entry = json.loads(raw.decode("utf-8"))
        except ValueError:
            continue
        if not isinstance(entry, dict) or not isinstance(entry.get("uuid"), str) or not entry["uuid"]:
            continue
        if not found:
            found = entry["uuid"] == after
        elif entry.get("sessionId") == conversation:
            out.append((raw, entry))
    return out if found else None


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
        if status != 200 or not isinstance(answer, dict) or not isinstance(answer.get("spans"), list):
            return "the secret check answered %d; nothing was sent" % status
        found = [s for s in answer["spans"] if isinstance(s, dict)]
        at = from_utf16(piece, [s.get("start", 0) for s in found] + [s.get("end", 0) for s in found])
        spans += [(offset + at[s.get("start", 0)], offset + at[s.get("end", 0)], str(s.get("rule", "secret"))) for s in found]
    return sorted(set(spans))  # a match in the overlap of two pieces comes back from both


def redact(text, spans):
    """Each span replaced by a marker; a span that starts inside the one before extends
    that marker to its own end."""
    out, last = [], 0
    for start, end, rule in spans:
        if start < last:
            last = max(last, end)
            continue
        out.append(text[last:start])
        out.append("[redacted: %s]" % rule)
        last = end
    out.append(text[last:])
    return "".join(out)


def masked(host, token, lines):
    """(the object's bytes, how many secrets were masked) for lines, or a string saying why
    the secret check could not run."""
    entries = [entry for _, entry in lines]
    changed = [unbinary(entry) for entry in entries]
    slots = [(i, c, k) for i, entry in enumerate(entries) for c, k in strings(entry, [])]
    values = [c[k] for _, c, k in slots]
    spans = secret_spans(host, token, "\n".join(values))
    if isinstance(spans, str):
        return spans
    at = 0
    for (i, c, k), value in zip(slots, values):
        end = at + len(value)
        mine = [(max(s, at) - at, min(e, end) - at, rule) for s, e, rule in spans if s < end and at < e]
        if mine:
            c[k] = redact(value, mine)
            changed[i] = True
        at = end + 1
    # A lone surrogate (JSON "\\udXXX", as JavaScript writes half an emoji) is written back as that escape.
    out = [json.dumps(entry, ensure_ascii=False, separators=(",", ":")).encode("utf-8", "backslashreplace") if changed[i]
           else raw for i, ((raw, _), entry) in enumerate(zip(lines, entries))]
    return b"".join(line + b"\n" for line in out), len(spans)


# ---- Blueprint --------------------------------------------------------------

def request(url, body, headers, method="POST"):
    req = urllib.request.Request(url, data=body, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=TIMEOUT) as res:
            return res.status, res.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()
    except (urllib.error.URLError, OSError, ValueError) as e:
        raise Unreachable(str(getattr(e, "reason", e)))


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
    path = os.path.join(state_dir(env), "sessions", slug(conversation) + ".json")
    try:
        with open(path, encoding="utf-8") as f:
            kept = json.load(f)
        if kept.get("repository") == repository and isinstance(kept.get("captured"), bool):
            return kept["captured"]
    except (OSError, ValueError, AttributeError):
        pass
    status, rows = get_rows(host, token, REPOSITORIES_PATH, {"repository": repository})
    if status != 200 or rows is None:
        return "Blueprint's CapturedRepositories answered %d; nothing was sent" % status
    captured = any(r.get("repository") == repository for r in rows)
    try:
        os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
        with open(path, "w", encoding="utf-8") as f:
            json.dump({"repository": repository, "captured": captured}, f)
    except OSError:
        pass
    return captured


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
        return "", "the upload was not granted (%s); nothing was sent" % why
    fields = [(str(k), str(v)) for k, v in grant["fields"].items()]
    names = {k for k, _ in fields}
    if "Content-Type" not in names:
        fields.append(("Content-Type", "text/plain"))
    if "x-amz-checksum-sha256" not in names:
        fields += [("x-amz-checksum-algorithm", "SHA256"), ("x-amz-checksum-sha256", base64.b64encode(digest).decode())]
    body, kind = multipart(fields, data)
    status, _ = request(grant["url"], body, {"Content-Type": kind})
    if not 200 <= status < 300:
        return "", "the store refused the upload (%d); nothing was captured" % status
    return str(grant.get("object_url", "")), ""


# ---- the capture --------------------------------------------------------------

def no_login():
    return "no Blueprint login on this laptop: run `blueprint-pv4 login --host <url>`; nothing was sent"


def no_token(host):
    return "no Blueprint sign-in for %s: run `blueprint-pv4 login --host %s`; nothing was sent" % (host, host)


def capture(env, project, cwd, transcript, session_id):
    """(SENT, FAILED or SKIPPED, one line): what is new of the conversation, sent."""
    if any(d and DESIGN_RUN.search(d) for d in (project, cwd)):
        return SKIPPED, "a Blueprint design run (.blueprint-worktrees/) is not captured"
    if not transcript:
        transcript = find_transcript(env, project, session_id)
    if not transcript or not os.path.isfile(transcript):
        return FAILED, "no transcript of this conversation was found; nothing was sent"
    conversation = session_id or os.path.splitext(os.path.basename(transcript))[0]
    remote = origin(project)
    repository = repository_of(remote) if remote else ""
    if not repository:
        return SKIPPED, "this clone has no origin remote; nothing was sent"
    host, about = target(env, project)
    if not host:
        return FAILED, no_login()
    token = token_of(env, host)
    if not token:
        return FAILED, no_token(host)
    try:
        ours = organisations(env, host, token, conversation, repository)
        if isinstance(ours, str):
            return FAILED, ours
        if not ours:
            return SKIPPED, "%s is not one of the organisation's repositories in Blueprint; nothing was sent" % repository
        status, rows = get_rows(host, token, PROGRESS_PATH, {"repository": repository, "conversation": conversation})
        if status != 200 or rows is None:
            return FAILED, "Blueprint's CaptureProgress answered %d; nothing was sent" % status
        after = next((str(r.get("last") or "") for r in rows if not r.get("thread")), "")
        lines = new_lines(transcript, conversation, after)
        if lines is None:
            return FAILED, "Blueprint has captured %s through line %s, which the transcript does not hold; nothing was sent" % (
                conversation, after)
        if not lines:
            return SENT, "nothing new in %s" % conversation
        prepared = masked(host, token, lines)
        if isinstance(prepared, str):
            return FAILED, prepared
        data, secrets = prepared
        url, why = upload(host, token, data)
        if why:
            return FAILED, why
        # CaptureConversation's fields (blueprint-pv4 modules/conversations/module.yaml:221-241);
        # thread, after and branch are optional there, and left out when blank: the main thread,
        # its first segment, a line naming no branch.
        body = {"repository": repository, "conversation": conversation, "last": lines[-1][1]["uuid"],
                "lines": len(lines), "url": url, "sha": hashlib.sha256(data).hexdigest(), "size": len(data)}
        if after:
            body["after"] = after
        branch = next((e["gitBranch"] for _, e in lines if isinstance(e.get("gitBranch"), str) and e["gitBranch"]), "")
        if branch:
            body["branch"] = branch
        if about:
            body["session"] = about
        status, answer = post_json(host, token, CAPTURE_PATH, body)
        if not 200 <= status < 300:
            said = answer.get("message") or answer.get("error") if isinstance(answer, dict) else ""
            return FAILED, "CaptureConversation was refused (%s); the lines are not captured" % (said or status)
    except Unreachable as e:
        return FAILED, "Blueprint is unreachable at %s (%s); nothing was sent" % (host, e)
    except OSError as e:
        return FAILED, "could not read the conversation (%s); nothing was sent" % e
    return SENT, "sent %d lines of %s to Blueprint's capture of %s; %d secret%s masked" % (
        len(lines), conversation, repository, secrets, "" if secrets == 1 else "s")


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
    code, line = capture(env, project, "", opts.get("--transcript", ""), opts.get("--session-id", ""))
    print("blueprint-send: " + line)
    return 0 if code == SENT else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:], dict(os.environ)))
