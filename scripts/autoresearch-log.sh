#!/usr/bin/env bash
# Results logger for autoresearch-loop.
#
# Appends one row to results.tsv. Creates the file with headers if missing.
#
# Usage:
#   autoresearch-log.sh <results_tsv> <hypothesis> <E> <C> <S> <decision> <attributable> [discard_type]
#
# The cloth column (git diff summary) is auto-captured from HEAD~1.
#
# Exit codes: 0 = logged

set -euo pipefail

RESULTS_TSV="${1:?Usage: autoresearch-log.sh <results_tsv> <hypo> <E> <C> <S> <decision> <attributable> [discard_type]}"
HYPOTHESIS="$2"
E="$3"; C="$4"; S="$5"
DECISION="$6"
ATTRIBUTABLE="$7"
DISCARD_TYPE="${8:-}"

# Create with headers if missing
if [ ! -f "$RESULTS_TSV" ]; then
    printf 'hypothesis\tE\t$\tS\tdecision\tattributable\tdiscard_type\tcloth\ttimestamp\n' > "$RESULTS_TSV"
fi

# Capture cloth (compressed diff summary)
CLOTH=""
if git rev-parse HEAD~1 >/dev/null 2>&1; then
    CLOTH=$(git diff HEAD~1 --stat 2>/dev/null \
        | grep '|' \
        | sed 's/ *| */|/; s/ insertion.*//; s/ deletion.*//; s/ file.*//' \
        | tr '\n' ',' \
        | sed 's/,$//')
fi

TIMESTAMP=$(date -u +%Y-%m-%dT%H:%M:%SZ)

printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$HYPOTHESIS" "$E" "$C" "$S" "$DECISION" "$ATTRIBUTABLE" \
    "$DISCARD_TYPE" "$CLOTH" "$TIMESTAMP" >> "$RESULTS_TSV"
