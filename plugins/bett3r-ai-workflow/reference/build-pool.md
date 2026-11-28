# /build — the worktree pool

*Companion to `/build` Step 2, read when `worktree-pool size` reports `pool>0`; not a step to run on its own.*

The git mechanics are `worktree-pool`'s: it provisions, resets, lands and tears down, and ends every call with one `WORKTREE-POOL:v1 cmd=… outcome=…` line. A call that prints no verdict line died before concluding: stop using the pool, check `git status` in the main checkout (a land may have died mid cherry-pick), report it, and finish the remaining slices sequentially in the main tree (`modeReason: no-verdict-line`).

## 1. Provision, before any slice runs

Resolve the install and build commands (the brief's `preconditions`, else the repo's `CLAUDE.md` and `.claude/rules/`; say which; `''` for one the repo lacks). `worktree-pool provision <pool>` requires `outcome=provisioned`. Pass no cloner yourself: the script resolves it (`--clone-deps` > `.blueprint.config.json` `worktreePool.cloneDeps` > `WORKTREE_POOL_CLONE_DEPS` > a `new-worktree` on PATH or at `~/bin/new-worktree`, run as `new-worktree --from <main checkout> --deps-only <worktree>`) and gives each new worktree copy-on-write clones of the main checkout's `node_modules/` and Cargo `target/`, never a bare `git worktree add` + cold install. Say the verdict's `cloner=`, `cloned=` and `fallback=`. `fallback>0` means the default cloner refused (no copy-on-write filesystem, nothing built to clone) and those worktrees install the plain way at their first reset; `cloner=none` means no cloner was found or one was declared off. Then dispatch the `pool-provisioner` (`haiku`) per listed worktree, one at a time and while none of your gates is running: cold builds under a running gate fail it falsely.

`outcome=refused` (`path-exists-not-a-worktree`: leave the path alone; `reused-worktree-holds-work`: name its `path=` as held work for a human), `outcome=failed` (`step=clone-deps` included: a declared cloner failed, or the default one failed after writing a tree; never retry it as a bare add), `outcome=error reason=worktreePool…` (the declaration is not a command string), and a `pool-provisioner` reporting `BLOCKED` take one exit: `worktree-pool teardown` what was added, run every slice sequentially in the main tree (`modeReason: provision-refused|provision-failed`), report why.

## 2. Reset before every take, unconditionally

Before a worktree takes a slice, its first included: `worktree-pool reset <worktree> <task-branch> --install '<cmd>' --build '<cmd>'`, requiring `outcome=reset`. Install and build run whether or not anything changed (a reused tree inherits stale build output), and a warm tree costs time, never correctness. The cloned trees are gitignored, so the reset's clean keeps them and the install runs on top of them; never delete them to "start clean". Never skip it because the lockfile did not move. `outcome=failed step=install|build`: retry the reset a single time, then retire the worktree. `outcome=refused reason=unlanded|dirty`: the worktree holds work; retire it. A retired worktree's slice goes to another worktree, or to the main tree when none is left (`modeReason: worktrees-retired`).

A worktree whose slice did not land takes no further slice until teardown: a reset would switch and clean the slice's work away, and an escalated new-files-only slice is untracked files the dirty check deliberately ignores. Retired, not reset; teardown's refusal keeps the work on disk.

## 3. Dispatch into the worktree

Each ready slice runs the whole of Step 3 there: executor, test-runner, scope-check and verifier receive the worktree path as the project directory, and the commit is made in that worktree. A dependent slice becomes ready only after its parent landed: its reset takes the task-branch tip, and a parent still in a worktree does not exist for it.

In a pool worktree point the scaffolder's `--design`/`--graph` at the main checkout's `.blueprint/design.json` and `.blueprint/graph.json`, and skip the step (*snapshot sha ≠ this worktree's base*) after a sibling has landed since the reset.

## 4. Land in dependency order, parents first

`worktree-pool land <worktree> <sha> --base <reset tip>`, `<reset tip>` being the `tip=` of that worktree's last reset verdict.

A land is a cherry-pick, and a host that merges generated files by keeping one side (a `merge=<driver>` in `.gitattributes`) loses a slice's generated change whenever a sibling changed the same file first. Such a host declares `designTooling.regenerate` (and optionally `designTooling.regenerateCheck`) in `.blueprint.config.json`; `land` runs them on the tip after every pick and commits the regen itself. You run neither by hand.

| Outcome | Action |
|---|---|
| `outcome=landed` | Set `passes: true` now, at the land, with the landed sha: the verdict's `sha=`, the **landed** sha, never the worker's, into `.work/slices.yaml` and a fleet's state file; then push. `already=true` reads the same way (a resumed run re-landing after a crash between land and record): record `sha=`. `regen=committed`: the script regenerated the tip and committed it as `regenSha=`; before `passes: true`, dispatch the `test-runner` on the landed slice's oracle in the main tree, and a red one is `ESCALATE` with the regen commit named. `regen=clean` or `regen=none` needs nothing more. |
| `outcome=refused reason=merge-driver-without-regenerate` | Branch untouched. The pick would hand `paths=` to a custom merge driver (one that keeps a side and expects a regenerate after) while the host declares no `designTooling.regenerate`. `ESCALATE` naming the paths and the missing key; never land it some other way, which leaves the tip stale. |
| `outcome=failed step=regenerate\|regenerate-check\|regenerate-commit` | The slice's commit is on the branch (`sha=`), its generated files not settled. `passes:` stays false: stop landing and `ESCALATE` with the output. |
| `outcome=conflict` | Branch untouched. `ESCALATE` the slice with `paths=`, resolve nothing by hand, dispatch none of its dependants. Its worktree keeps the commit and is retired. |
| `outcome=refused reason=main-checkout-dirty` | Your main tree has tracked modifications: contamination. Stop landing and surface them; a commit or discard made to let a land through is the move this refusal exists to stop. Untracked files refuse nothing. |
| `outcome=refused reason=sha-not-in-worktree` | Read that worktree's `git log`: exactly one commit in `<reset tip>..HEAD` lands; anything else is `ESCALATE`. |
| `outcome=refused reason=sha-not-after-base` | The worker made no commit, so the slice is not built and `passes:` stays false. A red gate: re-dispatch the executor into the same worktree within the fix-round cap, then `ESCALATE` and retire the worktree. |
| `outcome=failed step=cherry-pick` | Git refused before any conflict (an untracked main-tree file in the way, an empty pick). Branch untouched; `ESCALATE` with the output. |
| `outcome=error` | A usage defect, or `reason=tip-moved-after-abort`: stop all landing and inspect the task branch first. |

Workers never write the record: a worker reports facts (its commit sha, gate verdicts, flagged deviations), and you alone write `.work/slices.yaml`, `decisions.md` and `build-summary.md`, in the main tree, after the land, committing the record before the next land (a tracked modification in the main checkout refuses one).

## 5. Tear down when every slice landed

`worktree-pool teardown`; `outcome=removed` ends the pool. `outcome=refused reason=unlanded|dirty` names worktrees still holding work (a commit on no branch, an escalated slice's files): leave them and name them in the Step 5 report. `outcome=failed step=worktree-remove`: report the path, with no forced retry. In the pool, "committed" in the verdict means landed.
