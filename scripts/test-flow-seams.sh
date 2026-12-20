#!/bin/sh
# Oracle for the two generic flow seams added by ESAS-94:
#
#   Seam A — `/start`, `/design`, `/plan` and `/build` record the current mode
#            and work item in `.work/mode.yaml`, overwritten and never appended,
#            and `/start` CLEARS a stale one.
#   Seam B — `/design` Step 1 is a declared extension point where an optional
#            repo-local context provider may contribute grounding items.
#
# Both seams are text a model reads, so most of what they promise can only be
# reviewed. That is not a reason to assert nothing: the failure these seams exist
# to prevent is a *deletion* — the clearing sentence dropped in a tidy-up, or the
# failure-tolerance rule lost when the reference file is next reorganised — and
# deletion is exactly what a presence oracle catches. Wrongness is a review.
#
# One part can be **executed**, and this suite executes it: the marker's own
# field list. `commands/start.md` documents `.work/mode.yaml` as a fenced YAML
# block, and that block is the only specification of the format any of the four
# commands writes. It is extracted here verbatim and parsed, so a block edited
# into something that does not parse — or that quietly grows a fifth field the
# other three commands know nothing about — fails here rather than in a session.
#
# The four assertions named in ESAS-94's "Test seams" line are tagged [SEAM n]
# below, so a reader can check the ticket's contract against this file directly:
#
#   [SEAM 1] `/design` with zero providers is unchanged
#   [SEAM 2] a stale marker from a prior branch is cleared by `/start`
#   [SEAM 3] a throwing provider does not fail `/design`
#   [SEAM 4] the marker distinguishes a re-run `/design` from `/build` on one branch
#
# Run locally:  sh scripts/test-flow-seams.sh
# Exit code is non-zero if anything is broken, so CI fails the PR.
#
# MARKER_PY selects the interpreter that parses the extracted YAML block.

ROOT=$( CDPATH= cd -- "$( dirname -- "$0" )/.." && pwd )
# The Blueprint client (its skills, hooks and bin) moved to plugins/bett3r-blueprint in
# bett3r-ai-workflow 0.130.0; the seams below that cite it read it there.
PLUGIN="$ROOT/plugins/bett3r-ai-workflow"
BP_PLUGIN="$ROOT/plugins/bett3r-blueprint"
START_MD="$PLUGIN/commands/start.md"
DESIGN_MD="$PLUGIN/commands/design.md"
PLAN_MD="$PLUGIN/commands/plan.md"
BUILD_MD="$PLUGIN/commands/build.md"
PROVIDERS_MD="$PLUGIN/CONTEXT-PROVIDERS.md"
PENDING_MD="$BP_PLUGIN/skills/blueprint-pending/SKILL.md"
UNIT_LANE_MD="$PLUGIN/agents/unit-lane.md"
PROVISIONER_MD="$PLUGIN/agents/provisioner.md"
RUN_REPORT_MD="$PLUGIN/commands/run-report.md"
VERIFY_BUILD_MD="$PLUGIN/commands/verify-build.md"
DESIGN_MULTI_MD="$PLUGIN/commands/design-multi.md"
PHASE_MD="$PLUGIN/reference/design-multi-phase-boundary.md"
DESIGN_LANE_MD="$PLUGIN/agents/design-lane.md"
ADR_006_MD="$ROOT/docs/adr/ADR-006-one-program-writes-map-json.md"
ADR_013_MD="$ROOT/docs/adr/ADR-013-a-fleet-orchestrator-is-a-tick-not-a-session.md"
ADR_014_MD="$ROOT/docs/adr/ADR-014-the-md-projection-carries-one-machine-read-line-per-decided-fork.md"
LANE_STEP_FIXTURES="$ROOT/scripts/fixtures/lane-step"
MARKER_PY=${MARKER_PY:-python3}

TMP=$( mktemp -d "${TMPDIR:-/tmp}/flow-seams-test.XXXXXX" ) || exit 1
trap 'rm -rf "$TMP"' EXIT INT TERM

passed=0
failed=0

fail(){
  failed=$(( failed + 1 ))
  printf '  \033[31m✗\033[0m %s\n' "$1"
  shift
  for line in "$@"; do printf '      %s\n' "$line"; done
}

pass(){
  passed=$(( passed + 1 ))
  printf '  \033[32m✓\033[0m %s\n' "$1"
}

# present <file> <literal> <description>
#
# Compares against a whitespace-NORMALISED copy of the file, and normalises the
# needle the same way. These artifacts are hard-wrapped prose: a sentence that
# reflows when a word is added would otherwise break an assertion that is still
# true, and an oracle that goes red on reflow is one that gets edited to agree
# with the file rather than believed. Line structure is not what is being
# asserted here — the sentence surviving is.
norm(){
  cache="$TMP/norm.$( printf '%s' "$1" | tr -c 'A-Za-z0-9' '_' )"
  [ -f "$cache" ] || tr '\n' ' ' < "$1" | tr -s ' ' > "$cache"
  printf '%s' "$cache"
}

present(){
  needle=$( printf '%s' "$2" | tr '\n' ' ' | tr -s ' ' )
  if grep -qF "$needle" "$( norm "$1" )"; then
    pass "$3"
  else
    fail "$3" "expected literal not found in ${1#"$ROOT"/}:" "  $2"
  fi
}

# ---------------------------------------------------------------------------
printf '\nSeam A — the mode/work-item marker\n\n'
# ---------------------------------------------------------------------------

# The file itself, named in every command that writes it. If the path is
# renamed, it must be renamed in all four or the flow silently keeps two
# markers — which is the residue bug wearing a new hat.
for f in "$START_MD" "$DESIGN_MD" "$PLAN_MD" "$BUILD_MD"; do
  present "$f" '.work/mode.yaml' "${f##*/} names .work/mode.yaml"
done

# [SEAM 4] Each command claims its OWN mode. This is the assertion that makes a
# re-run `/design` distinguishable from `/build` on one branch: if `/design`
# stopped writing `mode: design`, the marker would still exist, still parse, and
# still be wrong — the exact silent failure the seam was built to end.
present "$DESIGN_MD" 'mode: design' '[SEAM 4] /design writes mode: design'
present "$PLAN_MD"   'mode: plan'   '[SEAM 4] /plan writes mode: plan'
present "$DESIGN_MD" 'the literal line `## Resolved decision tree`' '[ADR-007] /design requires the literal Resolved decision tree heading map-tree inserts after'
present "$BUILD_MD"  'mode: build'  '[SEAM 4] /build writes mode: build'
present "$START_MD"  'mode: start'  '[SEAM 4] /start writes mode: start'

# [SEAM 2] The load-bearing half. `/start` must CLEAR, not merge — a marker that
# survives a new `/start` is confidently wrong about the work item. The clear is
# a DELETE of the file — Seam D pins the sentence, `Delete any existing
# .work/mode.yaml or .work/lane.yaml outright` — and deleting the file is what
# makes merging, patching or preserving a field impossible rather than merely
# forbidden, so the old wording pins on those verbs (`clear and rewrite`, `never
# merge with, patch, or preserve a field`) are retired in favour of the one
# mechanism sentence. What stays here is the reason, and the overwrite rule.
present "$START_MD" 'A marker that survives a new `/start` is worse than no marker' \
  '[SEAM 2] and the reason the clearing matters is stated, not just the rule'

# Overwrite-not-append. /start states it for every later command in its own
# words; the four later commands carry it inside the byte-identical `## Step
# protocol` section (`replaced, not merged or appended`), which Seam F extracts
# once and compares across the copies — so the rule has one home there and one
# statement here, and no per-file wording pin.
present "$START_MD" 'rewrites the file whole' '/start states every later command overwrites the marker whole'

# A repo not using this must be unaffected — the marker lives in the gitignored
# workspace (/start adds `.work/` to `.gitignore`) and nothing else changes.
present "$START_MD" '`.gitignore`' 'the marker is confined to the gitignored .work/'

# --- executed: the marker format actually parses, and is exactly four fields ---
#
# Extract the first fenced ```yaml block from start.md. That block IS the format
# specification — there is no second copy to drift against.
awk '/^```yaml$/{f=1;next} /^```$/{if(f)exit} f' "$START_MD" > "$TMP/marker.yaml"

if [ ! -s "$TMP/marker.yaml" ]; then
  fail 'the marker format block is extractable from start.md' \
       'no fenced ```yaml block found — the format is now specified nowhere executable'
else
  pass 'the marker format block is extractable from start.md'

  # Parsed without a YAML dependency: the block is four `key: value` lines with
  # `#` comments, which is deliberately the whole grammar. Anything richer than
  # that in a marker four commands must write identically is a defect, so the
  # narrow parser is the assertion.
  "$MARKER_PY" - "$TMP/marker.yaml" > "$TMP/keys" 2>"$TMP/err" <<'PY'
import re, sys
keys = []
for line in open(sys.argv[1], encoding="utf-8"):
    line = line.split("#", 1)[0].strip()
    if not line:
        continue
    m = re.fullmatch(r"([A-Za-z_][A-Za-z0-9_]*):\s*(\S.*)?", line)
    if not m:
        sys.exit("unparseable marker line: %r" % line)
    keys.append(m.group(1))
print(" ".join(keys))
PY
  if [ $? -ne 0 ]; then
    fail 'the documented marker parses' "$( cat "$TMP/err" )"
  else
    pass 'the documented marker parses'
    actual=$( cat "$TMP/keys" )
    if [ "$actual" = 'mode work_item branch updated' ]; then
      pass 'the marker is exactly mode / work_item / branch / updated, in order'
    else
      fail 'the marker is exactly mode / work_item / branch / updated, in order' \
           "got: $actual" \
           'four commands write this file; a field one of them does not know about is residue.'
    fi
  fi

  # The documented `mode:` value must be one of the four the commands write —
  # an example naming a fifth mode is a specification of a mode nothing sets.
  m=$( sed -n 's/^mode:[[:space:]]*\([A-Za-z]*\).*/\1/p' "$TMP/marker.yaml" )
  case "$m" in
    start|design|plan|build) pass "the documented mode value ($m) is one a command actually writes" ;;
    *) fail 'the documented mode value is one a command actually writes' "got: ${m:-<none>}" ;;
  esac
fi

# ---------------------------------------------------------------------------
printf '\nSeam B — /design Step 1 context contributions\n\n'
# ---------------------------------------------------------------------------

# The pointer, and the file it points at. `check-eval-coverage.py` proves a
# scenario exists for this split; this proves the link itself still exists.
present "$DESIGN_MD" '(../CONTEXT-PROVIDERS.md)' '/design Step 1 links CONTEXT-PROVIDERS.md'
if [ -f "$PROVIDERS_MD" ]; then
  pass 'CONTEXT-PROVIDERS.md exists'
else
  fail 'CONTEXT-PROVIDERS.md exists' 'the pointer in /design resolves to nothing'
fi

# [SEAM 1] Zero providers is the normal case, and the no-provider path is
# SILENT. A seam that announces itself in every repo that does not use it has
# become the interruption it was designed to avoid.
present "$DESIGN_MD"    'zero providers is the normal case' \
  '[SEAM 1] /design states zero providers is the normal case'
present "$DESIGN_MD"    'do not mention that an extension point was consulted' \
  '[SEAM 1] with no providers, /design says nothing at all'
present "$PROVIDERS_MD" 'behaves exactly as it did before this file existed' \
  '[SEAM 1] the no-provider path is specified as byte-for-byte unchanged'

# [SEAM 3] Failure tolerance. The seam is optional enrichment; a design session
# that cannot start because it is down has inverted the priority.
present "$DESIGN_MD"    'never fails `/design`' \
  '[SEAM 3] /design states a failing provider does not fail the command'
present "$PROVIDERS_MD" 'Failure is tolerated, always' \
  '[SEAM 3] CONTEXT-PROVIDERS.md makes failure tolerance a named rule'
present "$PROVIDERS_MD" 'errors, times out, returns nothing, or returns something unparseable' \
  '[SEAM 3] and enumerates the failure modes, so none is left to improvisation'
present "$PROVIDERS_MD" 'Never retry in a loop, and never block on one' \
  '[SEAM 3] a hanging provider is bounded, not merely caught'
present "$PROVIDERS_MD" 'grounding degraded' \
  '[SEAM 3] the degrade is recorded in the existing voice, not a new one'

# The rejected alternative, and the evidence it was rejected on. This is the
# part most likely to be lost in a future tidy-up, and losing it is how the
# hook gets rebuilt by someone who never saw why it was suppressed.
present "$PROVIDERS_MD" 'telemetry, never a trigger' \
  'the hook alternative is rejected quoting the standing rule verbatim'
present "$PENDING_MD"   'telemetry, never a trigger' \
  'and that quote still matches skills/blueprint-pending/SKILL.md — the evidence, not a paraphrase'
present "$PROVIDERS_MD" 'blueprint-pending.sh' \
  'the rejected surface is named by the file that implements it'

# Neither seam may mention the experience layer: the base flow plugin stays
# store-agnostic and the store adapts to the flow, never the reverse. This is
# the coupling invariant, and it is asserted as a TABLE of (seam file x
# forbidden consumer term) rather than one hard-coded grep over five hard-coded
# file variables. Adding a seam file, or a second forbidden consumer, is a row
# added to one of the two lists below — never a second grep elsewhere.
#
# COUPLING_SEAM_FILES may be overridden by the environment (one "label|path"
# row per line) so a mutation test can point this same check at a scratch
# copy of the plugin tree without ever touching the tracked seam files.
COUPLING_SEAM_FILES=${COUPLING_SEAM_FILES:-"CONTEXT-PROVIDERS.md|$PROVIDERS_MD
design.md|$DESIGN_MD
start.md|$START_MD
plan.md|$PLAN_MD
build.md|$BUILD_MD
build-pool.md|$PLUGIN/reference/build-pool.md
build-record.md|$PLUGIN/reference/build-record.md
unit-lane.md|$UNIT_LANE_MD
provisioner.md|$PROVISIONER_MD"}

# COUPLING_FORBIDDEN_TERMS may likewise be overridden, one term per line.
# Terms are combined into a single case-insensitive alternation.
COUPLING_FORBIDDEN_TERMS=${COUPLING_FORBIDDEN_TERMS:-"experience layer
xp-layer"}

coupling_regex=$( printf '%s' "$COUPLING_FORBIDDEN_TERMS" | tr '\n' '|' )
coupling_regex=${coupling_regex%|}

# The two lists above are environment INPUTS, which is what makes this guard
# executable against a scratch tree — and also what makes it neuterable.
# `${VAR:-default}` catches an EMPTY override but never a WRONG one: a terms
# list naming something that appears nowhere, or a table truncated to one row,
# leaves every surviving row "passing" against nothing and prints a green tally
# byte-identical to a real full pass. A detector that can be silenced without
# saying so is not a detector. So the table asserts itself against a hard-coded
# floor before it is used; these two lists are deliberately NOT overridable.
#
# The floor is keyed on LABELS, not paths, because pointing the table at a
# scratch copy of the plugin tree is the supported use: paths move, the seams
# they name do not. A new seam file goes in BOTH lists: adding it to the table
# alone checks it but never notices its removal, which is a silent under-assert.
#
# The residual, named so nobody reads the floor as more than it is: it bounds
# WHICH SEAMS and WHICH TERMS, never WHICH BYTES. Pointing every required label
# at one benign file still clears the floor and still exits green. That is
# inherent to supporting retargeting at a scratch copy, and it takes a variable
# CI never sets — the floor closes term substitution and table truncation, and
# those two only.
COUPLING_REQUIRED_LABELS='CONTEXT-PROVIDERS.md
design.md
start.md
plan.md
build.md
build-pool.md
build-record.md
unit-lane.md
provisioner.md'
COUPLING_REQUIRED_TERMS='experience layer
xp-layer'

# Blank rows are dropped once, here, so that the row count the loop reconciles
# against is the same number of rows the loop actually sees.
printf '%s\n' "$COUPLING_SEAM_FILES" | grep -v '^[[:space:]]*$' > "$TMP/coupling-seam-files"
coupling_rows=$( wc -l < "$TMP/coupling-seam-files" | tr -d ' ' )
printf '%s\n' "$COUPLING_FORBIDDEN_TERMS" | grep -v '^[[:space:]]*$' > "$TMP/coupling-terms"

if [ "$coupling_rows" -gt 0 ]; then
  pass "coupling table is non-empty ($coupling_rows rows)"
else
  fail 'coupling table is non-empty' \
       'COUPLING_SEAM_FILES yielded no rows: the coupling invariant would assert nothing and still exit green.'
fi

cut -d'|' -f1 "$TMP/coupling-seam-files" > "$TMP/coupling-labels"
coupling_missing_labels=
while IFS= read -r want; do
  grep -Fxq "$want" "$TMP/coupling-labels" || coupling_missing_labels="$coupling_missing_labels $want"
done <<EOF
$COUPLING_REQUIRED_LABELS
EOF
if [ -z "$coupling_missing_labels" ]; then
  pass 'coupling table still covers all known seam files'
else
  fail 'coupling table still covers all known seam files' \
       "missing rows for:$coupling_missing_labels" \
       'a truncated COUPLING_SEAM_FILES silently stops checking the seams it dropped.'
fi

coupling_missing_terms=
while IFS= read -r want; do
  grep -Fxiq "$want" "$TMP/coupling-terms" || coupling_missing_terms="$coupling_missing_terms '$want'"
done <<EOF
$COUPLING_REQUIRED_TERMS
EOF
if [ -z "$coupling_missing_terms" ]; then
  pass 'coupling table still forbids all known consumer terms'
else
  fail 'coupling table still forbids all known consumer terms' \
       "missing terms:$coupling_missing_terms" \
       'a substituted COUPLING_FORBIDDEN_TERMS makes every row pass against a term no file contains.'
fi

# Written to a file rather than piped into the while loop below: a pipe would
# run the loop in a subshell, and the passed/failed counters it updates would
# be lost the moment the subshell exits.
coupling_asserted=0
while IFS='|' read -r label path rest; do
  coupling_asserted=$(( coupling_asserted + 1 ))
  # A malformed row must be RED, never skipped and never green. A row with no
  # separator parses as label=<the whole path>, path=<empty>, and a grep
  # against an empty path merely errors — which would otherwise fall through
  # to the else branch and emit pass() for a file that was never read.
  if [ -z "$label" ] || [ -z "$path" ] || [ -n "$rest" ]; then
    fail "coupling row is well-formed: '$label${path:+|}$path'" \
         'each row must be exactly "label|path" — this one is not, so its seam file was never checked.'
    continue
  fi
  if [ ! -f "$path" ]; then
    fail "$label stays store-agnostic" \
         "no such file: $path — the row names a seam that does not exist, so nothing was checked."
    continue
  fi
  if grep -qiE "$coupling_regex" "$path"; then
    fail "$label stays store-agnostic" \
         'mentions a forbidden consumer term — the base flow plugin must carry no consumer knowledge.'
  else
    pass "$label stays store-agnostic"
  fi
done < "$TMP/coupling-seam-files"

if [ "$coupling_asserted" -eq "$coupling_rows" ]; then
  pass "every coupling row was asserted ($coupling_asserted/$coupling_rows)"
else
  fail 'every coupling row was asserted' \
       "asserted $coupling_asserted of $coupling_rows rows — a row was skipped, and a skipped row is a seam nobody checked."
fi

# Scope: /design only, with the three rejections recorded.
present "$PROVIDERS_MD" 'Scope: `/design` only' 'the seam is scoped to /design'
present "$PROVIDERS_MD" 'no human to answer a fork' '/build is rejected, with its reason'
present "$PROVIDERS_MD" 'already self-skips when unattended' '/plan is rejected, with its reason'

# ---------------------------------------------------------------------------
printf '\nSeam C — the LANE-STEP:v1 step-outcome marker\n\n'
# ---------------------------------------------------------------------------
#
# ADR-004: a step reports what happened as a `LANE-STEP:v1` line, structured
# facts as attributes on the marker, emitted as the LAST line of the step. Two
# things are executed here rather than reviewed.
#
# First, the fenced spec block in `agents/unit-lane.md` — which, exactly like
# `mode.yaml`'s block in `commands/start.md`, is the ONLY specification of the
# format, so it is extracted verbatim and parsed. A block edited into something
# unparseable, or that quietly grows a fourth EMITTED outcome, fails here.
#
# Second, the parse rule itself — `take the last line-anchored, line-terminated
# match, and require it to be the final line` — against a decoy corpus. This
# half is the reason the marker needs a suite at all: `GATE-STEP:`'s producer is
# a shell script and cannot emit one by accident, but `LANE-STEP:`'s producer is
# a MODEL whose stdout also carries its own prose about the marker. It can
# mention the token, quote a full example inline, and print one at column 0
# inside a fence, all before the real line; it can narrate the marker
# mid-sentence on its very last line, which is the shape only anchoring rejects;
# and it can start the last line correctly and then append an aside after the
# attributes, which is the shape only the end-of-line clause rejects.

awk '/^```yaml$/{f=1;next} /^```$/{if(f)exit} f' "$UNIT_LANE_MD" > "$TMP/lane-step.yaml"

if [ ! -s "$TMP/lane-step.yaml" ]; then
  fail 'the LANE-STEP spec block is extractable from unit-lane.md' \
       'no fenced ```yaml block found — the step-outcome contract is now specified nowhere executable'
else
  pass 'the LANE-STEP spec block is extractable from unit-lane.md'

  # Same narrow `key: value` grammar the mode.yaml block is held to, plus the
  # two facts ADR-004 makes load-bearing: the EMITTED vocabulary, and that
  # `infra` is derived from the line's ABSENCE and never emitted. A step that
  # is being OOM-killed cannot emit anything, so an `infra` emission path would
  # be a promise nothing can keep.
  "$MARKER_PY" - "$TMP/lane-step.yaml" > "$TMP/lane-step-keys" 2>"$TMP/err" <<'PY'
import re, sys
fields = {}
order = []
for line in open(sys.argv[1], encoding="utf-8"):
    line = line.rstrip("\n").strip()
    if not line:
        continue
    m = re.fullmatch(r"([a-z_][a-z0-9_]*):\s+(\S.*)", line)
    if not m:
        sys.exit("unparseable LANE-STEP spec line: %r" % line)
    if m.group(1) in fields:
        sys.exit("duplicate key in LANE-STEP spec block: %r" % m.group(1))
    fields[m.group(1)] = m.group(2).strip()
    order.append(m.group(1))
for want in ("marker", "attributes", "emits", "absent", "position", "parse"):
    if want not in fields:
        sys.exit("LANE-STEP spec block is missing the %r key" % want)
if fields["marker"] != "LANE-STEP:v1":
    sys.exit("this is not the LANE-STEP block: marker=%r" % fields["marker"])
emits = [v.strip() for v in fields["emits"].split("|")]
if any(not v for v in emits):
    sys.exit("empty value in emits: %r" % fields["emits"])
print(" ".join(emits))
print(fields["absent"])
PY
  if [ $? -ne 0 ]; then
    fail 'the LANE-STEP spec block parses' "$( cat "$TMP/err" )"
  else
    pass 'the LANE-STEP spec block parses'

    lane_emits=$( sed -n 1p "$TMP/lane-step-keys" )
    if [ "$lane_emits" = 'success gate-red blocked-on' ]; then
      pass 'a step emits exactly success / gate-red / blocked-on, in order'
    else
      fail 'a step emits exactly success / gate-red / blocked-on, in order' \
           "got: $lane_emits" \
           'a fourth emitted outcome is a vocabulary the reader of the line knows nothing about.'
    fi

    lane_absent=$( sed -n 2p "$TMP/lane-step-keys" )
    case " $lane_emits " in
      *' infra '*)
        fail 'infra is derived from absence and has no emission path' \
             "emits: $lane_emits" \
             'a step being OOM-killed cannot emit a line; an infra emission path is a promise nothing can keep.' ;;
      *)
        if [ "$lane_absent" = 'infra' ]; then
          pass 'infra is derived from absence and has no emission path'
        else
          fail 'infra is derived from absence and has no emission path' \
               "absent: ${lane_absent:-<none>}" \
               'the absence of the line IS the infra signal, and the block must say so.'
        fi ;;
    esac
  fi
fi

# --- executed: the parse rule, THROUGH ITS PRODUCTION IMPLEMENTATION ---
#
# Until this slice nothing consumed the line, so this file carried its own
# reference copy of the rule. That copy is gone. `unit-lane` now reads a step's
# verdict through the shipped `bin/lane-step`, and two implementations that
# nothing runs side by side are drift no test can see: the fixtures would go on
# proving the rule about a parser production had stopped using. So every fixture
# below drives the same entrypoint a lane invokes, and each mutation it kills is
# a mutation of the thing that actually runs.
#
# Exit 3 means NO VERDICT, which the reader reads as `infra`.
LANE_STEP="$PLUGIN/bin/lane-step"

lane_decoy="$LANE_STEP_FIXTURES/decoy-transcript.txt"
if [ ! -f "$lane_decoy" ]; then
  fail 'the decoy transcript fixture exists' "no such file: $lane_decoy"
else
  got=$( "$LANE_STEP" "$lane_decoy" 2>"$TMP/err" )
  want=$( printf 'step=build\noutcome=success\nslices=3/3\ncommits=3' )
  if [ "$got" = "$want" ]; then
    pass 'the parse rule returns the real last line, not the prose or the fenced example'
  else
    fail 'the parse rule returns the real last line, not the prose or the fenced example' \
         "got:  $( printf '%s' "${got:-<no verdict>}" | tr '\n' ' ' )" \
         "want: $( printf '%s' "$want" | tr '\n' ' ' )" \
         'first-match, or match-anywhere, returns the model'\''s own explanation of the marker.'
  fi
fi

lane_trailing="$LANE_STEP_FIXTURES/trailing-prose-transcript.txt"
if [ ! -f "$lane_trailing" ]; then
  fail 'the trailing-prose transcript fixture exists' "no such file: $lane_trailing"
else
  got=$( "$LANE_STEP" "$lane_trailing" 2>"$TMP/err" )
  rc=$?
  if [ "$rc" -eq 3 ] && [ -z "$got" ]; then
    pass 'a marker followed by more prose is NO VERDICT, so absence still means infra'
  else
    fail 'a marker followed by more prose is NO VERDICT, so absence still means infra' \
         "rc=$rc got: ${got:-<none>}" \
         'dropping the final-line requirement lets a model'\''s afterthought report success.'
  fi
fi

# The marker must start the line. This is the shape the contract's `position:`
# clause exists for and the only one the other two fixtures cannot see: a model
# narrating the marker mid-sentence on its LAST line satisfies both `take the
# last match` and `it is the final line`. Anchoring is what rejects it, and the
# embedded marker says `gate-red`, so a rule that accepts it does not merely
# return different text — it reports the wrong verdict for a step that passed
# no gate. Anchoring lives in exactly one place, `token.match()`; swapping it
# for `token.search()` turns this assertion red and leaves the other six green.
lane_inline="$LANE_STEP_FIXTURES/inline-marker-transcript.txt"
if [ ! -f "$lane_inline" ]; then
  fail 'the inline-marker transcript fixture exists' "no such file: $lane_inline"
else
  got=$( "$LANE_STEP" "$lane_inline" 2>"$TMP/err" )
  rc=$?
  if [ "$rc" -eq 3 ] && [ -z "$got" ]; then
    pass 'a marker embedded in prose on the final line is NO VERDICT, not a gate-red'
  else
    fail 'a marker embedded in prose on the final line is NO VERDICT, not a gate-red' \
         "rc=$rc got: ${got:-<none>}" \
         'an unanchored match reads the model'\''s narration as the step'\''s own verdict.'
  fi
fi

# The marker must END the line. This is the shape the contract's `position:`
# clause means by "nothing after it", and it is ADR-004's second mitigation:
# give the token a shape that does not occur in prose ABOUT it. A model that
# starts the line correctly, on the last line, and then appends an aside after
# the attributes satisfies last-match, final-line AND column 0, so the decoy,
# trailing-prose and inline-marker fixtures are all three blind to it. The
# trailing `\s*$` is what rejects it; drop that clause and the parser hands the reader the whole line, aside and
# all, as the step's verdict: a "success" whose attribute list ends in
# unparseable prose. Measured: dropping it reddens this assertion and the
# punctuated-value one below, and nothing else. This is the only fixture that
# reddens for that mutation ALONE, which is what pins the clause; the
# punctuated-value fixture is reached by it too because a trailing full stop is
# also, structurally, an aside after the attributes.
lane_same_line="$LANE_STEP_FIXTURES/same-line-prose-transcript.txt"
if [ ! -f "$lane_same_line" ]; then
  fail 'the same-line-prose transcript fixture exists' "no such file: $lane_same_line"
else
  got=$( "$LANE_STEP" "$lane_same_line" 2>"$TMP/err" )
  rc=$?
  if [ "$rc" -eq 3 ] && [ -z "$got" ]; then
    pass 'a marker with prose appended after the attributes is NO VERDICT, not a success'
  else
    fail 'a marker with prose appended after the attributes is NO VERDICT, not a success' \
         "rc=$rc got: ${got:-<none>}" \
         'without the end-of-line clause the model'\''s aside is returned as part of the verdict.'
  fi
fi

# The value grammar, which is the clause the deleted reference implementation
# did NOT have. It typed a value as `\S+`, and `\S+` absorbs sentence
# punctuation: `commits=3.` parses, with the value `3.`. That was harmless
# while nothing read the attributes, and this slice is what stops it being
# harmless — a model ending its final line with a full stop is ordinary prose,
# not a malformed marker, and the SAME absorption one attribute earlier turns
# the verdict token itself into `success.`, a word in no vocabulary, handed to
# the caller as the step's outcome. The production grammar requires a value's
# separators to have alphanumerics on both sides, so this line fails the token
# match outright and the step reads as `infra`: retried, not believed.
# Loosening the value back to `\S+` turns this assertion red and leaves the
# other four fixtures green (each of their markers is either clean or already
# rejected by a different clause).
lane_punctuated="$LANE_STEP_FIXTURES/punctuated-value-transcript.txt"
if [ ! -f "$lane_punctuated" ]; then
  fail 'the punctuated-value transcript fixture exists' "no such file: $lane_punctuated"
else
  got=$( "$LANE_STEP" "$lane_punctuated" 2>"$TMP/err" )
  rc=$?
  if [ "$rc" -eq 3 ] && [ -z "$got" ]; then
    pass 'a value ending in sentence punctuation is NO VERDICT, not a value ending in a full stop'
  else
    fail 'a value ending in sentence punctuation is NO VERDICT, not a value ending in a full stop' \
         "rc=$rc got: $( printf '%s' "${got:-<none>}" | tr '\n' ' ' )" \
         'a `\S+` value grammar absorbs the full stop, and on `outcome=` it corrupts the verdict token.'
  fi
fi

# The marker is a PARAMETER, not a literal (GH-429). An orchestrator's wave yield
# is a second marker word on the same grammar, and the alternative to a parameter
# is a second parser — which is the drift the uniqueness guard below exists to
# stop. So `lane-step --marker FLEET-STEP` reads a `FLEET-STEP:v1` line with the
# SAME column-0 anchor, last-line-only rule, attribute grammar and exit 3; the
# three-outcome vocabulary is untouched and no fourth outcome word appears
# (GH-429-F3). Two fixtures, because a parameterisation that reads the happy line
# while quietly losing a clause for the new marker is the failure worth catching:
# one asserts the attributes come back in the carried order, the other that
# absence still reads as `infra` for the new marker too.
lane_fleet="$LANE_STEP_FIXTURES/fleet-yield-transcript.txt"
if [ ! -f "$lane_fleet" ]; then
  fail 'the FLEET-STEP yield transcript fixture exists' "no such file: $lane_fleet"
else
  got=$( "$LANE_STEP" --marker FLEET-STEP "$lane_fleet" 2>"$TMP/err" )
  want=$( printf 'outcome=success\nwaves=1/3\nunits=2/7' )
  if [ "$got" = "$want" ]; then
    pass 'the same parse rule reads a FLEET-STEP:v1 yield line when asked for that marker'
  else
    fail 'the same parse rule reads a FLEET-STEP:v1 yield line when asked for that marker' \
         "got:  $( printf '%s' "${got:-<no verdict>}" | tr '\n' ' ' )" \
         "want: $( printf '%s' "$want" | tr '\n' ' ' )" \
         'a marker hard-coded as a literal forces a second parser for the orchestrator'\''s yield.'
  fi
fi

lane_fleet_trailing="$LANE_STEP_FIXTURES/fleet-trailing-prose-transcript.txt"
if [ ! -f "$lane_fleet_trailing" ]; then
  fail 'the FLEET-STEP trailing-prose transcript fixture exists' "no such file: $lane_fleet_trailing"
else
  got=$( "$LANE_STEP" --marker FLEET-STEP "$lane_fleet_trailing" 2>"$TMP/err" )
  rc=$?
  if [ "$rc" -eq 3 ] && [ -z "$got" ]; then
    pass 'a FLEET-STEP marker followed by more prose is NO VERDICT, so absence still means infra'
  else
    fail 'a FLEET-STEP marker followed by more prose is NO VERDICT, so absence still means infra' \
         "rc=$rc got: $( printf '%s' "${got:-<none>}" | tr '\n' ' ' )" \
         'the final-line clause has to hold for the parameterised marker, not just the default one.'
  fi
fi

# Backward compatibility: every caller shipped today passes a path and nothing
# else, and must go on reading LANE-STEP. Asserted on a fixture whose verdict is
# known (the decoy's), so a default silently changed to the new marker reads as
# NO VERDICT here rather than as a pass.
if [ -f "$lane_decoy" ]; then
  got=$( "$LANE_STEP" "$lane_decoy" 2>"$TMP/err" )
  if [ "$got" = "$( printf 'step=build\noutcome=success\nslices=3/3\ncommits=3' )" ]; then
    pass 'with no marker argument the reader still reads LANE-STEP, as every shipped caller invokes it'
  else
    fail 'with no marker argument the reader still reads LANE-STEP, as every shipped caller invokes it' \
         "got: $( printf '%s' "${got:-<no verdict>}" | tr '\n' ' ' )" \
         'the marker is a parameter DEFAULTING to LANE-STEP; five commands pass only a path.'
  fi
fi

# ---------------------------------------------------------------------------
printf '\nSeam C2 — the verdict on the branch head (#326)\n\n'
# ---------------------------------------------------------------------------
#
# A scheduler that dispatches a step to a hosted session cannot read that
# session's stdout through any documented surface. So a brief carrying
# `verdictOnBranch: true` makes each step also write its marker onto a commit on
# its branch, via `bin/lane-step-record`, read back by the same `lane-step`
# parser: folded into the step's own unpushed last commit, else an EMPTY commit,
# else — a `/start` or `/plan` success with nothing to commit — nothing (#371).
# Executed against a real bare remote, because every property that matters is a
# git property: the line is the message's final line, an empty commit changes no
# tree, a fold adds no commit and rewrites nothing pushed, it reached the
# remote, and a line the reader cannot read is never recorded.

LANE_RECORD="$PLUGIN/bin/lane-step-record"

# Why a script writes the message rather than the model: a model appends its
# attribution trailer LAST, and that is no verdict by the final-line rule.
lane_attrib="$LANE_STEP_FIXTURES/attribution-after-marker-commit.txt"
if [ ! -f "$lane_attrib" ]; then
  fail 'the attribution-after-marker commit fixture exists' "no such file: $lane_attrib"
else
  got=$( "$LANE_STEP" "$lane_attrib" 2>"$TMP/err" )
  rc=$?
  if [ "$rc" -eq 3 ] && [ -z "$got" ]; then
    pass 'a commit message with a trailer after the marker is NO VERDICT'
  else
    fail 'a commit message with a trailer after the marker is NO VERDICT' \
         "rc=$rc got: $( printf '%s' "${got:-<none>}" | tr '\n' ' ' )" \
         'the recorder exists because a model composing this message puts Co-Authored-By last.'
  fi
fi

# Isolated from the runner's own git config: signing, hooks and templates there
# are properties of who ran the suite, not of the recorder.
: > "$TMP/gitconfig"
rec_git(){
  GIT_CONFIG_GLOBAL="$TMP/gitconfig" GIT_CONFIG_NOSYSTEM=1 \
  GIT_AUTHOR_NAME=seams GIT_AUTHOR_EMAIL=seams@example.invalid \
  GIT_COMMITTER_NAME=seams GIT_COMMITTER_EMAIL=seams@example.invalid \
  "$@"
}
rec_remote="$TMP/rec-remote.git"
rec_tree="$TMP/rec-tree"
rec_git git init -q --bare "$rec_remote" 2>/dev/null
rec_git git clone -q "$rec_remote" "$rec_tree" 2>/dev/null
( cd "$rec_tree" \
  && rec_git git checkout -q -b claude/lane-x \
  && printf '.work/\n' > .gitignore && rec_git git add .gitignore \
  && rec_git git commit -q -m base \
  && rec_git git push -q origin claude/lane-x 2>/dev/null \
  && mkdir -p .work )
rec_head(){ git -C "$rec_tree" rev-parse HEAD; }
rec_run(){ ( cd "$rec_tree" && rec_git "$LANE_RECORD" "$1" ) 2>"$TMP/err"; }

printf 'branch: claude/lane-x\n' > "$rec_tree/.work/lane.yaml"
before=$( rec_head )
rec_run 'LANE-STEP:v1 step=plan outcome=blocked-on slices=0'
rc=$?
if [ "$rc" -eq 0 ] && [ "$( rec_head )" = "$before" ]; then
  pass 'without verdictOnBranch the recorder writes nothing'
else
  fail 'without verdictOnBranch the recorder writes nothing' "rc=$rc $( cat "$TMP/err" )" \
       'a caller that owns the process would pay an empty commit per step for nothing.'
fi

printf 'branch: claude/lane-x\nverdictOnBranch: true\n' > "$rec_tree/.work/lane.yaml"
rec_run 'LANE-STEP:v1 step=plan outcome=blocked-on slices=0.'
rc=$?
if [ "$rc" -eq 2 ] && [ "$( rec_head )" = "$before" ]; then
  pass 'a line lane-step cannot read is refused, not durably recorded'
else
  fail 'a line lane-step cannot read is refused, not durably recorded' "rc=$rc $( cat "$TMP/err" )" \
       'a recorded unreadable verdict reads as infra to the scheduler forever.'
fi

printf 'branch: claude/lane-y\nverdictOnBranch: true\n' > "$rec_tree/.work/lane.yaml"
rec_run 'LANE-STEP:v1 step=plan outcome=blocked-on slices=0'
rc=$?
if [ "$rc" -eq 1 ] && [ "$( rec_head )" = "$before" ]; then
  pass 'a brief naming another branch is refused (a recycled worktree)'
else
  fail 'a brief naming another branch is refused (a recycled worktree)' "rc=$rc $( cat "$TMP/err" )" \
       'the verdict would land on a sibling lane'\''s branch.'
fi

printf 'branch: claude/lane-x\nverdictOnBranch: true\n' > "$rec_tree/.work/lane.yaml"
rec_run 'LANE-STEP:v1 step=plan outcome=blocked-on slices=0'
rc=$?
got=$( git --git-dir="$rec_remote" log -1 --format=%B claude/lane-x 2>/dev/null | "$LANE_STEP" - 2>/dev/null )
want=$( printf 'step=plan\noutcome=blocked-on\nslices=0' )
if [ "$rc" -eq 0 ] && [ "$got" = "$want" ] \
   && git --git-dir="$rec_remote" diff --quiet claude/lane-x~1 claude/lane-x 2>/dev/null \
   && [ "$( git --git-dir="$rec_remote" rev-parse claude/lane-x~1 2>/dev/null )" = "$before" ]; then
  pass 'a blocked-on with no work still reaches the remote as an empty commit lane-step reads'
else
  fail 'a blocked-on with no work still reaches the remote as an empty commit lane-step reads' \
       "rc=$rc got: $( printf '%s' "${got:-<no verdict>}" | tr '\n' ' ' ) $( cat "$TMP/err" )" \
       'to a git-only reader, no commit is infra, and a real question gets retried as a flaky VM.'
fi

# --- #371: the verdict rides the step's own commit; empty only when it must ---
rec_tip(){ git --git-dir="$rec_remote" rev-parse "${1:-claude/lane-x}" 2>/dev/null; }
rec_msg(){ git --git-dir="$rec_remote" log -1 --format=%B "${1:-claude/lane-x}" 2>/dev/null; }

# Skipped. DEPENDS ON THE READER: remote-ai-agents `classifyBranchVerdict` reads a
# tip with no verdict as not concluded and a later non-final success as
# progress. If it ever demands a verdict per step, this path must go.
remote_before=$( rec_tip ); local_before=$( rec_head )
out=$( rec_run 'LANE-STEP:v1 step=start outcome=success' ); rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "recorded=skipped sha=$local_before" ] \
   && [ "$( rec_head )" = "$local_before" ] && [ "$( rec_tip )" = "$remote_before" ]; then
  pass 'a /start success with nothing to commit writes no verdict commit'
else
  fail 'a /start success with nothing to commit writes no verdict commit' "rc=$rc out=$out $( cat "$TMP/err" )" \
       'an empty commit per no-op step lands in master on a merge-commit repo (TV2-21).'
fi

remote_before=$( rec_tip )
out=$( rec_run 'LANE-STEP:v1 step=design outcome=success' ); rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "recorded=empty sha=$( rec_tip )" ] \
   && [ "$( rec_tip claude/lane-x~1 )" = "$remote_before" ]; then
  pass 'only /start and /plan may skip: a /design success with nothing unpushed still records'
else
  fail 'only /start and /plan may skip: a /design success with nothing unpushed still records' "rc=$rc out=$out $( cat "$TMP/err" )"
fi

# (d) The last commit is already pushed: an empty commit, and nothing pushed is rewritten.
( cd "$rec_tree" && printf 'summary\n' > summary.md && rec_git git add summary.md \
  && rec_git git commit -q -m 'docs(record): measure the run' \
  && rec_git git push -q origin claude/lane-x 2>/dev/null )
pushed=$( rec_head )
out=$( rec_run 'LANE-STEP:v1 step=verify-build outcome=success' ); rc=$?
got=$( rec_msg | "$LANE_STEP" - 2>/dev/null )
if [ "$rc" -eq 0 ] && [ "$got" = "$( printf 'step=verify-build\noutcome=success' )" ] \
   && [ "$out" = "recorded=empty sha=$( rec_tip )" ] \
   && [ "$( rec_tip claude/lane-x~1 )" = "$pushed" ] \
   && [ "$( rec_msg claude/lane-x~1 )" = 'docs(record): measure the run' ] \
   && git --git-dir="$rec_remote" diff --quiet claude/lane-x~1 claude/lane-x 2>/dev/null; then
  pass 'a step whose last commit was pushed gets an empty verdict commit, never an amend'
else
  fail 'a step whose last commit was pushed gets an empty verdict commit, never an amend' \
       "rc=$rc out=$out got: $( printf '%s' "${got:-<no verdict>}" | tr '\n' ' ' ) $( cat "$TMP/err" )" \
       'amending a pushed commit needs a force-push, which a hosted venue refuses.'
fi

# (a) The step's last commit is unpushed: it carries the verdict, and no commit is added.
remote_before=$( rec_tip )
( cd "$rec_tree" && printf 'D1\n' > decisions.md && rec_git git add decisions.md \
  && rec_git git commit -q -m 'docs(record): summarise the build' )
out=$( rec_run 'LANE-STEP:v1 step=build outcome=success slices=3/3 commits=3' ); rc=$?
got=$( rec_msg | "$LANE_STEP" - 2>/dev/null )
if [ "$rc" -eq 0 ] && [ "$got" = "$( printf 'step=build\noutcome=success\nslices=3/3\ncommits=3' )" ] \
   && [ "$out" = "recorded=folded sha=$( rec_tip )" ] \
   && [ "$( rec_tip claude/lane-x~1 )" = "$remote_before" ] \
   && [ "$( rec_msg | sed -n 1p )" = 'docs(record): summarise the build' ] \
   && git --git-dir="$rec_remote" cat-file -e claude/lane-x:decisions.md 2>/dev/null; then
  pass 'an unpushed last commit carries the verdict as its final line, with no extra commit'
else
  fail 'an unpushed last commit carries the verdict as its final line, with no extra commit' \
       "rc=$rc out=$out got: $( printf '%s' "${got:-<no verdict>}" | tr '\n' ' ' ) $( cat "$TMP/err" )" \
       'every empty verdict commit lands in master on a merge-commit repo (TV2-21: 4 per run).'
fi

# (c) The unpushed commit's message has a trailer after a marker: rewritten so ours is last.
remote_before=$( rec_tip )
( cd "$rec_tree" && printf 'design\n' > design.md && rec_git git add design.md \
  && rec_git git commit -q --cleanup=verbatim -F "$lane_attrib" )
out=$( rec_run 'LANE-STEP:v1 step=design outcome=success' ); rc=$?
msg=$( rec_msg )
got=$( printf '%s\n' "$msg" | "$LANE_STEP" - 2>/dev/null )
markers=$( printf '%s\n' "$msg" | grep -c '^LANE-STEP:' )
if [ "$rc" -eq 0 ] && [ "$got" = "$( printf 'step=design\noutcome=success' )" ] && [ "$markers" -eq 1 ] \
   && [ "$out" = "recorded=folded sha=$( rec_tip )" ] \
   && [ "$( rec_tip claude/lane-x~1 )" = "$remote_before" ] \
   && printf '%s\n' "$msg" | rec_git git interpret-trailers --parse | grep -q '^Co-Authored-By: '; then
  pass 'a marker followed by attribution is rewritten: one marker, last, and the trailer survives'
else
  fail 'a marker followed by attribution is rewritten: one marker, last, and the trailer survives' \
       "rc=$rc out=$out markers=$markers got: $( printf '%s' "${got:-<no verdict>}" | tr '\n' ' ' ) $( cat "$TMP/err" )"
fi

# (e) ESAS-304: /design makes two unpushed commits, the docs commit and Step 4b's
# scaffold commit. The verdict folds into the LAST one, the docs commit beneath
# it keeps its message, and no commit is added.
remote_before=$( rec_tip )
( cd "$rec_tree" && printf 'design 2\n' > design.md && rec_git git add design.md \
  && rec_git git commit -q -m 'docs(X-1): design' \
  && printf '{}\n' > scaffold.json && rec_git git add scaffold.json \
  && rec_git git commit -q -m 'chore(X-1): scaffold the agreed design' )
docs_commit=$( git -C "$rec_tree" rev-parse HEAD~1 )
out=$( rec_run 'LANE-STEP:v1 step=design outcome=success' ); rc=$?
got=$( rec_msg | "$LANE_STEP" - 2>/dev/null )
if [ "$rc" -eq 0 ] && [ "$got" = "$( printf 'step=design\noutcome=success' )" ] \
   && [ "$out" = "recorded=folded sha=$( rec_tip )" ] \
   && [ "$( rec_msg | sed -n 1p )" = 'chore(X-1): scaffold the agreed design' ] \
   && [ "$( rec_tip claude/lane-x~1 )" = "$docs_commit" ] \
   && [ "$( rec_msg claude/lane-x~1 )" = 'docs(X-1): design' ] \
   && [ "$( rec_tip claude/lane-x~2 )" = "$remote_before" ]; then
  pass '/design'\''s verdict folds into its last commit, the scaffold commit, and the docs commit keeps its message'
else
  fail '/design'\''s verdict folds into its last commit, the scaffold commit, and the docs commit keeps its message' \
       "rc=$rc out=$out got: $( printf '%s' "${got:-<no verdict>}" | tr '\n' ' ' ) $( cat "$TMP/err" )"
fi

# (f) ESAS-304: a red Step 4b restores the tree, so the docs commit is the
# step's last commit, and it carries `gate-red`.
remote_before=$( rec_tip )
( cd "$rec_tree" && printf 'design 3\n' > design.md && rec_git git add design.md \
  && rec_git git commit -q -m 'docs(X-2): design' )
out=$( rec_run 'LANE-STEP:v1 step=design outcome=gate-red' ); rc=$?
got=$( rec_msg | "$LANE_STEP" - 2>/dev/null )
if [ "$rc" -eq 0 ] && [ "$got" = "$( printf 'step=design\noutcome=gate-red' )" ] \
   && [ "$out" = "recorded=folded sha=$( rec_tip )" ] \
   && [ "$( rec_msg | sed -n 1p )" = 'docs(X-2): design' ] \
   && [ "$( rec_tip claude/lane-x~1 )" = "$remote_before" ]; then
  pass 'a /design gate-red folds into the docs commit that stands'
else
  fail 'a /design gate-red folds into the docs commit that stands' \
       "rc=$rc out=$out got: $( printf '%s' "${got:-<no verdict>}" | tr '\n' ' ' ) $( cat "$TMP/err" )"
fi

# ---------------------------------------------------------------------------
printf '\nSeam D — the lane brief (.work/lane.yaml)\n\n'
# ---------------------------------------------------------------------------
#
# The brief is a FILE, not a message. The argument was already made in this repo
# for one field of it and is true of all of them: a lane that is `/clear`ed,
# handed off, or resumed by a fresh agent loses the message and keeps the file.
# A step invoked on its own is the limit case — every step is a fresh agent.
#
# So the brief has exactly ONE file, `.work/lane.yaml`, and exactly one scrub
# path. Two files meant two scrub paths, and a scrub that misses one leaves a
# marker that is confidently wrong about which run this worktree belongs to.
#
# Three things are executed here rather than reviewed: the schema block parses,
# it still carries every field the absorbed marker carried (dropping one is
# silent, not loud — see `runDir` below), and the old filename no longer names a
# live artifact anywhere outside the ADR that recorded it as history.

present "$PROVISIONER_MD" '.work/lane.yaml' 'the writer (provisioner) names .work/lane.yaml'

# --- executed: the brief's schema block parses and keeps every field ---
#
# Extracted from the writer's own section, which is the only specification of
# the format — same discipline as `mode.yaml`'s block in start.md. Scoped to the
# section rather than "the first fenced block in the file", because provisioner.md
# fences another manifest earlier and the first-block shortcut would silently
# assert against that one instead.
#
# The anchor is the heading's TEXT, not its number. It was `^## 6 ` and the
# brief moved to section 7; section 6 ("Carry the design layer in, read-only")
# fences a manifest of its own, so the extraction kept finding A block, the
# `-s` guard below was satisfied by it, and the two field-set assertions then
# reported all fifteen fields "missing" against the wrong yaml entirely. That
# is this very suite's own stated failure mode — "an absorbed field dropped in
# the rename is exactly what a rename loses quietly" — landing on the suite
# instead of the artifact. A renumbered heading must not be able to do it again.
awk '/^## [0-9]+ — Write the lane brief/{s=1} s&&/^```yaml$/{f=1;next} f&&/^```$/{exit} f' "$PROVISIONER_MD" > "$TMP/lane-brief.yaml"

# Two guards, because "I extracted something" is not "I extracted the brief".
# The needle is a field no other fenced block in the writer carries, so landing
# on the wrong section fails HERE, loudly and by name, rather than being
# re-described downstream as a brief that lost every field it has.
if [ ! -s "$TMP/lane-brief.yaml" ]; then
  fail 'the lane brief schema block is extractable from the writer' \
       'no fenced ```yaml block found under provisioner.md'"'"'s "Write the lane brief" section — the brief format is specified nowhere executable'
elif ! grep -q '^runId:' "$TMP/lane-brief.yaml"; then
  fail 'the lane brief schema block is extractable from the writer' \
       'the block extracted under "Write the lane brief" carries no top-level `runId:` — the section anchor matched the wrong block, so every field assertion below would be measured against the wrong yaml'
else
  pass 'the lane brief schema block is extractable from the writer'

  # TOP-LEVEL keys only. Unlike `mode.yaml`, this brief legitimately nests
  # (a runner/glob map, a list of handed-down facts), so indented lines are
  # deliberately out of scope here; what is asserted is the field set the
  # readers key off, all of which are top level.
  "$MARKER_PY" - "$TMP/lane-brief.yaml" > "$TMP/lane-brief-keys" 2>"$TMP/err" <<'PY'
import re, sys
keys = []
for raw in open(sys.argv[1], encoding="utf-8"):
    line = raw.rstrip("\n")
    if line[:1] in (" ", "\t", "-"):
        continue
    line = line.split("#", 1)[0].strip()
    if not line:
        continue
    m = re.fullmatch(r"([A-Za-z_][A-Za-z0-9_]*):(\s+\S.*)?", line)
    if not m:
        sys.exit("unparseable lane brief line: %r" % line)
    if m.group(1) in keys:
        sys.exit("duplicate key in lane brief: %r" % m.group(1))
    keys.append(m.group(1))
print(" ".join(keys))
PY
  if [ $? -ne 0 ]; then
    fail 'the lane brief schema parses' "$( cat "$TMP/err" )"
  else
    pass 'the lane brief schema parses'
    brief_keys=" $( cat "$TMP/lane-brief-keys" ) "

    # The absorbed marker's fields. `runDir` is the one that fails SILENTLY if
    # it goes: a fleet unit is not found by branch, by construction, so a lost
    # `runDir` does not error — run resolution simply finds nothing.
    missing=
    for want in runId runDir unitId integrationBranch gateDeferred; do
      case "$brief_keys" in *" $want "*) ;; *) missing="$missing $want" ;; esac
    done
    if [ -z "$missing" ]; then
      pass 'the brief keeps every field the absorbed lane marker carried'
    else
      fail 'the brief keeps every field the absorbed lane marker carried' \
           "missing:$missing" \
           'an absorbed field dropped in the rename is exactly what a rename loses quietly.'
    fi

    # The brief half: what a fresh agent invoked on one step needs and cannot
    # ask anybody for.
    missing=
    for want in ticket worktree branch base drift runners preconditions \
                adrAllocations modelRouting handedDownFacts scaffoldReport; do
      case "$brief_keys" in *" $want "*) ;; *) missing="$missing $want" ;; esac
    done
    if [ -z "$missing" ]; then
      pass 'the brief carries what a step invoked on its own cannot ask anyone for'
    else
      fail 'the brief carries what a step invoked on its own cannot ask anyone for' \
           "missing:$missing" \
           'a field left out of the file is a field a /clear-ed or resumed lane has no way to recover.'
    fi
  fi
fi

# Every reader names the file, each at the place that reader USES it. A reader
# left on the old name reads a file nothing writes any more, which is
# indistinguishable from "this is not a lane". Each needle below is that
# reader's own use-site rather than the bare filename: for a reader that also
# has a use-site needle, a bare-filename assertion is killed by nothing the
# use-site needle does not already kill — and a clause no mutation can kill on
# its own reads exactly like a clause that works. (Measured: renaming the file
# in verify-build.md reddened both its bare-filename row and its gateDeferred
# row; renaming ONE of run-report's two mentions reddened neither.)
present "$UNIT_LANE_MD" '.work/lane.yaml' 'unit-lane reads .work/lane.yaml'

# run-report has TWO use sites and needs one assertion each — the auto-discovery
# path, and the field it discovers through. Losing either alone is silent, and
# this is the reader most easily missed: a fleet unit is not found by branch, by
# construction, so a lost runDir returns nothing rather than failing.
present "$RUN_REPORT_MD" "automatic from a lane worktree's \`.work/lane.yaml\`" \
  'run-report auto-discovers the run from the brief in the worktree'
present "$RUN_REPORT_MD" '`.work/lane.yaml` `runDir`' \
  'run-report still resolves the run through the brief'\''s runDir'

# The absorbed JOB, not just the absorbed field name: the one behavior the
# separate marker existed for must survive the rename.
present "$VERIFY_BUILD_MD" '**`.work/lane.yaml` exists and carries `gateDeferred: true`**' \
  '/verify-build keys the gate mode off the brief'\''s gateDeferred field'
present "$VERIFY_BUILD_MD" 'run **`--fast`** only' \
  'and a deferred gate still selects --fast, not the full gate'

# [SEAM 2], applied to the absorbed file. One file, one scrub path — and the
# scrub is delete-and-rewrite, never a merge. A stale brief makes a PR claim a
# deferral to a run that no longer exists.
present "$START_MD" 'Delete any existing `.work/mode.yaml` or `.work/lane.yaml` outright' \
  '[SEAM 2] /start deletes a stale lane brief, not only the mode marker'
present "$START_MD" 'One file means one scrub path' \
  '[SEAM 2] and the reason there is only one brief file is stated, not just the rule'

# The old name must not survive as a LIVE artifact. ADR-003 is excluded by
# name: an accepted ADR records what was decided then, and rewriting it to
# match a later change is falsifying the record, not tidying it.
# `-a` is not needed by /usr/bin/grep, which reads run-metrics.mjs (NUL bytes
# and all) perfectly well. It is here because this repo now has a file where
# grep implementations DISAGREE: ugrep treats it as binary and matches nothing,
# BSD and GNU grep do not. So the guard's reach would otherwise be a property of
# whose `grep` is on PATH. One character buys independence from that.
# The exclusion is anchored to the full ADR-003 path prefix: a bare 'ADR-003'
# substring would silently exempt any future filename containing it.
stale=$( grep -ral 'fleet-lane\.yaml' "$PLUGIN" "$ROOT/docs" 2>/dev/null \
         | grep -v 'docs/adr/ADR-003-' || true )
if [ -z "$stale" ]; then
  pass 'the absorbed filename survives only in the ADR that recorded it as history'
else
  fail 'the absorbed filename survives only in the ADR that recorded it as history' \
       "still named in:" $( printf '%s\n' "$stale" | sed "s#^$ROOT/##" ) \
       'two names for one brief is two scrub paths, and the scrub can miss one.'
fi

# ---------------------------------------------------------------------------
printf '\nSeam E — unit-lane is a CALLER of the per-step surface\n\n'
# ---------------------------------------------------------------------------
#
# The consuming project's architecture.md 6.1 says `unit-lane` "mostly
# dissolves: its per-step commands survive, its orchestration role moves to the
# scheduler." Resolved here as: the agent survives, its *step-protocol
# judgement* dissolves. There is one implementation of the step protocol and
# more than one caller of it, and `unit-lane` is now the local sequencer — it
# runs the five commands over `.work/lane.yaml` and takes each outcome from the
# `LANE-STEP:` line rather than from the step's prose.
#
# A presence oracle, for the reason this file's header already argues: the
# failure this seam exists to prevent is a DELETION — a step quietly dropped
# from the sequence, or the marker read replaced by "judge from the report" in a
# tidy-up — and deletion is what a presence oracle catches. Wrongness is a
# review.

# One assertion per step, because losing ONE step from the sequence is the
# silent failure: four steps still run, still report, and still produce a PR —
# one that skipped its plan or its gate. The needle is the row's command/marker
# pair rather than the bare command name, which appears throughout the file for
# other reasons and so would be killed by nothing.
present "$UNIT_LANE_MD" '`/start` | `step=start`'               'unit-lane sequences /start'
present "$UNIT_LANE_MD" '`/design` | `step=design`'             'unit-lane sequences /design'
present "$UNIT_LANE_MD" '`/plan` | `step=plan`'                 'unit-lane sequences /plan'
present "$UNIT_LANE_MD" '`/build` | `step=build`'               'unit-lane sequences /build'
present "$UNIT_LANE_MD" '`/verify-build` | `step=verify-build`' 'unit-lane sequences /verify-build'

# And that the outcome comes from the contract, not from reading the step back.
# This is the half that makes the lane THIN: a sequencer that still adjudicates
# each step from its prose is the old agent with a table added.
present "$UNIT_LANE_MD" 'through `lane-step`' \
  'unit-lane takes each outcome from the LANE-STEP: contract, not from the step'\''s prose'

# ONE parser. Slice 2 wrote the parse rule inside this oracle because nothing
# consumed the line; this slice makes `unit-lane` the reader, and a reference
# copy left standing beside the production one is drift nothing can see —
# nobody runs both, so the fixtures would go on certifying a rule production had
# stopped using. Pinned on the regex SOURCE shape — the version group followed
# immediately by the attribute-list group — which a transcript's literal marker
# (`LANE-STEP:v1 step=...`) never contains, so a fixture is never mistaken for
# an implementation.
#
# The needle is the MARKER-INDEPENDENT half of the regex, not the marker literal
# (GH-429). It was the literal while the marker was one, and the marker is now a
# parameter: a needle carrying `LANE-STEP` would miss a second parser written for
# `FLEET-STEP` — the exact copy this slice's parameterisation exists instead of —
# while matching prose that merely QUOTES the old regex, which is what a design
# document does. So the pin moved onto the ATTRIBUTE clause every marker of this
# family shares -- specifically its key grammar, which `resolved-marker-lint.py`'s
# looser `[^\s=]+` keys do not match: that file parses a DIFFERENT marker family
# under a different grammar and is not a copy of this rule. A positive
# control is asserted first, because a needle that matches nothing turns a guard
# over a population into a guard over the empty set, and both read as a pass.
#
# The needle is assembled at runtime and never written as one literal, because
# a guard searching for its own search string finds itself: written whole, this
# very line would be reported as the second implementation. That is not
# fastidiousness — it is the shape that would have been "fixed" by excluding
# this file from the search, which is precisely the file the guard exists to
# watch, since this is where the second copy lived.
#
# Deliberately conservative in one direction: a commented-out second copy trips
# it. Commenting a parser out is exactly how a second one comes back.
# `-a` for the same reason the ADR-003 guard above gives: this repo has a file
# whose binary-ness grep implementations disagree about. `-F` so the paren is a
# character and not the start of a group.
LANE_PARSER="$PLUGIN/scripts/lane-step-parse.py"
lane_token_needle='((?:\s+[A-Za-z_]'
lane_token_needle="$lane_token_needle[A-Za-z0-9_]*="
if grep -qaF "$lane_token_needle" "$LANE_PARSER"; then
  pass 'the token-regex needle matches the production parser (positive control)'
else
  fail 'the token-regex needle matches the production parser (positive control)' \
       "the needle no longer occurs in $( printf '%s' "$LANE_PARSER" | sed "s#^$ROOT/##" )" \
       'a needle that matches nothing makes the uniqueness guard below a guard over the empty set.'
fi
# `__pycache__` is excluded, and this is a NARROWING rather than an exemption:
# a `.pyc` there is not loadable without its source (sourceless import requires
# the file to sit AT the source path -- byte-compile a module, delete the .py,
# import it, and you get ModuleNotFoundError). So a hit under `__pycache__/` is
# definitionally a derivative of the one file already excluded above, and cannot
# be a second parser anyone runs; excluding it removes zero reachable
# implementations. Byte-compiling the guarded file otherwise turns this assertion
# red, and a guard that reddens on ordinary use of the thing it guards is a guard
# somebody mutes -- the muting is how the mitigation dies, not the false positive.
second=$( grep -ralF "$lane_token_needle" "$ROOT/scripts" "$PLUGIN" "$ROOT/docs" 2>/dev/null \
          | grep -vF "$LANE_PARSER" \
          | grep -v '/__pycache__/' || true )
if [ -z "$second" ]; then
  pass 'the production parser is the only implementation of the parse rule'
else
  fail 'the production parser is the only implementation of the parse rule' \
       "a second implementation of the token regex lives in:" \
       $( printf '%s\n' "$second" | sed "s#^$ROOT/##" ) \
       'two parsers nothing runs together drift, and the fixtures certify the wrong one.'
fi

printf '\nSeam F — every step EMITS its LANE-STEP: line\n\n'
# ---------------------------------------------------------------------------
#
# Seam E asserts that `unit-lane` READS the contract. This asserts the other
# half WRITES it, and the two halves need separate assertions for the reason
# this seam exists at all: the contract shipped reader-only. A spec, a parser,
# a reader and a uniqueness guard all landed green while `LANE-STEP` appeared
# ZERO times in the five commands -- measured with a control string (`Step`)
# returning 6-16 hits per file, so the probe was known-good and the absence
# real. Nothing could notice, because a reader-only contract passes every gate
# a reader-only contract can pass: the tests exercise the half that exists, and
# the specified degrade path (no marker -> `infra`) is indistinguishable from a
# step that simply never emits. Every step would have read as `infra` forever,
# and `infra` is retried, so a fleet would have looped rather than failed.
#
# One assertion per command, not one over the corpus. Losing a SINGLE emitter is
# the silent failure -- four steps report, one is permanently `infra`, and the
# run still produces a PR. A corpus-wide count would stay green at 4 of 5.
#
# The needle is the command's own `step=` value inside a marker line, which is
# the emitter's payload and is not written anywhere else in these files.
present "$START_MD"        'LANE-STEP:v1 step=start'        '/start emits its LANE-STEP: line'
present "$DESIGN_MD"       'LANE-STEP:v1 step=design'       '/design emits its LANE-STEP: line'
present "$PLAN_MD"         'LANE-STEP:v1 step=plan'         '/plan emits its LANE-STEP: line'
present "$BUILD_MD"        'LANE-STEP:v1 step=build'        '/build emits its LANE-STEP: line'
present "$VERIFY_BUILD_MD" 'LANE-STEP:v1 step=verify-build' '/verify-build emits its LANE-STEP: line'

# The producer here is a MODEL, whose stdout also carries its own prose about
# the marker, so "print the line" is not enough -- it has to be the final line
# with nothing after it. ADR-004 names this as the trade it accepted and the
# parse rule as the mitigation; the emitter has to carry the other side of it.
# A closing remark after the marker reads as NO verdict, not a stale one, and
# that is `infra`, and `infra` is retried.
#
# --- executed: the Step protocol is ONE section, byte-identical in the four
# commands that share it (ADR-012). design, plan, build and verify-build each
# carry a `## Step protocol` section — the brief, the mode marker, the verdict —
# and /start carries its own variant, because it deletes and rewrites the marker
# instead of carrying it forward. Each copy is extracted (heading to the next
# `## ` heading), whitespace-normalised and compared with design.md's: a rule
# reworded in one copy is a rule three steps no longer share, and the failure
# prints the word diff. The rules the section carries are then pinned ONCE, on
# design.md's copy (the stated home); the comparison carries each pin to the
# other three. This replaces the per-file wording pins on the old tail
# paragraphs (`as the **final** line`, `Read your brief, if there is one`,
# `never an append`, `carried forward exactly as /start recorded it`), which
# five files each restated and which kept every restatement un-prunable.
protocol_section(){
  awk '/^## Step protocol$/{f=1;next} /^## /{if(f)exit} f' "$1" | tr '\n' ' ' | tr -s ' ' | sed 's/^ //; s/ $//'
}
word_diff(){
  # word_diff <file-a> <file-b> — the words that differ, ndiff style
  "$MARKER_PY" - "$1" "$2" <<'PYWD'
import difflib, sys
a = open(sys.argv[1], encoding="utf-8").read().split()
b = open(sys.argv[2], encoding="utf-8").read().split()
print("DIFF: " + (" ".join(d for d in difflib.ndiff(a, b) if d[:2] in ("- ", "+ ")) or "(identical words)"))
PYWD
}
PROTOCOL_HOME="$DESIGN_MD"
protocol_section "$PROTOCOL_HOME" > "$TMP/protocol-home.txt"
if [ ! -s "$TMP/protocol-home.txt" ]; then
  fail 'the Step protocol section is extractable from design.md' \
       'no `## Step protocol` section in commands/design.md — the shared step rules are now stated nowhere comparable'
else
  pass 'the Step protocol section is extractable from design.md'
  for f in "$PLAN_MD" "$BUILD_MD" "$VERIFY_BUILD_MD"; do
    protocol_section "$f" > "$TMP/protocol-other.txt"
    if cmp -s "$TMP/protocol-home.txt" "$TMP/protocol-other.txt"; then
      pass "$( basename "$f" .md )'s Step protocol section is identical to design.md's (whitespace aside)"
    else
      fail "$( basename "$f" .md )'s Step protocol section is identical to design.md's (whitespace aside)" \
           "$( word_diff "$TMP/protocol-home.txt" "$TMP/protocol-other.txt" )"
    fi
  done
  # protocol_pin <literal> <description> — the rule's one home is the shared section.
  protocol_pin(){
    needle=$( printf '%s' "$1" | tr '\n' ' ' | tr -s ' ' )
    if grep -qF "$needle" "$TMP/protocol-home.txt"; then
      pass "$2"
    else
      fail "$2" 'expected literal not found in the `## Step protocol` section of commands/design.md:' "  $1"
    fi
  }
  protocol_pin 'If `.work/lane.yaml` exists you are an unattended lane' \
    'Step protocol: a step reads its brief from .work/lane.yaml and asks no one (Seam G)'
  protocol_pin 'Rewrite `.work/mode.yaml` whole' 'Step protocol: a step rewrites the mode marker whole (Seam A)'
  protocol_pin 'carried forward exactly as `/start` recorded them' \
    'Step protocol: work_item and branch are carried forward as /start recorded them, never re-derived'
  protocol_pin 'replaced, not merged or appended' 'Step protocol: the marker is replaced, never merged or appended (Seam A)'
  protocol_pin 'at column 0 with nothing after it' 'Step protocol: the verdict is the LAST line, nothing after it (ADR-004)'
  protocol_pin "Run \`lane-step-record '<the identical line>'\`" \
    'Step protocol: the identical line is handed to the branch sink before it is printed (Seam C2)'
  protocol_pin 'take no turn after it' 'Step protocol: printing the verdict ends the run'
fi
# /start's own variant carries the same two verdict clauses in its own words.
present "$START_MD" 'at column 0 with nothing after it' 'start tells the model the marker must be the LAST line'
present "$START_MD" "Run \`lane-step-record '<the identical line>'\`" 'start records its verdict on the branch when the brief asks'

# Each command names its step ONCE in its opening — the text before the first
# `## ` heading: `This is the `<step>` step; its verdict is `LANE-STEP:v1
# step=<step> …``. One per command, for the reason above (a corpus count stays
# green at 4 of 5), and counted, so a second statement cannot drift from the first.
for pair in "$START_MD|start" "$DESIGN_MD|design" "$PLAN_MD|plan" "$BUILD_MD|build" "$VERIFY_BUILD_MD|verify-build"; do
  f=${pair%|*}; s=${pair#*|}
  awk '/^## /{exit} {print}' "$f" | tr '\n' ' ' | tr -s ' ' > "$TMP/opening.txt"
  n=$( grep -oF 'its verdict is `LANE-STEP:v1 step=' "$TMP/opening.txt" | wc -l | tr -d ' ' )
  if grep -qF "This is the \`$s\` step; its verdict is \`LANE-STEP:v1 step=$s" "$TMP/opening.txt" && [ "$n" -eq 1 ]; then
    pass "/$s states its own verdict once in its opening"
  else
    fail "/$s states its own verdict once in its opening" \
         "expected exactly one \`This is the \`$s\` step; its verdict is \`LANE-STEP:v1 step=$s …\` before the first ## heading; found $n verdict statement(s)"
  fi
done

# The recorder folds the verdict into the step's commit only while that commit is
# unpushed, so a step that pushes first pays an empty commit for nothing (#371).
present "$BUILD_MD" 'normally `build-summary.md`'\''s, so do not push before it' \
  '/build does not push before the verdict is folded into its last commit'
present "$DESIGN_MD" 'while that commit is unpushed, so do not push before it' \
  '/design does not push before the verdict is folded into design.md'\''s commit'
present "$VERIFY_BUILD_MD" 'when it printed `recorded=empty`' \
  '/verify-build re-posts flow/concerns only when an empty verdict commit moved the head'

printf '\nSeam G — every step READS the lane brief\n\n'
# ---------------------------------------------------------------------------
#
# The mirror of Seam F, and it shipped in the same asymmetric state: the brief
# was a file that only `/verify-build` read, so the other four ran on whatever
# the caller told them. Measured on master at 5e391d2: start 2 refs (the DELETE,
# not a read), design 0, plan 0, build 0, verify-build 1.
#
# Worse than the emitting gap, because that one produced `infra` -- retried, and
# loud eventually -- while this one produces a green run that did MORE work than
# asked and reports success: `/verify-build` keys `--fast` on `gateDeferred:
# true`, so a lane whose brief never arrived runs the FULL gate, silently, once
# per lane. Nothing errors, because "no lane brief" is a legitimate state for the
# single-unit flow: a missing brief and a unit that has none are the same
# observation.
#
# One assertion per command, for Seam F's reason: losing a SINGLE reader is the
# silent failure, and a corpus-wide count stays green at 4 of 5.
# `/start` is deliberately NOT in this loop: it names the file in order to DELETE
# it, so a bare filename needle is green on the state this seam exists to reject.
# Its reader assertion is the scrub exemption below -- the one clause whose
# absence actually costs a lane its brief. Two needles over one fact would make
# each other unkillable.
# The reader clause is the `**Brief.**` paragraph of the shared `## Step
# protocol` section: pinned once on design.md's copy in Seam F (`If
# .work/lane.yaml exists you are an unattended lane`) and carried to plan and
# build by the identical-section comparison there. A per-file wording pin here
# would be a second needle over the same clause, and two needles over one fact
# make each other unkillable.
# `/verify-build`'s own reader assertion is not repeated here: Seam D already
# needles the `gateDeferred` clause it reads, and a second needle over the same
# clause would make both unkillable.

# The scrub exemption in `/start`, which is the durable half of the fix and the
# reason the caller-side mitigation could be deleted. Needled on the CONDITION,
# not on the word "exemption": an unconditional delete with the word next to it
# is exactly the regression this asserts against.
present "$START_MD" 'leave `.work/lane.yaml` alone when its `worktree:` is this tree' \
  '/start does not scrub a brief that names this worktree and this branch'

# And that the mitigation is GONE from the caller. Seam E asserted its presence
# while the coupling was real; asserting the absence now is what stops it being
# reinstated "to be safe" -- two mechanisms for one fact, one of which nothing
# exercises.
if grep -qF 'Copy the brief aside before you run' "$UNIT_LANE_MD"; then
  fail 'unit-lane no longer carries the caller-side brief workaround' \
       'the copy-aside mitigation is still in unit-lane.md, but /start now scopes its delete' \
       'two mechanisms for one fact; the caller-side one is the coupling the per-step surface removes.'
else
  pass 'unit-lane no longer carries the caller-side brief workaround'
fi
# Needled on the rule, not on the history: b4fffb5 compressed the prose that
# explained how both halves moved, and the explanation is not what is asserted.
present "$UNIT_LANE_MD" 'you invoke it bare** — the command name and nothing else, neither the brief nor a pointer to it' \
  'unit-lane invokes each step bare, passing neither brief nor pointer'

# And that the local sequencer no longer supplies the emitting half at the
# invocation. That workaround was correct while the commands were silent and is
# a liability now: a lane that keeps reminding each step to emit is a lane whose
# steps a SCHEDULER cannot run, which is the exact coupling the per-step surface
# exists to remove.
present "$UNIT_LANE_MD" 'Each step finds its own inputs in `.work/lane.yaml` and ends by printing its own `LANE-STEP:` line' \
  'unit-lane no longer patches the emitting half in at the invocation'

printf '\nSeam G — the resolved-design marker pair is linted, not remembered\n\n'
# ---------------------------------------------------------------------------
#
# `/design-multi` emits its marker twice because some trackers strip comment
# nodes, which makes the inline line the fallback. A fallback with fewer
# attributes passes every check that reads the comment line, so parity is a
# script, and these two blocks are its positive and negative control. The bad
# block mentions `run=` in prose on purpose: that stray occurrence is what let a
# count-based check pass the real defect.
MARKER_LINT="$PLUGIN/bin/resolved-marker-lint"
present "$PLUGIN/commands/design-multi.md" 'resolved-marker-lint' '/design-multi runs the marker-parity lint before a write'
# ESAS-163 (ADR-007): decision text is a generated map-tree region. The file's
# author writes it; tracker-writer only checks it.
present "$PLUGIN/commands/design.md" 'map-tree write --map' '/design Step 4 regenerates the design.md region with map-tree write'
present "$PLUGIN/commands/verify-build.md" 'map-tree write --map' '/verify-build refresh regenerates the design.md region with map-tree write'
present "$PLUGIN/commands/design-multi.md" 'map-tree write --dialect jira' '/design-multi fold-back writes the ticket-block region with the jira dialect'
present "$PLUGIN/agents/tracker-writer.md" 'map-tree check' 'tracker-writer preflight refuses a source whose map-tree region is not fresh'
printf '%s\n' '<!-- design-multi:resolved:v2 status=ready base=abc run=r1 -->' '' \
  '## Resolved Design (design-multi)' '`design-multi:resolved:v2 status=ready base=abc run=r1`' > "$TMP/marker-good.md"
printf '%s\n' '<!-- design-multi:resolved:v2 status=ready base=abc run=r1 -->' \
  '## Resolved Design (design-multi)' '`design-multi:resolved:v2 status=ready base=abc`' 'see run=r1 above' > "$TMP/marker-bad.md"
if "$MARKER_LINT" "$TMP/marker-good.md" >/dev/null 2>&1; then
  pass 'a block whose marker lines agree passes the lint'
else
  fail 'a block whose marker lines agree passes the lint' "$( "$MARKER_LINT" "$TMP/marker-good.md" 2>&1 )"
fi
if "$MARKER_LINT" "$TMP/marker-bad.md" >/dev/null 2>&1; then
  fail 'an inline marker missing run= is refused despite run= in the prose' 'the lint exited 0'
else
  pass 'an inline marker missing run= is refused despite run= in the prose'
fi

printf '\nSeam H — /build runs ready slices in a worktree pool, through the script\n\n'
# ---------------------------------------------------------------------------
#
# The git mechanics are executed by scripts/test-worktree-pool.sh. What no
# suite can execute is /build CHOOSING to call them, so these needles pin the
# calls and the one rule most likely to be "optimised" away: the reset that runs
# install and build even when nothing changed.
#
# /build sizes the pool itself (Step 2) and opens the companion
# reference/build-pool.md only when `size` reports `pool>0` (ADR-012): the
# sizing call and the brief's cap stay in the command, the provision / reset /
# land / teardown mechanics and their verdict readings live in the companion.
# The pointer and its condition are pinned in the thin-context seam below.
BUILD_POOL_MD="$PLUGIN/reference/build-pool.md"
present "$BUILD_MD" 'worktree-pool size' '/build calls worktree-pool size'
present "$BUILD_MD" 'worktreePoolMax' '/build reads the brief'\''s worktreePoolMax'
present "$BUILD_MD" '[--only <ids>]' '/build sizes a targeted run by the slices it will run'
if [ ! -f "$BUILD_POOL_MD" ]; then
  fail 'the pool companion reference/build-pool.md exists' "no such file: $BUILD_POOL_MD"
else
  pass 'the pool companion reference/build-pool.md exists'
  for sub in provision reset land teardown; do
    present "$BUILD_POOL_MD" "worktree-pool $sub" "the pool companion calls worktree-pool $sub"
  done
  present "$BUILD_POOL_MD" 'pool-provisioner' 'the pool companion dispatches the pool-provisioner per worktree'
  present "$BUILD_POOL_MD" 'unconditionally' 'the pool companion resets a pool worktree unconditionally'
  present "$BUILD_POOL_MD" 'Never skip it because the lockfile did not move' \
    'the pool companion refuses the lockfile-conditional reset by name'
  present "$BUILD_POOL_MD" 'the **landed** sha, never the worker'\''s' 'the pool companion records the landed sha'
  present "$BUILD_POOL_MD" 'Workers never write the record' 'the pool companion keeps the orchestrator the single writer'
  present "$BUILD_POOL_MD" 'takes no further slice until teardown' \
    'the pool companion retires a worktree whose slice did not land (its uncommitted work survives to teardown)'
  present "$BUILD_POOL_MD" 'already=true' 'the pool companion reads an idempotent re-land as landed'
  present "$BUILD_POOL_MD" 'reason=main-checkout-dirty' 'the pool companion has a reading for a refused land, not only landed/conflict'
  present "$BUILD_POOL_MD" 'no verdict line' 'the pool companion reads a missing verdict line as the script dying, never as a pass'
  present "$BUILD_POOL_MD" 'In a pool worktree' 'the pool companion says where step 0 reads the design layer for a pool slice'
  present "$BUILD_POOL_MD" 'at the land, with the landed sha' 'the pool companion sets passes: true at the land for a pool slice'
fi

# And the same-tree parallelism it replaced is gone — from the command and from
# the companion. Asserting only the new text would stay green with both
# procedures present, and the old one is the shorter and more tempting to follow.
for f in "$BUILD_MD" "$BUILD_POOL_MD"; do
  [ -f "$f" ] || continue
  for old in 'be run in parallel (dispatch their executors concurrently)' 'When unsure, go sequential'; do
    if grep -qF "$old" "$( norm "$f" )"; then
      fail "${f##*/} no longer carries the same-tree \"may be run in parallel\" procedure" "still present: $old"
    else
      pass "${f##*/} no longer carries: $old"
    fi
  done
done

present "$PROVISIONER_MD" 'Use from `/start-multi` step 2, once per unit' 'the provisioner still serves /start-multi'
# A /build pool worktree is the pool-provisioner's, and the provisioner says so
# by name instead of claiming the dispatch itself (the old description claimed
# `/build` step 2 while build.md dispatched pool-provisioner there).
present "$PROVISIONER_MD" 'pool-provisioner' 'the provisioner hands a /build pool worktree to pool-provisioner by name'
if grep -qF 'or from `/build` step 2' "$( norm "$PROVISIONER_MD" )"; then
  fail 'the provisioner no longer claims the /build step 2 dispatch' 'still present: or from `/build` step 2 — build.md dispatches pool-provisioner there'
else
  pass 'the provisioner no longer claims the /build step 2 dispatch'
fi

# ---------------------------------------------------------------------------
# The design is committed beside the code, at the work-docs root (XL-27)
# ---------------------------------------------------------------------------
#
# `/design` writes and commits `<root>/<id>/design.md`, and there is ONE copy:
# no reader may fall back to the old gitignored scratch path (operator decision
# C3). The folder is named by `bin/work-docs-path`, executed by
# `scripts/test-work-docs-path.sh`; what is asserted here is that the prose
# around it moved with it.
#
# CENSUS_ROOT may be overridden by the environment so a mutation test can point
# the census at a scratch copy of the plugin tree without touching tracked
# files. The override is checked for being a plugin tree at all: a census run
# over a directory holding nothing reports zero occurrences of anything, green.
CENSUS_ROOT=${CENSUS_ROOT:-$PLUGIN}
OLD_DESIGN_PATH='.work/design.md'

if [ ! -f "$CENSUS_ROOT/commands/design.md" ]; then
  fail 'the census root is a plugin tree' "no commands/design.md under $CENSUS_ROOT"
else
  pass 'the census root is a plugin tree'
fi

# ZERO occurrences, structurally: every file under the plugin, whatever its
# extension, read as text (`-a` — `scripts/run-metrics.mjs` is classified binary
# by grep, and a binary file only prints "matches", never the line). The needle
# is the literal path and nothing else, so prose cannot trip it except by
# spelling the path — and there are no exclusions, so a sentence recalling the
# old location historically must be reworded rather than allowlisted. The
# trailing /dev/null forces the file-name prefix even when `find` hands grep a
# single file. Byte-compile caches are not source and are gitignored.
census="$TMP/old-design-path.census"
find "$CENSUS_ROOT" "${BP_CENSUS_ROOT:-$BP_PLUGIN}" -type f ! -path '*/__pycache__/*' \
  -exec grep -naF -e "$OLD_DESIGN_PATH" /dev/null {} + > "$census"
if [ -s "$census" ]; then
  # One context line per offending site: file:line, then the text, so the
  # message names every file and line without anyone re-running the grep.
  set --
  while IFS= read -r site; do
    set -- "$@" "${site#"$CENSUS_ROOT"/}"
  done < "$census"
  fail "no \`$OLD_DESIGN_PATH\` remains in the plugin — $( wc -l < "$census" | tr -d ' ' ) site(s)" "$@"
else
  pass "no \`$OLD_DESIGN_PATH\` remains anywhere in the plugin (no fallback reader)"
fi

# The positive half: every artifact that reads or writes the design reaches it
# through `work-docs-path` by name, instead of restating the root/id table. A
# ZERO census alone stays green when a reader's reference is simply deleted.
for f in commands/design.md commands/plan.md commands/verify-build.md agents/verifier.md \
         skills/handoff/SKILL.md skills/handon/SKILL.md skills/critique/SKILL.md \
         README.md; do
  if [ ! -f "$CENSUS_ROOT/$f" ]; then
    fail "$f reaches the design through work-docs-path" "file not found: $f"
  elif grep -qF 'work-docs-path' "$CENSUS_ROOT/$f"; then
    pass "$f reaches the design through work-docs-path"
  else
    fail "$f reaches the design through work-docs-path" "no \`work-docs-path\` in $f"
  fi
done
# The board-mode half of /design ships in bett3r-blueprint (since 0.130.0).
for f in skills/blueprint-design/SKILL.md skills/blueprint-design/BOARD-SETUP.md; do
  bp_root=${BP_CENSUS_ROOT:-$BP_PLUGIN}
  if [ ! -f "$bp_root/$f" ]; then
    fail "bett3r-blueprint $f reaches the design through work-docs-path" "file not found: $f"
  elif grep -qF 'work-docs-path' "$bp_root/$f"; then
    pass "bett3r-blueprint $f reaches the design through work-docs-path"
  else
    fail "bett3r-blueprint $f reaches the design through work-docs-path" "no \`work-docs-path\` in $f"
  fi
done

CENSUS_DESIGN_MD="$CENSUS_ROOT/commands/design.md"
present "$CENSUS_DESIGN_MD" '## Step 4 — Write and commit the design' '/design Step 4 writes AND commits the design'
present "$CENSUS_DESIGN_MD" 'commit it on every pass' '/design commits the design file on every pass, re-runs included (C4 noise accepted)'
present "$CENSUS_DESIGN_MD" 'git commit -m' '/design names the commit command for the design file'
present "$CENSUS_DESIGN_MD" 'outcome=error' '/design has a reading for a work-docs-path error'
present "$CENSUS_DESIGN_MD" 'Never fall back' '/design forbids a fallback location when the root cannot be resolved'
# Ownership of an existing folder is RECORDED in the design (a frontmatter
# header) and DECIDED by work-docs-path from that header — never inferred from
# git history, which falsely claimed another work item's folder in stacked,
# merged-feature and stale-origin topologies. The script's behaviour is executed
# in test-work-docs-path.sh; here the command is held to reading its verdict.
present "$CENSUS_DESIGN_MD" 'work-docs-path --item <work_item> --owner-branch "$(git branch --show-current)"' '/design asks work-docs-path for ownership, with the current branch'
present "$CENSUS_DESIGN_MD" '`work-docs-path --item <work_item>` — a Jira key, `#<n>` for a GitHub issue, or with no id the `<yyyy-mm-dd>-<slug>`' \
  '/design passes the recorded work_item through --item untouched, a dated no-id id included'
present "$CENSUS_DESIGN_MD" '**The same rule holds for a `--item` folder**' '/design applies the owner=self rule to ticket folders too'
present "$CENSUS_DESIGN_MD" 'A renamed branch is likewise a false stop' '/design names the renamed-branch false stop as the accepted direction'
present "$CENSUS_DESIGN_MD" '**on the same day** gets the same dated `work_item`' \
  '/design states the same-day reused-branch overwrite as the accepted residual'
# The retired flags: a command still passing them is a command re-deriving the
# date `/start` fixed. No exclusions — the script's own docs avoid the literal.
wdp_retired="$TMP/wdp-retired.census"
find "$CENSUS_ROOT" -type f ! -path '*/__pycache__/*' \
  -exec grep -naE -e 'work-docs-path[^|;]*--(slug|date)([^a-z-]|$)' -e '`--(slug|date)`' /dev/null {} + > "$wdp_retired"
if [ -s "$wdp_retired" ]; then
  set --
  while IFS= read -r site; do set -- "$@" "${site#"$CENSUS_ROOT"/}"; done < "$wdp_retired"
  fail 'no command passes the retired work-docs-path --slug / --date flags' "$@"
else
  pass 'no command passes the retired work-docs-path --slug / --date flags'
fi
step4="$TMP/design-step4.md"
awk '/^## Step 4/{f=1} /^## Step 5/{f=0} f' "$CENSUS_DESIGN_MD" > "$step4"
if [ ! -s "$step4" ]; then
  fail '/design Step 4 is extractable' 'no `## Step 4` … `## Step 5` span in commands/design.md'
else
  pass '/design Step 4 is extractable'
  # The retired git-history rule is gone, not merely joined by the new one.
  for old in 'git merge-base' 'git cat-file -e' '"$mb"..HEAD' 'git log' 'known-baseline-failures'; do
    if grep -qF -e "$old" "$step4"; then
      fail "/design Step 4 no longer decides ownership from git history: $old" "still present in Step 4: $old"
    else
      pass "/design Step 4 no longer decides ownership from git history: $old"
    fi
  done
  # The header's shape is the fenced ```yaml block in Step 4 — the only
  # specification of it, parsed like the mode.yaml block: frontmatter fences,
  # `key: value` lines, and exactly the two ownership keys, spelled as
  # `.work/mode.yaml` spells them.
  awk '/^```yaml$/{f=1;next} /^```$/{if(f)exit} f' "$step4" > "$TMP/owner-header.yaml"
  if [ ! -s "$TMP/owner-header.yaml" ]; then
    fail '/design Step 4 shows the ownership header as a fenced yaml block' 'no ```yaml block in Step 4'
  else
    pass '/design Step 4 shows the ownership header as a fenced yaml block'
    "$MARKER_PY" - "$TMP/owner-header.yaml" > "$TMP/owner-keys" 2>"$TMP/err" <<'PY2'
import re, sys
lines = [l.rstrip("\n") for l in open(sys.argv[1], encoding="utf-8") if l.strip()]
if len(lines) < 2 or lines[0] != "---" or lines[-1] != "---":
    sys.exit("the header block is not a frontmatter block (--- … ---): %r" % lines)
keys = []
for line in lines[1:-1]:
    m = re.fullmatch(r"([a-z_][a-z0-9_]*):\s+(\S+)", line.strip())
    if not m:
        sys.exit("unparseable header line: %r" % line)
    keys.append(m.group(1))
print(" ".join(keys))
PY2
    if [ $? -ne 0 ]; then
      fail 'the documented ownership header parses' "$( cat "$TMP/err" )"
    else
      pass 'the documented ownership header parses'
      check_keys=$( cat "$TMP/owner-keys" )
      if [ "$check_keys" = 'work_item branch' ]; then
        pass 'the ownership header is exactly work_item / branch (mode.yaml spelling)'
      else
        fail 'the ownership header is exactly work_item / branch (mode.yaml spelling)' "got: $check_keys"
      fi
    fi
  fi

  # --- executed: Step 4's outcome → action map ---------------------------------
  # Presence of the right sentences stays green with a wrong one beside them
  # (an `owner=unowned — overwrite` bullet added above the stop bullet), or with
  # the right bullet's action rewritten (the detached-HEAD bullet told to "write
  # fresh"). So the owner-decision list is PARSED into outcome → action and the
  # map itself is asserted.
  #
  # The grammar the parser relies on — any Step 4 edit outside it fails loudly,
  # it never skips:
  #   * the list is the run of `- ` lines right after the one line ending
  #     `Act on it and nothing else:` (blank lines before the first bullet are
  #     allowed; the list ends at the first blank line after one);
  #   * every bullet is ONE source line: `- ` + one or more code-span outcome
  #     labels joined by `, ` / ` or ` / `, or `, then ` — `, then the action;
  #   * an action is `stop` iff it says end `blocked-on`, `write` iff it carries
  #     a write/overwrite/rewrite verb once `Write nothing` is removed — exactly
  #     one of the two, so a bullet pairing a stop with a write verb, or saying
  #     neither, is a grammar error;
  #   * the labels are exactly the verdict readings below, each exactly once.
  "$MARKER_PY" - "$step4" > "$TMP/owner-map" 2>"$TMP/err" <<'PY3'
import re, sys
lines = open(sys.argv[1], encoding="utf-8").read().splitlines()
anchors = [i for i, l in enumerate(lines) if l.rstrip().endswith("Act on it and nothing else:")]
if len(anchors) != 1:
    sys.exit("expected exactly one line ending 'Act on it and nothing else:' in Step 4, found %d" % len(anchors))
i = anchors[0] + 1
while i < len(lines) and not lines[i].strip():
    i += 1
bullets = []
while i < len(lines) and lines[i].strip():
    if not lines[i].startswith("- "):
        sys.exit("line %r inside the owner-decision list is not a one-line `- ` bullet" % lines[i])
    bullets.append(lines[i])
    i += 1
if not bullets:
    sys.exit("no bullets after 'Act on it and nothing else:'")
label_run = r"`[^`]+`(?:(?:, or |, | or )`[^`]+`)*"
for b in bullets:
    m = re.fullmatch(r"- (%s) — (.+)" % label_run, b)
    if not m:
        sys.exit("bullet outside the grammar (`label` [or `label`] — action): %r" % b)
    action = m.group(2).replace("**", "")
    stop = re.search(r"\bend `blocked-on`", action, re.I) is not None
    write = re.search(r"\b(?:over|re)?writes?\b", re.sub(r"(?i)\bwrite nothing\b", "", action), re.I) is not None
    if stop == write:
        sys.exit("bullet is %s: %r" % ("both a stop and a write" if stop else "neither a stop nor a write", b))
    for label in re.findall(r"`([^`]+)`", m.group(1)):
        print("%s\t%s" % (label, "stop" if stop else "write"))
PY3
  if [ $? -ne 0 ]; then
    fail '/design Step 4 owner-decision list parses into outcome → action' "$( cat "$TMP/err" )"
  else
    pass '/design Step 4 owner-decision list parses into outcome → action'
    for want in 'owner=none	write' 'owner=self	write' 'owner=other	stop' 'owner=unowned	stop' \
                'outcome=error reason=malformed-owner-branch	stop' 'outcome=error reason=<any other>	stop' \
                'no verdict line	stop'; do
      label=${want%%	*} action=${want#*	}
      seen=$( awk -F '\t' -v l="$label" '$1 == l' "$TMP/owner-map" )
      n=$( printf '%s' "$seen" | grep -c . )
      if [ "$n" -ne 1 ]; then
        fail "Step 4 maps \`$label\` exactly once" "found $n bullet label(s):" "$( cat "$TMP/owner-map" )"
      elif [ "$seen" != "$want" ]; then
        fail "Step 4 maps \`$label\` → $action" "got: ${seen#*	}"
      else
        pass "Step 4 maps \`$label\` → $action"
      fi
    done
    extra=$( awk -F '\t' '$1 !~ /^(owner=(none|self|other|unowned)|outcome=error reason=(malformed-owner-branch|<any other>)|no verdict line)$/' "$TMP/owner-map" )
    if [ -n "$extra" ]; then
      fail 'Step 4 maps no outcome outside the verdict vocabulary' "$extra"
    else
      pass 'Step 4 maps no outcome outside the verdict vocabulary'
    fi
  fi
fi

# The marker's work_item must be something work-docs-path accepts: a no-id
# work item is `<yyyy-mm-dd>-<slug>`, dated ONCE by /start and carried forward,
# never a branch name with `/` in it and never re-dated by a later command. The
# spec comment is read from the parsed marker block itself, not the prose.
marker_item_comment=$( sed -n 's/^work_item:[^#]*#//p' "$TMP/marker.yaml" )
case $marker_item_comment in
  *'<yyyy-mm-dd>-<slug>'*'/start'*'fixed once'*)
    pass 'the marker block specifies a no-id work_item as <yyyy-mm-dd>-<slug>, dated at /start, fixed once' ;;
  *)
    fail 'the marker block specifies a no-id work_item as <yyyy-mm-dd>-<slug>, dated at /start, fixed once' \
         "work_item comment in start.md's block: ${marker_item_comment:-(none)}" ;;
esac
present "$START_MD" 'last path segment of the branch' '/start says how the no-id slug is derived from the branch'
present "$START_MD" 'The date is the day `/start` ran, in the local time zone, recorded once and never re-derived' \
  '/start fixes the no-id date once, local time, never re-derived'
present "$START_MD" 'carries `work_item:` forward unchanged' '/start says later commands carry work_item forward unchanged'
present "$START_MD" '**ask the user for a slug**' '/start says what to do when the derived slug is empty (Q8)'
# Every command after /start that fully rewrites `.work/mode.yaml` must carry
# `work_item:` forward, not re-derive it: the date /start fixed is not
# recoverable from the branch, so a re-derived id is malformed and a re-dated
# one splits the record into a second folder.
# The clause is the `**Mode marker.**` paragraph of the shared `## Step
# protocol` section (`carried forward exactly as /start recorded them`), pinned
# once on design.md's copy in Seam F and carried to plan and build by the
# identical-section comparison there.
if grep -qF 'lower-case dash-separated slug when there is no id' "$( norm "$START_MD" )"; then
  fail 'the marker spec no longer calls an undated slug a work_item' 'still present: lower-case dash-separated slug when there is no id'
else
  pass 'the marker spec no longer calls an undated slug a work_item'
fi
if grep -qF 'or the branch slug when there is no id' "$( norm "$START_MD" )"; then
  fail 'the marker spec no longer calls a raw branch slug a work_item' 'still present: or the branch slug when there is no id'
else
  pass 'the marker spec no longer calls a raw branch slug a work_item'
fi
present "$CENSUS_DESIGN_MD" '.claude/bett3r-ai-workflow.json' '/design names the config file the root is read from'
present "$CENSUS_ROOT/commands/plan.md" 'No design found' '/plan still stops when the design is absent'

# The reversed sentences are gone. Presence of the new rule alone stays green
# with the old one beside it, and "not committed" is the shorter to follow.
for old in 'ephemeral and **not committed**' '`design.md` is ephemeral' 'It holds `design.md` and `slices.yaml`'; do
  hit=
  for f in commands/design.md commands/start.md; do
    grep -qF "$old" "$( norm "$CENSUS_ROOT/$f" )" && hit="$hit $f"
  done
  if [ -n "$hit" ]; then
    fail "the design is no longer described as ephemeral scratch: $old" "still present in:$hit"
  else
    pass "the design is no longer described as ephemeral scratch: $old"
  fi
done

# ADR-003: the root is the plugin's own key, never another tool's config. The
# script is checked for existence first: grepping a missing file finds nothing,
# and "nothing" is exactly the passing answer.
WDP_PY="$PLUGIN/scripts/work-docs-path.py"
if [ ! -f "$WDP_PY" ]; then
  fail 'work-docs-path does not read .blueprint.config.json (ADR-003)' 'scripts/work-docs-path.py does not exist'
elif grep -qF '.blueprint.config.json' "$WDP_PY"; then
  fail 'work-docs-path does not read .blueprint.config.json (ADR-003)' "scripts/work-docs-path.py names .blueprint.config.json"
elif ! grep -qF '.claude", "bett3r-ai-workflow.json' "$WDP_PY"; then
  fail 'work-docs-path reads its own .claude/bett3r-ai-workflow.json' 'the config path literal is not in scripts/work-docs-path.py'
else
  pass 'work-docs-path reads .claude/bett3r-ai-workflow.json, not .blueprint.config.json (ADR-003)'
fi

# ---------------------------------------------------------------------------
printf '\nSeam I — /build leaves a committed record: decisions.md and build-summary.md (XL-27)\n\n'
# ---------------------------------------------------------------------------
#
# The record's shape is stated ONCE, as fenced blocks, in /build's companion
# reference/build-record.md (ADR-012: the command opens it when it writes
# `decisions.md` or `build-summary.md`; the pointer is pinned in the
# thin-context seam below). Both blocks are PARSED here, and the D-entry grammar
# parsed out of the companion is then executed against a real `decisions.md` —
# this unit's own — so an entry that drifts from the header it specifies goes red
# naming the entry, rather than a presence needle staying green beside an
# inverted meaning. What stays in build.md itself — the dispatch-description
# rule, the slice commit line, the resolver call — is pinned there.
#
# Overrides, for mutation tests on scratch copies (never on tracked files):
#   CENSUS_ROOT  — the plugin tree the files are read from (defined above);
#   RECORD_ROOT  — the repo whose work-docs folder holds decisions.md. The
#                  folder is resolved by work-docs-path, never spelled here.
#                  It must be a git repository: a mutation recipe copies the
#                  folder and runs `git init` in the copy, rather than leaning
#                  on work-docs-path accepting a non-repo `--repo` (finding Q4,
#                  which a fix would close).
RECORD_BUILD_MD="$CENSUS_ROOT/reference/build-record.md"
RECORD_CMD_MD="$CENSUS_ROOT/commands/build.md"
RECORD_POOL_MD="$CENSUS_ROOT/reference/build-pool.md"
RECORD_ROOT=${RECORD_ROOT:-$ROOT}
RECORD_ITEM=${RECORD_ITEM:-XL-27}

# The grammar the extractor holds the companion's blocks to — any edit outside
# it fails loudly, it never skips:
#   * a fence is a column-0 line starting ``` ; blocks are taken from the whole
#     file. The D-entry block is the ONE block whose first line is `## D1 — `;
#     the build-summary block is the ONE block whose first line is `---` and
#     which has a top-level `slices:` key.
#   * D-entry header lines follow the title: `key: value`, an optional trailing
#     comment introduced by whitespace + `#` + space. The header ends at the
#     first line that is not key-shaped (the prose). A line joined with ` · `
#     is ONE header line holding several keys: each segment is `key: value`,
#     and the line's trailing comment belongs to its LAST segment. So
#     `step: build · slice: 2 · decidedBy: executor  # a | b` yields the keys
#     step, slice, decidedBy, and the decidedBy enum `a b`.
#   * an enum is read from a key's comment: `|`-separated tokens.
#   * the build-summary block is `---` … `---` frontmatter: top-level `key:`
#     lines, `slices:` items as `  - key:` then `    key:` lines — deeper
#     nesting (a `usage:` map) is reported as a key, never skipped — followed by
#     markdown prose.
"$MARKER_PY" - "$RECORD_BUILD_MD" "$TMP/d-grammar.json" > "$TMP/record-shape" 2>"$TMP/err" <<'PYREC'
import json, re, sys
src, out = sys.argv[1], sys.argv[2]
lines = open(src, encoding="utf-8").read().splitlines()
blocks, cur = [], None
for l in lines:
    if l.startswith("```"):
        if cur is None:
            cur = []
        else:
            blocks.append(cur)
            cur = None
    elif cur is not None:
        cur.append(l)
if cur is not None:
    sys.exit("unterminated fence in build-record.md")

KEY = re.compile(r"([a-z][A-Za-z_]*):(?:\s+(.*))?$")
def split_comment(v):
    m = re.search(r"\s+#\s", v)
    return (v[:m.start()], v[m.end():]) if m else (v, "")

d = [b for b in blocks if b and re.match(r"## D1 — ", b[0])]
if len(d) != 1:
    sys.exit("expected exactly one fenced block starting `## D1 — ` in build-record.md, found %d" % len(d))
keys, enums = [], {}
for l in d[0][1:]:
    value, comment = split_comment(l)
    segs = value.split(" · ")
    ms = [KEY.fullmatch(s.strip()) for s in segs]
    if not all(ms):
        break
    for m in ms:
        keys.append(m.group(1))
    if comment:
        enums[ms[-1].group(1)] = [t.strip() for t in comment.split("|") if t.strip()]
n_header = 0
for l in d[0][1:]:
    if all(KEY.fullmatch(s.strip()) for s in split_comment(l)[0].split(" · ")):
        n_header += 1
    else:
        break
if n_header == len(d[0]) - 1:
    sys.exit("the D-entry block has no prose line after its header")
step_line = [l for l in d[0][1:] if l.startswith("step:")]
print("d.keys\t" + " ".join(keys))
print("d.stepline\t" + (" ".join(KEY.fullmatch(s.strip()).group(1) for s in split_comment(step_line[0])[0].split(" · ")) if step_line else ""))
for k in ("kind", "decidedBy"):
    print("d.enum.%s\t%s" % (k, " ".join(enums.get(k, []))))
print("d.alltext\t" + " ".join(d[0]).replace("\t", " "))
json.dump({"keys": keys, "kind": enums.get("kind", []), "decidedBy": enums.get("decidedBy", [])}, open(out, "w"))

s = [b for b in blocks if b and b[0] == "---" and any(l.startswith("slices:") for l in b)]
if len(s) != 1:
    sys.exit("expected exactly one fenced `---` frontmatter block with `slices:` in build-record.md, found %d" % len(s))
b = s[0]
try:
    close = b.index("---", 1)
except ValueError:
    sys.exit("the build-summary block has no closing `---`")
top, item_keys, all_keys, comments, values = [], [], [], {}, {}
items = 0
for l in b[1:close]:
    if not l.strip():
        continue
    value, comment = split_comment(l)
    m = re.fullmatch(r"([A-Za-z_]+):(?:\s+(.*))?", value)
    mi = re.fullmatch(r"  - ([A-Za-z_]+):(?:\s+(.*))?", value)
    mc = re.fullmatch(r"    ([A-Za-z_]+):(?:\s+(.*))?", value)
    md = re.fullmatch(r"\s+([A-Za-z_]+):(?:\s+(.*))?", value)
    if m:
        top.append(m.group(1)); all_keys.append(m.group(1))
    elif mi or mc:
        mm = mi or mc
        if mi:
            items += 1
        if items == 1:
            item_keys.append(mm.group(1))
        all_keys.append(mm.group(1))
        comments[mm.group(1)] = comment
        values[mm.group(1)] = (mm.group(2) or "").strip()
    elif md:
        all_keys.append(md.group(1))
    else:
        sys.exit("build-summary frontmatter line outside the grammar: %r" % l)
print("s.top\t" + " ".join(top))
print("s.item\t" + " ".join(item_keys))
print("s.all\t" + " ".join(all_keys))
for k in ("origin", "mode", "redBeforeGreen"):
    toks = [t.strip().split()[0] for t in comments.get(k, "").split("|") if t.strip()]
    print("s.enum.%s\t%s" % (k, " ".join(toks)))
for k in ("commit", "attempts", "verifier"):
    print("s.comment.%s\t%s" % (k, comments.get(k, "")))
print("s.pdd.value\t" + values.get("postDesignDecisions", ""))
print("s.pdd.comment\t" + comments.get("postDesignDecisions", ""))
print("s.prose\t" + " | ".join(l for l in b[close + 1:] if l.strip()))
PYREC
if [ $? -ne 0 ]; then
  fail 'build-record.md states the D-entry header and the build-summary frontmatter as parseable fenced blocks' "$( cat "$TMP/err" )"
else
  pass 'build-record.md states the D-entry header and the build-summary frontmatter as parseable fenced blocks'
  shape(){ awk -F '\t' -v k="$1" '$1 == k { sub(/^[^\t]*\t/, ""); print }' "$TMP/record-shape"; }
  # expect <label> <shape key> <wanted>
  expect(){
    got=$( shape "$2" )
    if [ "$got" = "$3" ]; then pass "$1"; else fail "$1" "want: $3" "got:  $got"; fi
  }
  expect 'the D-entry header keys are exactly kind, step · slice · decidedBy, sources, rejected, supersedes' \
    d.keys 'kind step slice decidedBy sources rejected supersedes'
  expect 'slice and decidedBy ride on the step line' d.stepline 'step slice decidedBy'
  expect 'the D-entry kind enum is false-premise | silent-seam | deviation | shipped-finding | overruled | waiver | in-lane-fork' \
    d.enum.kind 'false-premise silent-seam deviation shipped-finding overruled waiver in-lane-fork'
  expect 'the D-entry decidedBy enum is executor | verifier | orchestrator | lane | human' \
    d.enum.decidedBy 'executor verifier orchestrator lane human'
  if shape d.alltext | grep -qiE 'confiden|certaint|probab|score'; then
    fail 'the D-entry header carries no self-rated confidence field' "$( shape d.alltext )"
  else
    pass 'the D-entry header carries no self-rated confidence field'
  fi
  expect 'the build-summary frontmatter /build writes is exactly work_item, plugin, base, slices' \
    s.top 'work_item plugin base slices'
  expect 'each build-summary slice entry carries exactly the F3 keys' \
    s.item 'id name origin mode modeReason commit passed attempts fixRounds verifier redBeforeGreen postDesignDecisions'
  for absent in usage verifyBuild workItem; do
    if shape s.all | tr ' ' '\n' | grep -qx "$absent"; then
      fail "/build's build-summary block does not write \`$absent\`" "keys seen: $( shape s.all )"
    else
      pass "/build's build-summary block does not write \`$absent\`"
    fi
  done
  expect 'a slice origin is plan | verify-build' s.enum.origin 'plan verify-build'
  expect 'a slice mode is sequential | worktree | null' s.enum.mode 'sequential worktree null'
  expect 'redBeforeGreen is true | mutation | null' s.enum.redBeforeGreen 'true mutation null'
  case $( shape s.pdd.value ) in
    '['*']') pass 'postDesignDecisions is a list' ;;
    *) fail 'postDesignDecisions is a list' "got: $( shape s.pdd.value )" ;;
  esac
  case $( shape s.pdd.comment ) in
    *'[]'*) pass 'the block says an empty postDesignDecisions is written as []' ;;
    *) fail 'the block says an empty postDesignDecisions is written as []' "comment: $( shape s.pdd.comment )" ;;
  esac
  case $( shape s.prose ) in
    '## What shipped'*) pass 'the build-summary block ends with a ## What shipped prose section' ;;
    *) fail 'the build-summary block ends with a ## What shipped prose section' "got: $( shape s.prose )" ;;
  esac
fi

# The old principle is gone — from the command and from its companion; the
# rules that replace it are present, each in its one home.
for f in "$RECORD_CMD_MD" "$RECORD_BUILD_MD"; do
  for old in 'No `build-progress.md`, no `build-summary.md`' 'The commits and `passes` flags are the truth'; do
    if [ -f "$f" ] && grep -qF -e "$old" "$( norm "$f" )"; then
      fail "${f##*/} no longer carries: $old" "still present in ${f#"$CENSUS_ROOT"/}"
    else
      pass "${f##*/} no longer carries: $old"
    fi
  done
done
present "$RECORD_BUILD_MD" 'The orchestrator is the single writer of `decisions.md` and `build-summary.md`' \
  '/build names the orchestrator the single writer of both record files'
present "$RECORD_BUILD_MD" 'never write `decisions.md` or `build-summary.md`' \
  '/build forbids workers and executors from writing either record file'
present "$RECORD_CMD_MD" 'Every dispatch description names `slice <id>`' \
  '/build names the slice in every dispatch description'
present "$RECORD_BUILD_MD" 'generated later by `/verify-build`' \
  '/build says the usage and verifyBuild blocks are generated by /verify-build'
present "$RECORD_BUILD_MD" '`postDesignDecisions: []`' '/build writes zero decisions as postDesignDecisions: []'
present "$RECORD_BUILD_MD" 'green **or partial**' '/build writes build-summary.md on a partial end too'
present "$RECORD_CMD_MD" 'work-docs-path --item <work_item>' '/build resolves the record folder with work-docs-path'
present "$RECORD_BUILD_MD" '`.work/slices.yaml` stays working state' '/build keeps slices.yaml as uncommitted working state'
present "$RECORD_BUILD_MD" 'spelled `work_item:`, not `workItem:`' '/build names the work_item spelling for the frontmatter'
# A resumed or repeated /build has no source for an earlier session's per-slice
# facts: it must carry them verbatim or write null, never guess them (F3), and it
# must list every planned slice, because a missing slice reads as an unplanned one.
# Verbatim only while the entry still agrees with the passes flag: a slice that
# escalated in one session and landed in a later one that died before Step 6
# would otherwise keep `passed: false, commit: null` forever.
present "$RECORD_BUILD_MD" 'keeps its existing entry from `build-summary.md` verbatim only when that entry'\''s `passed` matches the slice'\''s `passes:` flag in `.work/slices.yaml`' \
  '/build carries an earlier slice entry verbatim only while it agrees with the passes flag'
present "$RECORD_BUILD_MD" 'and is rewritten from the flag' '/build rewrites a stale entry from the passes flag'
present "$RECORD_BUILD_MD" 'a `passes: false` one keeps its entry with `passed: false` and `commit: null`' \
  '/build keeps a reverted slice'\''s entry as unlanded, never as never-started'
# The lookup is anchored (`^… `, so `XL-2` never matches `XL-27`) and ranged
# (`<base>..HEAD`, so master's history of other work items is out of reach).
present "$RECORD_BUILD_MD" "git log --format=%H -E --grep '^Slice <id> of <work_item> ' <base>..HEAD" \
  '/build finds an earlier-session slice'\''s commit by an anchored, ranged lookup'
present "$RECORD_CMD_MD" 'Slice <id> of <work_item> — <slice name>' \
  '/build'\''s commit line carries the work_item the lookup searches for'
present "$RECORD_BUILD_MD" 'never pick one' '/build refuses to choose between several candidate commits'
present "$RECORD_BUILD_MD" '`passed: true` with `commit: null` is legal' \
  '/build states a passed slice whose commit cannot be found is recorded, not guessed'
present "$RECORD_BUILD_MD" 'never a guessed value' '/build writes null for an unproven fact, never a guessed value'
present "$RECORD_BUILD_MD" '`id` and `name` come from `.work/slices.yaml` and are never `null`' \
  '/build sources a slice entry'\''s id and name from slices.yaml, never null'
present "$RECORD_BUILD_MD" '`origin` is the slice'\''s own `origin:` field in `.work/slices.yaml`, else `plan`' \
  '/build sources origin from slices.yaml, defaulting to plan, never null'
present "$RECORD_BUILD_MD" 'Every slice in `.work/slices.yaml` gets an entry' '/build lists every planned slice in build-summary.md'
present "$RECORD_BUILD_MD" 'read it as `fixRounds:`' '/build still reads a build-summary entry written with the pre-rename `retries:` key'
present "$RECORD_BUILD_MD" 'never an absent key' '/build writes zero decisions as [], never an absent key'
present "$RECORD_BUILD_MD" 'Executors, verifiers and pool workers never write' \
  '/build names all three non-writers of the record (C1)'
present "$RECORD_BUILD_MD" 'before any slice ran' \
  '/build Step 6 skips build-summary.md only when no slice ran'
if [ -s "$TMP/record-shape" ]; then
  case $( shape s.comment.commit ) in *null*) pass 'the block allows commit: null for a slice that did not land' ;;
    *) fail 'the block allows commit: null for a slice that did not land' "comment: $( shape s.comment.commit )" ;; esac
  case $( shape s.comment.attempts ) in *'0 = never started'*) pass 'the block allows attempts: 0 for a never-started slice' ;;
    *) fail 'the block allows attempts: 0 for a never-started slice' "comment: $( shape s.comment.attempts )" ;; esac
  case $( shape s.comment.verifier ) in *null*) pass 'the block allows verifier: null for a slice no verifier saw' ;;
    *) fail 'the block allows verifier: null for a slice no verifier saw' "comment: $( shape s.comment.verifier )" ;; esac
fi
# The softenings, refuted over the WHOLE record companion (the section that
# used to be `## The committed record` … `## Step 5` is now that file): a word
# that makes a fact estimable, a slice or the postDesignDecisions key omissible,
# or a non-orchestrator a writer. The two literals that NAME the forbidden thing
# are removed before matching; any other use of these words in the companion
# must be reworded, never allowlisted.
if [ ! -s "$RECORD_BUILD_MD" ]; then
  fail '/build'\''s record companion is readable' 'reference/build-record.md is missing or empty'
else
  soft=$( tr '\n' ' ' < "$RECORD_BUILD_MD" | sed -e 's/never a guessed value//g' -e 's/never an absent key//g' \
    | grep -oiE '\b(estimat[a-z]*|guess[a-z]*|omit[a-z]*|optional|absent|left out|may append|may write|infer[a-z]*)\b' | sort -u | tr '\n' ' ' )
  if [ -n "$soft" ]; then
    fail '/build'\''s record companion makes no fact guessable, no key or slice omissible, no worker a writer' "softening word(s): $soft"
  else
    pass '/build'\''s record companion makes no fact guessable, no key or slice omissible, no worker a writer'
  fi
fi
for f in "$RECORD_CMD_MD" "$RECORD_BUILD_MD"; do
  if [ -f "$f" ] && grep -qF -e 'unless Step 1'\''s `work-docs-path` stopped the run' "$( norm "$f" )"; then
    fail "${f##*/} no longer ties the build-summary skip to work-docs-path alone" 'still present'
  else
    pass "${f##*/} no longer ties the build-summary skip to work-docs-path alone"
  fi
done
# No hardcoded root, in the command or either companion: the folder is
# work-docs-path's to name.
for f in "$RECORD_CMD_MD" "$RECORD_BUILD_MD" "$RECORD_POOL_MD"; do
  if [ -f "$f" ] && grep -qF 'docs/prs' "$f"; then
    fail "${f##*/} hardcodes no work-docs root" "$( grep -nF 'docs/prs' "$f" )"
  else
    pass "${f##*/} hardcodes no work-docs root"
  fi
done
# The reason for the `slice <id>` rule stays true: run-metrics attributes by
# that regex. `-a`: the file is classified binary by grep.
RUN_METRICS="$PLUGIN/scripts/run-metrics.mjs"
if grep -qaF 'd.match(/slice\s*(\d+)/i)' "$RUN_METRICS"; then
  pass 'run-metrics fixRoundLedger still attributes a dispatch by `slice <n>` in its description'
else
  fail 'run-metrics fixRoundLedger still attributes a dispatch by `slice <n>` in its description' \
       'the regex /build'\''s dispatch-description rule relies on is gone from scripts/run-metrics.mjs'
fi

# --- executed: this unit's decisions.md holds to the grammar the companion states --
#
# Grammar (from the parsed build-record.md block, not restated): `## D<n> — <title>`
# headings with ids contiguous from 1; the header keys, in the extracted order,
# on the lines right after the title (the same ` · ` joining and trailing-
# comment rule as above); `kind` and `decidedBy` in the extracted enums; `slice`
# a number or `—`; `sources` a non-empty `[…]`; `rejected` non-empty;
# `supersedes` either `—` or earlier ids `D<m>[, D<m>…]`; at least one prose
# line. A `## ` heading that is not a D title is malformed. Every error names
# its entry.
wdp_line=$( python3 "$PLUGIN/scripts/work-docs-path.py" --item "$RECORD_ITEM" --repo "$RECORD_ROOT" 2>&1 | tail -n 1 )
record_dir=$( printf '%s' "$wdp_line" | sed -n 's/.* outcome=ok .*path=\([^ ]*\).*/\1/p' )
if [ -z "$record_dir" ]; then
  fail "work-docs-path resolves $RECORD_ITEM's record folder" "verdict: $wdp_line"
elif [ ! -f "$TMP/d-grammar.json" ]; then
  fail "$RECORD_ITEM decisions.md holds to build-record.md's D-entry grammar" 'no grammar was extracted from build-record.md (see above)'
else
  case $record_dir in /*) ;; *) record_dir="$RECORD_ROOT/$record_dir" ;; esac
  DECISIONS="$record_dir/decisions.md"
  "$MARKER_PY" - "$TMP/d-grammar.json" "$DECISIONS" > "$TMP/decisions-out" 2>&1 <<'PYDEC'
import json, os, re, sys
g = json.load(open(sys.argv[1]))
path = sys.argv[2]
if not os.path.isfile(path):
    sys.exit("no decisions.md at %s" % path)
KEY = re.compile(r"([a-z][A-Za-z_]*):(?:\s+(.*))?$")
def split_comment(v):
    m = re.search(r"\s+#\s", v)
    return v[:m.start()] if m else v
lines = open(path, encoding="utf-8").read().splitlines()
entries, fence = [], False
for i, l in enumerate(lines):
    if l.startswith("```"):
        fence = not fence
    if fence or not l.startswith("## "):
        if entries:
            entries[-1][2].append(l)
        continue
    m = re.fullmatch(r"## D([1-9][0-9]*) — (\S.*)", l)
    if not m:
        entries.append(("line %d" % (i + 1), None, []))
        print("line %d: heading is not a `## D<n> — <title>` entry: %r" % (i + 1, l))
        continue
    entries.append(("D" + m.group(1), int(m.group(1)), []))
errors = 0
if not entries:
    print("decisions.md has no `## D<n> — ` entries"); errors += 1
for pos, (name, n, body) in enumerate(entries, 1):
    if n is None:
        errors += 1; continue
    def err(msg):
        global errors
        errors += 1
        print("%s: %s" % (name, msg))
    if n != pos:
        err("id out of sequence — expected D%d" % pos)
    keys, vals, j = [], {}, 0
    while j < len(body):
        segs = split_comment(body[j]).split(" · ")
        ms = [KEY.fullmatch(s.strip()) for s in segs]
        if not all(ms):
            break
        for mm in ms:
            keys.append(mm.group(1)); vals[mm.group(1)] = (mm.group(2) or "").strip()
        j += 1
    if keys != g["keys"]:
        missing = [k for k in g["keys"] if k not in keys]
        extra = [k for k in keys if k not in g["keys"]]
        err("header keys %s, want %s%s%s" % (" ".join(keys) or "(none)", " ".join(g["keys"]),
            ("; missing: " + " ".join(missing)) if missing else "", ("; unexpected: " + " ".join(extra)) if extra else ""))
    if "kind" in vals and vals["kind"] not in g["kind"]:
        err("kind %r is not one of %s" % (vals["kind"], " | ".join(g["kind"])))
    if "decidedBy" in vals and vals["decidedBy"] not in g["decidedBy"]:
        err("decidedBy %r is not one of %s" % (vals["decidedBy"], " | ".join(g["decidedBy"])))
    if "slice" in vals and not re.fullmatch(r"[0-9]+|—", vals["slice"]):
        err("slice %r is neither a number nor —" % vals["slice"])
    if "step" in vals and not re.fullmatch(r"[a-z][a-z-]*", vals["step"]):
        err("step %r is not a step name" % vals["step"])
    if "sources" in vals and not re.fullmatch(r"\[\s*\S.*\]", vals["sources"]):
        err("sources %r is not a non-empty [ … ] list" % vals["sources"])
    if "rejected" in vals and not vals["rejected"]:
        err("rejected is empty")
    if "supersedes" in vals:
        s = vals["supersedes"]
        if s != "—":
            if not re.fullmatch(r"D[0-9]+(, D[0-9]+)*", s):
                err("supersedes %r is neither — nor a D-id list" % s)
            else:
                for ref in re.findall(r"D([0-9]+)", s):
                    if not 1 <= int(ref) < n:
                        err("supersedes D%s, which is not an earlier entry" % ref)
    if not any(l.strip() for l in body[j:]):
        err("no prose after the header")
if errors:
    sys.exit(1)
print("entries=%d" % len(entries))
PYDEC
  if [ $? -ne 0 ]; then
    set --
    while IFS= read -r e; do set -- "$@" "$e"; done < "$TMP/decisions-out"
    fail "$RECORD_ITEM decisions.md holds to build-record.md's D-entry grammar (${DECISIONS#"$RECORD_ROOT"/})" "$@"
  else
    pass "$RECORD_ITEM decisions.md holds to build-record.md's D-entry grammar — $( cat "$TMP/decisions-out" )"
  fi
fi

# ---------------------------------------------------------------------------
printf '\nSeam — concerns: an owner'"'"'s bar, captured and checked, failing closed\n\n'
# ---------------------------------------------------------------------------
#
# Presence: record/SKILL.md's dangling reference now resolves to the concern
# skill; design.md Step 1 seeds concerns from explicit bars in the ticket.
CONCERN_SKILL_MD="$PLUGIN/skills/concern/SKILL.md"
CONCERNS_CHECK_PY="$PLUGIN/scripts/concerns-check.py"
CONCERNS_CHECK_BIN="$PLUGIN/bin/concerns-check"

present "$PLUGIN/skills/record/SKILL.md" '(../concern/SKILL.md)' \
  "record/SKILL.md's dangling concern reference resolves to the concern skill"
present "$DESIGN_MD" 'Seed concerns from explicit bars in the ticket' \
  '/design Step 1 seeds concerns from explicit bars in the ticket'
present "$DESIGN_MD" 'capture it now with the `concern` skill' \
  '/design Step 1 uses the concern skill to seed concerns'

# PARSED, not presence-only: extract the ONE fenced block in concern/SKILL.md
# whose first line is `## C1 — ` and read its `bar:`/`verdict:` comment enums,
# then compare them against concerns-check.py's own declared enums. The two
# files are one contract with two readers (the model writing an entry, the
# script ruling it) and a drift between them — the skill's example gaining a
# verdict value the checker does not know, or vice versa — must go red here
# rather than surface as a silent pass on a shape the checker never rejects.
"$MARKER_PY" - "$CONCERN_SKILL_MD" "$TMP/concern-template.md" > "$TMP/concern-shape" 2>"$TMP/err" <<'PYCONCERN'
import re, sys
lines = open(sys.argv[1], encoding="utf-8").read().splitlines()
blocks, cur = [], None
for l in lines:
    if l.startswith("```"):
        if cur is None:
            cur = []
        else:
            blocks.append(cur)
            cur = None
    elif cur is not None:
        cur.append(l)
if cur is not None:
    sys.exit("unterminated fence in concern/SKILL.md")
c = [b for b in blocks if b and re.match(r"## C1 — ", b[0])]
if len(c) != 1:
    sys.exit("expected exactly one fenced block starting `## C1 — ` in concern/SKILL.md, found %d" % len(c))
KEY = re.compile(r"([a-zA-Z][A-Za-z]*):(?:\s+(.*))?$")
keys, enums = [], {}
for l in c[0][1:]:
    m = re.match(r"^([a-zA-Z][A-Za-z]*):(.*)$", l)
    if not m:
        break
    key, rest = m.group(1), m.group(2)
    keys.append(key)
    cm = re.search(r"\s+#\s*(.*)$", rest)
    if cm:
        comment = re.split(r"\s+\u2014\s+", cm.group(1))[0]
        enums[key] = [t.strip() for t in comment.split("|") if t.strip()]
# The same block, every whole <…> placeholder value replaced by filler and the
# `# …` comments KEPT, is what a model copying the example writes: argv[2].
with open(sys.argv[2], "w", encoding="utf-8") as fh:
    for l in c[0]:
        fh.write(re.sub(r'"?<[^<>]*>"?', "filler text", l) + "\n")
print("c.keys\t" + " ".join(keys))
print("c.enum.bar\t" + " ".join(enums.get("bar", [])))
print("c.enum.verdict\t" + " ".join(enums.get("verdict", [])))
PYCONCERN
if [ $? -ne 0 ]; then
  fail 'concern/SKILL.md states the C-entry block as a parseable fenced block' "$( cat "$TMP/err" )"
else
  pass 'concern/SKILL.md states the C-entry block as a parseable fenced block'
  cshape(){ awk -F '\t' -v k="$1" '$1 == k { sub(/^[^\t]*\t/, ""); print }' "$TMP/concern-shape"; }
  cexpect(){
    got=$( cshape "$2" )
    if [ "$got" = "$3" ]; then pass "$1"; else fail "$1" "want: $3" "got:  $got"; fi
  }
  cexpect 'the C-entry header keys are exactly bar, raisedBy, quote, why, verify, verdict, evidence' \
    c.keys 'bar raisedBy quote why verify verdict evidence'
  cexpect 'the C-entry bar enum is hard | soft' c.enum.bar 'hard soft'
  cexpect 'the C-entry verdict enum is met | partial | unmet | cannot-determine | waived' \
    c.enum.verdict 'met partial unmet cannot-determine waived'

  # concerns-check.py's own declared enums (grepped, not imported, so this
  # oracle never depends on the checker's internal shape beyond its constants).
  py_bar=$( grep -o 'BAR_VALUES = ([^)]*)' "$CONCERNS_CHECK_PY" | grep -o '"[a-z-]*"' | tr -d '"' | tr '\n' ' ' | sed 's/ $//' )
  py_verdict=$( grep -o 'VERDICT_VALUES = ([^)]*)' "$CONCERNS_CHECK_PY" | grep -o '"[a-zA-Z-]*"' | tr -d '"' | tr '\n' ' ' | sed 's/ $//' )
  if [ "$py_bar" = "hard soft" ]; then
    pass "concerns-check.py's BAR_VALUES matches the skill's bar enum (hard soft)"
  else
    fail "concerns-check.py's BAR_VALUES matches the skill's bar enum" "got: $py_bar"
  fi
  # concerns-check.py's VERDICT_VALUES also carries the placeholder `—`
  # (unset), which the skill's enum comment never lists — that value is not a
  # concern's RULED verdict, it is the "not yet ruled" marker, so the two
  # enums are the ruled-verdict set plus that one sentinel, not identical sets.
  py_verdict_ruled=$( printf '%s' "$py_verdict" | sed 's/\xe2\x80\x94//' | tr -s ' ' | sed 's/^ //; s/ $//' )
  if [ "$py_verdict_ruled" = "met partial unmet cannot-determine waived" ]; then
    pass "concerns-check.py's VERDICT_VALUES (minus the — sentinel) matches the skill's verdict enum"
  else
    fail "concerns-check.py's VERDICT_VALUES (minus the — sentinel) matches the skill's verdict enum" "got: $py_verdict_ruled"
  fi

  # The skill's own example, copied as a model would copy it (comments and
  # all, placeholders filled), must parse: an unruled entry, not malformed.
  tmpl_out=$( "$PLUGIN/bin/concerns-check" "$TMP/concern-template.md" 2>&1 )
  tmpl_rc=$?
  if printf '%s' "$tmpl_out" | grep -qF 'outcome=fail hard=1 soft=0 unmet=none missing=C1 reason=missing-verdict' && [ "$tmpl_rc" -eq 1 ]; then
    pass "concern/SKILL.md's C-entry example, copied with its comments, parses in concerns-check (fail missing-verdict)"
  else
    fail "concern/SKILL.md's C-entry example, copied with its comments, parses in concerns-check (fail missing-verdict)" "got (rc=$tmpl_rc): $tmpl_out"
  fi
fi

# fixtures/concerns, driven through the shipped bin/concerns-check launcher —
# never the .py directly, so a change to the launcher's interpreter/path
# resolution is exercised too. Each assertion reads the VERDICT LINE fields, not
# just the exit code, per ADR-004: a wrapper that swallowed the exit status and
# always returned 0 would still be caught by the outcome= token below.
CONCERNS_FIXTURES="$ROOT/scripts/fixtures/concerns"
concerns_check(){
  # concerns_check <fixture> <expected-outcome-substring> <label>
  out=$( "$CONCERNS_CHECK_BIN" "$CONCERNS_FIXTURES/$1" 2>&1 )
  rc=$?
  if printf '%s' "$out" | grep -qF "CONCERNS-CHECK:v1 $2"; then
    pass "$3"
  else
    fail "$3" "expected verdict containing: CONCERNS-CHECK:v1 $2" "got (rc=$rc): $out"
  fi
}
concerns_check 'all-met.md'               'outcome=pass hard=1 soft=1 unmet=none' \
  'all concerns met -> pass'
concerns_check 'hard-unmet.md'            'outcome=fail hard=1 soft=0 unmet=C1' \
  'a hard concern unmet -> fail, naming the id'
concerns_check 'hard-partial.md'          'outcome=fail hard=1 soft=0 unmet=C1' \
  'a hard concern partial -> fail, naming the id'
concerns_check 'hard-cannot-determine.md' 'outcome=fail hard=1 soft=0 unmet=C1' \
  'a hard concern cannot-determine -> fail, naming the id'
concerns_check 'soft-unmet.md'            'outcome=pass hard=1 soft=1 unmet=C2' \
  'a soft concern unmet -> pass, but named in unmet='
concerns_check 'missing-verdict.md'       'outcome=fail hard=1 soft=0 unmet=none missing=C1' \
  'a concern still at verdict: — -> fail, naming the id'
concerns_check 'waived-without-quote.md'  'outcome=error reason=malformed-waived-without-quote id=C1' \
  'waived with an empty quote -> error, never a pass'
concerns_check 'waived-with-quote.md'     'outcome=pass hard=1 soft=0 unmet=none missing=none' \
  'waived, raising quote kept, evidence citing a decisions.md#D<n> waiver record -> pass'
concerns_check 'waived-without-waiver-record.md' 'outcome=error reason=malformed-waived-without-waiver-record id=C1' \
  'waived with evidence: — (no cited waiver record) -> error, never a pass'
concerns_check 'waived-prose-evidence-no-citation.md' 'outcome=error reason=malformed-waived-without-waiver-record id=C1' \
  'waived with non-empty prose evidence but no decisions.md#D<n> citation -> error, never a pass'
concerns_check 'trailing-comments-hard-unmet.md' 'outcome=fail hard=1 soft=0 unmet=C1 missing=none reason=hard-unmet' \
  'a trailing # comment after bar:/verdict: is ignored (bar: hard  # hard | soft, verdict: unmet # met)'
concerns_check 'malformed-verdict-comment-only.md' 'outcome=error reason=malformed-verdict-value id=C1' \
  'verdict: # met (a comment and no value) -> error'
concerns_check 'malformed-verdict-comment-no-space.md' 'outcome=error reason=malformed-verdict-value id=C1' \
  'verdict: met#x (no whitespace before #, not a comment) -> error'
concerns_check 'malformed-bar-two-words-comment.md' 'outcome=error reason=malformed-bar-value id=C1' \
  'bar: hard soft # x (two words before the comment) -> error'
concerns_check 'waived-placeholder-quote.md' 'outcome=error reason=malformed-waived-without-quote id=C1' \
  'waived with quote: — (a placeholder is an empty quote) -> error, never a pass'
concerns_check 'malformed-empty-raisedby.md' 'outcome=error reason=malformed-empty-field id=C1 field=raisedBy' \
  'raisedBy: — -> error naming the empty field'
concerns_check 'malformed-template-quote.md' 'outcome=error reason=malformed-empty-field id=C1 field=quote' \
  'quote: "<verbatim>" (the template placeholder) -> error naming the empty field'
concerns_check 'malformed-met-without-evidence.md' 'outcome=error reason=malformed-empty-field id=C1 field=evidence' \
  'a ruled verdict with evidence: — -> error naming the empty field'
concerns_check 'malformed-unknown-field.md' 'outcome=error reason=malformed-unknown-field id=C1 field=Note' \
  'a key outside the seven C-entry fields -> error, never silently ignored'
concerns_check 'malformed-prose-in-entry.md' 'outcome=error reason=malformed-entry id=C1 line=6' \
  'a prose line inside an entry -> error naming the line'
# Near-miss headers and content outside any entry: each file below carries a
# hard bar ruled unmet, so a parser that skips what it does not recognise
# would read it as "zero concerns" and pass.
concerns_check 'malformed-header-h3.md'            'outcome=error reason=malformed-header line=1' \
  '### C1 — (h3) -> error, never skipped as zero concerns'
concerns_check 'malformed-header-hyphen.md'        'outcome=error reason=malformed-header line=1' \
  '## C1 - (hyphen, not em dash) -> error, never skipped'
concerns_check 'malformed-header-lowercase.md'     'outcome=error reason=malformed-header line=1' \
  '## c1 — (lowercase) -> error, never skipped'
concerns_check 'malformed-header-concern-word.md'  'outcome=error reason=malformed-header line=1' \
  '## Concern 1 — -> error, never skipped'
concerns_check 'malformed-header-no-label.md'      'outcome=error reason=malformed-header line=1' \
  '## C1 — with no label -> error, never skipped'
concerns_check 'malformed-title-line.md'           'outcome=error reason=malformed-header line=1' \
  'a # title line (the skill never writes one) -> error'
concerns_check 'malformed-header-then-valid.md'    'outcome=error reason=malformed-header line=1' \
  'a malformed C1 header before a valid C2 -> error, C1'"'"'s bar never silently vanishes'
concerns_check 'malformed-prose-only.md'           'outcome=error reason=malformed-unrecognised-content line=1' \
  'a prose-only file -> error, never "zero concerns"'
concerns_check 'malformed-bullet-list.md'          'outcome=error reason=malformed-unrecognised-content line=1' \
  'a bullet-list bar outside the C-entry grammar -> error, never "zero concerns"'
concerns_check 'bom-before-valid-header.md'        'outcome=fail hard=1 soft=0 unmet=C1' \
  'a UTF-8 BOM before a valid header is stripped and the entry parses'
concerns_check 'malformed-missing-bar.md'      'outcome=error reason=malformed-missing-field id=C1 field=bar' \
  'an entry missing bar: -> error loudly, naming the entry'
concerns_check 'malformed-unknown-bar.md'      'outcome=error reason=malformed-bar-value id=C1' \
  'an entry with an unknown bar value -> error loudly, naming the entry'
concerns_check 'malformed-unknown-verdict.md'  'outcome=error reason=malformed-verdict-value id=C1' \
  'an entry with an unknown verdict value -> error loudly, naming the entry'
concerns_check 'malformed-duplicate-id.md'     'outcome=error reason=malformed-entry id=C1' \
  'a duplicated id -> error loudly, never silently merged'
concerns_check 'noncontiguous-ids.md'          'outcome=pass hard=1 soft=1 unmet=none' \
  'non-contiguous ids (a retired concern'"'"'s id never reused) -> pass, not malformed'
concerns_check 'empty.md'                      'outcome=pass hard=0 soft=0 unmet=none missing=none' \
  'a zero-byte file -> pass (nothing was raised, distinct from the file being absent)'

# Verdict-line values are percent-escaped (space, tab, %, =, control bytes) so
# a key=value reader splits the line correctly and a spaced value round-trips.
spaced_out=$( "$CONCERNS_CHECK_BIN" "$CONCERNS_FIXTURES/malformed-spaced-verdict.md" 2>&1 )
if printf '%s' "$spaced_out" | "$MARKER_PY" -c '
import sys, urllib.parse
kv = dict(t.split("=", 1) for t in sys.stdin.read().split()[1:])
sys.exit(0 if kv.get("reason") == "malformed-verdict-value" and urllib.parse.unquote(kv.get("value", "")) == "unmet (see PR)" else 1)
' 2>/dev/null; then
  pass 'a spaced verdict value (unmet (see PR)) is escaped and round-trips through a key=value split'
else
  fail 'a spaced verdict value (unmet (see PR)) is escaped and round-trips through a key=value split' "got: $spaced_out"
fi
spaced_path="$TMP/no such dir/concerns.md"
spaced_path_out=$( "$CONCERNS_CHECK_BIN" "$spaced_path" 2>&1 )
if printf '%s' "$spaced_path_out" | SPACED_PATH="$spaced_path" "$MARKER_PY" -c '
import os, sys, urllib.parse
kv = dict(t.split("=", 1) for t in sys.stdin.read().split()[1:])
sys.exit(0 if urllib.parse.unquote(kv.get("path", "")) == os.environ["SPACED_PATH"] else 1)
' 2>/dev/null; then
  pass 'a spaced path is escaped and round-trips through a key=value split'
else
  fail 'a spaced path is escaped and round-trips through a key=value split' "got: $spaced_path_out"
fi

# The absent-file case is fail-closed and distinct from the empty-file pass
# above: a caller passing a path that does not resolve must never read as "no
# concerns were raised".
absent_out=$( "$CONCERNS_CHECK_BIN" "$CONCERNS_FIXTURES/does-not-exist.md" 2>&1 )
absent_rc=$?
if printf '%s' "$absent_out" | grep -qF 'CONCERNS-CHECK:v1 outcome=error reason=file-not-found' && [ "$absent_rc" -eq 2 ]; then
  pass 'an absent concerns.md fails closed (outcome=error), never a silent pass'
else
  fail 'an absent concerns.md fails closed (outcome=error), never a silent pass' "got (rc=$absent_rc): $absent_out"
fi

# A wrapper swallowing the exit code cannot turn a fail into a pass: the
# verdict line is read, not $?. Prove it against the same hard-unmet fixture.
wrapped_out=$( "$CONCERNS_CHECK_BIN" "$CONCERNS_FIXTURES/hard-unmet.md" >/dev/null 2>&1; echo wrapped-exit-code-ignored )
if [ "$wrapped_out" = 'wrapped-exit-code-ignored' ] && \
   "$CONCERNS_CHECK_BIN" "$CONCERNS_FIXTURES/hard-unmet.md" 2>&1 | grep -qF 'outcome=fail'; then
  pass 'a wrapper swallowing the exit code still finds outcome=fail on the verdict line'
else
  fail 'a wrapper swallowing the exit code still finds outcome=fail on the verdict line' "$wrapped_out"
fi

# ---------------------------------------------------------------------------
printf '\nSeam — /verify-build measures the run before the PR (XL-27 F3b)\n\n'
# ---------------------------------------------------------------------------

# The usage numbers must reach build-summary.md in a commit the PR carries, so
# the measure step has to sit BEFORE the step that pushes and opens the PR.
# Presence cannot see a step moved below it; line numbers can.
# first_line / last_line <file> <literal> — a line number holding it, or empty.
first_line(){ grep -nF -e "$2" "$1" | head -1 | cut -d: -f1; }
last_line(){ grep -nF -e "$2" "$1" | tail -1 | cut -d: -f1; }
pr_step=$( first_line "$VERIFY_BUILD_MD" '## Step 6 — Open the PR' )
pr_create=$( first_line "$VERIFY_BUILD_MD" 'gh pr create' )
for probe in 'run-metrics --usage-fragment' 'run-metrics --emit --quiet' 'docs(record): measure the run'; do
  at=$( last_line "$VERIFY_BUILD_MD" "$probe" )
  if [ -n "$at" ] && [ -n "$pr_step" ] && [ -n "$pr_create" ] && [ "$at" -lt "$pr_step" ] && [ "$at" -lt "$pr_create" ]; then
    pass "/verify-build: \`$probe\` comes before the step that opens the PR"
  else
    fail "/verify-build: \`$probe\` comes before the step that opens the PR" \
         "last \`$probe\` at line ${at:-<absent>}; Step 6 heading at ${pr_step:-<absent>}; gh pr create at ${pr_create:-<absent>}"
  fi
done
present "$VERIFY_BUILD_MD" 'Usage is generated by `run-metrics`, never hand-written.' \
  '/verify-build states usage is generated by run-metrics, never hand-written'
present "$VERIFY_BUILD_MD" 'each slice entry in `build-summary.md` gets the `usage:` of the fragment entry with the same `id`' \
  '/verify-build fills each slice'\''s usage block in build-summary.md from the fragment'
present "$VERIFY_BUILD_MD" '`verifyBuild.usage` is the fragment'\''s' \
  '/verify-build fills verifyBuild.usage from the fragment'
present "$VERIFY_BUILD_MD" 'write `usage: null` on every slice and `verifyBuild.usage: null`' \
  '/verify-build writes a failure to measure as usage: null'
present "$VERIFY_BUILD_MD" 'Never invent numbers.' '/verify-build never invents usage numbers'
# F3's verifyBuild block is /verify-build's to fill, and no other slice owns
# its non-usage keys: each one's source step is named, with F3's sub-fields.
for needle in \
  '`verifyBuild.gate`, `verifyBuild.coherence`, `verifyBuild.fixSlicesAdded` and `verifyBuild.adrs` are this run'\''s own results' \
  '`gate: { mode, verdict, skipped, inconclusive }` from Step 2'\''s report block' \
  '`coherence: { critical, medium, low, shippedUnresolved }` from Step 3' \
  '`fixSlicesAdded:` the number of fix slices Step 3 added' \
  '`adrs:` the ADRs Step 5 wrote or amended' \
  '`verifyBuild.concerns` is copied from Step 5a'\''s verdict line' \
  'copied from those steps'\'' own reports, never estimated'; do
  present "$VERIFY_BUILD_MD" "$needle" "/verify-build fills verifyBuild: $needle"
done
# R7: a worker in a detached pool worktree is not attributed — the undercount
# must reach the record, never stay silent.
present "$VERIFY_BUILD_MD" 'droppedDetached=' '/verify-build reads droppedDetached off the verdict line'
# D78: the bullet says what the code counts, and that a fleet lane's 0 is "not measured".
present "$VERIFY_BUILD_MD" 'dispatches whose transcript is stamped `gitBranch: HEAD` (a detached checkout, such as a pool worktree)' \
  '/verify-build: droppedDetached counts transcripts stamped gitBranch: HEAD (D78)'
present "$VERIFY_BUILD_MD" 'a `/start-multi` unit reports 0 because it is never branch-filtered — 0 means not measured' \
  '/verify-build: a /start-multi unit'\''s droppedDetached=0 means not measured (D78)'
present "$VERIFY_BUILD_MD" 'ran in a detached pool worktree and were not attributed' \
  '/verify-build names a detached-worktree undercount in ## What shipped'
present "$VERIFY_BUILD_MD" 'A failure to measure must never block landing the work' \
  '/verify-build keeps: a failure to measure never blocks landing'
present "$VERIFY_BUILD_MD" 'work-docs-path --item <work_item>' \
  '/verify-build resolves build-summary.md through work-docs-path'
present "$VERIFY_BUILD_MD" 'the reader form, no `--owner-branch`' \
  '/verify-build calls work-docs-path in its reader form'
if grep -qF -e 'docs/prs' "$VERIFY_BUILD_MD"; then
  fail '/verify-build hardcodes no work-docs root' "$( grep -nF -e 'docs/prs' "$VERIFY_BUILD_MD" )"
else
  pass '/verify-build hardcodes no work-docs root'
fi
# The fragment attributes a dispatch through fixRoundLedger itself, so the report's
# ledger and build-summary.md cannot disagree about a slice. `-a`: binary-flagged.
if grep -qaF -e 'fixRoundLedger([r])' "$RUN_METRICS"; then
  pass 'run-metrics --usage-fragment attributes slices through fixRoundLedger, not a second regex'
else
  fail 'run-metrics --usage-fragment attributes slices through fixRoundLedger, not a second regex' \
       'no `fixRoundLedger([r])` call in scripts/run-metrics.mjs'
fi

# ---------------------------------------------------------------------------
printf '\nSeam — concerns-check --decisions verifies a waiver against THIS unit'"'"'s decisions.md\n\n'
# ---------------------------------------------------------------------------

# slice 5's checker accepts any `decisions.md#D<n>` substring in a waived
# entry's evidence (D63, D69). With --decisions the citation must resolve, in
# the named file only, to an entry with kind: waiver, decidedBy: human and a
# non-empty body. Every case reads the VERDICT LINE (ADR-004), never $?.
WAIVER_FIXTURES="$CONCERNS_FIXTURES/waiver"
WAIVER_DECISIONS="$WAIVER_FIXTURES/decisions.md"
concerns_check_decisions(){
  # concerns_check_decisions <concerns> <decisions> <expected-substring> <label>
  out=$( "$CONCERNS_CHECK_BIN" --decisions "$2" "$1" 2>&1 )
  rc=$?
  if printf '%s' "$out" | grep -qF -e "CONCERNS-CHECK:v1 $3"; then
    pass "$4"
  else
    fail "$4" "expected verdict containing: CONCERNS-CHECK:v1 $3" "got (rc=$rc): $out"
  fi
}
concerns_check_decisions "$WAIVER_FIXTURES/cites-waiver.md" "$WAIVER_DECISIONS" \
  'outcome=pass hard=1 soft=0 unmet=none missing=none' \
  '--decisions: a waived entry citing an existing kind: waiver, decidedBy: human entry -> pass'
concerns_check_decisions "$WAIVER_FIXTURES/cites-missing-id.md" "$WAIVER_DECISIONS" \
  'outcome=error reason=waiver-record-missing id=C1 decision=D9' \
  '--decisions: a citation to an id absent from decisions.md -> error naming C1 and D9'
concerns_check_decisions "$WAIVER_FIXTURES/cites-deviation.md" "$WAIVER_DECISIONS" \
  'outcome=error reason=waiver-record-not-waiver id=C1 decision=D5 value=deviation' \
  '--decisions: a citation to a kind: deviation entry (decidedBy: human) -> error'
concerns_check_decisions "$WAIVER_FIXTURES/cites-executor.md" "$WAIVER_DECISIONS" \
  'outcome=error reason=waiver-record-not-human id=C1 decision=D3 value=executor' \
  '--decisions: a kind: waiver entry decided by an executor -> error, only the owner waives'
concerns_check_decisions "$WAIVER_FIXTURES/cites-empty-body.md" "$WAIVER_DECISIONS" \
  'outcome=error reason=waiver-record-empty id=C1 decision=D4' \
  '--decisions: a waiver entry with no body (no verbatim quote) -> error'
concerns_check_decisions "$WAIVER_FIXTURES/cites-foreign-path.md" "$WAIVER_DECISIONS" \
  'outcome=error reason=waiver-record-foreign-file id=C1 decision=D2' \
  '--decisions: a path-prefixed citation to another unit'\''s decisions.md -> error, even where D2 is a valid waiver here'
concerns_check_decisions "$WAIVER_FIXTURES/cites-negated.md" "$WAIVER_DECISIONS" \
  'outcome=error reason=waiver-record-not-waiver id=C1 decision=D1' \
  '--decisions: "not decisions.md#D1" where D1 is not a waiver -> error'
concerns_check_decisions "$WAIVER_FIXTURES/cites-waiver-and-executor.md" "$WAIVER_DECISIONS" \
  'outcome=error reason=waiver-record-not-human id=C1 decision=D3' \
  '--decisions: every citation is verified, not just the first valid one'
concerns_check_decisions "$WAIVER_FIXTURES/cites-waiver.md" "$WAIVER_FIXTURES/decisions-duplicate-d2.md" \
  'outcome=error reason=waiver-record-ambiguous id=C1 decision=D2' \
  '--decisions: a cited id allocated twice in decisions.md -> error, never the first match'
concerns_check_decisions "$WAIVER_FIXTURES/cites-waiver.md" "$WAIVER_FIXTURES/does-not-exist.md" \
  'outcome=error reason=waiver-decisions-not-found id=C1' \
  '--decisions: pointing at a missing file while an entry is waived -> error'
concerns_check_decisions "$CONCERNS_FIXTURES/waived-with-quote.md" "$WAIVER_DECISIONS" \
  'outcome=error reason=waiver-record-missing id=C1 decision=D999' \
  '--decisions: slice 5'\''s fake-id waiver fixture, passing without the flag, is caught with it'
concerns_check_decisions "$WAIVER_FIXTURES/no-waiver-all-met.md" "$WAIVER_FIXTURES/does-not-exist.md" \
  'outcome=pass hard=1 soft=0 unmet=none missing=none' \
  '--decisions: no waived entry -> the decisions file is not needed, so a unit with no decisions.md still passes'
concerns_check_decisions "$CONCERNS_FIXTURES/hard-unmet.md" "$WAIVER_DECISIONS" \
  'outcome=fail hard=1 soft=0 unmet=C1 missing=none reason=hard-unmet' \
  '--decisions: a file with no waiver keeps its slice-5 outcome (hard unmet -> fail)'
concerns_check_decisions "$CONCERNS_FIXTURES/malformed-missing-bar.md" "$WAIVER_DECISIONS" \
  'outcome=error reason=malformed-missing-field id=C1 field=bar' \
  '--decisions: a malformed concerns.md keeps its slice-5 error'
concerns_check_decisions "$WAIVER_FIXTURES/cites-other-concern.md" "$WAIVER_DECISIONS" \
  'outcome=error reason=waiver-record-other-concern id=C2 decision=D2' \
  '--decisions: a hard C2 citing a waiver whose title names only C1 -> error, one concern'\''s waiver never backs another'
concerns_check_decisions "$WAIVER_FIXTURES/cites-near-miss-id.md" "$WAIVER_DECISIONS" \
  'outcome=error reason=waiver-record-other-concern id=C1 decision=D7' \
  '--decisions: a waiver titled for C12 and XC1 does not name C1 -> error'
concerns_check_decisions "$WAIVER_FIXTURES/cites-no-quote.md" "$WAIVER_DECISIONS" \
  'outcome=error reason=waiver-record-no-quote id=C1 decision=D6' \
  '--decisions: a waiver body with no quoted span (no verbatim owner words) -> error'
concerns_check_decisions "$WAIVER_FIXTURES/cites-curly-quote.md" "$WAIVER_DECISIONS" \
  'outcome=pass hard=1 soft=0 unmet=none missing=none' \
  '--decisions: a waiver quote in curly quotes counts as a quoted span -> pass'
concerns_check_decisions "$WAIVER_FIXTURES/cites-fenced-waiver.md" "$WAIVER_FIXTURES/decisions-fenced-waiver.md" \
  'outcome=error reason=waiver-record-missing id=C1 decision=D7' \
  '--decisions: a waiver entry inside a code fence is prose (as Seam I reads it), never a record -> error'
concerns_check_decisions "$WAIVER_FIXTURES/cites-backtick.md" "$WAIVER_DECISIONS" \
  'outcome=error reason=malformed-waived-without-waiver-record id=C1' \
  '--decisions: a backticked citation is not a citation -> error (Step 5a says write it without backticks)'
concerns_check 'waiver/cites-backtick.md' 'outcome=error reason=malformed-waived-without-waiver-record id=C1' \
  'without --decisions a backticked citation errors the same way'
flagless_out=$( "$CONCERNS_CHECK_BIN" "$WAIVER_FIXTURES/cites-missing-id.md" 2>&1 )
if printf '%s' "$flagless_out" | grep -qF -e 'CONCERNS-CHECK:v1 outcome=pass'; then
  pass 'without --decisions the checker behaves as slice 5 shipped (a missing-id citation is not resolved)'
else
  fail 'without --decisions the checker behaves as slice 5 shipped (a missing-id citation is not resolved)' "got: $flagless_out"
fi
usage_out=$( "$CONCERNS_CHECK_BIN" "$WAIVER_FIXTURES/cites-waiver.md" --decisions 2>&1 )
usage_rc=$?
if [ "$usage_rc" -eq 2 ] && ! printf '%s' "$usage_out" | grep -qF -e 'outcome=pass'; then
  pass '--decisions with no value is a usage error, never a pass'
else
  fail '--decisions with no value is a usage error, never a pass' "got (rc=$usage_rc): $usage_out"
fi

# ---------------------------------------------------------------------------
printf '\nSeam — /verify-build rules every concern, opens the PR either way, posts flow/concerns (XL-27 F4)\n\n'
# ---------------------------------------------------------------------------

# ORDER, by line number: the ruling precedes Step 5b (whose commit carries the
# result), Step 5b precedes the PR, and the status is posted on the PR's head.
rule_step=$( first_line "$VERIFY_BUILD_MD" '## Step 5a — Rule every concern' )
measure_step=$( first_line "$VERIFY_BUILD_MD" '## Step 5b — Measure the run' )
status_step=$( first_line "$VERIFY_BUILD_MD" '## Step 6b — Post the' )
cost_step=$( first_line "$VERIFY_BUILD_MD" '## Step 7 — Put what the run cost' )
check_call=$( first_line "$VERIFY_BUILD_MD" 'concerns-check --decisions' )
status_call=$( first_line "$VERIFY_BUILD_MD" 'statuses/<head-sha>' )
in_order(){
  # in_order <label> <n1> <n2> ... — every value present and strictly increasing
  label=$1; shift
  prev=''; detail="$*"
  for n in "$@"; do
    if [ -z "$n" ] || { [ -n "$prev" ] && [ "$n" -le "$prev" ]; }; then
      fail "$label" "line numbers (empty = absent): $detail"
      return
    fi
    prev=$n
  done
  pass "$label"
}
in_order '/verify-build ORDER: Step 5a (rule concerns) < its concerns-check call < Step 5b < Step 6 (open the PR)' \
  "$rule_step" "$check_call" "$measure_step" "$pr_step"
in_order '/verify-build ORDER: gh pr create < Step 6b heading < the statuses/<head-sha> post < Step 7' \
  "$pr_create" "$status_step" "$status_call" "$cost_step"

# Every structural rule below is parsed by one python pass over the file, so a
# sentence that INVERTS a rule is refuted, not merely outvoted by a needle.
"$MARKER_PY" - "$VERIFY_BUILD_MD" > "$TMP/vb-concerns" 2>&1 <<'PYVB'
import re, sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
lines = text.splitlines()
out = []
def check(ok, label, detail=""):
    out.append(("ok" if ok else "bad") + "|" + label + "|" + detail.replace("|", "/").replace("\n", " "))

# 1. outcome -> state mapping, grammar: a bullet at column 0 of the exact shape
#    - `outcome=<o>` → `state=<s>` ...
MAP = re.compile(r"^- `outcome=([a-z-]+)` → `state=([a-z-]+)`")
pairs = [MAP.match(l).groups() for l in lines if MAP.match(l)]
outcomes = [o for o, _ in pairs]
check(sorted(outcomes) == ["error", "fail", "pass"],
      "status mapping names each concerns-check outcome exactly once (pass, fail, error)",
      "got outcomes: %s" % outcomes)
check(dict(pairs) == {"pass": "success", "fail": "failure", "error": "failure"} and len(pairs) == 3,
      "status mapping is exactly pass -> success, fail -> failure, error -> failure",
      "got: %s" % pairs)
bad_error = [l for l in lines if re.search(r"outcome=error\S*\s.*(?:→|->|\bmaps? to\b|\breads? as\b|\bis\b)\s*`?(?:state=)?success\b", l)]
check(not bad_error, "no line reads outcome=error as success", " || ".join(bad_error))

# 2. Sentences, with markdown emphasis stripped and whitespace normalised.
flat = re.sub(r"\s+", " ", text.replace("**", ""))
sentences = re.split(r"(?<=[.!?])\s+", flat)
STOP = re.compile(r"(do not|don't|never|must not|cannot|can't|won't|refuse to) (open|push) (the|a) PR"
                  r"|skip(s|ping)? (opening|Step 6|the PR)|stop(s)? before (opening|Step 6|the PR)"
                  r"|blocks? (opening|Step 6|the PR)|instead of opening the PR", re.I)
stops = [s for s in sentences if re.search(r"concern", s, re.I) and STOP.search(s)]
check(not stops, "no sentence stops or skips opening the PR on a concern", " || ".join(stops))

AGENT_WAIVES = re.compile(r"\b(you|the agent|an agent|agents|the executor|the verifier|the orchestrator|the lane|/verify-build)"
                          r" (may|can|should|could|is allowed to|decides? to) (set `?verdict: waived`?|waive)", re.I)
agent = [s for s in sentences if AGENT_WAIVES.search(s)]
check(not agent, "no sentence lets an agent waive a concern", " || ".join(agent))

# 3. --decisions wherever concerns-check is invoked (the name followed by an argument).
calls = re.findall(r"concerns-check\s+[^\s`'’),.;:]\S*", text)
check(bool(calls) and all(c.split()[1] == "--decisions" for c in calls),
      "every concerns-check invocation in verify-build.md passes --decisions",
      "calls: %s" % calls)

# 4. No git hook for human pushes; no Actions workflow or App-backed Check Run.
hooks = re.findall(r"pre-push|post-commit|post-receive|\.git/hooks|core\.hooksPath|husky|lefthook|\.github/workflows|checks API|check-runs", text, re.I)
check(not hooks, "verify-build.md proposes no git hook, Actions workflow or Check Run for the status", "found: %s" % hooks)

# 5. The PR-body template: the fenced block opening `## <TICKET-ID>`.
blocks = re.findall(r"^```\n(## <TICKET-ID>.*?)^```$", text, re.S | re.M)
check(len(blocks) == 1, "exactly one PR-body template block (## <TICKET-ID>)", "found %d" % len(blocks))
tpl = blocks[0] if blocks else ""
for f in ("design.md", "decisions.md", "concerns.md", "build-summary.md"):
    check(re.search(r"\]\(https://github\.com/<owner>/<repo>/blob/<branch>/<path>/%s\)" % re.escape(f), tpl) is not None,
          "PR-body template links %s as a blob on the branch" % f)
for h in ("### Slices", "### Verification", "### Unmet hard concerns"):
    check(("\n" + h + "\n") in ("\n" + tpl), "PR-body template keeps the section %s" % h)
check(not re.search(r"promot|design narrative", tpl, re.I),
      "PR-body template no longer promotes the design narrative", tpl[:120])
promo = [m.group(0) for m in re.finditer(r"Promote the design|promoted from the (?:committed )?design|not\*? committed as a standalone doc", text)]
check(not promo, "verify-build.md no longer says the design is promoted into the PR body", "found: %s" % promo)

for l in out:
    print(l)
PYVB
if [ ! -s "$TMP/vb-concerns" ] || grep -qv -e '^ok|' -e '^bad|' "$TMP/vb-concerns"; then
  fail 'the verify-build.md concerns parser ran' "$( cat "$TMP/vb-concerns" )"
fi
while IFS='|' read -r verdict_word label detail; do
  case "$verdict_word" in
    ok)  pass "/verify-build: $label" ;;
    bad) fail "/verify-build: $label" "$detail" ;;
  esac
done < "$TMP/vb-concerns"

# Presence — each of these is a rule a later edit could drop without anything
# else going red. The inversions of the load-bearing ones are refuted above.
present "$VERIFY_BUILD_MD" 'opens the PR either way' '/verify-build opens the PR either way'
present "$VERIFY_BUILD_MD" 'work-docs-path --item <work_item>' '/verify-build resolves concerns.md through work-docs-path'
present "$VERIFY_BUILD_MD" 'Only the owner waives.' '/verify-build: only the owner waives'
# The inversion — an agent waiving — is refuted by the sentence parser above
# (`no sentence lets an agent waive a concern`) and refused by the checker itself
# (`--decisions: a kind: waiver entry decided by an executor -> error`, executed
# above), so the old wording pin `Never waive on an agent's own judgment` is
# retired: the positive rule is `Only the owner waives.`, one home, one line.
present "$VERIFY_BUILD_MD" '`kind: waiver`, `decidedBy: human`' '/verify-build: a waiver appends kind: waiver, decidedBy: human'
present "$VERIFY_BUILD_MD" 'the owner'\''s verbatim waiver quote' '/verify-build: the decisions.md entry carries the owner'\''s verbatim waiver quote'
present "$VERIFY_BUILD_MD" 'cites it as `decisions.md#D<n>`' '/verify-build: the C-entry'\''s evidence cites the waiver as decisions.md#D<n>'
present "$VERIFY_BUILD_MD" '`quote:` stays the raising quote' '/verify-build: quote: stays the raising quote'
present "$VERIFY_BUILD_MD" 'gh api repos/{owner}/{repo}/statuses/<head-sha> -f context=flow/concerns -f state=<failure|success>' \
  '/verify-build posts the design'\''s flow/concerns status command shape'
present "$VERIFY_BUILD_MD" 'context=flow/concerns -f state=<failure|success> -f description="<description>" -f target_url=<blob URL of concerns.md on the branch>' \
  '/verify-build: the status target_url is the concerns.md blob on the branch'
present "$VERIFY_BUILD_MD" 'a status cannot be required, so the red mark is advisory in a single flow' \
  '/verify-build states R5: the status is advisory in a private free-plan repo'
present "$VERIFY_BUILD_MD" '`/merge-multi` is the hard block' '/verify-build names /merge-multi as the hard block'
present "$VERIFY_BUILD_MD" 'nothing in this flow reads it back' '/verify-build: the status is display, never read back'
present "$VERIFY_BUILD_MD" 'A failed status post never blocks landing' '/verify-build: a failed status post never blocks landing'
present "$VERIFY_BUILD_MD" 'nothing re-posts on a human'\''s push' '/verify-build: no status re-post on a human push (no hook)'
present "$VERIFY_BUILD_MD" 'every later push this flow makes' '/verify-build re-posts on every push the flow makes'
present "$VERIFY_BUILD_MD" '140 characters' '/verify-build states the status description length it assumes'
present "$VERIFY_BUILD_MD" 'with `origin: verify-build`' '/verify-build: a fix slice carries origin: verify-build (D50)'
present "$VERIFY_BUILD_MD" 'one slice commit per slice' '/verify-build Step 1: one slice commit per slice (D49)'
present "$VERIFY_BUILD_MD" 'except the counts Step 5b records' '/verify-build Step 3: the review is uncommitted except the counts Step 5b records (D78)'
present "$VERIFY_BUILD_MD" 'Its title names every C-entry it waives by id (`## D<n> — The owner waives C<n>: <label>`)' \
  '/verify-build: a waiver entry'\''s title names every C-entry it waives by id'
# The checker's refusal of a waiver whose title does not name the citing
# concern is EXECUTED above (`cites-other-concern.md -> waiver-record-other-concern`),
# and verify-build states the rule it enforces (`Its title names every C-entry it
# waives by id`); the sentence that restated the tool's behaviour is retired.
present "$VERIFY_BUILD_MD" 'written without backticks' '/verify-build: the waiver citation is written without backticks'
present "$VERIFY_BUILD_MD" 'post Step 6b'\''s status again, unchanged, on the new head' \
  '/verify-build Step 9: the lane-step-record push gets the same flow/concerns status on its new head'
present "$VERIFY_BUILD_MD" 'Among verdicts, only Step 2'\''s `FAIL` and, in a lone unit, Step 2a'\''s block hold this step back.' \
  '/verify-build Step 6: among verdicts, only the gate FAIL and a lone unit'\''s census block (ESAS-304) hold the PR back; a concerns verdict does not'
present "$VERIFY_BUILD_MD" 'no concerns recorded' '/verify-build: an empty concerns.md is "no concerns recorded"'

# ESAS-162 — the goal-signal line under ### Record, and the (inert) map-drift
# step before Step 5b. Presence rows only: the executable half is
# scripts/test-design-snapshot.sh's count/drift matrix (AC2/AC4); this is AC5.
present "$VERIFY_BUILD_MD" 'design-map count' '/verify-build: ### Record carries the design-map count line'
present "$VERIFY_BUILD_MD" 'design-map drift' '/verify-build: a map-drift step calls design-map drift'
present "$VERIFY_BUILD_MD" 'no-map-feed' '/verify-build: the drift step names the no-map-feed skip reason'

for refuted in 'one commit per slice' 'follow-up slice' '`verifyBuild.concerns` is `null` until' 'no concerns raised' 'none raised'; do
  if grep -qF -e "$refuted" "$( norm "$VERIFY_BUILD_MD" )"; then
    fail "/verify-build no longer says: $refuted" "found in ${VERIFY_BUILD_MD#"$ROOT"/}"
  else
    pass "/verify-build no longer says: $refuted"
  fi
done

# ADR-005 reversed the founding "Nothing else is kept" principle: a work item's
# record (design, decisions, concerns, build summary) is committed beside the
# code. Neither sentence of the old rule may survive anywhere in the plugin —
# not in the README's Core principles, not in /verify-build's Principles.
for refuted in 'Nothing else is kept' 'committed scratch docs'; do
  hits=$( grep -rlF -e "$refuted" "$PLUGIN" )
  if [ -n "$hits" ]; then
    fail "the plugin no longer states the reversed rule: $refuted (ADR-005)" $hits
  else
    pass "the plugin no longer states the reversed rule: $refuted (ADR-005)"
  fi
done

# ---------------------------------------------------------------------------
# ESAS-165 — /plan offers candidate oracles from a resolved map, never
# promotes them unattended, and /verify-build reports them (D6/D7/U4).
# ---------------------------------------------------------------------------

present "$PLAN_MD" 'If `<path>/map.json` exists, run' '/plan Step 1 checks for <path>/map.json before offering candidates'
present "$PLAN_MD" 'design-map candidates' '/plan Step 1 runs design-map candidates positionally over map.json'
present "$PLAN_MD" 'confirm, reject, or re-attach each candidate' '/plan Step 4 asks to confirm, reject, or re-attach each candidate'
present "$PLAN_MD" 'design-map check-plan' '/plan runs design-map check-plan against .work/slices.yaml'
present "$PLAN_MD" 'review: unattended' '/plan writes review: unattended in the unattended branch'
present "$PLAN_MD" '`reason=candidate-in-oracle` →' '/plan Step 5 handles check-plan reason=candidate-in-oracle'
present "$PLAN_MD" '`reason=unattended-confirmed` →' '/plan Step 5 handles check-plan reason=unattended-confirmed'
present "$PLAN_MD" 'and its **oracle** — followed by that slice' '/plan Step 4 shows each slice oracle with its candidates under it (D7)'
present "$PLAN_MD" 'mark every candidate `status: unconfirmed`' '/plan writes every unattended candidate as unconfirmed'
present "$PLAN_MD" 'also write a top-level `candidateOracles:`' '/plan Step 5 writes a top-level candidateOracles: block'

# The old wording ("whose slicing the human already reviewed") described a
# resolved block as reviewing the SLICING; U4 corrects this — a block reviews
# the design, not the breakdown /plan itself produces.
if grep -qF -e 'whose slicing the human already reviewed' "$( norm "$PLAN_MD" )"; then
  fail '/plan no longer says a resolved block reviewed the slicing (U4)' "still present in ${PLAN_MD#"$ROOT"/}"
else
  pass '/plan no longer says a resolved block reviewed the slicing (U4)'
fi

present "$PLUGIN/skills/vertical-slicing/SKILL.md" 'review:' 'vertical-slicing SKILL.md schema names review:'
present "$PLUGIN/skills/vertical-slicing/SKILL.md" 'candidateOracles:' 'vertical-slicing SKILL.md schema names candidateOracles:'


# ESAS-165 D5/U3 — /verify-build PR body reports Oracle candidates. The
# positive control proves the file and extractor work, so an absent heading
# cannot pass vacuously.
present "$VERIFY_BUILD_MD" '### Slices' 'positive control: verify-build.md PR template carries ### Slices'
present "$VERIFY_BUILD_MD" '### Oracle candidates' '/verify-build PR template carries ### Oracle candidates (D5)'
present "$VERIFY_BUILD_MD" 'Breakdown not human-reviewed (unattended /plan).' '/verify-build prints the not-human-reviewed line on review: unattended (U3)'
present "$VERIFY_BUILD_MD" 'Oracle candidates: none (owner answers not carried: run dir absent)' '/verify-build D5 form: mapProvenance lost'
present "$VERIFY_BUILD_MD" 'Oracle candidates: none (no map.json)' '/verify-build D5 form: no candidateOracles key'
present "$VERIFY_BUILD_MD" 'one bullet per unconfirmed candidate — `<fork>` / `<option>`: <scenario> — e.g. <example>' '/verify-build D5 form: unattended lists unconfirmed candidates'
present "$VERIFY_BUILD_MD" 'Oracle candidates: <confirmed> confirmed, <rejected> rejected' '/verify-build D5 form: human-reviewed counts'
in_order '/verify-build ORDER: ### Slices < ### Oracle candidates (D5)' \
  "$( first_line "$VERIFY_BUILD_MD" '### Slices' )" "$( first_line "$VERIFY_BUILD_MD" '### Oracle candidates' )"

# ESAS-166 D10 / E163-1, E162-2 -> R2 — provenance decides map reuse. The
# provisioner carries the Phase-C projection into the lane or reports it lost;
# /design reuses a map as-is only on `carried`; /verify-build reports `lost`.
present "$PROVISIONER_MD" 'mapProvenance: carried' 'provisioner writes mapProvenance: carried when it copies the projection (D10)'
present "$PROVISIONER_MD" 'mapProvenance: lost' 'provisioner writes mapProvenance: lost when the run dir or projection is absent (D10)'
present "$PROVISIONER_MD" 'scaffoldReport: <the fleet'\''s scaffold.json path on int/<run-id>' \
  'provisioner'\''s lane brief carries scaffoldReport, the path /start-multi step 0 hands it (ESAS-304)'
present "$PROVISIONER_MD" 'with its `runId` and `scaffoldReport: <path>`' \
  'provisioner'\''s report names the scaffoldReport it wrote, or why it is absent (ESAS-304)'
present "$PROVISIONER_MD" '`scaffoldReport` is written only when step 0 made the fleet'\''s scaffold commit, and never as `none`' \
  'provisioner writes scaffoldReport only for a real scaffold commit: /design Step 4b reads its presence (ESAS-304)'
present "$PROVISIONER_MD" 'docs/prs/<id>/map.json' 'provisioner names the lane map destination docs/prs/<id>/map.json (D10)'
present "$DESIGN_MD" 'mapProvenance: carried' '/design Step 4 reuses a map as-is only on mapProvenance: carried (R2)'
present "$DESIGN_MD" 'never re-authored in the lane' '/design Step 4: a carried map is frozen in the lane; fork changes escalate (R2, D9)'
present "$VERIFY_BUILD_MD" 'owner answers not carried: run dir absent' 'pin: /verify-build reports mapProvenance lost as owner answers not carried'

# ESAS-166 AC2 — /design-multi answers on subject maps; the lane emits a fragment.
present "$DESIGN_MULTI_MD" 'parent:' '/design-multi step 0 records parent: <EPIC> in the ticket snapshot header (D2)'
present "$DESIGN_MULTI_MD" 'design-multi-subjects group' '/design-multi Phase B item 1 groups units with design-multi-subjects group (D2, Fork 1)'
present "$DESIGN_MULTI_MD" 'subjectsFingerprint' '/design-multi persists subjects[] and subjectsFingerprint in run.yaml (D4)'
present "$DESIGN_MULTI_MD" 'design-map select' '/design-multi calls design-map select per subject (D7, D11)'
present "$DESIGN_MULTI_MD" 'design-map render --stack' '/design-multi renders every subject on one page with render --stack (D3)'
present "$DESIGN_MULTI_MD" 'design-map apply-answers' '/design-multi routes every answer through design-map apply-answers (D5)'
present "$DESIGN_MULTI_MD" 'decisions --closed' '/design-multi one-answer check is design-map decisions --closed (D5)'
present "$DESIGN_MULTI_MD" 'outcome=ok verb=decisions open=0' '/design-multi gates the one-answer check on the decisions verdict line, not the exit code (ADR-004)'
present "$DESIGN_MULTI_MD" 'counted in `otherMap=`' '/design-multi relies on apply-answers otherMap= skipping, not per-subject sorting (D5)'
present "$DESIGN_LANE_MD" 'design-map validate' 'design-lane validates its fragment before write (D1)'
present "$DESIGN_LANE_MD" 'design-map write' 'design-lane emits its fork fragment through design-map write (D1)'
# C3: the lane may name map_* MCP tools as forbidden, but must never instruct a
# design-map verb beyond validate/write.
if lane_verbs=$( grep -nE 'design-map (render|apply-answers|project|decisions|count|check-page)' "$DESIGN_LANE_MD" ); then
  fail 'design-lane names no design-map verb beyond validate/write (D1, C3)' 'forbidden design-map verb in agents/design-lane.md:' "  $lane_verbs"
else
  pass 'design-lane names no design-map verb beyond validate/write (D1, C3)'
fi

printf '\n'
# ESAS-166: ADR-006's amended section names the subject/stacking/projection/
# provenance vocabulary this unit adds, so a future edit that drops the section
# (or renames a term the code actually uses) fails here rather than in review.
present "$ADR_006_MD" 'Subject' \
  '[ESAS-166] ADR-006 names Subject in its glossary'
present "$ADR_006_MD" 'mapProvenance: carried' \
  '[ESAS-166] ADR-006 names mapProvenance: carried'
present "$ADR_006_MD" 'design-multi-subjects' \
  '[ESAS-166] ADR-006 names the design-multi-subjects helper'
present "$ADR_006_MD" 'so `/design` proceeds' \
  '[ESAS-166] ADR-006 says a map-only owner=none folder lets /design proceed'

# ---------------------------------------------------------------------------
printf '\nSeam — thin context (ADR-012): companions, a delegation-only lane, one routing table, the lane git guard\n\n'
# ---------------------------------------------------------------------------
#
# The rewrite moved branch-only reference out of the commands into companions
# (`reference/`, and beside the skills), made the unit-lane a pure caller, and
# turned the stash/reset prohibition into a hook. Each is a mechanism with a
# shape a test can hold: a companion that exists and is linked from its parent
# with its condition named on the pointer's own line (a companion nobody links is
# a rule nobody reads; `check-eval-coverage.py` demands the scenario, this pins
# the edge), a `tools:` block that cannot run a step inline, one routing table,
# one registered hook, one sentence naming the sanctioned alternative.
REFERENCE_DIR="$PLUGIN/reference"

# Every companion under reference/ is linked from at least one entrypoint, and
# the census read the files ADR-012 created (fewer means one was deleted or
# moved without its pointer going red).
if [ ! -d "$REFERENCE_DIR" ]; then
  fail 'the reference/ companion directory exists' "no $REFERENCE_DIR"
else
  n_ref=0
  for c in "$REFERENCE_DIR"/*.md; do
    [ -f "$c" ] || continue
    n_ref=$(( n_ref + 1 ))
    name=${c##*/}
    if grep -rlF "reference/$name)" "$PLUGIN/commands" "$PLUGIN/agents" "$PLUGIN/skills" >/dev/null 2>&1; then
      pass "reference/$name is linked from an entrypoint"
    else
      fail "reference/$name is linked from an entrypoint" \
           "no \`](…/reference/$name)\` link in commands/, agents/ or skills/ — a companion nobody points at is unread"
    fi
  done
  if [ "$n_ref" -ge 3 ]; then
    pass "the companion census read $n_ref file(s) under reference/"
  else
    fail "the companion census read $n_ref file(s) under reference/" 'fewer than the three companions ADR-012 created'
  fi
fi

# pointer_names <parent> <link-target> <condition-literal> <label>: the line that
# links the companion also names the condition that opens it, so the reader
# knows when to follow the pointer without opening the file to find out.
pointer_names(){
  hits=$( grep -F "]($2)" "$1" )
  if [ -z "$hits" ]; then
    fail "$4" "no \`]($2)\` link in ${1#"$ROOT"/}"
  elif printf '%s\n' "$hits" | grep -qF -- "$3"; then
    pass "$4"
  else
    fail "$4" "the link to $2 names no \`$3\` on its line:" "$hits"
  fi
}
pointer_names "$BUILD_MD" '../reference/build-pool.md' 'pool>0' \
  '/build opens the pool companion on pool>0, and says so on the pointer line'
pointer_names "$BUILD_MD" '../reference/build-record.md' 'build-summary.md' \
  '/build opens the record companion when it writes build-summary.md, and says so on the pointer line'
pointer_names "$PLUGIN/commands/start-multi.md" '../reference/start-multi-serial.md' '--serial' \
  '/start-multi opens the serial companion on --serial, and says so on the pointer line'
pointer_names "$PLUGIN/commands/start-multi.md" '../reference/start-multi-tick-boundary.md' 'normative' \
  '/start-multi opens the tick-boundary companion and calls it normative on the pointer line (the five preconditions live there; a pointer that reads as optional is how a silently-failing precondition gets skipped)'
pointer_names "$PLUGIN/skills/design-map/SKILL.md" './FLEET.md' '/design-multi' \
  'design-map opens its fleet companion under /design-multi (test-design-map.sh pins the same edge from the map side)'

# The unit-lane is a CALLER: its frontmatter `tools:` grants `Agent` and neither
# `Skill` nor `SlashCommand`, so a step can only be dispatched, never run inline
# — a lane that ran a command body inline would produce plausible green with no
# dual gate and no verdict line, which a scheduler reads as fleet-wide `infra`.
# Read from the frontmatter block only, both spellings (inline and block list).
"$MARKER_PY" - "$UNIT_LANE_MD" > "$TMP/lane-tools" 2>"$TMP/err" <<'PYT'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
m = re.match(r"\A---\r?\n(.*?)\r?\n---\r?\n", text, re.S)
if not m:
    sys.exit("no frontmatter block in unit-lane.md")
lines = m.group(1).splitlines()
tools = []
for i, line in enumerate(lines):
    key, sep, value = line.partition(":")
    if line.startswith((" ", "\t", "-", "#")) or not sep or key.strip() != "tools":
        continue
    value = value.split(" #", 1)[0].strip()
    if value:
        tools += [t.strip() for t in value.strip("[]").split(",") if t.strip()]
        break
    for nxt in lines[i + 1:]:
        if not nxt.strip() or nxt.lstrip().startswith("#"):
            continue
        if not nxt.startswith((" ", "\t", "-")):
            break
        tools.append(nxt.lstrip(" \t-").split(" #", 1)[0].strip())
    break
if not tools:
    sys.exit("no tools: allowlist in unit-lane.md's frontmatter")
print("\n".join(tools))
PYT
if [ $? -ne 0 ]; then
  fail 'unit-lane declares a tools: allowlist' "$( cat "$TMP/err" )"
else
  pass 'unit-lane declares a tools: allowlist'
  if grep -qx 'Agent' "$TMP/lane-tools"; then
    pass 'unit-lane holds Agent (it dispatches its steps)'
  else
    fail 'unit-lane holds Agent (it dispatches its steps)' "tools: $( tr '\n' ' ' < "$TMP/lane-tools" )"
  fi
  for forbidden in Skill SlashCommand; do
    if grep -qx "$forbidden" "$TMP/lane-tools"; then
      fail "unit-lane cannot run a step inline: no $forbidden in tools:" "tools: $( tr '\n' ' ' < "$TMP/lane-tools" )"
    else
      pass "unit-lane cannot run a step inline: no $forbidden in tools:"
    fi
  done
fi

# The file-reading lane variant carries the two skill-free steps (/start, /build)
# without the Skill tool, so the skill listing never rides in the longest lanes.
# Same parser as above, run on step-lane-file.md; the unit-lane must link both
# variants and route /build's re-dispatch to the file variant.
STEP_LANE_FILE_MD="$PLUGIN/agents/step-lane-file.md"
if [ -f "$STEP_LANE_FILE_MD" ]; then
  pass 'agents/step-lane-file.md exists (the skill-free lane for /start and /build)'
  "$MARKER_PY" - "$STEP_LANE_FILE_MD" > "$TMP/slf-tools" 2>"$TMP/err" <<'PYT'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
m = re.match(r"\A---\r?\n(.*?)\r?\n---\r?\n", text, re.S)
if not m:
    sys.exit("no frontmatter block in step-lane-file.md")
lines = m.group(1).splitlines()
tools = []
for i, line in enumerate(lines):
    key, sep, value = line.partition(":")
    if line.startswith((" ", "\t", "-", "#")) or not sep or key.strip() != "tools":
        continue
    value = value.split(" #", 1)[0].strip()
    if value:
        tools += [t.strip() for t in value.strip("[]").split(",") if t.strip()]
        break
    for nxt in lines[i + 1:]:
        if not nxt.strip() or nxt.lstrip().startswith("#"):
            continue
        if not nxt.startswith((" ", "\t", "-")):
            break
        tools.append(nxt.lstrip(" \t-").split(" #", 1)[0].strip())
    break
if not tools:
    sys.exit("no tools: allowlist in step-lane-file.md's frontmatter")
print("\n".join(tools))
PYT
  if [ $? -ne 0 ]; then
    fail 'step-lane-file declares a tools: allowlist' "$( cat "$TMP/err" )"
  else
    if grep -qx 'Agent' "$TMP/slf-tools"; then
      pass 'step-lane-file holds Agent (/build dispatches its gate agents from inside it)'
    else
      fail 'step-lane-file holds Agent (/build dispatches its gate agents from inside it)' "tools: $( tr '\n' ' ' < "$TMP/slf-tools" )"
    fi
    for forbidden in Skill SlashCommand; do
      if grep -qx "$forbidden" "$TMP/slf-tools"; then
        fail "step-lane-file pays no skill listing: no $forbidden in tools:" "tools: $( tr '\n' ' ' < "$TMP/slf-tools" )"
      else
        pass "step-lane-file pays no skill listing: no $forbidden in tools:"
      fi
    done
  fi
  present "$STEP_LANE_FILE_MD" 'command -v lane-step' 'step-lane-file locates the command file through the bin/ directory on PATH'
  present "$STEP_LANE_FILE_MD" 'commands/<step>.md' 'step-lane-file reads commands/<step>.md and follows it as the command'
  present "$UNIT_LANE_MD" '](step-lane-file.md)' 'unit-lane links the file variant beside step-lane'
  present "$UNIT_LANE_MD" 'dispatch a **fresh** `step-lane-file` for `/build`' 'unit-lane re-dispatches a yielded /build to the file variant'
else
  fail 'agents/step-lane-file.md exists (the skill-free lane for /start and /build)' 'missing'
fi

# One routing table, in /build. The `verifier` row is the pin — the one dispatch
# that is never downgraded — no other artifact carries a routing row, and every
# caller that routes points at /build's table by name instead of restating it.
present "$BUILD_MD" '| `verifier` |' '/build carries the model routing table (its verifier row)'
routing_copies=$( grep -rlF '| `verifier` |' "$PLUGIN/commands" "$PLUGIN/agents" "$PLUGIN/skills" "$PLUGIN/reference" 2>/dev/null \
                  | grep -vF "$BUILD_MD" || true )
if [ -z "$routing_copies" ]; then
  pass 'no artifact other than /build carries a routing table row'
else
  fail 'no artifact other than /build carries a routing table row' 'a second routing table lives in:' \
       $( printf '%s\n' "$routing_copies" | sed "s#^$ROOT/##" )
fi
present "$UNIT_LANE_MD" "Route models as \`/build\`'s table does" 'unit-lane routes models as /build'\''s table does'
present "$VERIFY_BUILD_MD" "routed as \`/build\`'s table does" '/verify-build routes its sweeps as /build'\''s table does'
present "$PLAN_MD" 'routes as its table does' '/plan defers model routing to /build'\''s table'

# The stash/reset/checkout guard is a hook, not prose: hooks.json registers
# lane-git-guard.sh under PreToolUse, matched on the Bash tool (the script itself
# is driven by scripts/test-lane-git-guard.sh). The artifacts that carried the NEVER list
# now carry one sentence naming the sanctioned alternative.
HOOKS_JSON="$PLUGIN/hooks/hooks.json"
"$MARKER_PY" - "$HOOKS_JSON" > "$TMP/hook-out" 2>&1 <<'PYH'
import json, sys
h = json.load(open(sys.argv[1], encoding="utf-8"))["hooks"]
hits = [x for entry in h.get("PreToolUse", []) for x in entry.get("hooks", [])
        if entry.get("matcher") == "Bash"
        and any(str(a).endswith("hooks/lane-git-guard.sh") for a in x.get("args", []))]
print(len(hits))
PYH
if [ "$( cat "$TMP/hook-out" )" = 1 ]; then
  pass 'hooks.json registers lane-git-guard.sh once, under PreToolUse, matched on Bash'
else
  fail 'hooks.json registers lane-git-guard.sh once, under PreToolUse, matched on Bash' "$( cat "$TMP/hook-out" )"
fi
for f in agents/executor.md agents/scope-check.md agents/provisioner.md commands/build.md; do
  present "$PLUGIN/$f" 'git stash create' "$f names the sanctioned alternative to the blocked git forms (git stash create)"
done

printf '\nSeam I — /start-multi is a TICK: it yields at the wave boundary\n\n'
# ---------------------------------------------------------------------------
#
# GH-429-F1/F3/F4. The orchestrator was one context for a whole run; it is now a
# re-dispatchable tick that ends at wave completion and is dispatched again on a
# fresh context. A presence oracle, for this file's header reason: the yield is
# prose a model reads, and the failure it exists to prevent is a DELETION of one
# of its preconditions. That matters more here than anywhere else in this file,
# because EVERY precondition fails silently:
#
#   - the push dropped: a gate-red lane's commits live only in a worktree, so the
#     next tick (possibly on another machine) resumes from a branch that never saw
#     them, and a recycled worktree loses them outright;
#   - the lock precondition dropped: the heartbeat refresher dies with the
#     context, so a lock left held is reclaimable only after the full
#     `5 x interval` wait — paid by every later tick, looking like slowness;
#   - the tick stamp dropped: tick 2 resolves a `SendMessage` recipient from tick
#     1's rows and messages corpses, and a message that goes nowhere is
#     indistinguishable from a lane not answering.
#
# None of the three turns anything red on its own. Hence one assertion each,
# never one over the paragraph: losing a single precondition is the failure, and
# a needle over the whole block would stay green while two of the three went.
START_MULTI_MD="$PLUGIN/commands/start-multi.md"
TICK_MD="$PLUGIN/reference/start-multi-tick-boundary.md"

present "$TICK_MD" 'FLEET-STEP:v1 outcome=success waves=<k>/<N> units=<t>/<u>' \
  '/start-multi emits the FLEET-STEP:v1 wave verdict (GH-429-F3)'
present "$TICK_MD" 'at column 0 with nothing after it, and take no turn after it' \
  '/start-multi'\''s verdict is the final line and ends the tick (ADR-004)'

# The push precondition, in the YIELD's own words. Deliberately NOT the wording of
# the step 2 cost stop (`keep its worktree, because a lane that has not reached
# /verify-build has pushed nothing`): two needles over one sentence make each
# other unkillable, and the cost stop's sentence is about whether to dispatch,
# while this one is about whether ending is safe. Deleting the yield's sentence
# must redden this and leave the cost stop's pin alone — that is the slice's probe.
present "$TICK_MD" '`git push` every started lane'\''s branch and keep every worktree this tick touched' \
  '/start-multi pushes every started branch and keeps the worktrees before it yields (GH-429-F1)'
present "$TICK_MD" 'Hold no lock directory and leave no background `heartbeat` refresher alive' \
  '/start-multi holds no lock and leaves no heartbeat refresher alive when it yields (design risk 3)'

# The tick stamp, and BOTH readers. One needle over the stamp alone would be
# green on the state that costs the run its addressing: rows stamped, and tick 2
# still messaging every row it finds. So the addressing lifetime and the
# attribution lifetime are separately pinned (design risk 2 — two readers, two
# lifetimes); losing either one is silent.
present "$TICK_MD" 'Stamp every `agents.yaml` row you wrote with `tick: <n>`' \
  '/start-multi stamps agents.yaml rows with the tick that wrote them (design risk 2)'
present "$TICK_MD" 'recipient **only** from rows stamped with the current tick' \
  '/start-multi addresses only the current tick'\''s rows'
present "$TICK_MD" 'attribution (`/run-report --fleet`) reads **every** tick'\''s rows' \
  '/start-multi keeps attribution reading every tick'\''s rows'

# F4's positive half: the resume point is DERIVED. Pinned on the derivation
# sentence rather than on the word "derive", because "derived from the state
# file" is the exact misread the command itself calls its commonest (git is the
# primary signal).
present "$TICK_MD" 'Wave progress is `units[].wave` plus `step`/`status`, cross-checked against `git log' \
  '/start-multi derives wave progress from units[] cross-checked against git (GH-429-F4)'
# F3's positive half, in the command's own words: a yield is a short success, not
# a fourth outcome word.
present "$TICK_MD" 'a wave short of the total is a `success` whose `waves=` is short' \
  '/start-multi spells a yield as a short success, not a fourth outcome (GH-429-F3)'

# The orchestrator is the WRITER of pluginVersion (GH-429 design risk 4), because
# it is the only reader that can observe which plugin copy `claude -p` loaded —
# it is that copy. The pin is on the UNCONDITIONAL half of the rule, not on the
# key's name: `bin/fleet-loop` refuses when the value is absent after a tick, so
# a step 0 that writes it only when run.yaml is created reads as contract drift
# on every resumed run and stops the fleet on its second tick. "Writes
# pluginVersion" would stay green on exactly that state.
present "$START_MULTI_MD" 'Record `pluginVersion` in `run.yaml` on every tick, resume included' \
  '/start-multi records pluginVersion on every tick, resume path included (GH-429 risk 4)'
present "$START_MULTI_MD" 'your own loaded manifest' \
  '/start-multi takes pluginVersion from the manifest IT loaded, not the branch checkout'\''s'

# A refusing tick (framework skill, collision, dirty tree) has already written
# run.yaml with pluginVersion and no BASE (BP-196 D7). Resume keyed on "run.yaml
# exists" alone reads that file as a run in progress and reaches step 2 with no
# base to cut from. The pin is on the resume CONDITION naming createdBaseSha and
# on the never-started disposition, in the command and in the tick-boundary
# companion that restates the resume rule; `bin/fleet-loop` is pinned by
# scripts/test-fleet-loop.sh.
present "$START_MULTI_MD" 'Resume when `run.yaml` exists, records `createdBaseSha`, and `--fresh` is absent' \
  '/start-multi resumes only a run.yaml that records createdBaseSha (BP-196 D7)'
present "$START_MULTI_MD" 'A `run.yaml` with no `createdBaseSha` is a run that never started' \
  '/start-multi reads a run.yaml without createdBaseSha as never started, not as a resume (BP-196 D7)'
present "$START_MULTI_MD" 'never started, recreating as a fresh run' \
  '/start-multi says in one line that it is recreating a never-started run (BP-196 D7)'
present "$TICK_MD" 'one without it never started and is recreated fresh' \
  'the tick-boundary companion restates the never-started rule beside its resume rule (BP-196 D7)'

# --- executed: the run.yaml block gains waveBudget and a spend addend, and
# NOTHING else. The fenced block under `## run.yaml` is the only specification of
# the file any tick writes, so it is extracted and read as text: the two additive
# keys must be there, and `wavesDone:` / `phase:` must not, because a stored wave
# pointer is a second and staler answer to a question `units[]` already answers
# (GH-429-F4) and the command names that misread as its commonest. Extraction is
# positive-controlled first: an empty block would make both halves pass.
awk '/^## run.yaml/{f=1} f&&/^```/{n++; if(n==1){next} if(n==2){exit}} f&&n==1{print}' \
  "$START_MULTI_MD" > "$TMP/start-multi-runyaml.txt"
if [ ! -s "$TMP/start-multi-runyaml.txt" ] || ! grep -q 'runId:' "$TMP/start-multi-runyaml.txt"; then
  fail 'the run.yaml block is extractable from start-multi.md (positive control)' \
       'no fenced YAML block carrying runId: under the `## run.yaml` heading' \
       'an empty extraction makes every assertion over the block pass, in both directions.'
else
  pass 'the run.yaml block is extractable from start-multi.md (positive control)'
  if grep -q '^waveBudget:' "$TMP/start-multi-runyaml.txt"; then
    pass 'run.yaml carries waveBudget — the one policy input no unit determines (GH-429-F4)'
  else
    fail 'run.yaml carries waveBudget — the one policy input no unit determines (GH-429-F4)' \
         "block keys: $( grep -o '^[a-zA-Z]*:' "$TMP/start-multi-runyaml.txt" | tr '\n' ' ' )" \
         'without it a resumed tick invents its own wave ceiling, which is the cost stop with no trigger.'
  fi
  if grep -q '^spendToDate:' "$TMP/start-multi-runyaml.txt"; then
    pass 'run.yaml carries the cumulative spend addend (design risk 5)'
  else
    fail 'run.yaml carries the cumulative spend addend (design risk 5)' \
         "block keys: $( grep -o '^[a-zA-Z]*:' "$TMP/start-multi-runyaml.txt" | tr '\n' ' ' )" \
         'spend is an accumulator, not a projection of units[]: after the yield nothing else can notice the ceiling.'
  fi
  if grep -q '^pluginVersion:' "$TMP/start-multi-runyaml.txt"; then
    pass 'run.yaml carries pluginVersion — the key bin/fleet-loop'\''s version guard reads (GH-429 risk 4)'
  else
    fail 'run.yaml carries pluginVersion — the key bin/fleet-loop'\''s version guard reads (GH-429 risk 4)' \
         "block keys: $( grep -o '^[a-zA-Z]*:' "$TMP/start-multi-runyaml.txt" | tr '\n' ' ' )" \
         'the schema block is the only specification of the file: a key step 0 writes but the block omits is a key the next writer drops.'
  fi
  stored=$( grep -n 'wavesDone:\|phase:' "$TMP/start-multi-runyaml.txt" || true )
  if [ -z "$stored" ]; then
    pass 'run.yaml stores no wavesDone or phase key — both are projections of units[] (GH-429-F4)'
  else
    fail 'run.yaml stores no wavesDone or phase key — both are projections of units[] (GH-429-F4)' \
         "stored in the run.yaml block: $stored" \
         'a state file that says step: plan while the branch carries three slices is the commonest misread.'
  fi
fi

# --- executed: no FOURTH outcome word enters the vocabulary (GH-429-F3).
# Two halves, because either alone reads as a pass. The positive half is a
# census: every `FLEET-STEP:v1 outcome=<word>` written anywhere in the corpus —
# plugin, docs and the parser's fixtures — must spell one of the three, and the
# census must have found something, or it is a guard over the empty set.
fleet_words=$( grep -rhao 'FLEET-STEP:v1 outcome=[A-Za-z-]*' "$PLUGIN" "$ROOT/docs" "$ROOT/scripts/fixtures" 2>/dev/null \
               | sed 's/.*outcome=//' | sort -u )
if [ -z "$fleet_words" ]; then
  fail 'the FLEET-STEP outcome census found verdict lines to check (positive control)' \
       'no `FLEET-STEP:v1 outcome=` occurrence anywhere under plugins/, docs/ or scripts/fixtures/' \
       'a vocabulary census over zero verdict lines passes whatever the vocabulary is.'
else
  pass 'the FLEET-STEP outcome census found verdict lines to check (positive control)'
  bad_words=
  for w in $fleet_words; do
    case $w in success|gate-red|blocked-on) ;; *) bad_words="$bad_words $w" ;; esac
  done
  if [ -z "$bad_words" ]; then
    pass 'every FLEET-STEP verdict spells success / gate-red / blocked-on and nothing else (GH-429-F3)'
  else
    fail 'every FLEET-STEP verdict spells success / gate-red / blocked-on and nothing else (GH-429-F3)' \
         "outcome word(s) outside the three:$bad_words" \
         'the reader of the line (verdict.ts OUTCOMES) is a three-value table; a fourth word is `infra unknown-outcome`.'
  fi
fi
# The negative half: the rejected word appears NOWHERE outside the design that
# rejected it. Positive-controlled against that design first — a needle that
# matches nothing would make this a guard over the empty set too, and the word
# genuinely does occur there (the F3 rejected option and its evidence line).
# `docs/prs/GH-429/` is excluded as a whole rather than design.md alone: the
# design's map.json / map.html are one generated artifact set with it, carrying
# the same rejected-option label, and no tick reads any of the three.
if grep -qF 'outcome=yield' "$ROOT/docs/prs/GH-429/design.md"; then
  pass 'the rejected outcome word is spelled in the design that rejected it (positive control)'
else
  fail 'the rejected outcome word is spelled in the design that rejected it (positive control)' \
       'no `outcome=yield` in docs/prs/GH-429/design.md' \
       'if the needle matches nothing, the census below is a guard over the empty set.'
fi
yield_word=$( grep -ralF 'outcome=yield' "$PLUGIN" "$ROOT/docs" 2>/dev/null \
              | grep -v '^'"$ROOT"'/docs/prs/GH-429/' || true )
if [ -z "$yield_word" ]; then
  pass 'no artifact outside the design that rejected it spells outcome=yield (GH-429-F3)'
else
  fail 'no artifact outside the design that rejected it spells outcome=yield (GH-429-F3)' \
       'the fourth outcome word is spelled in:' \
       $( printf '%s\n' "$yield_word" | sed "s#^$ROOT/##" ) \
       'a fourth outcome word is a vocabulary the three-value reader of the line knows nothing about.'
fi

# --- executed: teardown is gated on `terminal: true`, not on a pushed branch.
# The yield's precondition 1 pushes EVERY started lane's branch, including a
# gate-red lane that is not terminal. If step 7 removes a worktree on "branch is
# pushed" alone, the same tick destroys the tree precondition 1 exists to
# preserve — and the loss is silent, because the branch really is pushed and the
# removal really did succeed. So step 7's own paragraph is extracted and read:
# the removal condition must name `terminal: true`, and the literal Bash call
# must still be there (a condition pinned onto a paragraph that no longer issues
# the command is a guard over nothing). Extraction is positive-controlled first,
# and narrowed to the REMOVAL CONDITION's own sentence rather than the whole
# paragraph: step 7's Done line also spells `terminal: true`, so a needle over
# the paragraph stays green while the condition itself reverts to pushed-alone —
# measured, not supposed: that probe produced zero reds before this narrowing.
awk '/^\*\*7 — Teardown\./{f=1} /^\*\*8 —/{f=0} f' "$START_MULTI_MD" > "$TMP/start-multi-step7.txt"
grep -F 'remove only worktrees' "$TMP/start-multi-step7.txt" > "$TMP/start-multi-step7-cond.txt"
if [ ! -s "$TMP/start-multi-step7.txt" ] || ! grep -qF 'git worktree remove <path>' "$TMP/start-multi-step7.txt" \
   || [ ! -s "$TMP/start-multi-step7-cond.txt" ]; then
  fail 'step 7 is extractable and still issues the literal worktree removal (positive control)' \
       'no `**7 — Teardown.**` section carrying both a `remove only worktrees …` condition and `git worktree remove <path>`' \
       'an empty extraction makes the terminal-condition assertion below pass whatever step 7 says.'
else
  pass 'step 7 is extractable and still issues the literal worktree removal (positive control)'
  if grep -qF 'terminal: true' "$TMP/start-multi-step7-cond.txt"; then
    pass 'step 7 removes a worktree only for a unit at `terminal: true` (GH-429 precondition 1)'
  else
    fail 'step 7 removes a worktree only for a unit at `terminal: true` (GH-429 precondition 1)' \
         "step 7's removal condition reads: $( cat "$TMP/start-multi-step7-cond.txt" )" \
         'expected the condition to require `terminal: true`; a pushed-branch-alone condition tears down the' \
         'gate-red lane the yield just pushed, which is the tree the next tick resumes from.'
  fi
fi
# The tick boundary must say the same thing step 7 now says, in the place a
# reader of the yield looks. Two opposite claims about one mechanism in one file
# is what this pins against.
present "$TICK_MD" 'keeps its worktree even though its branch is now pushed' \
  '/start-multi keeps a non-terminal lane'\''s worktree after the yield pushes its branch (GH-429-F1)'

# --- executed: the spend accumulator carries its UNIT, and the ceiling it is
# measured against carries the same one. `spendToDate` is written as an addend by
# a tick that cannot see the previous tick's reasoning (design risk 5, a named
# mitigation): an unlabelled addend lets tick 1 write dollars and tick 2 tokens,
# and the sum is silently meaningless — which is the accumulator failure the risk
# names. Guarded on the extracted run.yaml block, reusing the positive control
# above ($TMP/start-multi-runyaml.txt is non-empty or that control already failed).
if grep -q '^spendToDate:.*USD' "$TMP/start-multi-runyaml.txt" 2>/dev/null; then
  pass 'run.yaml names the unit of the spend addend (USD) (design risk 5)'
else
  fail 'run.yaml names the unit of the spend addend (USD) (design risk 5)' \
       "spendToDate reads: $( grep '^spendToDate:' "$TMP/start-multi-runyaml.txt" 2>/dev/null )" \
       'an addend with no unit sums dollars onto tokens across ticks and reads as a number.'
fi
if grep -q '^waveBudget:.*ceiling:.*USD' "$TMP/start-multi-runyaml.txt" 2>/dev/null; then
  pass 'run.yaml states the spend ceiling in the same unit as the addend (USD) (design risk 5)'
else
  fail 'run.yaml states the spend ceiling in the same unit as the addend (USD) (design risk 5)' \
       "waveBudget reads: $( grep '^waveBudget:' "$TMP/start-multi-runyaml.txt" 2>/dev/null )" \
       'the cost stop compares spendToDate against this ceiling; two units make the comparison a coin flip.'
fi

printf '\nSeam J — /design-multi ends at the A/B and B/C phase boundaries\n\n'
# ---------------------------------------------------------------------------
#
# GH-429-F5. `/design-multi` was one context for three phases; it is now three
# ticks, ending at the A/B and the B/C boundary and reopening cold against the
# run dir. Presence oracle, for Seam I's reason one command over: the boundary is
# prose, and the failure it prevents is a DELETION. Each half fails silently on
# its own, so each gets its own assertion and never one over the paragraph:
#
#   - an end sentence dropped: the phase runs on into the next one and the
#     context is a session again — nothing is red, it is just long;
#   - a restart source dropped: the next phase opens cold with nothing named to
#     read back, so it re-derives from its own memory, which is empty;
#   - "the human opens Phase B" dropped: a driver opens a sitting nobody is
#     sitting in, and every fork is then taken on its recommendation;
#   - the derivation dropped: a `phase:` key appears, and a stale pointer becomes
#     a second answer to a question `units[].step` already answers.
SERIAL_MD="$PLUGIN/reference/start-multi-serial.md"

# --- the two boundaries, each named as a session end in its own sentence. Two
# needles, deliberately not one over both: a single pin over "ends its context
# twice" stays green while either boundary's own instruction is deleted, and the
# A/B one is this slice's probe.
present "$PHASE_MD" 'Step 3'\''s collect is the A/B boundary: print the A/B verdict and **end your context**' \
  '/design-multi ends its context at the A/B boundary (GH-429-F5)'
present "$DESIGN_MULTI_MD" 'the B/C boundary ends this context the same way' \
  '/design-multi ends its context at the B/C boundary, the same kind of end (GH-429-F5)'

# --- each phase names the ON-DISK source it restarts from. Separate pins per
# phase: the whole point of ending is that the next phase reads its input back,
# and a phase with no named source reconstructs from a memory it does not have.
present "$PHASE_MD" 'Phase B opens cold and restarts from `<run>/units/`, which is its primary source' \
  'Phase B restarts cold from <run>/units/, named as its primary source (GH-429-F5 walk 1)'
present "$PHASE_MD" 'Phase C opens cold and restarts from `<run>/subjects/` and `<run>/answers/`' \
  'Phase C restarts cold from <run>/subjects/ and <run>/answers/ (GH-429-F5)'
# The restart claim above is only TRUE if the answers are already on disk when
# the context ends. Its own pin, narrowed to the obligation's own clause (the
# shape and the deadline) and not to the sentence's subject: Step 5.2, which
# reads those rows, sits inside Step 5 — Phase C, so without this clause a
# terminal answer is written AFTER the boundary and the restart source is empty
# for exactly the answers only the sitting saw.
present "$PHASE_MD" 'in the shape Step 5.2 reads, `map: <S>` included — **before** this context ends' \
  'terminal answers are written to <run>/answers/ in Step 5.2'\''s shape BEFORE the B/C context ends (GH-429-F5)'
# The half-answered sitting (walk 2): the answers come out of the artifact db,
# not out of a session that ended. Pinned on the read_db readback rather than on
# the directory, because the directory is also where a remembered answer would
# be written — the source is what is being asserted.
present "$PHASE_MD" 'reads the owner'\''s answers back with `read_db` over the `answers` collection, never from any surviving session state' \
  'a fresh Phase B reads the owner'\''s answers back with read_db, not from session state (GH-429-F5 walk 2)'

# --- the human opens Phase B, and the mechanism that makes that more than a
# request. Two pins: the rule, and the token a driver actually reads. The rule
# alone is green on a design-multi that says "the human opens Phase B" and then
# prints a verdict any driver ticks again on.
present "$PHASE_MD" 'The owner opens Phase B by hand, and no driver ever does' \
  'Phase B is opened by the human, never by a driver (GH-429-F5, option C rejected)'
present "$DESIGN_MULTI_MD" 'blockedOn=awaiting-owner-sitting' \
  'the A/B verdict stops a driver rather than inviting it to tick again (GH-429-F5)'

# --- F4 one command over: the phase is DERIVED from units[].step.
present "$DESIGN_MULTI_MD" 'The phase is read from `units[].step` and never stored' \
  '/design-multi derives the phase from units[].step (GH-429-F4)'

# --- executed: the structural census. NO state-file block anywhere in the plugin
# gains a `phase:` key. Both halves, because either alone reads as a pass: the
# census must have found the blocks (an extraction that found none passes the
# absence assertion whatever the files say), and the needle must be able to fire
# (a `phase:` that the grep cannot see passes too). Comment lines are stripped
# first: a fenced block's `# step: pending|drafting|...` comment is documentation
# of the enum, not a key, and the prohibition itself is written as `phase:` in
# start-multi's precondition 4 prose.
find "$PLUGIN" -name '*.md' -print0 \
  | xargs -0 awk '/^```ya?ml/{f=1; next} f&&/^```/{f=0; next} f' \
  > "$TMP/plugin-state-blocks-raw.txt"
sed 's/#.*$//' "$TMP/plugin-state-blocks-raw.txt" > "$TMP/plugin-state-blocks.txt"
blocks=$( grep -c 'runId:\|work_item:\|unitId:\|slices:\|id:' "$TMP/plugin-state-blocks.txt" || true )
if [ ! -s "$TMP/plugin-state-blocks.txt" ] || [ "$blocks" -lt 5 ]; then
  fail 'the plugin'\''s fenced state-file blocks are extractable (positive control)' \
       "extracted $(wc -l < "$TMP/plugin-state-blocks.txt" 2>/dev/null) line(s), $blocks key-bearing" \
       'an empty extraction makes the phase-key census below pass whatever the state files say.'
else
  pass 'the plugin'\''s fenced state-file blocks are extractable (positive control)'
  # The needle's own positive control: injected into a copy, it must fire.
  { cat "$TMP/plugin-state-blocks.txt"; echo 'phase: B'; } > "$TMP/plugin-state-blocks-mutant.txt"
  if grep -q '^ *phase:' "$TMP/plugin-state-blocks-mutant.txt"; then
    pass 'the phase-key needle fires on a block that carries one (positive control)'
  else
    fail 'the phase-key needle fires on a block that carries one (positive control)' \
         'an injected `phase: B` line was not matched' \
         'a census whose needle cannot match is a guard over nothing.'
  fi
  # The negative half, which is the assertion.
  phase_keys=$( grep -n '^ *phase:' "$TMP/plugin-state-blocks.txt" || true )
  if [ -z "$phase_keys" ]; then
    pass 'no state-file block in the plugin carries a `phase:` key — it is derived from units[].step (GH-429-F4)'
  else
    fail 'no state-file block in the plugin carries a `phase:` key — it is derived from units[].step (GH-429-F4)' \
         "stored phase key(s): $phase_keys" \
         'a stored phase is a second and staler answer to a question units[].step already answers.'
  fi
  # And the census's own subject: the enum the derivation reads must still be
  # there, or the derivation sentence points at nothing.
  # Read from the RAW extraction, not the comment-stripped one: design-multi
  # documents the enum in the block's own trailing comment, which is exactly the
  # line the census above has to strip in order not to read it as a key.
  if grep -q 'pending | drafting | critiqued | resolved | written | done' "$TMP/plugin-state-blocks-raw.txt" \
     || grep -q 'pending|drafting|critiqued|resolved|written|done' "$TMP/plugin-state-blocks-raw.txt"; then
    pass 'the units[].step enum the phase is derived from is still in a state-file block (GH-429-F4)'
  else
    fail 'the units[].step enum the phase is derived from is still in a state-file block (GH-429-F4)' \
         "design-multi step: line(s): $( grep -n 'step:' "$TMP/plugin-state-blocks-raw.txt" | head -3 | tr '\n' ' ' )" \
         'the derivation reads this enum; without it the phase is derived from nothing.'
  fi
fi

# --- the negative half of the design's Unspecified seams: NOTHING licenses a
# /merge-multi yield by analogy. Positive half first (the refusal is written
# down), then the census over the corpus: no merge-multi artifact may spell a
# tick/yield boundary of its own.
present "$DESIGN_MULTI_MD" 'nothing here licenses a `/merge-multi` yield by analogy' \
  'the phase boundary refuses to generalise itself to /merge-multi (design Unspecified seams)'
merge_yield=$( grep -n 'FLEET-STEP\|tick boundary\|phase boundary\|end your context' \
               "$PLUGIN/commands/merge-multi.md" || true )
if [ -z "$merge_yield" ]; then
  pass '/merge-multi invents no yield boundary of its own (design Unspecified seams)'
else
  fail '/merge-multi invents no yield boundary of its own (design Unspecified seams)' \
       "merge-multi.md now carries: $merge_yield" \
       'the design states plainly that nothing in it licenses a merge-multi yield by analogy.'
fi

# --- `--serial` answers the question in its OWN words (design Unspecified
# seams: it must either yield on the same boundary or say that it never does).
# Pinned in reference/start-multi-serial.md, not in start-multi.md: the reference
# file is what the serial path reads, and a rule stated only in the parallel
# command is one the serial reader never sees.
present "$SERIAL_MD" '`--serial` never yields' \
  '--serial states in its own words that it does not yield (design Unspecified seams)'
# ...and the parallel command, which used to record the question as OPEN, must
# now record it as ANSWERED and point at the file that answers it. Pinned
# because two opposite status claims about one mechanism shipping in one branch
# is exactly the drift a reader resolves by believing the wrong one.
present "$TICK_MD" 'whether a serialised run yields on this boundary **is decided there, and the answer is never**' \
  'start-multi records the --serial yield question as decided, in start-multi-serial.md (GH-429-F5)'
# And the tick stamp it must therefore write, which is behaviourally constant
# here precisely BECAUSE it never yields — unstamped rows are addressable by no
# tick, so "always 1" has to be written down rather than left implied.
present "$SERIAL_MD" 'stamp every row `tick: 1`' \
  '--serial stamps its agents.yaml rows tick: 1 (slice 3 carry-over)'

# ---------------------------------------------------------------------------
printf '\nSeam K — ADR-013 records the tick, and attribution is stated per tick\n\n'
# ---------------------------------------------------------------------------
#
# GH-429 slice 5. Two artifacts, and the failure mode of each is different.
#
# ADR-013 is the decision record: it must exist, follow the ADR-004/ADR-012
# shape, and carry the two things the design reserved it for — the
# projection/accumulator split (the rule that makes a resumed tick safe) and the
# CORRECTED reason a yield is not a fourth outcome word. The correction is the
# part worth a test: the issue attributed the blocker to a `step=` enum, and an
# ADR that repeats a mechanism which does not exist sends every future reader to
# look for it. So the pin is on the sentence that denies the enum, not on the
# words "three outcomes", which a wrong version of the record would also carry.
#
# `run-report.md` is the measurement instrument, and it is the design's
# GATE-LESS seam: with N ticks per run, nothing goes red when the attribution is
# wrong — the numbers are simply mis-attributed. A presence oracle is what is
# available, so the per-tick wording is pinned, and the retired claim's ABSENCE
# is pinned separately, because a file can gain the new sentence while keeping
# the old one and read as two opposite rules to whichever the reader hits first.

# The record exists and is shaped like its siblings: an H1 title sentence and a
# `## Status` section (ADR-004 and ADR-012 both end on one). Positive control
# FIRST — every assertion below this point would pass vacuously on a file that
# is missing or empty, and `present` on an absent file reports "literal not
# found", which reads like a wording drift rather than a missing record.
if [ ! -s "$ADR_013_MD" ]; then
  fail 'docs/adr/ADR-013 exists and is non-empty (positive control)' \
       "no ${ADR_013_MD#"$ROOT"/}" \
       'ADR-013 is the number this work reserved; the design defers its content to this slice.'
else
  pass 'docs/adr/ADR-013 exists and is non-empty (positive control)'
  present "$ADR_013_MD" '# A fleet orchestrator is a re-dispatchable tick, not a session' \
    'ADR-013 states the decision in its H1, as ADR-004 and ADR-012 do'
  present "$ADR_013_MD" '## Status' \
    'ADR-013 carries the Status section every accepted ADR here ends on'

  # The projection/accumulator split (GH-429-F4 + design risk 5). Three pins,
  # because the split has three halves that fail separately: a derived
  # projection, a stored policy input, and a stored ACCUMULATOR — which F4's
  # "derive everything but waveBudget" does not reach, and which is the half a
  # summary of this ADR would drop.
  present "$ADR_013_MD" 'Projections are derived, every tick' \
    'ADR-013 states that wave progress and phase are derived on every tick (GH-429-F4)'
  present "$ADR_013_MD" '`waveBudget` is a **policy input**' \
    'ADR-013 names waveBudget the one stored policy input (GH-429-F4)'
  present "$ADR_013_MD" '`spendToDate` is an **accumulator**' \
    'ADR-013 names cumulative spend an accumulator, not a projection (design risk 5)'
  present "$ADR_013_MD" 'a `wavesDone:` or `phase:` key there is a second, staler answer' \
    'ADR-013 carries the negative half: no stored wave or phase pointer (GH-429-F4)'

  # The corrected verdict-grammar constraint (GH-429-F3). The enum denial is the
  # whole point of re-deriving it, so it is pinned as its own sentence.
  present "$ADR_013_MD" 'The `OUTCOMES` table is exactly three values' \
    'ADR-013 names the three-value OUTCOMES table as the first constraint (GH-429-F3)'
  present "$ADR_013_MD" 'takes an `expectedStep`' \
    'ADR-013 names the scheduler'\''s expectedStep lease as the second constraint (GH-429-F3)'
  present "$ADR_013_MD" '**There is no `step=` enum anywhere.**' \
    'ADR-013 says explicitly that no step= enum exists — the correction the issue got wrong'
fi

# ---------------------------------------------------------------------------
printf '\nADR-014 — the machine-read line, and the ADR-003 exception it needs\n\n'
# ---------------------------------------------------------------------------
# XL-62 taught `map-tree.py` to emit a column-0 `resolved_by:` line that a
# program in ANOTHER repository reads. The key and its vocabulary are that
# consumer's, not this plugin's, so the renderer now knows a consumer's grammar
# term — the shape ADR-003 exists to keep out of the base flow plugin.
#
# The decision was to hardcode it and WRITE THE COUPLING DOWN. That makes the
# record itself load-bearing: if the paragraph is lost in a tidy-up, what
# remains is a store-agnostic plugin with an unexplained consumer term in it,
# and the next reader's only options are to rip it out or to assume someone
# checked. Deletion is what a presence oracle catches, so each of the four
# clauses the design fixed is pinned as its own literal.
if [ ! -s "$ADR_014_MD" ]; then
  fail 'docs/adr/ADR-014 exists and is non-empty (positive control)' \
       "no ${ADR_014_MD#"$ROOT"/}" \
       'every ADR-014 assertion below passes vacuously on a missing file, and `present` would report it as wording drift.'
else
  pass 'docs/adr/ADR-014 exists and is non-empty (positive control)'
  present "$ADR_014_MD" '# The md projection carries one machine-read line per decided fork' \
    'ADR-014 states the decision in its H1, as its siblings do'
  present "$ADR_014_MD" '## Status' \
    'ADR-014 carries the Status section every accepted ADR here ends on'

  # Clause (a) — the projection rule slice 1 obeyed. Two pins: the line exists
  # per decided fork, and its VALUE has one source. The value half fails
  # separately, and it is the half a summary drops.
  present "$ADR_014_MD" '**The md projection carries one machine-read line per decided fork.**' \
    'ADR-014 records the one-line-per-decided-fork rule (XL-62 clause a)'
  present "$ADR_014_MD" '**The value is `status.resolvedBy` verbatim where the map carries it, and the `status.source` fallback otherwise.**' \
    'ADR-014 records that the value is status.resolvedBy verbatim, else the source fallback (XL-62 clause a)'

  # Clause (b) — the generation rule. `GEN` is what keeps an already-committed
  # region rendered under the old shape from reading as `tampered`, so a render
  # that changes the machine-read surface without bumping it is a silent
  # false-tamper across every existing design.md.
  present "$ADR_014_MD" '**Any render change that adds or removes a machine-read line bumps `GEN`.**' \
    'ADR-014 records that adding or removing a machine-read line bumps GEN (XL-62 clause b)'

  # Clause (c) — THE EXCEPTION, and the probe for this slice. Three facts in
  # one sentence each: the file, the hardcoded key, and ADR-003 as the rule
  # being excepted. Pinned as two literals so that losing the "accepted, named
  # exception" verdict fails even if the descriptive half survives.
  present "$ADR_014_MD" '**`map-tree.py` hardcodes the key `resolved_by:` and the five-value vocabulary around it, and that key and vocabulary are defined by a consumer outside this plugin.**' \
    'ADR-014 names map-tree.py and the hardcoded resolved_by: key (XL-62 clause c)'
  present "$ADR_014_MD" '**This is an accepted, named exception to ADR-003, not an oversight.**' \
    'ADR-014 names ADR-003 as the rule this excepts, accepted rather than overlooked (XL-62 clause c)'
  present "$ADR_014_MD" '**No coupling guard covers this file.**' \
    'ADR-014 records that no coupling guard covers map-tree.py (XL-62 clause c)'

  # Clause (d) — the trigger. The rejected host-configured option is DEFERRED,
  # not abandoned, and the trigger is a checkable fact (a second consumer
  # exists) rather than a judgement anyone can defer indefinitely.
  present "$ADR_014_MD" '**A second consumer repo wanting a different key or a different vocabulary is the named trigger to make this host-configured instead.**' \
    'ADR-014 names a second consumer repo as the trigger to make this host-configured (XL-62 clause d)'
fi

# --- STRUCTURAL: ADR-014's central factual claim, checked against the tree.
#
# The ADR says the coupling guard is silent on `map-tree.py` BY CONSTRUCTION —
# it never looked, rather than looked and passed. That is a claim about
# COUPLING_SEAM_FILES above, and a claim in prose about a table twenty lines up
# is exactly the kind that quietly stops being true. So it is executed: the
# rows the coupling loop actually reconciled are searched for map-tree.py, and
# finding it fails. If someone adds map-tree.py to that table the guard starts
# covering the file, the ADR's paragraph becomes false, and this assertion is
# what says so instead of leaving the record to rot silently.
#
# Positive control first: the same grep over the same rows MUST find a file
# that IS in the table. Without it a truncated, renamed or mis-parsed row file
# makes the negative pass by matching nothing, which is the reassuring shape.
if grep -qF 'design.md' "$TMP/coupling-seam-files"; then
  pass 'the coupling-table rows are searchable (positive control for the absence below)'
else
  fail 'the coupling-table rows are searchable (positive control for the absence below)' \
       'design.md is a known row and was not found: the absence assertion below would match nothing and pass.'
fi
coupling_map_tree=$( grep -F 'map-tree.py' "$TMP/coupling-seam-files" || true )
if [ -z "$coupling_map_tree" ]; then
  pass '[ADR-014] the coupling table does NOT cover map-tree.py — the exception ADR-014 records is real'
else
  fail '[ADR-014] the coupling table does NOT cover map-tree.py — the exception ADR-014 records is real' \
       'COUPLING_SEAM_FILES now lists:' $( printf '%s\n' "$coupling_map_tree" ) \
       'map-tree.py is now covered, so ADR-014'\''s "no coupling guard covers this file" is false and the ADR must be revisited.'
fi

# --- run-report.md: the per-tick window wording. The probe for this slice is
# deleting the N-disjoint-windows sentence, so it is pinned on its own and not
# as part of a paragraph.
present "$RUN_REPORT_MD" '`--fleet --all`'\''s orchestrator-only time is N disjoint windows' \
  'run-report states that a ticking run'\''s orchestrator time is N disjoint windows'
present "$RUN_REPORT_MD" 'an approximation, labelled as one' \
  'run-report labels the orchestrator-only figure an approximation where it is one'
# The two lifetimes of agents.yaml, which is the half a reader needs to know is
# not a bug: addressing may only use this tick's rows (an agentId does not
# outlive its session) while attribution must use every tick's.
present "$RUN_REPORT_MD" 'read per tick for addressing, across every tick for attribution' \
  'run-report states agents.yaml'\''s two lifetimes: per tick to address, across ticks to attribute'

# --- STRUCTURAL: the retired claim is gone everywhere it was a live rule, not
# just from the line this slice rewrote.
#
# The retired claim is that a fleet unit's records carry ONE orchestrator's
# branch as an invariant of the run. Census of `carry|carries the orchestrator's
# branch` under plugins/ at this slice's base (88d798d), read with
# /usr/bin/grep -rn:
#
#   commands/run-report.md:32      the live rule — RETIRED here
#   LEDGER.md:1711, LEDGER.md:1714 the recorded incident, verbatim
#   scripts/run-metrics.mjs:369,486 two docstrings in the implementation
#
# and one near-miss inspected and left alone: `agents/provisioner.md:108` says a
# lane's transcript "is stamped with the orchestrator's branch", which is a
# per-tick fact that stays true and does not match the pattern.
#
# Two exclusions, both by full path and both for a stated reason:
#   - LEDGER.md carries EVIDENCE, not rules (ADR-012). Rewriting an entry to
#     match a later change falsifies the record — the same reasoning the
#     ADR-003 exclusion above gives.
#   - scripts/run-metrics.mjs is out of this slice's scope by instruction; the
#     `--fleet` reader's own docstrings are a code change, not a prose one.
# A third file gaining the sentence is what this guard is for.
#
# `-a` is mandatory, not tidy: run-metrics.mjs is classified BINARY (`file` says
# "binary data"), ugrep matches nothing in it and BSD/GNU grep match two lines,
# so without `-a` the guard's reach is a property of whose grep is on PATH.
#
# The traversal is pinned by a LIVE positive control rather than a planted
# fixture: the unexcluded census must still find LEDGER.md, which proves the walk
# reached the tree and the pattern matches real prose. A pattern that matched
# nothing anywhere would otherwise make the absence assertion pass by walking
# past everything.
retired_re="carr(y|ies) the orchestrator's branch"
census=$( grep -ralE "$retired_re" "$PLUGIN" 2>/dev/null | sed "s#^$ROOT/##" | sort || true )
if printf '%s\n' "$census" | grep -q 'LEDGER\.md$'; then
  pass 'the retired-claim census reaches the tree and matches real prose (positive control)'
else
  fail 'the retired-claim census reaches the tree and matches real prose (positive control)' \
       "census: $( printf '%s' "$census" | tr '\n' ' ' )" \
       'LEDGER.md records the claim verbatim, so a census that misses it is matching nothing.'
fi
live=$( printf '%s\n' "$census" \
        | grep -v '^plugins/bett3r-ai-workflow/LEDGER\.md$' \
        | grep -v '^plugins/bett3r-ai-workflow/scripts/run-metrics\.mjs$' \
        | grep -v '^$' || true )
if [ -z "$live" ]; then
  pass 'no live artifact under plugins/ still carries the one-orchestrator-branch invariant (GH-429 risk 1)'
else
  fail 'no live artifact under plugins/ still carries the one-orchestrator-branch invariant (GH-429 risk 1)' \
       "still claimed in:" $( printf '%s\n' "$live" ) \
       'a run has N orchestrator ticks; a rule that says one mis-attributes every fleet report and nothing goes red.'
fi

# ---------------------------------------------------------------------------
printf '\nESAS-304 — the design ends in the scaffold commit\n\n'
# ---------------------------------------------------------------------------
# `/design` Step 4b drives `scaffold-commit` (prepare, the placing agent,
# finish) after the docs commit; a fleet makes the one scaffold commit on
# int/<run-id> in /start-multi step 0, with the asked blocks surfaced by a
# /design-multi Step 3.5 dry-run while the owner is in the sitting. The launcher
# itself is executed by scripts/test-scaffold-commit.sh; what is pinned here is
# the command text that calls it, since deletion is what a presence oracle
# catches. Step 4b's own needles and its order live in test-work-docs-path.sh's
# Step 4 loop, beside the docs commit they follow.

# position <file> <literal> — the offset of the literal in the whitespace-
# normalised file, 0 when absent; an ordering check compares two of these.
position(){
  needle=$( printf '%s' "$2" | tr '\n' ' ' | tr -s ' ' )
  NEEDLE=$needle awk 'BEGIN{RS="\001"} { print index($0, ENVIRON["NEEDLE"]) ; exit }' "$( norm "$1" )"
}
# in_order <description> <file> <literal>… — every literal present, each after the one before.
in_order(){
  d=$1 f=$2; shift 2
  prev=0 seen=
  for lit in "$@"; do
    at=$( position "$f" "$lit" )
    seen="$seen $at"
    if [ "${at:-0}" -eq 0 ] || [ "$at" -le "$prev" ]; then
      fail "$d" "offsets in ${f#"$ROOT"/} (0 = absent):$seen" "  at: $lit"
      return
    fi
    prev=$at
  done
  pass "$d"
}

# /design: the step, its gate-red verdict, the generated section, the fleet skip.
present "$DESIGN_MD" '## Step 4b — The scaffold commit' \
  '/design has a Step 4b, the scaffold commit'
in_order '/design names Step 4b after the docs commit' "$DESIGN_MD" \
  'git commit -m "docs(<id>): design"' '## Step 4b — The scaffold commit'
present "$DESIGN_MD" 'Placement never covers registration' \
  '/design Step 4b states that placement never covers registration'
present "$DESIGN_MD" '`outcome=gate-red` when Step 4b'\''s `finish` ended `gate-red`' \
  '/design'\''s verdict gains gate-red, for a red scaffold commit'
present "$DESIGN_MD" 'Where `.work/lane.yaml` carries `scaffoldReport:`' \
  '/design Step 4b defers to the fleet'\''s one scaffold commit in a lane'
present "$DESIGN_MD" '**Scaffold**: written in Step 4b from the draft report; finish'\''s counts govern' \
  'design.md gains a Scaffold section, written from the draft report, finish'\''s counts governing'
# Zero forks (P1) and the tier rule, stated and not enforced.
present "$DESIGN_MD" 'Every pass writes `grounded: true`' \
  '/design always writes a grounded map'
present "$DESIGN_MD" 'its region reads `Nothing to decide.`' \
  'a zero-fork /design says Nothing to decide'
present "$DESIGN_MD" '**The tier rule, stated and not enforced.**' \
  'the map gate states the tier rule, and that it is not enforced'
present "$DESIGN_MD" 'a design on an eventstorming board also gets an impact map; a design with decisions only gets a decision tree; a design with nothing to decide gets no map, the session still exists, and the flow continues' \
  'the tier rule names all three tiers'
present "$DESIGN_MD" 'design-map export-examples <path>/map.json --from' \
  '/design Step 4.1 carries the agreed examples into the committed map'

# /design-multi: the pre-sitting dry-run and the projection's export.
present "$DESIGN_MULTI_MD" '## Step 3.5 — Scaffold dry-run' \
  '/design-multi has a Step 3.5 scaffold dry-run'
in_order '/design-multi runs the dry-run before the sitting' "$DESIGN_MULTI_MD" \
  '## Step 3.5 — Scaffold dry-run' '## Step 4 — Phase B: the one sitting'
present "$DESIGN_MULTI_MD" 'Each asked block, of either kind, becomes a sitting fork in its unit' \
  '/design-multi: an asked block becomes a sitting fork'
# Step 3.5 is ONE dry-run over the shared design, its maps repeated, its blocks
# deduplicated and attributed by node, counting asked as scaffold-commit does.
present "$DESIGN_MULTI_MD" 'run the declared scaffolder **once for the whole fleet**, without `--write`' \
  '/design-multi Step 3.5 is one dry-run for the fleet, never written (without --write)'
present "$DESIGN_MULTI_MD" 'one `--map` per unit map on disk, in unit order' \
  '/design-multi Step 3.5 repeats --map, one per unit map'
present "$DESIGN_MULTI_MD" 'Read its blocks **deduplicated by node and attributed by node**' \
  '/design-multi Step 3.5 deduplicates and attributes the blocks by node'
present "$DESIGN_MULTI_MD" 'every `skipped[]` entry whose reason is `blocked` or `error`, unless every one of its decision codes is `no-template`' \
  '/design-multi Step 3.5 counts a blocked or errored skipped[] entry (not all no-template) as asked, as classify() does'
present "$DESIGN_MULTI_MD" 'every `scenarioTests[]` entry whose `outcome` is `decision`' \
  '/design-multi Step 3.5 counts a scenario test needing a decision as asked, as scaffold-commit classify() does'
present "$DESIGN_MULTI_MD" 'design-map export-examples <run>/units/<id>.map.json --from' \
  '/design-multi Phase C'\''s projection runs export-examples'

# /start-multi: one commit on int/<run-id>, before the base gate (scenario
# "Shared design commits once").
START_MULTI_MD="$PLUGIN/commands/start-multi.md"
in_order '/start-multi step 0: prepare, the placing agent, finish on int/<run-id>, then baseGate' "$START_MULTI_MD" \
  'make the fleet'\''s one scaffold commit on `int/<run-id>`' \
  'scaffold-commit prepare --item <run-id>' 'the placing agent' 'scaffold-commit finish --item <run-id>' \
  'record it as `baseGate`'
present "$START_MULTI_MD" 'into its lane brief as `scaffoldReport:`' \
  '/start-multi: the lane brief gains scaffoldReport'
# Block (Fleet, owner answer B): lane graph snapshots come after the scaffold
# commit (for ESAS-300). Step 0 re-extracts in <scaffold-wt> after finish and
# writes <runDir>/scaffold-design/ keyed to the scaffold commit; the provisioner
# snapshots from there, not from the main checkout at BASE.
in_order '/start-multi step 0: after the scaffold commit, re-extract and write <runDir>/scaffold-design/' "$START_MULTI_MD" \
  'scaffold-commit finish --item <run-id>' 'Lane graph snapshots come after this commit (for ESAS-300)' \
  'run the declared `designTooling.extract` there once more' '<runDir>/scaffold-design/' '`sourceSha:` the scaffold commit'
present "$START_MULTI_MD" 'With no `extract` declared, write no `scaffold-design/` and record why' \
  '/start-multi step 0 writes no post-scaffold snapshot when it cannot re-extract'
present "$PROVISIONER_MD" '**After a fleet scaffold commit, the snapshot comes from the run dir.**' \
  'provisioner step 6 snapshots from <runDir>/scaffold-design/ after a fleet scaffold commit (ESAS-300)'
present "$PROVISIONER_MD" 'when that `manifest.yaml`'"'"'s `sourceSha` is this worktree'"'"'s `HEAD` as cut (`git -C <worktree> rev-parse HEAD`' \
  'provisioner step 6 copies the post-scaffold snapshot only when its sourceSha is the lane base'
present "$START_MULTI_MD" '`--map` is repeatable' \
  '/start-multi names --map as repeatable (ESAS-297)'
present "$START_MULTI_MD" 'one `--map <runDir>/units/<id>.map.json` per unit projection on disk' \
  '/start-multi step 0 passes one --map per unit projection'
present "$START_MULTI_MD" 'records each map (repo-relative when it lies inside the repo, else as given) and its digest under `inputs.maps[]`' \
  '/start-multi step 0 says the report records each map, repo-relative inside the repo, and its digest'
# The provisioner's input list requires the scaffold report path ("Anything
# missing: ask"), so the step 2 dispatch list must hand it over: read from the
# dispatch sentence alone, since step 0 names the report path too.
grep -F 'Then dispatch the [`provisioner`]' "$START_MULTI_MD" > "$TMP/start-multi-dispatch.txt"
present "$TMP/start-multi-dispatch.txt" 'and the scaffold report path step 0'\''s finish wrote on `int/<run-id>`, or that step 0 made no scaffold commit and why' \
  '/start-multi step 2 dispatches the provisioner with the scaffold report path, or why there is none (ESAS-304)'
present "$PROVISIONER_MD" 'the path of the fleet'\''s scaffold report when `/start-multi` step 0 made the fleet'\''s scaffold commit' \
  'the provisioner'\''s input list names the scaffold report path the dispatch hands it (ESAS-304)'

# F1: step 0 runs the launcher in a clean checkout on int/<run-id> (the primary
# checkout is typically dirty, and prepare refuses a dirty tree) and carries the
# design layer into that checkout's .blueprint/: a worktree holds none, so the
# default would skip. R1: both verbs read the DEFAULTS, because finish's extract
# rewrites .blueprint/graph.json and a --graph named elsewhere stays stale
# (scripts/test-scaffold-commit.sh "fleet step 0" is the behavioural oracle).
present "$START_MULTI_MD" 'It runs in a clean worktree checked out on `int/<run-id>`' \
  '/start-multi step 0 runs the scaffold commit in a clean checkout on int/<run-id>'
present "$START_MULTI_MD" '`design.json` and `graph.json` to `<scaffold-wt>/.blueprint/`' \
  '/start-multi step 0 carries the design layer into <scaffold-wt>/.blueprint/'
present "$START_MULTI_MD" '`scaffold-commit prepare --item <run-id> --repo <scaffold-wt>` on the launcher'\''s default `--design` and `--graph`' \
  '/start-multi step 0 runs prepare on the default --design/--graph'
present "$START_MULTI_MD" 'with the same `--repo`, again on the defaults' \
  '/start-multi step 0 runs finish on the defaults too'
hits=$( grep -nE -- '--(design|graph) \.work/design-snapshot|<scaffold-wt>/\.work/design-snapshot' "$START_MULTI_MD" || true )
if [ -z "$hits" ]; then
  pass '[STRUCTURAL] /start-multi step 0 names no .work/design-snapshot design layer for the scaffold commit'
else
  fail '[STRUCTURAL] /start-multi step 0 names no .work/design-snapshot design layer for the scaffold commit' "$hits" \
       'finish re-extracts into .blueprint/graph.json; a --graph snapshot is never rewritten, so placement never reads satisfied.'
fi
present "$START_MULTI_MD" '`reason=no-design-layer`' \
  '/start-multi step 0 records a launcher skip for no design layer as the reason there is no scaffold commit'
# F2 (owner decision ESAS-304-F3): a lane never scaffolds. Without a
# scaffoldReport it says so; it does not make its own commit.
present "$TMP/start-multi-dispatch.txt" 'a lane never scaffolds' \
  '/start-multi step 2: a lane never scaffolds, report or not (ESAS-304-F3)'
present "$PROVISIONER_MD" 'its absence as "the fleet made no scaffold commit"' \
  'provisioner: an absent scaffoldReport reads as no fleet scaffold commit, not as a lane commit (ESAS-304-F3)'
for f in "$START_MULTI_MD" "$PROVISIONER_MD" "$DESIGN_MD"; do
  hits=$( grep -nE 'makes (its own scaffold commit|no scaffold commit of its own)' "$f" || true )
  if [ -z "$hits" ]; then
    pass "[STRUCTURAL] ${f#"$PLUGIN"/} does not say a lane without scaffoldReport makes its own scaffold commit"
  else
    fail "[STRUCTURAL] ${f#"$PLUGIN"/} does not say a lane without scaffoldReport makes its own scaffold commit" "$hits" \
         'ESAS-304-F3 rejected a per-lane scaffold commit: a fleet lane never scaffolds.'
  fi
done
# F3: the dry-run under-asks too: no agreed scenario is in a unit map before Phase C.
present "$DESIGN_MULTI_MD" 'so it also under-asks. Four kinds of block it cannot see:' \
  '/design-multi Step 3.5 states the under-ask direction'
present "$DESIGN_MULTI_MD" 'The unit maps hold no agreed scenarios until Phase C step 4 projects them' \
  '/design-multi Step 3.5 under-ask 1: scenario tests cannot surface pre-sitting'
present "$DESIGN_MULTI_MD" '**Blocks only `finish`'"'"'s re-run over the placed tree meets.**' \
  '/design-multi Step 3.5 under-ask 2: blocks only finish'"'"'s re-run over the placed tree meets'
present "$DESIGN_MULTI_MD" '**Elements added or changed on the board during the sitting.**' \
  '/design-multi Step 3.5 under-ask 3: elements added on the board during the sitting'
present "$DESIGN_MULTI_MD" '**A base that moves during the sitting.**' \
  '/design-multi Step 3.5 under-ask 4: the base moving during the sitting'
present "$DESIGN_MULTI_MD" 'Each of the four first appears at `/start-multi` step 0, after the owner has left, where it is an escalation' \
  '/design-multi Step 3.5 says where the under-asked blocks surface'
# The escalation sentence at step 0 must be true for every under-ask, so it
# names them rather than claiming every asked block "was due at Step 3.5".
present "$START_MULTI_MD" 'An asked block here is an escalation: either `/design-multi` Step 3.5 should have asked it, or it is one of the four under-asks Step 3.5 names' \
  '/start-multi step 0: an asked block is an escalation, due at Step 3.5 or one of its named under-asks'
for needle in 'a block only `finish`'"'"'s re-run over the placed tree meets' 'an element added or changed on the board during the sitting' 'a base that moved during the sitting'; do
  present "$START_MULTI_MD" "$needle" "/start-multi step 0 names the under-ask: $needle"
done
hits=$( grep -nF 'An asked block was due at `/design-multi` Step 3.5' "$START_MULTI_MD" || true )
if [ -z "$hits" ]; then
  pass '[STRUCTURAL] /start-multi step 0 does not claim every asked block was due at Step 3.5'
else
  fail '[STRUCTURAL] /start-multi step 0 does not claim every asked block was due at Step 3.5' "$hits"
fi
DESIGN_304_MD="$ROOT/docs/prs/ESAS-304/design.md"
if [ -f "$DESIGN_304_MD" ]; then
  present "$DESIGN_304_MD" 'The fleet'"'"'s Step 3.5 dry-run under-asks' 'ESAS-304 design.md Risks names the Step 3.5 under-asks'
  for needle in 'blocks only `finish`'"'"'s re-run over the placed tree meets' 'elements added or changed on the board during the sitting' 'a base that moves during the sitting'; do
    present "$DESIGN_304_MD" "$needle" "ESAS-304 design.md Risks names: $needle"
  done
fi
hits=$( grep -nF 'it can only over-ask' "$DESIGN_MULTI_MD" || true )
if [ -z "$hits" ]; then
  pass '[STRUCTURAL] /design-multi Step 3.5 does not claim the dry-run can only over-ask'
else
  fail '[STRUCTURAL] /design-multi Step 3.5 does not claim the dry-run can only over-ask' "$hits"
fi

# F1 (backfill): /start-multi step 0 reads the main checkout's design.json, so
# /design-multi's canvas teardown must wait for it, and step 0 says when it may run.
present "$DESIGN_MULTI_MD" 'only after `/start-multi` step 0 has made the fleet'"'"'s scaffold commit or recorded why it made none, and has provisioned its last lane' \
  '/design-multi teardown waits for /start-multi step 0 (it reads design.json)'
hits=$( grep -nF 'and only after any unit built in this checkout (`/build`' "$DESIGN_MULTI_MD" || true )
if [ -z "$hits" ]; then
  pass '[STRUCTURAL] /design-multi teardown is not gated on a /build in this checkout alone'
else
  fail '[STRUCTURAL] /design-multi teardown is not gated on a /build in this checkout alone' "$hits" \
       'fleet units build in worktrees, so that condition never holds the teardown back from /start-multi step 0.'
fi
present "$START_MULTI_MD" 'is safe only past this point and once the run'"'"'s last lane is provisioned' \
  '/start-multi step 0 says when /design-multi'"'"'s canvas teardown becomes safe'
in_order '/start-multi step 0: the teardown is cleared only after the scaffold commit' "$START_MULTI_MD" \
  'scaffold-commit finish --item <run-id>' 'canvas teardown (deleting the main checkout'"'"'s `.blueprint/design.json` and siblings) is safe only past this point'

# Backfill (Low): step 0's scaffold worktree carries a .blueprint/, so the
# "holds no .blueprint/" rule is scoped to lane worktrees.
present "$PROVISIONER_MD" 'A lane worktree holds no `.blueprint/`' 'provisioner scopes "holds no .blueprint/" to a lane worktree'
for f in "$PROVISIONER_MD" "$PLUGIN/agents/unit-lane.md" "$START_MULTI_MD"; do
  hits=$( grep -nE '(^|[-.] )(A|Your) worktree holds no `\.blueprint/`' "$f" || true )
  if [ -z "$hits" ]; then
    pass "[STRUCTURAL] ${f#"$PLUGIN"/} states no unscoped \"worktree holds no .blueprint/\""
  else
    fail "[STRUCTURAL] ${f#"$PLUGIN"/} states no unscoped \"worktree holds no .blueprint/\"" "$hits"
  fi
done

# Block (/build Step 3.0): the PV3 skill scaffold-from-design drops "at the
# START of any slice" and its framework default; a report-covered slice runs no scaffolder.
SFD_MD="$ROOT/plugins/bett3r-pv3-ai-skills/skills/scaffold-from-design/SKILL.md"
for gone in 'at the START of any slice' "a PV3 repo's default is"; do
  hits=$( grep -niF -- "$gone" "$SFD_MD" || true )
  if [ -z "$hits" ]; then
    pass "[STRUCTURAL] pv3 scaffold-from-design no longer says: $gone"
  else
    fail "[STRUCTURAL] pv3 scaffold-from-design no longer says: $gone" "$hits"
  fi
done
present "$SFD_MD" 'There is no framework default' 'pv3 scaffold-from-design states there is no framework default'
present "$SFD_MD" 'that no committed scaffold report covers' 'pv3 scaffold-from-design is the fallback for a slice no scaffold report covers'

# --- STRUCTURAL: no command outside design.md and start-multi.md invokes
# `scaffold-commit prepare`: a census over every commands/*.md, so a new step
# is covered without being named here. /start-multi is the fleet orchestrator,
# not a step, and runs it on int/<run-id> by design (ESAS-304-F3).
# Positive control first: the same grep over the files that DO invoke it must
# find it, or a renamed verb makes the absence pass by matching nothing.
for f in "$DESIGN_MD" "$START_MULTI_MD"; do
  if grep -qF 'scaffold-commit prepare' "$f"; then
    pass "the prepare census finds the invocation in ${f#"$PLUGIN"/} (positive control)"
  else
    fail "the prepare census finds the invocation in ${f#"$PLUGIN"/} (positive control)" \
         'the absence assertion below would match nothing and pass.'
  fi
done
censused=0
for f in "$PLUGIN"/commands/*.md; do
  case "$f" in "$DESIGN_MD"|"$START_MULTI_MD") continue ;; esac
  censused=$(( censused + 1 ))
  hits=$( grep -nF 'scaffold-commit prepare' "$f" || true )
  if [ -z "$hits" ]; then
    pass "[STRUCTURAL] ${f#"$PLUGIN"/} does not invoke scaffold-commit prepare"
  else
    fail "[STRUCTURAL] ${f#"$PLUGIN"/} does not invoke scaffold-commit prepare" "$hits" \
         'the scaffold commit is /design'\''s: a later step that prepares one re-asks design questions unattended.'
  fi
done
# Pinned traversal: the glob must reach the per-unit steps the scenario names.
for f in "$START_MD" "$PLAN_MD" "$BUILD_MD" "$VERIFY_BUILD_MD"; do
  case " $( printf '%s ' "$PLUGIN"/commands/*.md ) " in
    *" $f "*) pass "the prepare census reaches ${f#"$PLUGIN"/}" ;;
    *) fail "the prepare census reaches ${f#"$PLUGIN"/}" 'the glob missed a named step: the absence above did not look at it.' ;;
  esac
done
[ "$censused" -ge 4 ] && pass "the prepare census walked $censused command files" \
  || fail 'the prepare census walked at least 4 command files' "walked: $censused"

# ---------------------------------------------------------------------------
printf '\nESAS-304 — downstream reads the scaffold report\n\n'
# ---------------------------------------------------------------------------
# scaffold-commit (slice 1) WRITES <path>/scaffold.json; these steps READ it:
# /build hands the executor the report's entries for the slice's designs: and
# runs no scaffolder, /plan counts the report's files, the verifier refuses a
# pending scenario test, and the census (executed in test-scaffold-commit.sh)
# warns in a fleet lane, blocks a lone unit's /verify-build and /merge-multi.
VERIFIER_MD="$PLUGIN/agents/verifier.md"
MERGE_MULTI_MD="$PLUGIN/commands/merge-multi.md"
EXECUTOR_MD="$PLUGIN/agents/executor.md"

# /build Step 3.0: the report branch first, today's path its permanent fallback.
present "$BUILD_MD" 'With a scaffold report, run no scaffolder' \
  '/build Step 3.0: with a scaffold report, no scaffolder runs'
present "$BUILD_MD" 'the report'\''s entries whose `node` is in the slice'\''s `designs:`' \
  '/build Step 3.0 hands the executor the report entries whose node is in the slice'\''s designs:'
present "$BUILD_MD" 'Without a report, today'\''s path is the permanent fallback' \
  '/build Step 3.0: without a report, today'\''s scaffolder path is the permanent fallback'
in_order '/build Step 3.0 reads the report before the fallback and its skip reasons' "$BUILD_MD" \
  '0. **Scaffold.** With a scaffold report, run no scaffolder' \
  'Without a report, today'\''s path is the permanent fallback' \
  'skip it and say which reason'

# /plan: the report's files are intended files.
present "$PLAN_MD" 'every `manifest[].file` and `placed[].file` whose `node` is in a slice'\''s `designs:` is in that slice'\''s intended files' \
  '/plan adds the scaffold report'\''s files to the slice'\''s intended files'

# Verifier check 4.
# BP-269 D2: pending is `.todo(` or `.skip(`, optionally `.each`, on the title's
# line; `.skipIf(` is a runtime condition and stays a test.
present "$VERIFIER_MD" 'A delivered file that declares a scenario test pending, `.todo(` or `.skip(` (optionally `.each`, as in `.skip.each(`) on a title starting `"<scenarioId>: "`, is RETRY' \
  'verifier check 4 RETRYs a delivered file with .todo( or .skip( (optionally .each) on a "<scenarioId>: " title (BP-269 D2)'
present "$VERIFIER_MD" 'the match keys on the scenario id only' \
  'verifier check 4 keys the pending rule on the scenario id only'
present "$VERIFIER_MD" '`.skipIf(` is a runtime condition, not a pending test' \
  'verifier check 4 keeps .skipIf( implemented (BP-269 D2)'
# BP-269 D9: a pending test the scaffolder created for this slice is RETRY,
# whatever its title; a deliberate skip elsewhere is not refused.
present "$VERIFIER_MD" 'A `.skip(` or `.todo(` test in a file the scaffold report'\''s `created[]` lists for a node in the slice'\''s `designs:` is RETRY' \
  'verifier check 4: a .skip(/.todo( test in a created[] file of a designs: node is RETRY (BP-269 D9)'
present "$VERIFIER_MD" 'a deliberate skip in any other file is not refused by this rule' \
  'verifier check 4: a deliberate skip outside the created[] files is not refused by D9 (BP-269 D9)'
present "$VERIFIER_MD" 'The scaffold report is `<path>/scaffold.json`, or in a fleet lane at the brief'\''s `scaffoldReport:`' \
  'verifier check 4 names where the scaffold report D9 reads lives (BP-269 D9)'
present "$EXECUTOR_MD" 'flip each `.skip(` you satisfy' \
  'executor.md tells the executor to flip each .skip( it satisfies (BP-269 D9)'
present "$EXECUTOR_MD" 'a `.skip(` or `.todo(` test left in a file the report created for a node in your slice'\''s `designs:` is verifier RETRY' \
  'executor.md names the D9 RETRY rule (BP-269 D9)'
present "$VERIFY_BUILD_MD" 'a pending `.todo(` or `.skip(` test counts as none' \
  '/verify-build Step 2a: a pending .todo( or .skip( test counts as none (BP-269 D2)'
present "$MERGE_MULTI_MD" 'a pending `.todo(` or `.skip(` test counting as none' \
  '/merge-multi 2b: a pending .todo( or .skip( test counts as none (BP-269 D2)'
# The base refusal stands: ANY TODO(scaffold) marker in a delivered file. Only a
# marker that names a node is scoped to designs:; one that names none (PV3's bare
# `TODO(scaffold):`, the core's `no subject` case) refuses unscoped, so a
# mechanical test left `it.todo(...)` under `// TODO(scaffold) cmd-happy: ...` is
# never waved through.
present "$VERIFIER_MD" '4. **Scaffolded slice.** No `TODO(scaffold)` marker and no `STILL OWED` block survives in a file the slice delivers.' \
  'verifier check 4 refuses ANY TODO(scaffold) marker in a delivered file (the base clause, unnarrowed)'
present "$VERIFIER_MD" 'A marker that names no node (the PV3 emitters'\'' bare `TODO(scaffold):` or the scaffold core'\''s `no subject` case) refuses the file whatever the slice designs.' \
  'verifier check 4: a marker naming no node (bare TODO(scaffold):, no subject) is unscoped'
present "$VERIFIER_MD" 'Only a marker that names a node, `TODO(scaffold) [<nodeId>]` or the scaffold core'\''s `TODO(scaffold) <key>: subject <nodeId>`, is scoped: it refuses when that node is in the slice'\''s `designs:`' \
  'verifier check 4 scopes only a node-naming marker ([<nodeId>] or the core'\''s subject <id>) to designs:'
# [STRUCTURAL] BP-269: `scaffoldTodo(` names a function nothing defines; no file
# under the plugin names it. Positive control first: the walk finds a planted one.
mkdir -p "$TMP/scaffoldtodo-control/agents"
printf 'no `scaffoldTodo(` call\n' > "$TMP/scaffoldtodo-control/agents/x.md"
if grep -rlF 'scaffoldTodo(' "$TMP/scaffoldtodo-control" >/dev/null; then
  pass 'the scaffoldTodo( walk finds a planted reference (positive control)'
else
  fail 'the scaffoldTodo( walk finds a planted reference (positive control)'
fi
hits=$( grep -rlF 'scaffoldTodo(' "$PLUGIN" || true )
if [ -z "$hits" ]; then
  pass '[STRUCTURAL] no file under plugins/bett3r-ai-workflow names scaffoldTodo( (BP-269)'
else
  fail '[STRUCTURAL] no file under plugins/bett3r-ai-workflow names scaffoldTodo( (BP-269)' "$hits"
fi
# [STRUCTURAL] negative half: `.todo(` is read in check 4 alone, and no sentence
# in verifier.md lets a pending scenario test count as delivered.
todo_lines=$( grep -nF '.todo(' "$VERIFIER_MD" || true )
if [ "$( printf '%s\n' "$todo_lines" | grep -c . )" -eq 1 ] \
   && printf '%s' "$todo_lines" | grep -qE '^[0-9]+:4\. \*\*Scaffolded slice\.\*\*'; then
  pass '[STRUCTURAL] verifier.md reads `.todo(` in check 4 only'
else
  fail '[STRUCTURAL] verifier.md reads `.todo(` in check 4 only' "lines: ${todo_lines:-<none>}"
fi
PENDING_OK='pending[^.]*(counts as|is|are) (delivered|implemented|a test|accepted)'
# Positive control: the absence regex matches the sentence it exists to forbid.
if printf 'a pending scenario test counts as delivered\n' | grep -qiE "$PENDING_OK"; then
  pass 'the pending-as-delivered regex matches a synthesized offending sentence (positive control)'
else
  fail 'the pending-as-delivered regex matches a synthesized offending sentence (positive control)'
fi
hits=$( grep -niE "$PENDING_OK" "$VERIFIER_MD" || true )
if [ -z "$hits" ]; then
  pass '[STRUCTURAL] no check in verifier.md treats a pending scenario test as delivered'
else
  fail '[STRUCTURAL] no check in verifier.md treats a pending scenario test as delivered' "$hits"
fi

# /verify-build Step 2a: the stub census and the scenario census.
present "$VERIFY_BUILD_MD" '## Step 2a — Scaffold census' \
  '/verify-build has a Step 2a scaffold census'
in_order '/verify-build runs the census after the gate and before the review' "$VERIFY_BUILD_MD" \
  '## Step 2 — Run the gate' '## Step 2a — Scaffold census' '## Step 3 — Whole-PR review'
present "$VERIFY_BUILD_MD" 'a stub whose `git hash-object <file>` equals its `blob`' \
  '/verify-build censuses blob-identical stubs against the report'\''s manifest'
present "$VERIFY_BUILD_MD" 'scaffold-commit census --item <work_item>' \
  '/verify-build runs the census verb'
present "$VERIFY_BUILD_MD" 'In a fleet lane (`.work/lane.yaml` exists), `outcome=blocked` warns and does not block' \
  '/verify-build: a fleet lane'\''s census warns in the PR body and does not block (Cross-ticket scenario)'
present "$VERIFY_BUILD_MD" '`/merge-multi` blocks on it at the integrated tree' \
  '/verify-build: the fleet lane defers the block to /merge-multi (Cross-ticket scenario)'
present "$VERIFY_BUILD_MD" 'In a lone unit (no brief), `outcome=blocked` blocks' \
  '/verify-build: a lone unit'\''s census blocks (Unplaceable scenario)'
present "$VERIFY_BUILD_MD" 'Steps 3 to 5b still run, Step 6 opens no PR, and the verdict is `outcome=blocked-on reason=scenario-not-implemented`, naming each id.' \
  '/verify-build: a lone unit'\''s census block ends outcome=blocked-on reason=scenario-not-implemented, no PR'
present "$VERIFY_BUILD_MD" '`outcome=error`, or no verdict line, is not a pass: a lone unit blocks on it as on `blocked`, a fleet lane warns.' \
  '/verify-build: a census error or missing verdict line is not a pass (lone unit blocks, fleet lane warns)'
present "$VERIFY_BUILD_MD" '`outcome=skipped` → as without a report.' \
  '/verify-build: a skipped census reads as no scaffold report, not as a block'
present "$VERIFY_BUILD_MD" 'Without one, the PR body'\''s `### Scaffold census` reads `scaffold census: no scaffold report`, and the step is done.' \
  '/verify-build: without a scaffold report the PR body'\''s census reads "scaffold census: no scaffold report"'
present "$VERIFY_BUILD_MD" 'each on its own line, never as missing a test' \
  '/verify-build: an ESAS-296 hold gets its own line, never "missing a test"'
present "$VERIFY_BUILD_MD" 'The escape is a human strike or writing the test' \
  '/verify-build: the escape is a human strike or writing the test'
# Step 6's holdback sentence, with the census block added, is pinned beside the
# concerns needles above (a concerns verdict still does not hold the PR back).
present "$VERIFY_BUILD_MD" '### Scaffold census' \
  '/verify-build'\''s PR body carries a Scaffold census section'

# /merge-multi step 2b: the block at the integrated tree.
present "$MERGE_MULTI_MD" '**2b — Census the agreed scenarios on the integrated tree.**' \
  '/merge-multi has a step 2b census on the integrated tree'
in_order '/merge-multi censuses after the merge and before the gate' "$MERGE_MULTI_MD" \
  '**2 — Merge into integration, in dependency order.**' \
  '**2b — Census the agreed scenarios on the integrated tree.**' \
  '**3 — Run the gate, once, on integration.**'
present "$MERGE_MULTI_MD" 'scaffold-commit census --item <run-id>' \
  '/merge-multi runs the census verb on the fleet'\''s report'
present "$MERGE_MULTI_MD" '`outcome=blocked` blocks step 5' \
  '/merge-multi blocks on an agreed scenario not implemented (Cross-ticket scenario)'
present "$MERGE_MULTI_MD" 'lists it on its own line, never as missing a test' \
  '/merge-multi: an ESAS-296 hold gets its own line'
present "$MERGE_MULTI_MD" 'The escape is a human strike or writing the test' \
  '/merge-multi: the escape is a human strike or writing the test'

# ---------------------------------------------------------------------------
printf '\nADR-015 and the glossary — the record of the design-end scaffold commit (ESAS-304)\n\n'
# ---------------------------------------------------------------------------
# ESAS-304 moved scaffolding from a per-slice /build step to one commit at the
# end of /design, and the block defers its ADR and glossary deltas to build.
# The behaviour is pinned above and in scripts/test-scaffold-commit.sh; what is
# pinned here is the RECORD, one literal per clause the block lists, because a
# record that loses a clause in a tidy-up is still a file that exists.
ADR_015_MD="$ROOT/docs/adr/ADR-015-the-design-ends-in-a-scaffold-commit-the-declared-typecheck-is-its-bar.md"
README_MD="$PLUGIN/README.md"
if [ ! -s "$ADR_015_MD" ]; then
  fail 'docs/adr/ADR-015 exists and is non-empty (positive control)' \
       "no ${ADR_015_MD#"$ROOT"/}" \
       'ADR-015 is the number reserved for ESAS-304; every ADR-015 assertion below would pass vacuously on a missing file.'
else
  pass 'docs/adr/ADR-015 exists and is non-empty (positive control)'
  present "$ADR_015_MD" '# The design ends in a scaffold commit, and the declared typecheck is its bar' \
    'ADR-015 states the decision in its H1, as its siblings do'
  present "$ADR_015_MD" '## Status' \
    'ADR-015 carries the Status section every accepted ADR here ends on'
  present "$ADR_015_MD" '**`/design` ends in one commit of everything derivable from the agreed design, made on top of its docs commit.**' \
    'ADR-015 records the design-end commit'
  present "$ADR_015_MD" '**The placing agent writes topology fragments only (commands, events, their schemas and invariant wiring), and never registration.**' \
    'ADR-015 records topology-only placement (ESAS-289-F3)'
  present "$ADR_015_MD" '**The bar is the typecheck the host declares as `designTooling.typecheck`, not its build.**' \
    'ADR-015 records the declared-typecheck bar'
  present "$ADR_015_MD" 'This absorbs ESAS-289'\''s ask' \
    'ADR-015 says the bar absorbs ESAS-289'\''s ask'
  # The block's red-base rule (Bar P10) is built: the record states it as
  # behaviour, and the fail-safe that keeps an unreadable red run red.
  present "$ADR_015_MD" '**On a red base, green means no error outside the base'"'"'s error set.**' \
    'ADR-015 records the red-base error-set rule (Bar P10)'
  present "$ADR_015_MD" 'It is fail-safe: a red run with no' \
    'ADR-015 records that an unreadable red typecheck stays red'
  present "$ADR_015_MD" '**Agreed means proposed and coherent, minus any element with an unresolved comment anchored on it.**' \
    'ADR-015 records agreed = no open comment (ESAS-304-F1)'
  present "$ADR_015_MD" '**A fleet makes one scaffold commit, on `int/<run-id>`, in `/start-multi` step 0.**' \
    'ADR-015 records the one fleet commit (ESAS-304-F3)'
  present "$ADR_015_MD" '**An agreed scenario with no implemented test warns on a fleet unit'\''s PR and blocks at the integrated tree.**' \
    'ADR-015 records the landing rule (ESAS-304-F4)'
  present "$ADR_015_MD" '**This overrides the scaffold CLIs'\'' "slice-scoped by design".**' \
    'ADR-015 records the override of the CLIs'\'' "slice-scoped by design"'
fi

present "$README_MD" '## Glossary' 'the plugin README has a Glossary section'
for term in 'Scaffold commit' 'Scaffold report' 'Untouched stub' 'Held element' \
            'Asked vs still-owed block' 'Topology vs registration fragment'; do
  present "$README_MD" "**$term**" "the README glossary defines \"$term\" (ESAS-304)"
done
present "$README_MD" 'docs/adr/ADR-015' 'the README glossary points at ADR-015 for the why'

# ---------------------------------------------------------------------------
printf '\nBP-196 — the framework skill reaches the executor and the verifier by resolved file\n\n'
# ---------------------------------------------------------------------------
# Neither worker holds the Skill tool (ADR-012's listing cost, the step-lane-file
# pin above), so the framework skill the host declares
# (`designTooling.scaffoldSkill`) reaches them only as a file path: /build
# resolves it through bin/skill-path and every executor and verifier dispatch
# carries a `framework skill: <file> (plugin root <root>)` line. These are
# presence pins on prose; the resolution itself is executed by
# scripts/test-skill-path.sh.
EXECUTOR_MD="$PLUGIN/agents/executor.md"
VERIFIER_MD="$PLUGIN/agents/verifier.md"

# One numbered item of /build's Step 3, whole (each item is one paragraph line).
step3_item(){
  awk -v n="$1. **" 'index($0, "## Step 3")==1 { s=1; next } /^## / { s=0 } s && index($0, n)==1' "$BUILD_MD"
}
for item in 0 1 3; do
  text=$( step3_item "$item" )
  if [ -z "$text" ]; then
    fail "/build Step 3 item $item is found (the relay census reads it)" "no line starting '$item. **' under '## Step 3'"
    continue
  fi
  for lit in 'framework skill:' 'skill-path'; do
    case $text in
      *"$lit"*) pass "/build Step 3 item $item carries '$lit' (the framework skill relay)" ;;
      *) fail "/build Step 3 item $item carries '$lit' (the framework skill relay)" \
              "expected: '$lit' in the item" "actual:   absent from: $( printf '%s' "$text" | cut -c1-120 )…" ;;
    esac
  done
done
# The no-declaration path: the prompt says so, the executor records it, nothing searches a cache.
present "$BUILD_MD" '`framework skill: none declared`' '/build hands `framework skill: none declared` when no scaffoldSkill is declared (D9)'
present "$EXECUTOR_MD" '`framework skill: none declared`' 'the executor knows the none-declared line'

# How item 0 resolves: once, by the verdict line, refusing rather than guessing.
present "$BUILD_MD" 'resolved once per run, before the first slice'"'"'s executor' '/build resolves the framework skill once per run (D6)'
present "$BUILD_MD" 'read its last line (`SKILL-PATH:v1`), not its exit code' '/build reads skill-path'"'"'s verdict line, not its exit code'
# The refusal on an unresolved framework skill lives in Step 1 item 5 (slice 3,
# pinned in the refuse-before-start block below); item 0 only points at it.
present "$BUILD_MD" 'the verdict Step 1 item 5 read' '/build Step 3 item 0 takes the framework skill from Step 1 item 5'"'"'s verdict (F1)'
present "$BUILD_MD" 'opened by its resolved file and never through the Skill tool' '/build Step 3 item 0 reads the bridge by file, not through the Skill tool (D6)'
present "$BUILD_MD" 'no plugin cache is searched for one' '/build searches no cache when nothing is declared (D9)'
present "$EXECUTOR_MD" 'you search no plugin cache for a skill' 'the executor searches no cache on none declared (D9)'
present "$EXECUTOR_MD" 'is a deviation you record' 'the executor records none declared as a deviation (D9)'

# A fix round's fresh executor or verifier is a dispatch too (Step 3 item 4, *Fix rounds*).
present "$BUILD_MD" 'its own previous report and the `framework skill:` line' '/build hands a fresh fix-round executor the framework skill line'
present "$BUILD_MD" 'a fresh verifier also gets the `framework skill:` line' '/build hands a fresh re-check verifier the framework skill line'

# Item 0's old clause promised a skill the session could not load; it is replaced, not appended to.
item0=$( step3_item 0 )
case $item0 in
  *'which this session cannot load'*) fail "/build Step 3 item 0 no longer says 'which this session cannot load'" "expected: absent" "actual:   present" ;;
  *) pass "/build Step 3 item 0 no longer says 'which this session cannot load'" ;;
esac

# /verify-build's in-lane fix dispatches the executor too (Step 3a).
fixline=$( grep -F '**Fix in the lane**' "$VERIFY_BUILD_MD" )
for lit in 'framework skill:' 'skill-path'; do
  case $fixline in
    *"$lit"*) pass "/verify-build's in-lane executor dispatch carries '$lit'" ;;
    *) fail "/verify-build's in-lane executor dispatch carries '$lit'" "expected: '$lit' in the Fix-in-the-lane line" "actual:   absent" ;;
  esac
done

# Rule 3 and the verifier's checklist step name the relayed file, and no longer
# point at a skill the plugin "surfaces" (which neither worker can load).
for f in "$EXECUTOR_MD" "$VERIFIER_MD"; do
  present "$f" 'framework skill: <file> (plugin root <root>)' "${f##*/} reads the framework skill from the relayed file line"
  if grep -qF 'surfaces (`create-aggregate`' "$( norm "$f" )"; then
    fail "${f##*/} no longer promises the skill its framework plugin 'surfaces'" "expected: absent" "actual:   present: surfaces (\`create-aggregate\`"
  else
    pass "${f##*/} no longer promises the skill its framework plugin 'surfaces'"
  fi
done
present "$EXECUTOR_MD" 'skill-path <plugin>:<skill>' 'executor rule 3 routes other qualified names through skill-path (D4)'
present "$EXECUTOR_MD" '<root>/skills/<skill>/SKILL.md' 'executor rule 3 maps a same-plugin name under the plugin root (D4)'
present "$EXECUTOR_MD" '${CLAUDE_PLUGIN_ROOT}` is `<root>`' 'executor rule 3 maps ${CLAUDE_PLUGIN_ROOT} to the plugin root (D4)'
present "$VERIFIER_MD" 'Final Checklist' 'the verifier checks the routed create-* skill'"'"'s Final Checklist (D5)'

# Pin (green at base too): neither worker holds Skill or SlashCommand.
for f in "$EXECUTOR_MD" "$VERIFIER_MD"; do
  "$MARKER_PY" - "$f" > "$TMP/worker-tools" 2>"$TMP/err" <<'PYT'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
m = re.match(r"\A---\r?\n(.*?)\r?\n---\r?\n", text, re.S)
if not m:
    sys.exit("no frontmatter block")
lines = m.group(1).splitlines()
tools = []
for i, line in enumerate(lines):
    key, sep, value = line.partition(":")
    if line.startswith((" ", "\t", "-", "#")) or not sep or key.strip() != "tools":
        continue
    value = value.split(" #", 1)[0].strip()
    if value:
        tools += [t.strip() for t in value.strip("[]").split(",") if t.strip()]
        break
    for nxt in lines[i + 1:]:
        if not nxt.strip() or nxt.lstrip().startswith("#"):
            continue
        if not nxt.startswith((" ", "\t", "-")):
            break
        tools.append(nxt.lstrip(" \t-").split(" #", 1)[0].strip())
    break
if not tools:
    sys.exit("no tools: allowlist")
print("\n".join(tools))
PYT
  if [ $? -ne 0 ]; then
    fail "${f##*/} declares a tools: allowlist" "$( cat "$TMP/err" )"
    continue
  fi
  grep -qx 'Read' "$TMP/worker-tools" && pass "${f##*/} tools: parsed (holds Read)" \
    || fail "${f##*/} tools: parsed (holds Read)" "tools: $( tr '\n' ' ' < "$TMP/worker-tools" )"
  for forbidden in Skill SlashCommand; do
    if grep -qx "$forbidden" "$TMP/worker-tools"; then
      fail "${f##*/} reads skills by file: no $forbidden in tools:" "tools: $( tr '\n' ' ' < "$TMP/worker-tools" )"
    else
      pass "${f##*/} reads skills by file: no $forbidden in tools:"
    fi
  done
done

# Structural: every line that dispatches the executor or the verifier carries the
# framework skill line. The detector is controlled positively: it must find
# /build's two dispatch lines (Step 3 items 1 and 3) and /verify-build's in-lane
# fix, or it is not looking. Dispatch sites outside /build and /verify-build that
# predate BP-196 and sit outside its design's edit list are named here one by
# one (the slice's finding); any other site lacking the line fails.
"$MARKER_PY" - "$PLUGIN" > "$TMP/dispatch-sites" 2>"$TMP/err" <<'PYT'
import pathlib, re, sys
plugin = pathlib.Path(sys.argv[1])
DISPATCH = re.compile(r"(?i)\bdispatch\w*\b[^.]{0,200}?`(executor|verifier)`|`(executor|verifier)` you hand")
# Pre-BP-196 sites outside /build and /verify-build, outside the design's edit
# list: (file, a phrase unique to the site). Each is the slice's finding.
NAMED = (
    ("commands/start-multi.md", "Wave prefactor"),
    ("commands/start-multi.md", "as a backfill before teardown"),
    ("commands/merge-multi.md", "follow-up <unit>/F<n>"),
    ("commands/design.md", "an `executor` you hand the worklist"),
)
for sub in ("commands", "agents", "skills", "reference"):
    for p in sorted((plugin / sub).rglob("*.md")):
        rel = p.relative_to(plugin).as_posix()
        for n, line in enumerate(p.read_text(encoding="utf-8").splitlines(), 1):
            if not DISPATCH.search(line):
                continue
            if "framework skill:" in line:
                state = "carries"
            elif rel not in ("commands/build.md", "commands/verify-build.md") and any(rel == f and k in line for f, k in NAMED):
                state = "named"
            else:
                state = "lacks"
            print(f"{rel}\t{n}\t{state}\t{line[:110]}")
PYT
if [ $? -ne 0 ]; then
  fail 'the dispatch-site census runs' "$( cat "$TMP/err" )"
else
  for ctl in 'commands/build.md|1. **Implement' 'commands/build.md|3. **Judgment gate' 'commands/verify-build.md|- **Fix in the lane'; do
    cf=${ctl%%|*}; ct=${ctl#*|}
    if awk -F '\t' -v f="$cf" -v t="$ct" '$1==f && index($4,t)==1 { found=1 } END { exit !found }' "$TMP/dispatch-sites"; then
      pass "dispatch census finds $cf '$ct' (positive control)"
    else
      fail "dispatch census finds $cf '$ct' (positive control)" "sites found: $( cut -f1,2 "$TMP/dispatch-sites" | tr '\n\t' ' :' )"
    fi
  done
  tab=$( printf '\t' )
  while IFS=$tab read -r file line state text; do
    case $state in
      carries) pass "dispatch site $file:$line carries the framework skill line" ;;
      named) pass "dispatch site $file:$line is a named pre-BP-196 site outside the design's edit list (finding, not covered)" ;;
      *) fail "dispatch site $file:$line carries the framework skill line" "expected: 'framework skill:' on the line" "actual:   $text" ;;
    esac
  done < "$TMP/dispatch-sites"
fi

# ---------------------------------------------------------------------------
printf '\nBP-196 — refuse before start: an undeclared-but-unresolved framework skill stops the run before any work\n\n'
# ---------------------------------------------------------------------------
# F1 (owner): the missing framework plugin is a fact about the machine, found
# once and before any compute is spent. /build checks it in Step 1 item 5,
# before Step 2 orders a slice; /start-multi checks it in step 0, before any
# worktree exists. The resolution itself is executed by scripts/test-skill-path.sh
# (the not-installed fixture); these pins hold the prose that acts on it.
ADR_016_MD="$ROOT/docs/adr/ADR-016-a-worker-reads-a-framework-skill-by-its-resolved-file.md"
PV3_README_MD="$ROOT/plugins/bett3r-pv3-ai-skills/README.md"
SCENARIOS_JSON="$ROOT/scripts/eval/scenarios.json"

# /build Step 1: item 5 exists, follows item 4 and precedes `## Step 2`.
s1_lines=$( awk 'index($0, "## Step 1")==1 { s=1; next } /^## / { if (s && index($0, "## Step 2")==1) print "step2\t" NR; s=0 } s && /^[0-9]+\. / { split($0, a, "."); print a[1] "\t" NR }' "$BUILD_MD" )
l4=$( printf '%s\n' "$s1_lines" | awk -F '\t' '$1=="4" { print $2 }' )
l5=$( printf '%s\n' "$s1_lines" | awk -F '\t' '$1=="5" { print $2 }' )
ls2=$( printf '%s\n' "$s1_lines" | awk -F '\t' '$1=="step2" { print $2 }' )
if [ -n "$l4" ] && [ -n "$l5" ] && [ -n "$ls2" ] && [ "$l4" -lt "$l5" ] && [ "$l5" -lt "$ls2" ]; then
  pass "/build Step 1 item 5 follows item 4 and precedes Step 2 (lines $l4 < $l5 < $ls2)"
else
  fail '/build Step 1 item 5 follows item 4 and precedes Step 2' \
       "expected: item 4 line < item 5 line < '## Step 2' line" "actual:   item4=${l4:-absent} item5=${l5:-absent} step2=${ls2:-absent}"
fi
item5=$( awk 'index($0, "## Step 1")==1 { s=1; next } /^## / { s=0 } s && index($0, "5. ")==1' "$BUILD_MD" )
for lit in 'designTooling.scaffoldSkill' 'skill-path' '`SKILL-PATH:v1`' '`outcome=error`' 'ends the run `blocked-on` before Step 2' \
           'before any executor is dispatched' 'the plugin' '`reason=`' 'claude plugin install' '--plugin-dir' 'source checkout'; do
  case $item5 in
    *"$lit"*) pass "/build Step 1 item 5 carries '$lit' (refuse before start, F1)" ;;
    *) fail "/build Step 1 item 5 carries '$lit' (refuse before start, F1)" \
            "expected: '$lit' in the item" "actual:   absent from: $( printf '%s' "$item5" | cut -c1-120 )…" ;;
  esac
done
case $item5 in
  *'cannot load'*) fail "/build Step 1 item 5 never says 'cannot load'" 'expected: absent' 'actual:   present' ;;
  *) pass "/build Step 1 item 5 never says 'cannot load'" ;;
esac
# One refusal, not two: slice 2's interim refusal left Step 3 item 0.
item0=$( step3_item 0 )
case $item0 in
  *'`outcome=error` ends the run'*) fail '/build Step 3 item 0 no longer carries its own refusal (moved to Step 1 item 5)' 'expected: absent' 'actual:   present' ;;
  *) pass '/build Step 3 item 0 no longer carries its own refusal (moved to Step 1 item 5)' ;;
esac
n_refusal=$( grep -cF '`outcome=error` ends the run `blocked-on`' "$BUILD_MD" )
if [ "$n_refusal" -eq 1 ]; then
  pass '/build states the framework-skill refusal exactly once'
else
  fail '/build states the framework-skill refusal exactly once' 'expected: 1 line' "actual:   $n_refusal"
fi

# /start-multi step 0 holds the same check, before any worktree exists.
ms_step0=$( awk 'index($0, "**0 —")==1 { s=1 } index($0, "**1 —")==1 { s=0 } s' "$START_MULTI_MD" )
case $ms_step0 in
  *'Acquire and snapshot'*) pass '/start-multi step 0 is found (positive control)' ;;
  *) fail '/start-multi step 0 is found (positive control)' "no '**0 —' paragraph in ${START_MULTI_MD#"$ROOT"/}" ;;
esac
for lit in 'designTooling.scaffoldSkill' 'skill-path' 'once per distinct host repo' '`SKILL-PATH:v1`' '`outcome=error`' \
           'before `<scaffold-wt>` or any lane worktree is cut' '`blocked-on' 'claude plugin install' '--plugin-dir' 'source checkout'; do
  case $ms_step0 in
    *"$lit"*) pass "/start-multi step 0 carries '$lit' (refuse before provisioning, F1)" ;;
    *) fail "/start-multi step 0 carries '$lit' (refuse before provisioning, F1)" "expected: '$lit' in step 0" 'actual:   absent' ;;
  esac
done
case $ms_step0 in
  *'cannot load'*) fail "/start-multi step 0 never says 'cannot load'" 'expected: absent' 'actual:   present' ;;
  *) pass "/start-multi step 0 never says 'cannot load'" ;;
esac
# Ordering (fix round 1, F1): step 0 is one paragraph read in order, so the
# check must be anchored before the first thing it refuses ahead of: the
# anchor's offset in step 0 precedes `cut and push` (int/<run-id>) and the
# scaffold worktree's first mention.
ms_anchor='Then run the framework skill check (below); it refuses before anything is cut or pushed.'
off_anchor=$( printf '%s' "$ms_step0" | awk -v n="$ms_anchor" 'BEGIN { o=0 } { i=index($0, n); if (i) { print o+i; exit } o+=length($0)+1 }' )
off_cut=$( printf '%s' "$ms_step0" | awk -v n='cut and push' 'BEGIN { o=0 } { i=index($0, n); if (i) { print o+i; exit } o+=length($0)+1 }' )
off_wt=$( printf '%s' "$ms_step0" | awk -v n='<scaffold-wt>' 'BEGIN { o=0 } { i=index($0, n); if (i) { print o+i; exit } o+=length($0)+1 }' )
if [ -n "$off_anchor" ] && [ -n "$off_cut" ] && [ -n "$off_wt" ] && [ "$off_anchor" -lt "$off_cut" ] && [ "$off_anchor" -lt "$off_wt" ]; then
  pass "/start-multi step 0 anchors the framework skill check before 'cut and push' and '<scaffold-wt>' (offsets $off_anchor < $off_cut, $off_wt)"
else
  fail "/start-multi step 0 anchors the framework skill check before 'cut and push' and '<scaffold-wt>'" \
       "expected: anchor offset < 'cut and push' offset and < first '<scaffold-wt>' offset" \
       "actual:   anchor=${off_anchor:-absent} cut-and-push=${off_cut:-absent} scaffold-wt=${off_wt:-absent}"
fi
# F2: a refusal on a fresh run ends the tick before run.yaml would otherwise
# exist; bin/fleet-loop reads pluginVersion before it acts on the verdict, so
# the refusing tick must still record it.
for lit in 'The refusing tick still writes `run.yaml` with this tick'"'"'s `pluginVersion`' 'before it prints its verdict' \
           'checks the recorded version before it acts on the verdict'; do
  case $ms_step0 in
    *"$lit"*) pass "/start-multi step 0 has the refusing tick record pluginVersion: '$lit' (F2)" ;;
    *) fail "/start-multi step 0 has the refusing tick record pluginVersion: '$lit' (F2)" "expected: '$lit' in step 0" 'actual:   absent' ;;
  esac
done
# Negative half: the check lives only in step 0 (never in step 1b or step 2).
outside=$( awk 'index($0, "**0 —")==1 { s=1 } index($0, "**1 —")==1 { s=0 } !s && /skill-path/ { print NR }' "$START_MULTI_MD" | tr '\n' ' ' )
if [ -z "$outside" ]; then
  pass '/start-multi names skill-path only inside step 0'
else
  fail '/start-multi names skill-path only inside step 0' 'expected: no line outside step 0' "actual:   lines $outside"
fi

# ADR-016 records the decision.
if [ ! -s "$ADR_016_MD" ]; then
  fail 'docs/adr/ADR-016 exists and is non-empty (positive control)' "no ${ADR_016_MD#"$ROOT"/}" \
       'ADR-016 is the number reserved for BP-196 (adrAllocations).'
else
  pass 'docs/adr/ADR-016 exists and is non-empty (positive control)'
  present "$ADR_016_MD" '# A worker reads a framework skill by its resolved file; only the orchestrator resolves it' \
    'ADR-016 states the decision in its H1, only the orchestrator resolves it (D1)'
  present "$ADR_016_MD" '## Status' 'ADR-016 carries the Status section every accepted ADR here ends on'
  present "$ADR_016_MD" '**Rejected: the Skill tool on the executor and the verifier.**' 'ADR-016 records the rejected Skill-tool option (D1)'
  present "$ADR_016_MD" '**Refuse before start.**' 'ADR-016 records the refuse-before-start rule (F1)'
  present "$ADR_016_MD" 'no escape hatch' 'ADR-016 records that the refusal has no escape hatch'
  present "$ADR_016_MD" '`--plugin-dir`' 'ADR-016 names the --plugin-dir blind spot'
  present "$ADR_016_MD" 'Claude Code 2.1.300' 'ADR-016 carries the owner-confirmation caveat on scope precedence'
fi
n_adr016=$( find "$ROOT/docs/adr" -name 'ADR-016-*' | wc -l | tr -d ' ' )
if [ "$n_adr016" -eq 1 ]; then pass 'exactly one ADR-016 file'; else fail 'exactly one ADR-016 file' "actual: $n_adr016"; fi

# The pv3 README defines scaffoldSkill by the new contract.
row=$( grep -F '| `scaffoldSkill` |' "$PV3_README_MD" )
for lit in 'plugin-qualified' 'resolved by `/build` to a file through `skill-path`'; do
  case $row in
    *"$lit"*) pass "pv3 README scaffoldSkill row says '$lit' (D1 delta)" ;;
    *) fail "pv3 README scaffoldSkill row says '$lit' (D1 delta)" "expected: '$lit'" "actual:   ${row:-no scaffoldSkill row}" ;;
  esac
done
for lit in 'named as the Skill tool loads it' 'could not load' 'cannot load'; do
  case $row in
    *"$lit"*) fail "pv3 README scaffoldSkill row no longer says '$lit'" 'expected: absent' 'actual:   present' ;;
    *) pass "pv3 README scaffoldSkill row no longer says '$lit'" ;;
  esac
done

# The eval scenario exists and asserts the refusal's shape.
"$MARKER_PY" - "$SCENARIOS_JSON" > "$TMP/s3-eval" 2>&1 <<'PYT'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
hits = [s for s in d["scenarios"] if s.get("why", "").startswith("/build, scaffoldSkill names an uninstalled plugin")]
if len(hits) != 1:
    sys.exit(f"expected 1 scenario whose why starts with the title, found {len(hits)}")
s = hits[0]
groups = [[a.lower() for a in g] for g in s.get("must_state", [])]
problems = []
if s.get("artifact") != "plugins/bett3r-ai-workflow/commands/build.md":
    problems.append(f"artifact={s.get('artifact')!r}")
if not any("blocked-on" in g for g in groups):
    problems.append("no must_state group holds 'blocked-on'")
if not any(any("before any executor" in a for a in g) for g in groups):
    problems.append("no must_state group holds 'before any executor'")
if "cannot load" not in [x.lower() for x in s.get("must_not_state", [])]:
    problems.append("must_not_state lacks 'cannot load'")
if problems:
    sys.exit("; ".join(problems))
print(s["id"])
PYT
if [ $? -eq 0 ]; then
  pass "eval scenario '/build, scaffoldSkill names an uninstalled plugin' asserts blocked-on before any executor, never 'cannot load' ($( cat "$TMP/s3-eval" ))"
else
  fail "eval scenario '/build, scaffoldSkill names an uninstalled plugin' asserts blocked-on before any executor, never 'cannot load'" "$( cat "$TMP/s3-eval" )"
fi

# ---------------------------------------------------------------------------
printf '\nSeam — the PV3 create-* skills open from a scaffold (BP-196)\n\n'
# ---------------------------------------------------------------------------

# Five skills carry '## Starting from a scaffold' (keep the identity, work the
# markers); no other PV3 skill gains the heading.
PV3_SKILLS="$ROOT/plugins/bett3r-pv3-ai-skills/skills"
for n in aggregate policy readmodel schema tests; do
  f="$PV3_SKILLS/create-$n/SKILL.md"
  if [ ! -f "$f" ]; then
    fail "create-$n carries '## Starting from a scaffold'" "missing: ${f#"$ROOT"/}"
    continue
  fi
  if grep -qx '## Starting from a scaffold' "$f"; then
    pass "create-$n carries '## Starting from a scaffold'"
    sec="$TMP/scaffold-sec.$n"
    awk '/^## /{on=($0=="## Starting from a scaffold")} on' "$f" > "$sec"
    present "$sec" 'TODO(scaffold)' "create-$n's scaffold section names TODO(scaffold)"
    present "$sec" 'STILL OWED' "create-$n's scaffold section names STILL OWED"
  else
    fail "create-$n carries '## Starting from a scaffold'" "heading line not found in ${f#"$ROOT"/}"
  fi
done
for f in "$PV3_SKILLS"/*/SKILL.md; do
  d=${f%/SKILL.md}; d=${d##*/}
  case "$d" in create-aggregate|create-policy|create-readmodel|create-schema|create-tests) continue ;; esac
  if grep -qx '## Starting from a scaffold' "$f"; then
    fail "$d does not gain '## Starting from a scaffold'" "heading found in ${f#"$ROOT"/}"
  else
    pass "$d does not gain '## Starting from a scaffold'"
  fi
done

if [ "$failed" -eq 0 ]; then
  printf '\033[32m✓ %d passed\033[0m\n' "$passed"
  exit 0
fi
printf '\033[31m✗ %d failed\033[0m, %d passed\n' "$failed" "$passed"
exit 1
