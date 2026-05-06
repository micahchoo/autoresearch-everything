#!/usr/bin/env bash
# autoresearch-refill-check.sh — Validate a candidate hypothesis batch against
# the lever taxonomy and required schema fields.
#
# Enforces three structural disciplines on hypothesis refill:
#   1. Lever diversity   — batch must span >= N distinct lever families
#   2. Mechanism field   — each hypothesis must declare a non-tautological causal mechanism
#   3. Expected delta    — each hypothesis must predict E/C/S movement (used for calibration)
#
# Usage:
#   autoresearch-refill-check.sh <candidate.jsonl> <levers.json> [--min-families N]
#
# Exits 0 if batch passes; 1 with diagnostic on failure. Does NOT mutate the
# candidate file — caller decides whether to commit it as the new backlog.
set -euo pipefail

if [[ $# -lt 2 ]]; then
  sed -n '2,17p' "$0" >&2
  exit 2
fi

CANDIDATE="$1"
LEVERS="$2"
MIN_FAMILIES_OVERRIDE=""
shift 2
while [[ $# -gt 0 ]]; do
  case "$1" in
    --min-families) MIN_FAMILIES_OVERRIDE="$2"; shift 2 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done

[[ -f "$CANDIDATE" ]] || { echo "candidate file not found: $CANDIDATE" >&2; exit 1; }
[[ -f "$LEVERS"    ]] || { echo "levers file not found: $LEVERS"      >&2; exit 1; }

command -v jq >/dev/null || { echo "jq required" >&2; exit 1; }

# Extract valid family names from taxonomy
VALID_FAMILIES=$(jq -r '.families | keys[]' "$LEVERS" | sort -u)
TAXONOMY_MIN=$(jq -r '.diversity_min // 3' "$LEVERS")
MIN_FAMILIES="${MIN_FAMILIES_OVERRIDE:-$TAXONOMY_MIN}"

# Parse candidate hypotheses
COUNT=$(wc -l < "$CANDIDATE" | tr -d ' ')
[[ "$COUNT" -gt 0 ]] || { echo "FAIL: candidate file is empty" >&2; exit 1; }

ERRORS=0
LINE=0
declare -A FAMILY_COUNTS

while IFS= read -r entry; do
  LINE=$((LINE+1))
  [[ -z "$entry" ]] && continue

  # Schema check — required fields
  for field in id description expected_metric lever lever_family mechanism expected_delta; do
    val=$(echo "$entry" | jq -r ".$field // empty")
    if [[ -z "$val" ]]; then
      echo "FAIL line $LINE: missing required field '$field'" >&2
      ERRORS=$((ERRORS+1))
    fi
  done

  # Lever family must exist in taxonomy OR be 'other' with justification
  family=$(echo "$entry" | jq -r '.lever_family // empty')
  if [[ -n "$family" && "$family" != "other" ]]; then
    if ! echo "$VALID_FAMILIES" | grep -qx "$family"; then
      echo "FAIL line $LINE: lever_family '$family' not in taxonomy ($LEVERS)" >&2
      ERRORS=$((ERRORS+1))
    fi
  elif [[ "$family" == "other" ]]; then
    other_just=$(echo "$entry" | jq -r '.other_justification // empty')
    [[ -z "$other_just" ]] && {
      echo "FAIL line $LINE: lever_family='other' requires other_justification field" >&2
      ERRORS=$((ERRORS+1))
    }
  fi
  [[ -n "$family" ]] && FAMILY_COUNTS["$family"]=$((${FAMILY_COUNTS["$family"]:-0}+1))

  # Mechanism non-tautology check — heuristic: mechanism must mention something
  # other than the metric name. If it ONLY references "score", "metric",
  # "the number", "E/C/S", flag as tautological.
  mech=$(echo "$entry" | jq -r '.mechanism // empty')
  if [[ -n "$mech" ]]; then
    # Strip whitespace, lowercase
    mech_lc=$(echo "$mech" | tr '[:upper:]' '[:lower:]')
    # Tautological patterns: mechanism is just restating the metric movement
    if echo "$mech_lc" | grep -qE '^[^.]*\b(score|metric|the number|e value|c value|s value|effectiveness|efficiency|simplicity)\b[^.]*(go|will|should) (up|down|improve|increase|decrease)[^.]*$'; then
      # Check it has at least one structural noun: cache, loop, parse, match, branch, etc.
      if ! echo "$mech_lc" | grep -qE '\b(cache|loop|parse|match|branch|index|table|pass|step|stage|filter|order|input|output|file|function|call|path|tree|node|edge|state|field|param|format|prompt|example|context)\b'; then
        echo "WARN line $LINE: mechanism may be metric-tautological — '$mech'" >&2
        ERRORS=$((ERRORS+1))
      fi
    fi
    # Minimum length — under 20 chars is almost certainly empty
    if [[ ${#mech} -lt 20 ]]; then
      echo "FAIL line $LINE: mechanism too short (<20 chars) — '$mech'" >&2
      ERRORS=$((ERRORS+1))
    fi
  fi

  # expected_delta must be an object with at least one of E/C/S
  has_delta=$(echo "$entry" | jq -r '.expected_delta | (.E // .C // .S // empty)')
  if [[ -z "$has_delta" ]]; then
    echo "FAIL line $LINE: expected_delta must include at least one of E, C, S" >&2
    ERRORS=$((ERRORS+1))
  fi

done < "$CANDIDATE"

# Diversity check
DISTINCT_FAMILIES=${#FAMILY_COUNTS[@]}
if [[ "$DISTINCT_FAMILIES" -lt "$MIN_FAMILIES" ]]; then
  echo "FAIL diversity: batch covers $DISTINCT_FAMILIES lever families, required $MIN_FAMILIES" >&2
  echo "  families seen: ${!FAMILY_COUNTS[*]}" >&2
  ERRORS=$((ERRORS+1))
fi

if [[ "$ERRORS" -gt 0 ]]; then
  echo "" >&2
  echo "REFILL CHECK FAILED: $ERRORS issue(s) — fix candidate before committing as backlog" >&2
  exit 1
fi

# Summary on success — caller can pipe to log
echo "OK: $COUNT hypotheses, $DISTINCT_FAMILIES distinct lever families (min $MIN_FAMILIES)"
for fam in "${!FAMILY_COUNTS[@]}"; do
  echo "  $fam: ${FAMILY_COUNTS[$fam]}"
done
exit 0
