#!/usr/bin/env bash
# Results summary for hypothesis refill in autoresearch-loop.
#
# Analyzes results.tsv to produce a structured summary the LLM uses
# for hypothesis generation. Deterministic data extraction — judgment
# happens in the skill, not here.
#
# Usage:
#   autoresearch-results-summary.sh <results_tsv>
#
# Output (stdout): structured summary
#
# Exit codes: 0 = success, 1 = file not found or empty

set -euo pipefail

RESULTS_TSV="${1:?Usage: autoresearch-results-summary.sh <results_tsv>}"

if [ ! -f "$RESULTS_TSV" ] || [ ! -s "$RESULTS_TSV" ]; then
    echo "No results to summarize" >&2
    exit 1
fi

# Skip header
ROWS=$(tail -n +2 "$RESULTS_TSV")
TOTAL=$(echo "$ROWS" | wc -l)

echo "=== AUTORESEARCH RESULTS SUMMARY ==="
echo "Total iterations: $TOTAL"
echo ""

# Decision distribution
echo "--- Decision Distribution ---"
echo "$ROWS" | cut -f5 | sort | uniq -c | sort -rn
echo ""

# Discard taxonomy (if present)
DISCARDS=$(echo "$ROWS" | awk -F'\t' '$5 ~ /discard/' | cut -f7 | grep -v '^$' || true)
if [ -n "$DISCARDS" ]; then
    echo "--- Discard Taxonomy ---"
    echo "$DISCARDS" | sort | uniq -c | sort -rn
    echo ""
fi

# Keeps — what worked
KEEPS=$(echo "$ROWS" | awk -F'\t' '$5 ~ /keep/')
if [ -n "$KEEPS" ]; then
    echo "--- Kept Hypotheses ---"
    echo "$KEEPS" | awk -F'\t' '{printf "  %s: E=%s C=%s S=%s (%s)\n", $1, $2, $3, $4, $5}'
    echo ""
fi

# Metric trajectory (first and last baselines)
FIRST_E=$(echo "$ROWS" | head -1 | cut -f2)
LAST_KEEP=$(echo "$ROWS" | awk -F'\t' '$5 ~ /keep/' | tail -1)
if [ -n "$LAST_KEEP" ]; then
    LAST_E=$(echo "$LAST_KEEP" | cut -f2)
    LAST_C=$(echo "$LAST_KEEP" | cut -f3)
    LAST_S=$(echo "$LAST_KEEP" | cut -f4)
    echo "--- Metric Trajectory ---"
    echo "  Current best: E=$LAST_E C=$LAST_C S=$LAST_S"
fi
echo ""

# Attributable ratio
ATTR_TRUE=$(echo "$ROWS" | cut -f6 | grep -c 'true' || true)
echo "--- Attribution ---"
echo "  Attributable: $ATTR_TRUE/$TOTAL"
echo ""

# Recent streak (last 5)
echo "--- Recent (last 5) ---"
echo "$ROWS" | tail -5 | awk -F'\t' '{printf "  %s → %s\n", $1, $5}'
