#!/usr/bin/env bash
# Convergence tracker for autoresearch-loop.
#
# Maintains consecutive streak counters and emits convergence signals.
# State persists in a file between iterations.
#
# Usage:
#   autoresearch-convergence.sh <decision> <E_state> <C_state> <S_state> [state_file]
#
# Output (stdout): convergence signal or "none"
#   none              — no convergence detected
#   flat:N            — N consecutive flat iterations (no metric movement)
#   discard:N         — N consecutive discards
#   keep:N            — N consecutive keeps (informational)
#   pause             — 2+ discards, loop should pause for user input
#   force_cluster     — 3+ flat, needs force-cluster analysis
#   sunk_cost         — 5+ discards, invoke sunk-cost guardrail
#
# Exit codes: 0 = success

set -euo pipefail

DECISION="${1:?Usage: autoresearch-convergence.sh <decision> <E_state> <C_state> <S_state> [state_file]}"
E_STATE="$2"
C_STATE="$3"
S_STATE="$4"
STATE_FILE="${5:-/tmp/autoresearch-convergence.state}"

# Load or initialize state
CONSECUTIVE_FLAT=0
CONSECUTIVE_DISCARD=0
CONSECUTIVE_KEEP=0

if [ -f "$STATE_FILE" ]; then
    # shellcheck source=/dev/null
    source "$STATE_FILE"
fi

# Update counters
case "$DECISION" in
    strong_keep|keep|trade_keep)
        CONSECUTIVE_KEEP=$((CONSECUTIVE_KEEP + 1))
        CONSECUTIVE_DISCARD=0
        if [ "$E_STATE" = "=" ] && [ "$C_STATE" = "=" ] && [ "$S_STATE" = "=" ]; then
            CONSECUTIVE_FLAT=$((CONSECUTIVE_FLAT + 1))
        else
            CONSECUTIVE_FLAT=0
        fi
        ;;
    *)
        CONSECUTIVE_DISCARD=$((CONSECUTIVE_DISCARD + 1))
        CONSECUTIVE_KEEP=0
        CONSECUTIVE_FLAT=$((CONSECUTIVE_FLAT + 1))
        ;;
esac

# Persist state
cat > "$STATE_FILE" <<EOF
CONSECUTIVE_FLAT=$CONSECUTIVE_FLAT
CONSECUTIVE_DISCARD=$CONSECUTIVE_DISCARD
CONSECUTIVE_KEEP=$CONSECUTIVE_KEEP
EOF

# Thresholds (override via env vars)
THRESHOLD_SUNK_COST="${AUTORESEARCH_SUNK_COST_THRESHOLD:-5}"
THRESHOLD_FORCE_CLUSTER="${AUTORESEARCH_FORCE_CLUSTER_THRESHOLD:-3}"
THRESHOLD_PAUSE="${AUTORESEARCH_PAUSE_THRESHOLD:-2}"

# Emit signal (ordered by urgency)
if [ "$CONSECUTIVE_DISCARD" -ge "$THRESHOLD_SUNK_COST" ]; then
    echo "sunk_cost"
elif [ "$CONSECUTIVE_FLAT" -ge "$THRESHOLD_FORCE_CLUSTER" ]; then
    echo "force_cluster"
elif [ "$CONSECUTIVE_DISCARD" -ge "$THRESHOLD_PAUSE" ]; then
    echo "pause"
else
    # Informational streaks
    if [ "$CONSECUTIVE_FLAT" -gt 0 ]; then
        echo "flat:$CONSECUTIVE_FLAT"
    elif [ "$CONSECUTIVE_DISCARD" -gt 0 ]; then
        echo "discard:$CONSECUTIVE_DISCARD"
    elif [ "$CONSECUTIVE_KEEP" -gt 0 ]; then
        echo "keep:$CONSECUTIVE_KEEP"
    else
        echo "none"
    fi
fi
