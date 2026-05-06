#!/usr/bin/env bash
# Initialization for autoresearch-loop.
#
# Checks preconditions, creates dedicated branch, measures baseline,
# runs null hypothesis gate.
#
# Usage:
#   autoresearch-init.sh <metrics_json>
#
# Output (stdout, on success):
#   BASELINE_COMMIT=<sha>
#   BRANCH=<branch_name>
#   ORIGIN_BRANCH=<original_branch>
#   E_BASELINE=<value>
#   C_BASELINE=<value>
#   S_BASELINE=<value>
#
# Exit codes:
#   0 = initialized, baseline measured, null hypothesis passed
#   1 = working tree dirty
#   2 = metrics validation failed
#   3 = null hypothesis failed (metrics non-deterministic)
#   4 = pre_baseline command failed
#
# Environment variable escape hatches:
#   AUTORESEARCH_INIT_RUNS  — variance runs during init only (default: inherits
#                              AUTORESEARCH_VARIANCE_RUNS, which defaults to 3).
#                              Set to 1 for expensive pipelines (2hr+/run).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
METRICS_JSON="${1:?Usage: autoresearch-init.sh <metrics_json>}"

# Cap variance runs during init for expensive pipelines
if [ -n "${AUTORESEARCH_INIT_RUNS:-}" ]; then
    export AUTORESEARCH_VARIANCE_RUNS="$AUTORESEARCH_INIT_RUNS"
fi

# --- Precondition: python3 available ---
if ! command -v python3 &>/dev/null; then
    echo "ERROR: python3 required but not found. Scripts use it for numeric comparisons." >&2
    exit 1
fi

# --- Precondition: clean working tree ---
if ! git diff --quiet || ! git diff --cached --quiet; then
    if [[ "${AUTORESEARCH_ALLOW_DIRTY:-}" == "1" ]]; then
        echo "WARN: Working tree not clean — proceeding anyway (AUTORESEARCH_ALLOW_DIRTY=1)" >&2
    else
        echo "ERROR: Working tree not clean. Commit or stash first (or set AUTORESEARCH_ALLOW_DIRTY=1)." >&2
        git status --short >&2
        exit 1
    fi
fi

# --- Validate metrics ---
if [ -x "$SCRIPT_DIR/autoresearch-validate.sh" ]; then
    "$SCRIPT_DIR/autoresearch-validate.sh" "$METRICS_JSON" || exit 2
fi

# --- Pre-baseline setup ---
PRE_BASELINE=$(jq -r '.pre_baseline // empty' "$METRICS_JSON")
if [ -n "$PRE_BASELINE" ]; then
    echo "Running pre_baseline setup..." >&2
    bash -c "$PRE_BASELINE" || {
        echo "ERROR: pre_baseline failed — aborting init" >&2
        exit 4
    }
fi

# --- Create dedicated branch ---
TAG="autoresearch/$(date +%Y%m%d-%H%M)"
ORIGIN_BRANCH=$(git rev-parse --abbrev-ref HEAD)
BASELINE_COMMIT=$(git rev-parse HEAD)
git checkout -b "$TAG" >/dev/null 2>&1

echo "BRANCH=$TAG"
echo "ORIGIN_BRANCH=$ORIGIN_BRANCH"
echo "BASELINE_COMMIT=$BASELINE_COMMIT"

# --- Baseline measurement ---
BASELINE=$("$SCRIPT_DIR/autoresearch-measure.sh" "$METRICS_JSON" --baseline-commit "$BASELINE_COMMIT")
E_BASELINE=$(echo "$BASELINE" | cut -f1)
C_BASELINE=$(echo "$BASELINE" | cut -f2)
S_BASELINE=$(echo "$BASELINE" | cut -f3)

echo "E_BASELINE=$E_BASELINE"
echo "C_BASELINE=$C_BASELINE"
echo "S_BASELINE=$S_BASELINE"

# --- Null hypothesis gate ---
# Measure again with no changes. Should produce E= $= S= → discard.
NULL=$("$SCRIPT_DIR/autoresearch-measure.sh" "$METRICS_JSON" --baseline-commit "$BASELINE_COMMIT")
E_NULL=$(echo "$NULL" | cut -f1)
C_NULL=$(echo "$NULL" | cut -f2)
S_NULL=$(echo "$NULL" | cut -f3)

NULL_DECISION=$(python3 "$SCRIPT_DIR/autoresearch-decide.py" \
    "$E_BASELINE" "$E_NULL" \
    "$C_BASELINE" "$C_NULL" \
    "$S_BASELINE" "$S_NULL" | cut -f1)

if [ "$NULL_DECISION" != "discard" ]; then
    echo "NULL HYPOTHESIS FAILED: expected 'discard', got '$NULL_DECISION'" >&2
    echo "Metrics are non-deterministic. Baseline: E=$E_BASELINE C=$C_BASELINE S=$S_BASELINE" >&2
    echo "Null re-measure: E=$E_NULL C=$C_NULL S=$S_NULL" >&2
    # Return to original branch
    git checkout "$ORIGIN_BRANCH" >/dev/null 2>&1
    git branch -D "$TAG" >/dev/null 2>&1
    exit 3
fi

echo "NULL_HYPOTHESIS=passed"
