#!/usr/bin/env bash
# Schema validator for autoresearch-metrics.json.
#
# Checks:
#   1. All three metrics have populated derived_from fields
#   2. All measurement commands return a single number
#   3. quality_test_inputs paths exist on disk
#   4. Overrides (if present) are well-formed
#
# Usage:
#   autoresearch-validate.sh <metrics_json>
#
# Output (stderr): validation errors
# Exit codes: 0 = valid, 1 = invalid

set -euo pipefail

METRICS_JSON="${1:?Usage: autoresearch-validate.sh <metrics_json>}"
ERRORS=0

err() {
    echo "VALIDATION ERROR: $1" >&2
    ERRORS=$((ERRORS + 1))
}

if [ ! -f "$METRICS_JSON" ]; then
    echo "File not found: $METRICS_JSON" >&2
    exit 1
fi

# Check derived_from fields
for metric in effectiveness efficiency simplicity; do
    derived=$(jq -r ".$metric.derived_from // empty" "$METRICS_JSON")
    if [ -z "$derived" ]; then
        err "$metric.derived_from is empty — re-run elicitation Q2/Q4/Q5"
    fi
done

# Check measurement commands return a single number.
# Accepts .command (string) or .command_sequence (array); sequence runs all
# steps, suppressing stdout of all but the last.
resolve_validate_cmd() {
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
        jq -r ".$metric.command // empty" "$METRICS_JSON"
    fi
}

for metric in effectiveness efficiency simplicity; do
    cmd=$(resolve_validate_cmd "$metric")
    if [ -z "$cmd" ] || [ "$cmd" = "set -e; " ]; then
        err "$metric: requires .command or .command_sequence"
        continue
    fi

    result=$(timeout 30 bash -c "$cmd" 2>/dev/null) || {
        err "$metric command failed (exit $?)"
        continue
    }

    if ! echo "$result" | grep -qE '^-?[0-9]+\.?[0-9]*$'; then
        err "$metric command returned non-scalar: '$result'"
    fi
done

# Check quality_test_inputs paths exist
if jq -e '.quality_test_inputs.paths' "$METRICS_JSON" >/dev/null 2>&1; then
    while IFS= read -r path; do
        if [ ! -e "$path" ]; then
            err "quality_test_inputs path not found: $path"
        fi
    done < <(jq -r '.quality_test_inputs.paths[]' "$METRICS_JSON")
else
    err "quality_test_inputs.paths missing — re-run elicitation Q7"
fi

# Check overrides (optional)
if jq -e '.overrides' "$METRICS_JSON" >/dev/null 2>&1; then
    override_count=$(jq '.overrides | length' "$METRICS_JSON")
    for idx in $(seq 0 $((override_count - 1))); do
        name=$(jq -r ".overrides[$idx].name // empty" "$METRICS_JSON")
        cmd=$(jq -r ".overrides[$idx].command // empty" "$METRICS_JSON")
        veto=$(jq -r ".overrides[$idx].veto_on // empty" "$METRICS_JSON")

        [ -z "$name" ] && err "overrides[$idx].name is empty"
        [ -z "$cmd" ] && err "overrides[$idx].command is empty"
        [ -z "$veto" ] && err "overrides[$idx].veto_on is empty"
    done
fi

if [ "$ERRORS" -gt 0 ]; then
    echo "$ERRORS validation error(s) found" >&2
    exit 1
fi

echo "Metrics validated: 3 scalars + $(jq '.quality_test_inputs.paths | length' "$METRICS_JSON") inputs" >&2
