#!/usr/bin/env python3
"""The sidekick session of a Claude Code conversation: run from scripts/test-hooks.sh as
    python3 scripts/test-blueprint-sidekick.py <plugin dir> <work dir> <HOOK_SH>
and prints one PASS or FAIL line per case.

The contract is blueprint-pv4's docs/prs/2026-12-30-blueprint-follows-claude-code/contract.md.
The hook runs as hooks.json declares it, the plugin root substituted, under HOOK_SH, this
process standing in for Claude Code (its pid is CLAUDE_PID). Every conversation is made up.
"""
import json, os, stat, subprocess, sys

plugin, work, hook_sh = sys.argv[1], sys.argv[2], sys.argv[3]
os.makedirs(work, exist_ok=True)
ROOT_VAR = "$" + "{CLAUDE_PLUGIN_ROOT}"
REPO = "github.com/acme/shop"
PID = str(os.getpid())

results = []
def check(name, ok, detail=""):
    results.append((name, bool(ok), detail))

def repo(name, origin="git@github.com:Acme/Shop.git"):
    path = os.path.join(work, name)
    os.makedirs(path, exist_ok=True)
    subprocess.run(["git", "init", "-q", path], check=True)
    subprocess.run(["git", "-C", path, "remote", "add", "origin", origin], check=True)
    return path

def home(name):
    path = os.path.join(work, "home-" + name)
    os.makedirs(path, exist_ok=True)
    return path

def state(h, *parts):
    return os.path.join(h, ".local", "state", "blueprint", "capture", *parts)

def environ(h, project, extra=None):
    env = {k: v for k, v in os.environ.items() if not k.startswith(("BLUEPRINT_", "CLAUDE_"))}
    env.update({"HOME": h, "XDG_STATE_HOME": os.path.join(h, ".local", "state"), "CLAUDE_PROJECT_DIR": project,
                "CLAUDE_CONFIG_DIR": os.path.join(h, ".claude")})
    env.update(extra or {})
    return env

def load(path):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return None

def put(path, obj):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        json.dump(obj, f)

def mode(path):
    return stat.S_IMODE(os.stat(path).st_mode) if os.path.exists(path) else None

shop = repo("shop")

# ---- the hook: which conversation this Claude Code is in -------------------------------

declared = json.load(open(os.path.join(plugin, "hooks", "hooks.json"), encoding="utf-8"))["hooks"]
wired = [(event, entry.get("matcher"), x.get("command"), len(x["args"]), x.get("timeout")) for event in sorted(declared)
         for entry in declared[event] for x in entry["hooks"] if str(x["args"][0]).endswith("hooks/blueprint-sidekick.sh")]
check("hooks.json declares sh hooks/blueprint-sidekick.sh once on SessionStart and once on UserPromptSubmit, no matcher, 5 s",
      wired == [("SessionStart", None, "sh", 1, 5), ("UserPromptSubmit", None, "sh", 1, 5)], json.dumps(wired))
HOOK = os.path.join(plugin, "hooks", "blueprint-sidekick.sh")

def hook(h, event, conversation, project=None, extra=None, **payload):
    project = project or shop
    body = dict({"session_id": conversation, "transcript_path": os.path.join(work, conversation + ".jsonl"),
                 "cwd": project, "hook_event_name": event}, **payload)
    r = subprocess.run([hook_sh, HOOK], input=json.dumps(body), capture_output=True, text=True, timeout=30,
                       env=environ(h, project, dict({"CLAUDE_PID": PID}, **(extra or {}))))
    return r.returncode == 0 and r.stdout == "" and r.stderr == ""

ana = home("hook")
mine = state(ana, "sessions", PID + ".json")
quiet = hook(ana, "SessionStart", "c-one", source="startup")
kept = load(mine) or {}
check("SessionStart writes sessions/<CLAUDE_PID>.json: the conversation, its transcript, cwd and when, printing nothing",
      quiet and {k: kept.get(k) for k in ("conversation", "transcript", "cwd")} == {
          "conversation": "c-one", "transcript": os.path.join(work, "c-one.jsonl"), "cwd": shop}
      and set(kept) == {"conversation", "transcript", "cwd", "at"} and kept["at"].endswith("Z"), json.dumps(kept))
check("the file and its folder are the owner's alone, and no temporary file is left",
      mode(mine) == 0o600 and mode(os.path.dirname(mine)) == 0o700 and os.listdir(os.path.dirname(mine)) == [PID + ".json"],
      "%s %s %s" % (mode(mine), mode(os.path.dirname(mine)), os.listdir(os.path.dirname(mine))))

bob = home("prompt")
quiet = hook(bob, "UserPromptSubmit", "c-prompt", prompt="add price alerts", extra={"BLUEPRINT_CAPTURE": "off"})
check("UserPromptSubmit writes it too (a session older than the plugin), with BLUEPRINT_CAPTURE=off as well, and never the prompt",
      quiet and (load(state(bob, "sessions", PID + ".json")) or {}).get("conversation") == "c-prompt"
      and "price alerts" not in open(state(bob, "sessions", PID + ".json")).read())
hook(bob, "UserPromptSubmit", "c-child", prompt="look around", agent_id="a1")
check("a subagent's prompt leaves it alone", load(state(bob, "sessions", PID + ".json"))["conversation"] == "c-prompt")

design = repo(os.path.join("shop.blueprint-worktrees", "s-1"))
cid = home("design")
check("in one of Blueprint's own worktrees nothing is written",
      hook(cid, "SessionStart", "c-design", project=design, source="startup") and not os.path.exists(state(cid, "sessions")))

dan = home("ppid")
r = subprocess.run([hook_sh, HOOK], input=json.dumps({"session_id": "c-ppid", "cwd": shop, "hook_event_name": "SessionStart"}),
                   capture_output=True, text=True, env=environ(dan, shop), timeout=30)
check("without CLAUDE_PID the file is named by the hook's parent, the Claude Code that spawned it",
      r.returncode == 0 and (load(state(dan, "sessions", PID + ".json")) or {}).get("conversation") == "c-ppid", r.stderr)

SIDE = {"host": "http://h", "repository": REPO, "sessionId": "s-1", "name": "Price alerts", "connectedAt": "2026-12-30T10:00:00Z",
        "printed": {"F1": 3}, "rules": [], "touching": [], "commit": "", "discarded": False}
put(state(ana, "sidekick", "c-one.json"), SIDE)
gone = subprocess.Popen(["true"]); gone.wait()
put(state(ana, "sessions", "%d.json" % gone.pid), {"conversation": "c-gone"})
put(state(ana, "sessions", "c-one.json"), {"repository": REPO, "captured": True})  # the capture's own file
quiet = hook(ana, "SessionStart", "c-two", source="clear")
check("after a /clear the file names the new conversation", quiet and (load(mine) or {}).get("conversation") == "c-two", json.dumps(load(mine)))
two = state(ana, "sidekick", "c-two.json")
check("and the sidekick session of the one before is handed on, what was printed included, owner-only",
      load(two) == SIDE and mode(two) == 0o600 and mode(state(ana, "sidekick", "c-one.json")) is not None, json.dumps(load(two)))
check("at SessionStart the file of a Claude Code that is gone is removed, the capture's file of a conversation is not",
      sorted(os.listdir(state(ana, "sessions"))) == sorted([PID + ".json", "c-one.json"]), json.dumps(os.listdir(state(ana, "sessions"))))
hook(ana, "SessionStart", "c-other", source="resume")
check("resuming another conversation in the same Claude Code hands nothing on",
      (load(mine) or {}).get("conversation") == "c-other" and not os.path.exists(state(ana, "sidekick", "c-other.json")))
put(state(ana, "sidekick", "c-other.json"), dict(SIDE, discarded=True))
hook(ana, "SessionStart", "c-after", source="clear")
check("a discarded sidekick is not handed on", not os.path.exists(state(ana, "sidekick", "c-after.json")))

for what, body in (("a payload that is not JSON", "{"), ("a payload with no session id", json.dumps({"hook_event_name": "SessionStart"}))):
    eve = home("bad")
    r = subprocess.run([hook_sh, HOOK], input=body, capture_output=True, text=True, env=environ(eve, shop, {"CLAUDE_PID": PID}), timeout=30)
    check("%s: exit 0, nothing printed, nothing written" % what,
          (r.returncode, r.stdout, r.stderr) == (0, "", "") and not os.path.exists(state(eve, "sessions")), r.stderr)

# ---- end of cases ------------------------------------------------------------------------

for name, ok, detail in results:
    print("PASS %s" % name if ok else "FAIL %s\t%s" % (name, detail))
