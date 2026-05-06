#!/usr/bin/env bash
# Discard taxonomy classifier for autoresearch-loop.
#
# Classifies a discard into: identical | data_gated | metric_blind | noise | wrong_lever | coupled_regression | overshoot
#
# Usage:
#   autoresearch-classify.sh <E_base> <E_cur> <C_base> <C_cur> <S_base> <S_cur> <E_state> <C_state> <S_state> [--identical] [--data-gated] [--metric-blind]
#
# Output (stdout, one line): the discard type
#
# Flags:
#   --identical     Output was bit-for-bit identical to baseline. Auto-detected if all 3
#                   metrics are exactly equal to baseline, but can be forced by LLM when
#                   output hashes match even if metrics differ slightly due to noise.
#   --data-gated    Input doesn't hit the code path (LLM judgment — hypothesis targets a
#                   path requiring input characteristics absent from quality_test_inputs).
#                   Recovery: expand fixtures. Decide DURING hypothesis formulation.
#   --metric-blind  Code path ran but the metric can't perceive the effect (LLM judgment
#                   after instrumenting the path). Recovery: redesign the metric, not retry.
#                   Distinguish from --data-gated: path runs + metric flat = blind.
#
# Exit codes: 0 = classified, 1 = invalid input

set -euo pipefail

if [ $# -lt 9 ]; then
    echo "Usage: autoresearch-classify.sh E_base E_cur C_base C_cur S_base S_cur E_state C_state S_state [--identical] [--data-gated] [--metric-blind]" >&2
    exit 1
fi

E_BASE="$1"; E_CUR="$2"
C_BASE="$3"; C_CUR="$4"
S_BASE="$5"; S_CUR="$6"
E_STATE="$7"; C_STATE="$8"; S_STATE="$9"
shift 9

IDENTICAL=false
DATA_GATED=false
METRIC_BLIND=false
for arg in "$@"; do
    case "$arg" in
        --identical) IDENTICAL=true ;;
        --data-gated) DATA_GATED=true ;;
        --metric-blind) METRIC_BLIND=true ;;
    esac
done

if [ "$DATA_GATED" = "true" ] && [ "$METRIC_BLIND" = "true" ]; then
    echo "autoresearch-classify: --data-gated and --metric-blind are mutually exclusive" >&2
    exit 1
fi

# Auto-detect identical: all 3 metrics exactly equal to baseline
if [ "$IDENTICAL" != "true" ]; then
    if python3 -c "exit(0 if $E_CUR == $E_BASE and $C_CUR == $C_BASE and $S_CUR == $S_BASE else 1)" 2>/dev/null; then
        IDENTICAL=true
    fi
fi

# Identical output — provably no-op
if [ "$IDENTICAL" = "true" ]; then
    echo "identical"
    exit 0
fi

# data_gated — input doesn't hit the code path
if [ "$DATA_GATED" = "true" ]; then
    echo "data_gated"
    exit 0
fi

# metric_blind — code path ran but metric can't perceive the effect
if [ "$METRIC_BLIND" = "true" ]; then
    echo "metric_blind"
    exit 0
fi

# Compute relative deltas
e_delta=$(python3 -c "print(abs($E_CUR - $E_BASE) / max(abs($E_BASE), 0.001))")
c_delta=$(python3 -c "print(abs($C_CUR - $C_BASE) / max(abs($C_BASE), 0.001))")
s_delta=$(python3 -c "print(abs($S_CUR - $S_BASE) / max(abs($S_BASE), 1))")

# Noise: all metrics moved < 0.5%
if python3 -c "exit(0 if $e_delta < 0.005 and $c_delta < 0.005 and $s_delta < 0.005 else 1)"; then
    echo "noise"
# Coupled regression: E improved but trade-off too steep
elif [ "$E_STATE" = "+" ]; then
    echo "coupled_regression"
# Overshoot: E regressed by >5%
elif python3 -c "exit(0 if $e_delta > 0.05 else 1)" && [ "$E_STATE" = "-" ]; then
    echo "overshoot"
# Wrong lever: E unchanged, something else regressed
elif [ "$E_STATE" = "=" ] && { [ "$C_STATE" = "-" ] || [ "$S_STATE" = "-" ]; }; then
    echo "wrong_lever"
# Default
else
    echo "wrong_lever"
fi
