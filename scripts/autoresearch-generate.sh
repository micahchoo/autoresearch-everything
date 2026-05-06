#!/usr/bin/env bash
# autoresearch-generate.sh — Pluggable hypothesis generator.
#
# Builds a model-ready prompt that combines:
#   - Results summary (autoresearch-results-summary.sh)
#   - Lever taxonomy (references/levers/<artifact_type>.json)
#   - Current artifact contents OR diff since last refill (#6 grounding)
#   - Mode-specific instructions
#
# Modes:
#   explore      — maximize lever-family diversity, ignore prior payoff weights.
#                  Use after force_cluster or when stuck.
#   exploit      — weight by historical lever keep-rate. Use during a keep streak.
#   consolidate  — only generate combinations of past keeps (H_a+H_b style).
#                  Use after plateau with multiple keeps logged.
#
# The script PRINTS a structured prompt to stdout and the constraints JSON to
# fd 3 (or stderr if fd 3 unavailable). It does NOT call an LLM — orchestrators
# pipe the prompt to the agent of their choice (opencode, Claude, local model).
# The agent emits hypothesis JSONL, which the orchestrator validates with
# autoresearch-refill-check.sh before committing as backlog.
#
# Usage:
#   autoresearch-generate.sh <mode> <metrics.json> <results.tsv> <artifact_type> <target_file> [--n N]
#
# artifact_type ∈ { prompt, code, config }  (selects lever taxonomy)
# target_file: the file the agent is optimizing — its current state grounds hypotheses.
set -euo pipefail

MODE="${1:?mode required: explore|exploit|consolidate}"
METRICS="${2:?metrics.json required}"
RESULTS="${3:?results.tsv required}"
ARTIFACT_TYPE="${4:?artifact_type required: prompt|code|config}"
TARGET_FILE="${5:?target_file required}"
N=8
shift 5
while [[ $# -gt 0 ]]; do
  case "$1" in
    --n) N="$2"; shift 2 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done

case "$MODE" in
  explore|exploit|consolidate) ;;
  *) echo "invalid mode: $MODE (must be explore|exploit|consolidate)" >&2; exit 2 ;;
esac
case "$ARTIFACT_TYPE" in
  prompt|code|config) ;;
  *) echo "invalid artifact_type: $ARTIFACT_TYPE" >&2; exit 2 ;;
esac

SCRIPT_DIR="$(dirname "$0")"
SKILL_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
LEVERS="$SKILL_ROOT/references/levers/$ARTIFACT_TYPE.json"

[[ -f "$METRICS" ]]     || { echo "metrics not found: $METRICS"     >&2; exit 3; }
[[ -f "$RESULTS" ]]     || { echo "results not found: $RESULTS"     >&2; exit 3; }
[[ -f "$LEVERS"  ]]     || { echo "lever taxonomy not found: $LEVERS"  >&2; exit 3; }
[[ -f "$TARGET_FILE" ]] || { echo "target_file not found: $TARGET_FILE" >&2; exit 3; }

# 1. Get results summary
SUMMARY=$("$SCRIPT_DIR/autoresearch-results-summary.sh" "$RESULTS" 2>/dev/null || echo "(no results yet)")

# 2. Compute per-family keep-rate from results.tsv (used by exploit mode)
# results.tsv columns: timestamp\thypo\tE\tC\tS\tdecision\tattributable\t[discard_type]
# This is best-effort — if results.tsv doesn't carry lever_family, fallback to even weights.
KEEP_RATES_JSON=$(python3 <<PY
import json, csv, sys, collections
fam_total = collections.Counter()
fam_keep  = collections.Counter()
try:
    with open("$RESULTS") as f:
        r = csv.reader(f, delimiter="\t")
        header = next(r, None)
        # Look for lever_family column if present
        if header and "lever_family" in header:
            i_fam = header.index("lever_family")
            i_dec = header.index("decision") if "decision" in header else 5
            for row in r:
                if len(row) <= max(i_fam, i_dec): continue
                fam = row[i_fam]
                dec = row[i_dec]
                if not fam: continue
                fam_total[fam] += 1
                if "keep" in dec: fam_keep[fam] += 1
except Exception:
    pass
rates = {fam: (fam_keep[fam]/fam_total[fam]) for fam in fam_total if fam_total[fam] > 0}
print(json.dumps(rates))
PY
)

# 3. Fetch artifact content (or diff if a marker file tracks last refill)
LAST_REFILL_MARKER=".autoresearch-last-refill"
if [[ -f "$LAST_REFILL_MARKER" ]]; then
  LAST_SHA=$(cat "$LAST_REFILL_MARKER")
  if git cat-file -t "$LAST_SHA" >/dev/null 2>&1; then
    ARTIFACT_VIEW=$(git diff "$LAST_SHA" -- "$TARGET_FILE" 2>/dev/null)
    [[ -z "$ARTIFACT_VIEW" ]] && ARTIFACT_VIEW="(no changes since last refill — viewing full file below)
$(cat "$TARGET_FILE")"
    ARTIFACT_VIEW_LABEL="DIFF since last refill ($LAST_SHA):"
  else
    ARTIFACT_VIEW=$(cat "$TARGET_FILE")
    ARTIFACT_VIEW_LABEL="ARTIFACT (full):"
  fi
else
  ARTIFACT_VIEW=$(cat "$TARGET_FILE")
  ARTIFACT_VIEW_LABEL="ARTIFACT (full, first refill):"
fi

# 4. Mode-specific instruction block
MODE_INSTRUCTION=""
case "$MODE" in
  explore)
    MODE_INSTRUCTION="MODE: EXPLORE
Goal: maximize structural diversity of lever families. Ignore prior payoff history.
Each hypothesis must select a DIFFERENT lever_family. Reuse a family only if every other family already has at least one hypothesis in this batch.
Bias toward families with NO entries in keep-rate history (untested ground)."
    ;;
  exploit)
    MODE_INSTRUCTION="MODE: EXPLOIT
Goal: extend the winning vein. Bias new hypotheses toward lever families with high historical keep-rate.
Family keep-rates from results.tsv: $KEEP_RATES_JSON
Generate at least N/2 hypotheses in the top two families by keep-rate; the rest may explore.
Each hypothesis must still articulate a DISTINCT mechanism — do not generate near-duplicates of past keeps."
    ;;
  consolidate)
    MODE_INSTRUCTION="MODE: CONSOLIDATE
Goal: combine past keeps that targeted different bottlenecks.
Read results.tsv; identify pairs of past KEEPs whose lever_families differ AND whose mechanisms are likely composable (e.g., caching + batching, short_circuit + reuse).
Each generated hypothesis is a COMBINED hypothesis (id like 'H_a+H_b'), with a mechanism explaining why the composition does not regress either parent's gain."
    ;;
esac

# 5. Emit the prompt
cat <<PROMPT
You are generating the next hypothesis batch for an autoresearch loop. Output strictly N=$N JSONL lines, no commentary, no markdown fences.

ARTIFACT TYPE: $ARTIFACT_TYPE
TARGET FILE:   $TARGET_FILE

$MODE_INSTRUCTION

LEVER TAXONOMY ($LEVERS):
$(jq -r '.families | to_entries | map("- \(.key): \(.value.description)") | .[]' "$LEVERS")

DIVERSITY CONSTRAINT: batch must span at least $(jq -r '.diversity_min' "$LEVERS") distinct lever families.

REQUIRED HYPOTHESIS SCHEMA (one per JSONL line):
{
  "id": "<H17 or similar — fresh id>",
  "description": "<short, action-oriented>",
  "expected_metric": "E|C|S",
  "lever": "<concrete code/text mechanism — what changes>",
  "lever_family": "<one of the taxonomy keys, or 'other' with other_justification>",
  "mechanism": "<causal explanation independent of the metric — WHY the artifact improves, not WHY the number changes. Must reference a structural noun (cache, loop, parse, branch, etc.). >=20 chars.>",
  "expected_delta": {"E": "+5%", "C": "-10%", "S": "+0"},
  "pre_mortem": "<one sentence: most likely failure mode if this hypothesis fails>",
  "priority": <int, 1=highest>
}

CURRENT RESULTS SUMMARY:
$SUMMARY

$ARTIFACT_VIEW_LABEL
$ARTIFACT_VIEW

GENERATE NOW. Output exactly $N lines of JSONL. No prose.
PROMPT

exit 0
