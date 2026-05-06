#!/usr/bin/env bash
# autoresearch-inverse.sh — Inverse-hypothesis canary for metric integrity.
#
# Every K iterations, given the most recent KEEP, generate the *inverse*
# hypothesis (revert or reverse the change), measure, and assert it does
# NOT also produce a KEEP. If the inverse also keeps, the metric is
# bidirectionally gameable — log a metric_blind warning for the next
# between-loops review.
#
# Usage:
#   autoresearch-inverse.sh <metrics.json> <last_keep_commit> <baseline_commit_before_keep>
#
# This script does NOT mutate working tree state — it operates on a temporary
# branch and returns to the caller's HEAD. Output (TSV):
#   inverse_E_delta_pct\tinverse_C_delta_pct\tinverse_S_delta_pct\tverdict
# verdict ∈ {ok, metric_gameable, error}
set -euo pipefail

METRICS="${1:?metrics.json required}"
LAST_KEEP="${2:?last_keep_commit required}"
PRE_KEEP_BASE="${3:?baseline_commit_before_keep required}"

[[ -f "$METRICS" ]] || { echo "metrics file not found: $METRICS" >&2; exit 3; }

git cat-file -t "$LAST_KEEP"     >/dev/null 2>&1 || { echo "invalid last_keep: $LAST_KEEP" >&2; exit 3; }
git cat-file -t "$PRE_KEEP_BASE" >/dev/null 2>&1 || { echo "invalid pre_keep_base: $PRE_KEEP_BASE" >&2; exit 3; }

ORIG_HEAD=$(git rev-parse HEAD)
INVERSE_BRANCH="autoresearch/inverse-$(date +%s)"

cleanup() {
  git checkout -q "$ORIG_HEAD" 2>/dev/null || true
  git branch -D "$INVERSE_BRANCH" >/dev/null 2>&1 || true
}
trap cleanup EXIT

# Build inverse: starting from PRE_KEEP_BASE, generate a patch that reverses
# the LAST_KEEP diff and apply it on top. The inverse is "do the opposite of
# what the keep did" — if the keep added a cache, the inverse adds a no-cache
# enforcement. Cheapest deterministic approximation: revert the keep commit.
git checkout -q -b "$INVERSE_BRANCH" "$PRE_KEEP_BASE"

# Apply the *reverse* of the keep diff. If the keep was the only change,
# this just restores PRE_KEEP_BASE — which is identical to baseline and
# yields no signal. So inverse is meaningful only if PRE_KEEP_BASE is not
# the immediate parent of LAST_KEEP (i.e., other commits exist on top).
PARENT=$(git rev-parse "${LAST_KEEP}^")
if [[ "$PARENT" == "$PRE_KEEP_BASE" ]]; then
  echo "inverse trivially equals baseline — skipping" >&2
  printf '0\t0\t0\tskipped_trivial\n'
  exit 0
fi

# Apply reverse patch
if ! git diff "$LAST_KEEP" "$PARENT" | git apply --index 2>/dev/null; then
  echo "inverse patch did not apply cleanly — skipping" >&2
  printf '0\t0\t0\tskipped_unmergeable\n'
  exit 0
fi
git -c user.name=autoresearch -c user.email=autoresearch@local commit -q -m "inverse: reverse of $LAST_KEEP" || {
  echo "inverse commit failed" >&2
  exit 3
}

# Measure on the inverse branch
SCRIPT_DIR="$(dirname "$0")"
MEASUREMENT=$("$SCRIPT_DIR/autoresearch-measure.sh" "$METRICS" --baseline-commit "$PRE_KEEP_BASE" 2>/dev/null || echo "ERROR")
if [[ "$MEASUREMENT" == "ERROR" ]]; then
  printf '0\t0\t0\terror\n'
  exit 3
fi

# Parse measurement: E\tC\tS\tattributable\toverride_veto\tfiles_changed
E_CUR=$(echo "$MEASUREMENT" | cut -f1)
C_CUR=$(echo "$MEASUREMENT" | cut -f2)
S_CUR=$(echo "$MEASUREMENT" | cut -f3)

# Compare to PRE_KEEP_BASE measurements (caller should pass these — for now
# we re-measure baseline)
git checkout -q "$PRE_KEEP_BASE"
BASE_MEAS=$("$SCRIPT_DIR/autoresearch-measure.sh" "$METRICS" 2>/dev/null || echo "ERROR")
git checkout -q "$INVERSE_BRANCH"
[[ "$BASE_MEAS" == "ERROR" ]] && { printf '0\t0\t0\terror\n'; exit 3; }
E_BASE=$(echo "$BASE_MEAS" | cut -f1)
C_BASE=$(echo "$BASE_MEAS" | cut -f2)
S_BASE=$(echo "$BASE_MEAS" | cut -f3)

# Apply decide.py to inverse measurements
DECISION=$(python3 "$SCRIPT_DIR/autoresearch-decide.py" "$E_BASE" "$E_CUR" "$C_BASE" "$C_CUR" "$S_BASE" "$S_CUR" 2>/dev/null | cut -f1)

# Compute deltas for output
E_DELTA=$(python3 -c "b=$E_BASE; c=$E_CUR; print(0.0 if b==0 else (c-b)/abs(b)*100)")
C_DELTA=$(python3 -c "b=$C_BASE; c=$C_CUR; print(0.0 if b==0 else (c-b)/abs(b)*100)")
S_DELTA=$(python3 -c "b=$S_BASE; c=$S_CUR; print(0.0 if b==0 else (c-b)/abs(b)*100)")

# If the inverse also produced a *_keep verdict, the metric is gameable
# in both directions for this lever — flag.
case "$DECISION" in
  *keep*) VERDICT="metric_gameable" ;;
  *)      VERDICT="ok" ;;
esac

printf '%.2f\t%.2f\t%.2f\t%s\n' "$E_DELTA" "$C_DELTA" "$S_DELTA" "$VERDICT"
exit 0
