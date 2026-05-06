#!/usr/bin/env bash
# Single-iteration pipeline for autoresearch-loop.
#
# Chains: measure → decide → classify (if discard) → convergence → log
# into one tool call instead of 5.
#
# Usage:
#   autoresearch-iterate.sh <metrics_json> <results_tsv> <hypothesis_id> \
#     <E_baseline> <C_baseline> <S_baseline> <baseline_commit> \
#     [--data-gated] [--metric-blind] [--convergence-state <path>]
#
# --data-gated:    pre-measurement short-circuit (input doesn't hit the code path).
# --metric-blind:  post-measurement hint — forces classify to emit metric_blind when
#                  the verdict is a discard (path ran but metric can't see the effect).
#
# Output (stdout, structured):
#   VERDICT=<strong_keep|keep|trade_keep|trade_discard|discard|hard_discard>
#   E_STATE=<+|=|->  C_STATE=<+|=|->  S_STATE=<+|=|->
#   E_CUR=<value>  C_CUR=<value>  S_CUR=<value>
#   E_DELTA=<pct>  C_DELTA=<pct>  S_DELTA=<pct>
#   ATTRIBUTABLE=<true|false>
#   OVERRIDE_VETO=<true|false>
#   DISCARD_TYPE=<type|->
#   CONVERGENCE=<signal>
#   LOGGED=<true|false>
#
# Exit codes:
#   0 = iteration complete
#   1 = measurement failed (crash/timeout)
#   2 = invalid input

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

METRICS_JSON="${1:?Usage: autoresearch-iterate.sh <metrics> <results> <hypo> <E_b> <C_b> <S_b> <baseline_commit>}"
RESULTS_TSV="$2"
HYPO_ID="$3"
E_BASELINE="$4"
C_BASELINE="$5"
S_BASELINE="$6"
BASELINE_COMMIT="$7"
shift 7

DATA_GATED=false
METRIC_BLIND=false
CONVERGENCE_STATE="/tmp/autoresearch-convergence.state"

while [ $# -gt 0 ]; do
    case "$1" in
        --data-gated) DATA_GATED=true; shift ;;
        --metric-blind) METRIC_BLIND=true; shift ;;
        --convergence-state) CONVERGENCE_STATE="$2"; shift 2 ;;
        *) shift ;;
    esac
done

if [ "$DATA_GATED" = "true" ] && [ "$METRIC_BLIND" = "true" ]; then
    echo "autoresearch-iterate: --data-gated and --metric-blind are mutually exclusive" >&2
    exit 2
fi

# --- Data-gated short circuit ---
if [ "$DATA_GATED" = "true" ]; then
    "$SCRIPT_DIR/autoresearch-log.sh" "$RESULTS_TSV" "$HYPO_ID" \
        "$E_BASELINE" "$C_BASELINE" "$S_BASELINE" "discard" "true" "data_gated"

    CONV=$("$SCRIPT_DIR/autoresearch-convergence.sh" "discard" "=" "=" "=" "$CONVERGENCE_STATE")

    echo "VERDICT=discard"
    echo "E_STATE==  C_STATE==  S_STATE=="
    echo "E_CUR=$E_BASELINE  C_CUR=$C_BASELINE  S_CUR=$S_BASELINE"
    echo "E_DELTA=0  C_DELTA=0  S_DELTA=0"
    echo "ATTRIBUTABLE=true"
    echo "OVERRIDE_VETO=false"
    echo "DISCARD_TYPE=data_gated"
    echo "CONVERGENCE=$CONV"
    echo "LOGGED=true"
    exit 0
fi

# --- Measure ---
MEASURE_OUT=$("$SCRIPT_DIR/autoresearch-measure.sh" "$METRICS_JSON" --baseline-commit "$BASELINE_COMMIT") || {
    echo "MEASUREMENT_FAILED=true"
    exit 1
}

E_CUR=$(echo "$MEASURE_OUT" | cut -f1)
C_CUR=$(echo "$MEASURE_OUT" | cut -f2)
S_CUR=$(echo "$MEASURE_OUT" | cut -f3)
ATTRIBUTABLE=$(echo "$MEASURE_OUT" | cut -f4)
OVERRIDE_VETO=$(echo "$MEASURE_OUT" | cut -f5)

# --- Decide ---
DECIDE_OUT=$(python3 "$SCRIPT_DIR/autoresearch-decide.py" \
    "$E_BASELINE" "$E_CUR" "$C_BASELINE" "$C_CUR" "$S_BASELINE" "$S_CUR")

VERDICT=$(echo "$DECIDE_OUT" | cut -f1)
E_STATE=$(echo "$DECIDE_OUT" | cut -f2)
C_STATE=$(echo "$DECIDE_OUT" | cut -f3)
S_STATE=$(echo "$DECIDE_OUT" | cut -f4)
E_DELTA=$(echo "$DECIDE_OUT" | cut -f5)
C_DELTA=$(echo "$DECIDE_OUT" | cut -f6)
S_DELTA=$(echo "$DECIDE_OUT" | cut -f7)

# Override veto
if [ "$OVERRIDE_VETO" = "true" ]; then
    VERDICT="hard_discard"
fi

# --- Classify (if discard) ---
DISCARD_TYPE="-"
if [[ "$VERDICT" == *discard* ]]; then
    CLASSIFY_ARGS=("$E_BASELINE" "$E_CUR" "$C_BASELINE" "$C_CUR" "$S_BASELINE" "$S_CUR" \
        "$E_STATE" "$C_STATE" "$S_STATE")
    if [ "$METRIC_BLIND" = "true" ]; then
        CLASSIFY_ARGS+=(--metric-blind)
    fi
    DISCARD_TYPE=$("$SCRIPT_DIR/autoresearch-classify.sh" "${CLASSIFY_ARGS[@]}")
fi

# --- Log ---
"$SCRIPT_DIR/autoresearch-log.sh" "$RESULTS_TSV" "$HYPO_ID" \
    "$E_CUR" "$C_CUR" "$S_CUR" "$VERDICT" "$ATTRIBUTABLE" "$DISCARD_TYPE"

# --- Convergence ---
CONV=$("$SCRIPT_DIR/autoresearch-convergence.sh" "$VERDICT" "$E_STATE" "$C_STATE" "$S_STATE" "$CONVERGENCE_STATE")

# --- Output ---
echo "VERDICT=$VERDICT"
echo "E_STATE=$E_STATE  C_STATE=$C_STATE  S_STATE=$S_STATE"
echo "E_CUR=$E_CUR  C_CUR=$C_CUR  S_CUR=$S_CUR"
echo "E_DELTA=$E_DELTA  C_DELTA=$C_DELTA  S_DELTA=$S_DELTA"
echo "ATTRIBUTABLE=$ATTRIBUTABLE"
echo "OVERRIDE_VETO=$OVERRIDE_VETO"
echo "DISCARD_TYPE=$DISCARD_TYPE"
echo "CONVERGENCE=$CONV"
echo "LOGGED=true"
