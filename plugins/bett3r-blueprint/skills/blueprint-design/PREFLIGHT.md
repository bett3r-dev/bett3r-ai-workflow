# BLUEPRINT board preflight (used by /design)

The capability half of the board-mode gate: what is on disk in this checkout. Run it from the repo root. It reports facts and decides nothing; the table under it decides. `/design` owns the relevance half.

```sh
# --- blueprint preflight ---
# Facts about this checkout's design layer. Decides nothing; the table below
# does that. Every `key: value` line it can print has a row there, and
# scripts/test-blueprint-design.sh asserts both halves of that.
#
# The plugin line leads because it is the one fact that can invalidate every
# line under it — and the whole command around them. A session runs the build
# the version-keyed cache holds, not the source tree you are reading, so if
# those two have drifted, everything below is a correct report from the wrong
# copy of this file. That is worth one line at the top rather than four JSON
# files under ~/.claude/plugins/ once somebody suspects it.
#
# No `exit` anywhere and every variable prefixed: this runs in whatever shell
# the tool call lands in, and it has no business ending it or renaming
# somebody's `path`.

# `CLAUDE_PLUGIN_ROOT` is substituted for *hook* invocations only, so it is
# unset here and cannot answer this. `PATH` can: the cache `bin` directory of
# every enabled plugin is on it, and that directory is keyed by the version —
#     …/plugins/cache/<marketplace>/bett3r-blueprint/<version>/bin
# This skill ships in `bett3r-blueprint` (split out of `bett3r-ai-workflow`
# at its 0.130.0), whose marketplace directory is `bett3r-ai-workflow`. The
# pattern insists on a path segment *before* the plugin one and on the plugin
# segment itself, so neither the marketplace directory nor a sibling plugin
# under it (`bett3r-ai-workflow`, `bett3r-pv3-ai-skills`) reads as this
# plugin and reports its version as ours.
blueprint_plugin_version=''
blueprint_path_rest=$PATH
while [ -n "$blueprint_path_rest" ]; do
  blueprint_path_entry=${blueprint_path_rest%%:*}
  case $blueprint_path_rest in
    *:*) blueprint_path_rest=${blueprint_path_rest#*:} ;;
    *)   blueprint_path_rest='' ;;
  esac
  case $blueprint_path_entry in
    */plugins/cache/*/bett3r-blueprint/*/bin)
      blueprint_plugin_version=${blueprint_path_entry%/bin}
      blueprint_plugin_version=${blueprint_plugin_version##*/} ;;
  esac
done
if [ -n "$blueprint_plugin_version" ]; then
  printf 'plugin: loaded\n'; printf '  version: %s\n' "$blueprint_plugin_version"
else
  printf 'plugin: unknown\n'
fi

blueprint_port=${BLUEPRINT_BOARD_PORT:-3727}

if [ ! -d .blueprint ]; then
  printf 'blueprint_dir: absent\n'
else
  printf 'blueprint_dir: present\n'
  if [ -f .blueprint/graph.json ];  then printf 'graph: present\n';  else printf 'graph: absent\n';  fi
  if [ -f .blueprint/design.json ]; then printf 'design: present\n'; else printf 'design: absent\n'; fi
  if [ -f .blueprint/ops.jsonl ];   then printf 'ops: present\n';    else printf 'ops: absent\n';    fi

  if [ ! -f .mcp.json ]; then
    printf 'mcp: absent\n'
  else
    blueprint_registered=no
    while IFS= read -r blueprint_line || [ -n "$blueprint_line" ]; do
      case $blueprint_line in *blueprint-mcp/bin/blueprint-mcp.mjs*) blueprint_registered=yes ;; esac
    done < .mcp.json
    if [ "$blueprint_registered" = yes ]
      then printf 'mcp: registered\n'
      else printf 'mcp: unregistered\n'
    fi
  fi

  # The line the user launches the board with, read the way the .mcp.json
  # probe reads: line by line, by pattern, no JSON parser. The host's own
  # `blueprint:board` script through its own package manager (`packageManager`,
  # else the lockfile, else npm), with the checkout in front when the script
  # reads BLUEPRINT_CHECKOUT, since a `${BLUEPRINT_CHECKOUT:?}` aborts a
  # background launch unread. No script (or no package.json) gets the blueprint
  # checkout's own bin. `<blueprint checkout>` is left for the agent to resolve.
  blueprint_board_script=no
  blueprint_needs_checkout=no
  blueprint_pm=''
  if [ -f package.json ]; then
    while IFS= read -r blueprint_line || [ -n "$blueprint_line" ]; do
      case $blueprint_line in
        *'"blueprint:board"'*:*)
          blueprint_board_script=yes
          case $blueprint_line in *BLUEPRINT_CHECKOUT*) blueprint_needs_checkout=yes ;; esac ;;
      esac
      case $blueprint_line in
        *'"packageManager"'*'"yarn@'*) blueprint_pm=yarn ;;
        *'"packageManager"'*'"pnpm@'*) blueprint_pm=pnpm ;;
        *'"packageManager"'*'"npm@'*)  blueprint_pm=npm ;;
      esac
    done < package.json
  fi
  if [ -z "$blueprint_pm" ]; then
    if   [ -f pnpm-lock.yaml ];    then blueprint_pm=pnpm
    elif [ -f yarn.lock ];         then blueprint_pm=yarn
    elif [ -f package-lock.json ]; then blueprint_pm=npm
    else                                blueprint_pm=npm
    fi
  fi
  if [ "$blueprint_board_script" = yes ]; then
    blueprint_launch="$blueprint_pm run blueprint:board"
    if [ "$blueprint_needs_checkout" = yes ]; then
      blueprint_launch="BLUEPRINT_CHECKOUT=<blueprint checkout> $blueprint_launch"
    fi
    printf 'board_script: present\n'; printf '  launch: %s\n' "$blueprint_launch"
  else
    printf 'board_script: absent\n'
    printf '  launch: %s\n' 'node <blueprint checkout>/src/apps/sticky-notes-board/bin/blueprint-board.mjs .'
  fi

  if ! command -v curl >/dev/null 2>&1; then
    printf 'board: unknown\n'
  else
    blueprint_body=$( curl -fs --max-time 2 "http://127.0.0.1:$blueprint_port/api/blueprint/status" 2>/dev/null )
    # Which checkout the board serves is not a question about how it spells the
    # path or serialises the answer, so both spellings of this directory are
    # tried (the board resolves symlinks, a shell does not), spaced and
    # compact. A false `other-repo` sends the user hunting for a rival board
    # that is not there, which is worse than the ambiguity it would report.
    blueprint_serving=no
    for blueprint_path in "$PWD" "$( pwd -P )"; do
      case $blueprint_body in
        *"\"repoPath\":\"$blueprint_path\""*|*"\"repoPath\": \"$blueprint_path\""*) blueprint_serving=yes ;;
      esac
    done
    if [ -z "$blueprint_body" ]; then
      printf 'board: off\n'
    elif [ "$blueprint_serving" = yes ]; then
      printf 'board: serving\n';    printf '  status: %s\n' "$blueprint_body"
    else
      printf 'board: other-repo\n'; printf '  status: %s\n' "$blueprint_body"
    fi
  fi
fi

# A hosted connection (BP-277): `/blueprint connect` records the session this
# checkout drives in the git dir. Printed only when the record exists and its
# four fields read, so a checkout that never connected reports as before.
blueprint_record=''
if command -v git >/dev/null 2>&1; then
  blueprint_git_dir=$( git rev-parse --absolute-git-dir 2>/dev/null )
  if [ -n "$blueprint_git_dir" ] && [ -f "$blueprint_git_dir/blueprint-connection.json" ]; then
    blueprint_record=$( tr -d '\n' <"$blueprint_git_dir/blueprint-connection.json" 2>/dev/null )
  fi
fi
if [ -n "$blueprint_record" ]; then
  blueprint_host=$( printf '%s\n' "$blueprint_record" | sed -n 's/.*"host"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' )
  blueprint_session=$( printf '%s\n' "$blueprint_record" | sed -n 's/.*"sessionId"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' )
  blueprint_branch=$( printf '%s\n' "$blueprint_record" | sed -n 's/.*"branchAtConnect"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' )
  blueprint_connected_at=$( printf '%s\n' "$blueprint_record" | sed -n 's/.*"connectedAt"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' )
  if [ -n "$blueprint_host" ] && [ -n "$blueprint_session" ] && [ -n "$blueprint_branch" ] && [ -n "$blueprint_connected_at" ]; then
    printf 'connection: hosted\n'
    printf '  host: %s\n' "$blueprint_host"; printf '  session: %s\n' "$blueprint_session"; printf '  branch: %s\n' "$blueprint_branch"
  fi
fi
# --- end blueprint preflight ---
```

## What each verdict means

| report | meaning | what you do |
|---|---|---|
| `plugin: loaded` | A version-keyed cache directory for this plugin is on `PATH`; the `version:` line under it is the build this session runs, which is a different question from which source tree you are editing. | Nothing, ordinarily. If you have just changed this plugin and the number is the previous release, the change is not loaded: say so before acting on anything you read here; the fix is a version bump and a fresh session. |
| `plugin: unknown` | No cache directory for this plugin on `PATH`: it runs from source, or was never installed from the marketplace. | Not an error. Carry on; if the version matters, read `~/.claude/plugins/installed_plugins.json`. |
| `blueprint_dir: absent` | No design layer here: a fleet worktree, or a repo the extractor never ran in. | Board mode off. Run Steps 1–4 as written and leave the directory absent; it is the marker of "this checkout designs". |
| `blueprint_dir: present`, `graph: absent` | `.blueprint/` exists but the extractor has produced no graph. | Board mode off until it has: ask the user to run the extractor `.blueprint.config.json` declares as `designTooling.extract`, then re-run the preflight. |
| `blueprint_dir: present`, `graph: present` | Reality is on disk. | Board mode is possible; continue down the table. |
| `design: absent`, `ops: absent` | No design session has started here. | The clean start. There is nothing to create: BOARD-SETUP.md §3. |
| `design: present` or `ops: present` | A design layer is already on disk. | The unit you are resuming, or the residue of one that shipped. Ask whose session it is: BOARD-SETUP.md §3. |
| `mcp: registered` | The entry is in `.mcp.json`; that is not the same as the server running. | Call the `status` tool now: BOARD-SETUP.md §1. |
| `mcp: unregistered` / `mcp: absent` | This repo's `.mcp.json` does not register the server (the preflight reads the project file only). | Write the entry, then stop: BOARD-SETUP.md §2. Skip the write when the `mcp__blueprint__*` tools are already in this session (a user-scoped `~/.claude.json`); it would cost a needless restart and a duplicate entry in a git-tracked file. |
| `board_script: present` | `package.json` has a `blueprint:board` script. The `launch:` line under it runs that script through the host's package manager (`packageManager`, else the lockfile, else npm), prefixed with `BLUEPRINT_CHECKOUT=<blueprint checkout>` when the script reads that variable. | The `launch:` line is the one to offer when the board is off: BOARD-SETUP.md §4. Replace `<blueprint checkout>` with the resolved checkout path before handing it over. |
| `board_script: absent` | No `blueprint:board` script, or no `package.json`. The `launch:` line under it runs the board's bin straight from the blueprint checkout, serving this directory. | The same: offer the `launch:` line, with `<blueprint checkout>` resolved first: BOARD-SETUP.md §4. |
| `board: off` | Nothing is serving this repo on :3727. | The normal state before the user launches it. Carry on; the offer comes when the first batch of questions is ready: BOARD-SETUP.md §4. |
| `board: serving` | A board is up on this checkout. The `status:` line under it is the board's whole answer, including `sessions`: how many sessions hold the summon channel (`/api/blueprint/ws`) open. | Compare its `lastSeq` with the `status` tool's; the same number means the link is live. `"sessions":0` means nobody would hear the *Ask Claude* button: open the channel (`blueprint-design`, the summon). A count of one or more is not proof anyone is listening (no heartbeat, so a half-open socket counts) and never decides against opening one; an older board omits the field, which is unknown, never zero. |
| `board: other-repo` | Something holds :3727 serving a different checkout, and the `status:` line says which. | **Name the repo that holds it** (the `repoPath` in the `status:` line is the project root that board serves) before the first proposal: until it is closed this repo's board cannot claim the port, and the screen the user is watching will never move. Then carry on. |
| `board: unknown` | No `curl` here, so the board was not probed. | Say it was not verified rather than reporting it down, and carry on. |
| `connection: hosted` | This checkout is connected to a hosted session (`/blueprint connect` wrote the record in the git dir); the `host:`, `session:` and `branch:` lines under it are the record's, `branch:` being the branch it was connected on. | `blueprint-mcp` works on that hosted session, not this checkout's `.blueprint/` (unless `BLUEPRINT_HOST_URL` is set, which overrides the record), so the `board:` and `blueprint_dir:` rows above describe a local board this session is not designing on: no local board to offer, and the summon arrives through the listener, not `/api/blueprint/ws`. Call `status`, which answers for the hosted session (BOARD-SETUP.md §1); `/blueprint disconnect` returns to a local board. Run `/blueprint status` if the `SessionStart` hook said no listener holds the session. |
