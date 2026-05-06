#!/usr/bin/env bash
# autoresearch-holdout-check.sh — Re-measure effectiveness on holdout fixtures
# after a KEEP. If train metric improved but holdout did not, the change
# overfit to the training signal — flag as Goodhart suspect.
#
# Phase 0 must split quality_test_inputs into:
#   { "train_paths": [...], "holdout_paths": [...] }
# Existing single-list "paths" still works (acts as train, holdout skipped).
#
# Usage:
#   autoresearch-holdout-check.sh <metrics.json> <train_E_baseline> <train_E_current>
#
# Output (TSV): holdout_E_baseline\tholdout_E_current\tholdout_delta_pct\tdivergence
# divergence ∈ {agree, suspect, baseline_only}
#
# Exit codes:
#   0 = check ran (read divergence column for verdict)
#   2 = no holdout configured (skipped)
#   3 = config error
set -euo pipefail

METRICS="${1:?metrics.json required}"
TRAIN_E_BASE="${2:?train_E_baseline required}"
TRAIN_E_CUR="${3:?train_E_current required}"

[[ -f "$METRICS" ]] || { echo "metrics file not found: $METRICS" >&2; exit 3; }

HOLDOUT_PATHS=$(jq -r '.quality_test_inputs.holdout_paths // empty | if type=="array" then join(" ") else . end' "$METRICS")
if [[ -z "$HOLDOUT_PATHS" ]]; then
  echo "no holdout_paths configured — skipping holdout check" >&2
  exit 2
fi

E_CMD_TEMPLATE=$(jq -r '.effectiveness.command // empty' "$METRICS")
[[ -z "$E_CMD_TEMPLATE" ]] && { echo "effectiveness.command missing in $METRICS" >&2; exit 3; }

HOLDOUT_INPUTS_VAR=$(jq -r '.effectiveness.holdout_inputs_var // "QUALITY_TEST_INPUTS"' "$METRICS")

# Run effectiveness command twice — once at HEAD~1 (proxy for baseline pre-keep),
# once at HEAD (current). Caller should invoke this immediately after a KEEP
# while baseline_commit and HEAD differ by exactly one commit.
BASELINE_COMMIT=$(git rev-parse HEAD~1 2>/dev/null || echo "")
CURRENT_COMMIT=$(git rev-parse HEAD)
[[ -z "$BASELINE_COMMIT" ]] && { echo "cannot resolve HEAD~1 — need at least 2 commits on branch" >&2; exit 3; }

run_holdout() {
  local commit="$1"
  git -c advice.detachedHead=false checkout -q "$commit"
  # shellcheck disable=SC2086
  local out
  out=$(env "$HOLDOUT_INPUTS_VAR=$HOLDOUT_PATHS" timeout 120 bash -c "$E_CMD_TEMPLATE" 2>/dev/null || echo "ERROR")
  echo "$out"
}

ORIG_HEAD=$(git rev-parse HEAD)
HOLDOUT_BASE=$(run_holdout "$BASELINE_COMMIT")
HOLDOUT_CUR=$(run_holdout "$CURRENT_COMMIT")
git checkout -q "$ORIG_HEAD"

if [[ "$HOLDOUT_BASE" == "ERROR" || "$HOLDOUT_CUR" == "ERROR" ]]; then
  echo "holdout measurement failed — check $E_CMD_TEMPLATE supports $HOLDOUT_INPUTS_VAR" >&2
  exit 3
fi

# Compute deltas
TRAIN_DELTA_PCT=$(python3 -c "b=$TRAIN_E_BASE; c=$TRAIN_E_CUR; print(0.0 if b==0 else (c-b)/abs(b)*100)")
HOLDOUT_DELTA_PCT=$(python3 -c "b=$HOLDOUT_BASE; c=$HOLDOUT_CUR; print(0.0 if b==0 else (c-b)/abs(b)*100)")

# Divergence: train improved >1% but holdout did not move >0.5% in same direction
DIVERGENCE=$(python3 <<PY
t=$TRAIN_DELTA_PCT
h=$HOLDOUT_DELTA_PCT
direction = lambda x: 1 if x > 0.5 else (-1 if x < -0.5 else 0)
td, hd = direction(t), direction(h)
if abs(t) <= 1.0:
    print("agree")
elif td == hd and hd != 0:
    print("agree")
elif td != 0 and hd == 0:
    print("suspect")
elif td != 0 and hd != 0 and td != hd:
    print("suspect")
else:
    print("agree")
PY
)

printf '%s\t%s\t%.2f\t%s\n' "$HOLDOUT_BASE" "$HOLDOUT_CUR" "$HOLDOUT_DELTA_PCT" "$DIVERGENCE"
exit 0
