#!/usr/bin/env bash
# Measurement harness for autoresearch-loop.
#
# Runs all metric commands from autoresearch-metrics.json with:
# - Variance checking (3-run, uses mean if >5% deviation)
# - Timeout + hang detection
# - Cache clearing before measurement
# - Attribution check (single-file change)
# - Override metric veto
#
# Usage:
#   autoresearch-measure.sh <metrics_json> [--baseline-commit <sha>]
#
# Output (stdout, tab-separated):
#   E_value  C_value  S_value  attributable  override_veto  files_changed
#
# Environment variable escape hatches:
#   AUTORESEARCH_METRIC_TIMEOUT   — per-command timeout in seconds (default: 120)
#   AUTORESEARCH_VARIANCE_RUNS    — number of runs for variance check (default: 3)
#   AUTORESEARCH_VARIANCE_THRESHOLD — max deviation before using mean (default: 0.05)
#   AUTORESEARCH_EXTRA_CACHE_CLEAR — extra glob pattern to clear before measurement
#                                    e.g. "/tmp/my-project-cache-*"
#   AUTORESEARCH_SKIP_CACHE_CLEAR — set to "true" to skip all cache clearing
#
# Exit codes:
#   0 = all metrics measured
#   1 = metric command crashed
#   2 = metric command timed out (hung)
#   3 = invalid metrics file

set -euo pipefail

METRICS_JSON="${1:?Usage: autoresearch-measure.sh <metrics_json> [--baseline-commit <sha>]}"
BASELINE_COMMIT=""
METRIC_TIMEOUT="${AUTORESEARCH_METRIC_TIMEOUT:-120}"
VARIANCE_RUNS="${AUTORESEARCH_VARIANCE_RUNS:-3}"
VARIANCE_THRESHOLD="${AUTORESEARCH_VARIANCE_THRESHOLD:-0.05}"

shift
while [ $# -gt 0 ]; do
    case "$1" in
        --baseline-commit) BASELINE_COMMIT="$2"; shift 2 ;;
        --timeout) METRIC_TIMEOUT="$2"; shift 2 ;;
        *) shift ;;
    esac
done

if [ ! -f "$METRICS_JSON" ]; then
    echo "Metrics file not found: $METRICS_JSON" >&2
    exit 3
fi

# Build a shell string for a metric's command.
# If command_sequence is present, runs each step in order; only the last
# step's stdout is captured (earlier steps redirect to /dev/null).
# Falls back to .command for single-command metrics.
resolve_cmd() {
    local metric="$1"
    if jq -e ".$metric.command_sequence" "$METRICS_JSON" >/dev/null 2>&1; then
        jq -r --arg m "$metric" '
            .[$m].command_sequence as $seq |
            ($seq | length) as $n |
            "set -e; " + (
                [range($n) |
                    if . < ($n - 1)
                    then $seq[.] + " >/dev/null 2>&1"
                    else $seq[.]
                    end
                ] | join("; ")
            )
        ' "$METRICS_JSON"
    else
        jq -r ".$metric.command" "$METRICS_JSON"
    fi
}

E_CMD=$(resolve_cmd effectiveness)
C_CMD=$(resolve_cmd efficiency)
S_CMD=$(resolve_cmd simplicity)

# Clear known caches before measurement
if [ "${AUTORESEARCH_SKIP_CACHE_CLEAR:-false}" != "true" ]; then
    rm -f /tmp/anti-pattern-cache-* /tmp/codebase-analytics-* 2>/dev/null
    if [ -n "${AUTORESEARCH_EXTRA_CACHE_CLEAR:-}" ]; then
        # shellcheck disable=SC2086
        rm -f $AUTORESEARCH_EXTRA_CACHE_CLEAR 2>/dev/null
    fi
fi

# Check for untracked files (contamination signal)
UNTRACKED=$(git status --porcelain | grep -c '^?' || true)
if [ "$UNTRACKED" -gt 0 ]; then
    echo "WARNING: $UNTRACKED untracked files during measurement" >&2
fi

measure_with_variance() {
    local cmd="$1" label="$2"
    local results=()
    local i

    # First run
    local result
    result=$(timeout "$METRIC_TIMEOUT" bash -c "$cmd" 2>/dev/null) || {
        local ec=$?
        if [ $ec -eq 124 ]; then
            echo "HUNG: $label timed out after ${METRIC_TIMEOUT}s" >&2
            exit 2
        else
            echo "CRASH: $label exited $ec" >&2
            exit 1
        fi
    }

    if [ -z "$result" ]; then
        echo "CRASH: $label returned empty" >&2
        exit 1
    fi

    results+=("$result")

    # Additional runs for variance check
    for i in $(seq 2 "$VARIANCE_RUNS"); do
        local r
        r=$(timeout "$METRIC_TIMEOUT" bash -c "$cmd" 2>/dev/null) || true
        [ -n "$r" ] && results+=("$r")
    done

    # Check variance; use mean if deviation exceeds threshold
    if [ ${#results[@]} -ge "$VARIANCE_RUNS" ]; then
        python3 -c "
vals = [float(x) for x in '${results[*]}'.split()]
mean = sum(vals) / len(vals)
max_dev = max(abs(v - mean) / abs(mean) if mean != 0 else 0 for v in vals)
print(f'{mean:.6f}' if max_dev > $VARIANCE_THRESHOLD else f'{vals[0]:.6f}')
"
    else
        echo "$result"
    fi
}

E_VAL=$(measure_with_variance "$E_CMD" "effectiveness")
C_VAL=$(measure_with_variance "$C_CMD" "efficiency")
S_VAL=$(measure_with_variance "$S_CMD" "simplicity")

# Attribution check
FILES_CHANGED=0
ATTRIBUTABLE=true
if [ -n "$BASELINE_COMMIT" ]; then
    FILES_CHANGED=$(git diff "$BASELINE_COMMIT" --stat | grep -c '|' || true)
    if [ "$FILES_CHANGED" -gt 1 ]; then
        ATTRIBUTABLE=false
        echo "WARNING: $FILES_CHANGED files changed — unattributable" >&2
    fi
fi

# Override metric veto check
OVERRIDE_VETO=false
HAS_OVERRIDES=$(jq -r '.overrides // empty | length' "$METRICS_JSON" 2>/dev/null || echo "0")
if [ "$HAS_OVERRIDES" -gt 0 ]; then
    # Read baseline values for skip_when check
    E_BASE=$(jq -r '.effectiveness.baseline // empty' "$METRICS_JSON")
    C_BASE=$(jq -r '.efficiency.baseline // empty' "$METRICS_JSON")
    S_BASE=$(jq -r '.simplicity.baseline // empty' "$METRICS_JSON")
    METRICS_IDENTICAL=false
    if [ -n "$E_BASE" ] && [ -n "$C_BASE" ] && [ -n "$S_BASE" ]; then
        if python3 -c "exit(0 if $E_VAL == $E_BASE and $C_VAL == $C_BASE and $S_VAL == $S_BASE else 1)" 2>/dev/null; then
            METRICS_IDENTICAL=true
        fi
    fi

    OVERRIDE_COUNT=$(jq -r '.overrides | length' "$METRICS_JSON")
    for idx in $(seq 0 $((OVERRIDE_COUNT - 1))); do
        SKIP_WHEN=$(jq -r ".overrides[$idx].skip_when // empty" "$METRICS_JSON")

        # Honor skip_when: if metrics are identical to baseline, skip override
        if [ -n "$SKIP_WHEN" ] && [ "$METRICS_IDENTICAL" = "true" ]; then
            OVERRIDE_NAME=$(jq -r ".overrides[$idx].name" "$METRICS_JSON")
            echo "SKIP: override '$OVERRIDE_NAME' — metrics identical to baseline" >&2
            continue
        fi

        OVERRIDE_CMD=$(jq -r ".overrides[$idx].command" "$METRICS_JSON")
        VETO_ON=$(jq -r ".overrides[$idx].veto_on" "$METRICS_JSON")

        override_result=$(timeout "$METRIC_TIMEOUT" bash -c "$OVERRIDE_CMD" 2>/dev/null) || true
        if [ "$override_result" = "$VETO_ON" ]; then
            OVERRIDE_VETO=true
            OVERRIDE_NAME=$(jq -r ".overrides[$idx].name" "$METRICS_JSON")
            echo "VETO: override '$OVERRIDE_NAME' returned '$VETO_ON'" >&2
        fi
    done
fi

printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$E_VAL" "$C_VAL" "$S_VAL" "$ATTRIBUTABLE" "$OVERRIDE_VETO" "$FILES_CHANGED"
