#!/usr/bin/env bash
# test-package-abc.sh — End-to-end smoke test for the three hypothesis-side
# packages added to autoresearch-loop:
#
#   A — Hypothesis Schema Hardening (lever taxonomy + refill-check.sh)
#   B — Anti-Goodhart Validation    (holdout-check.sh + inverse.sh contracts)
#   C — Pluggable Generator         (generate.sh prompt assembly)
#
# Tests ONLY the hypothesis-side surface — does not run the measurement loop,
# does not invoke an LLM, does not require git or python beyond what scripts
# already require. Each test prints PASS/FAIL with a one-line reason.
#
# Usage:
#   bash test-package-abc.sh           # run all
#   bash test-package-abc.sh A         # run package A only
#   bash test-package-abc.sh -v        # verbose
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SKILL_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
TMPDIR=$(mktemp -d -t autoresearch-test-XXXXXX)
trap 'rm -rf "$TMPDIR"' EXIT

VERBOSE=0
FILTER=""
for arg in "$@"; do
  case "$arg" in
    -v|--verbose) VERBOSE=1 ;;
    A|B|C) FILTER="$arg" ;;
  esac
done

PASS=0
FAIL=0
report() {
  local status="$1" name="$2" detail="${3:-}"
  if [[ "$status" == "PASS" ]]; then
    PASS=$((PASS+1))
    echo "  PASS  $name"
  else
    FAIL=$((FAIL+1))
    echo "  FAIL  $name${detail:+ — $detail}"
  fi
}

run_pkg() {
  [[ -z "$FILTER" || "$FILTER" == "$1" ]]
}

# ─── Package A ────────────────────────────────────────────────────────────────
if run_pkg A; then
  echo "[Package A — Hypothesis Schema Hardening]"

  # A1: lever taxonomies are valid JSON with required structure
  for type in prompt code config; do
    f="$SKILL_ROOT/references/levers/$type.json"
    if [[ ! -f "$f" ]]; then
      report FAIL "A1.$type taxonomy exists" "$f missing"
      continue
    fi
    families=$(jq -r '.families | keys | length' "$f" 2>/dev/null || echo 0)
    diversity_min=$(jq -r '.diversity_min // empty' "$f" 2>/dev/null || echo "")
    if [[ "$families" -ge 3 && -n "$diversity_min" ]]; then
      report PASS "A1.$type taxonomy ($families families, diversity_min=$diversity_min)"
    else
      report FAIL "A1.$type taxonomy" "families=$families diversity_min=$diversity_min"
    fi
  done

  # A2: refill-check accepts a valid batch
  cat > "$TMPDIR/valid.jsonl" <<'EOF'
{"id":"H1","description":"add file-level cache","expected_metric":"C","lever":"memoize parsed scan","lever_family":"caching","mechanism":"Avoids repeated regex evaluation by storing parsed output keyed on file mtime","expected_delta":{"E":"0","C":"-30%","S":"+5"},"pre_mortem":"cache invalidation may miss content-only edits","priority":1}
{"id":"H2","description":"single awk pass per file","expected_metric":"C","lever":"batch into one process","lever_family":"batching","mechanism":"One process spawn per file replaces N spawns; awk handles all patterns over file content","expected_delta":{"C":"-50%","S":"0"},"pre_mortem":"awk pattern translation may miss edge cases","priority":2}
{"id":"H3","description":"hash table for symbol lookup","expected_metric":"C","lever":"O(1) lookup","lever_family":"data_structure","mechanism":"Replaces linear scan over symbol list with hash lookup; eliminates n*m inner loop","expected_delta":{"C":"-20%"},"pre_mortem":"hash collision on synthetic test data","priority":3}
{"id":"H4","description":"early exit on first match","expected_metric":"C","lever":"return on hit","lever_family":"short_circuit","mechanism":"When only existence check is needed, return immediately rather than collecting all matches in branch","expected_delta":{"E":"0","C":"-15%"},"pre_mortem":"breaks downstream code that expects full match list","priority":4}
EOF
  if bash "$SCRIPT_DIR/autoresearch-refill-check.sh" "$TMPDIR/valid.jsonl" "$SKILL_ROOT/references/levers/code.json" >/dev/null 2>"$TMPDIR/err"; then
    report PASS "A2 refill-check accepts valid 4-hypothesis batch"
  else
    report FAIL "A2 refill-check on valid batch" "$(head -1 "$TMPDIR/err")"
  fi

  # A3: refill-check rejects monoculture batch (all same lever_family)
  cat > "$TMPDIR/mono.jsonl" <<'EOF'
{"id":"H1","description":"cache v1","expected_metric":"C","lever":"x","lever_family":"caching","mechanism":"variant a of caching strategy applied to scan results","expected_delta":{"C":"-5%"},"pre_mortem":"may miss invalidation","priority":1}
{"id":"H2","description":"cache v2","expected_metric":"C","lever":"y","lever_family":"caching","mechanism":"variant b of caching strategy applied to scan results","expected_delta":{"C":"-3%"},"pre_mortem":"may miss invalidation","priority":2}
{"id":"H3","description":"cache v3","expected_metric":"C","lever":"z","lever_family":"caching","mechanism":"variant c of caching strategy applied to scan results","expected_delta":{"C":"-2%"},"pre_mortem":"may miss invalidation","priority":3}
EOF
  if bash "$SCRIPT_DIR/autoresearch-refill-check.sh" "$TMPDIR/mono.jsonl" "$SKILL_ROOT/references/levers/code.json" >/dev/null 2>"$TMPDIR/err"; then
    report FAIL "A3 refill-check rejects monoculture" "should have failed but exited 0"
  else
    if grep -q "FAIL diversity" "$TMPDIR/err"; then
      report PASS "A3 refill-check rejects monoculture (diversity floor)"
    else
      report FAIL "A3 refill-check rejects monoculture" "wrong failure reason"
    fi
  fi

  # A4: refill-check rejects tautological mechanism
  cat > "$TMPDIR/tauto.jsonl" <<'EOF'
{"id":"H1","description":"x","expected_metric":"E","lever":"x","lever_family":"caching","mechanism":"the score will go up","expected_delta":{"E":"+5%"},"pre_mortem":"none","priority":1}
{"id":"H2","description":"y","expected_metric":"C","lever":"y","lever_family":"batching","mechanism":"reduce process spawn count by batching into single awk pass","expected_delta":{"C":"-10%"},"pre_mortem":"none","priority":2}
{"id":"H3","description":"z","expected_metric":"S","lever":"z","lever_family":"reuse","mechanism":"hoist invariant computation out of inner loop to avoid duplicate work","expected_delta":{"S":"-2"},"pre_mortem":"none","priority":3}
{"id":"H4","description":"w","expected_metric":"C","lever":"w","lever_family":"short_circuit","mechanism":"return early when filter rejects to skip expensive scoring branch","expected_delta":{"C":"-15%"},"pre_mortem":"none","priority":4}
EOF
  if bash "$SCRIPT_DIR/autoresearch-refill-check.sh" "$TMPDIR/tauto.jsonl" "$SKILL_ROOT/references/levers/code.json" >/dev/null 2>"$TMPDIR/err"; then
    report FAIL "A4 refill-check rejects tautological mechanism" "should have failed"
  else
    if grep -qE "(too short|tautological)" "$TMPDIR/err"; then
      report PASS "A4 refill-check rejects tautological/short mechanism"
    else
      report FAIL "A4 refill-check rejects tautological" "wrong failure: $(head -1 "$TMPDIR/err")"
    fi
  fi

  # A5: refill-check accepts lever_family=other when justified
  cat > "$TMPDIR/other.jsonl" <<'EOF'
{"id":"H1","description":"swap encoding","expected_metric":"C","lever":"binary format","lever_family":"representation","mechanism":"use compact binary representation in hot path to reduce parse cost","expected_delta":{"C":"-10%"},"pre_mortem":"deserialize bug","priority":1}
{"id":"H2","description":"add eviction","expected_metric":"S","lever":"LRU","lever_family":"caching","mechanism":"bound cache memory by evicting least recent entries on overflow","expected_delta":{"S":"+5"},"pre_mortem":"hot key thrashing","priority":2}
{"id":"H3","description":"reorder pipeline","expected_metric":"C","lever":"filter first","lever_family":"short_circuit","mechanism":"runs cheap filter step before expensive scorer to skip work in inner branch","expected_delta":{"C":"-25%"},"pre_mortem":"order assumption","priority":3}
{"id":"H4","description":"experimental approach","expected_metric":"E","lever":"novel","lever_family":"other","other_justification":"cross-cuts taxonomy — combines algorithm and representation","mechanism":"restructures the index to allow direct lookup without intermediate parse step","expected_delta":{"E":"+10%"},"pre_mortem":"index drift","priority":4}
EOF
  if bash "$SCRIPT_DIR/autoresearch-refill-check.sh" "$TMPDIR/other.jsonl" "$SKILL_ROOT/references/levers/code.json" --min-families 3 >/dev/null 2>"$TMPDIR/err"; then
    report PASS "A5 refill-check accepts lever_family=other with justification"
  else
    report FAIL "A5 refill-check accepts other+justification" "$(head -1 "$TMPDIR/err")"
  fi
fi

# ─── Package B ────────────────────────────────────────────────────────────────
if run_pkg B; then
  echo "[Package B — Anti-Goodhart Validation]"

  # B1: holdout-check exits 2 when holdout_paths absent
  cat > "$TMPDIR/metrics-no-holdout.json" <<'EOF'
{
  "effectiveness": {"name":"x","command":"echo 1","direction":"higher","baseline":1.0},
  "efficiency":   {"name":"y","command":"echo 1","direction":"lower","baseline":1.0},
  "simplicity":   {"name":"z","command":"echo 1","direction":"lower","baseline":1.0},
  "quality_test_inputs": {"train_paths":["/tmp/in.txt"]}
}
EOF
  bash "$SCRIPT_DIR/autoresearch-holdout-check.sh" "$TMPDIR/metrics-no-holdout.json" 1.0 1.1 >/dev/null 2>"$TMPDIR/err"
  rc=$?
  if [[ "$rc" -eq 2 ]]; then
    report PASS "B1 holdout-check exits 2 when holdout_paths absent"
  else
    report FAIL "B1 holdout-check skip behavior" "exit $rc, expected 2"
  fi

  # B2: holdout-check exits 3 on bad metrics path
  bash "$SCRIPT_DIR/autoresearch-holdout-check.sh" "$TMPDIR/nope.json" 1.0 1.1 >/dev/null 2>"$TMPDIR/err"
  rc=$?
  if [[ "$rc" -eq 3 ]]; then
    report PASS "B2 holdout-check exits 3 on missing metrics file"
  else
    report FAIL "B2 holdout-check missing-metrics" "exit $rc, expected 3"
  fi

  # B3: inverse.sh rejects invalid commit shas
  bash "$SCRIPT_DIR/autoresearch-inverse.sh" "$TMPDIR/metrics-no-holdout.json" deadbeef cafebabe >/dev/null 2>"$TMPDIR/err"
  rc=$?
  if [[ "$rc" -eq 3 ]] && grep -q "invalid" "$TMPDIR/err"; then
    report PASS "B3 inverse-canary rejects invalid commit shas"
  else
    report FAIL "B3 inverse-canary input validation" "exit $rc"
  fi

  # B4: inverse.sh exits 3 on bad metrics path (gate before commit lookup)
  # Use plausible-shaped sha; metrics check fails first
  bash "$SCRIPT_DIR/autoresearch-inverse.sh" "$TMPDIR/nope.json" HEAD HEAD~1 >/dev/null 2>"$TMPDIR/err"
  rc=$?
  if [[ "$rc" -eq 3 ]]; then
    report PASS "B4 inverse-canary exits 3 on missing metrics file"
  else
    report FAIL "B4 inverse-canary missing-metrics" "exit $rc, expected 3"
  fi
fi

# ─── Package C ────────────────────────────────────────────────────────────────
if run_pkg C; then
  echo "[Package C — Pluggable Generator]"

  # Set up minimal fixtures
  cat > "$TMPDIR/results.tsv" <<'EOF'
timestamp	hypo	E	C	S	decision	attributable	discard_type	lever_family
1700000000	H1	0.84	120	450	keep	true		caching
1700000100	H2	0.85	115	451	keep	true		batching
1700000200	H3	0.85	116	452	discard	true	noise	caching
EOF
  echo "stub artifact for testing" > "$TMPDIR/target.txt"
  cp "$TMPDIR/metrics-no-holdout.json" "$TMPDIR/metrics.json" 2>/dev/null || cat > "$TMPDIR/metrics.json" <<'EOF'
{"effectiveness":{"name":"x","command":"echo 1","direction":"higher","baseline":1.0},"efficiency":{"name":"y","command":"echo 1","direction":"lower","baseline":1.0},"simplicity":{"name":"z","command":"echo 1","direction":"lower","baseline":1.0}}
EOF

  # C1: generate.sh rejects invalid mode
  if bash "$SCRIPT_DIR/autoresearch-generate.sh" bogus "$TMPDIR/metrics.json" "$TMPDIR/results.tsv" code "$TMPDIR/target.txt" >/dev/null 2>"$TMPDIR/err"; then
    report FAIL "C1 generate.sh rejects invalid mode" "should have failed"
  else
    report PASS "C1 generate.sh rejects invalid mode"
  fi

  # C2: generate.sh rejects invalid artifact_type
  if bash "$SCRIPT_DIR/autoresearch-generate.sh" explore "$TMPDIR/metrics.json" "$TMPDIR/results.tsv" yaml "$TMPDIR/target.txt" >/dev/null 2>"$TMPDIR/err"; then
    report FAIL "C2 generate.sh rejects invalid artifact_type" "should have failed"
  else
    report PASS "C2 generate.sh rejects invalid artifact_type"
  fi

  # C3: explore mode emits a prompt with all required schema markers
  out=$(bash "$SCRIPT_DIR/autoresearch-generate.sh" explore "$TMPDIR/metrics.json" "$TMPDIR/results.tsv" code "$TMPDIR/target.txt" --n 4 2>/dev/null)
  required_markers=("MODE: EXPLORE" "lever_family" "mechanism" "expected_delta" "pre_mortem" "DIVERSITY CONSTRAINT" "GENERATE NOW")
  missing=()
  for m in "${required_markers[@]}"; do
    echo "$out" | grep -q -- "$m" || missing+=("$m")
  done
  if [[ ${#missing[@]} -eq 0 ]]; then
    report PASS "C3 generate explore emits prompt with all required markers"
  else
    report FAIL "C3 generate explore prompt completeness" "missing: ${missing[*]}"
  fi

  # C4: exploit mode includes keep-rate JSON from results.tsv
  out=$(bash "$SCRIPT_DIR/autoresearch-generate.sh" exploit "$TMPDIR/metrics.json" "$TMPDIR/results.tsv" code "$TMPDIR/target.txt" --n 4 2>/dev/null)
  if echo "$out" | grep -q "MODE: EXPLOIT" && echo "$out" | grep -qE 'keep-rates.*caching|caching.*keep-rate|"caching":'; then
    report PASS "C4 generate exploit injects keep-rate history"
  else
    report FAIL "C4 generate exploit keep-rate injection" "expected MODE:EXPLOIT and caching keep-rate"
  fi

  # C5: consolidate mode emits combination instruction
  out=$(bash "$SCRIPT_DIR/autoresearch-generate.sh" consolidate "$TMPDIR/metrics.json" "$TMPDIR/results.tsv" code "$TMPDIR/target.txt" --n 4 2>/dev/null)
  if echo "$out" | grep -q "MODE: CONSOLIDATE" && echo "$out" | grep -qE "H_a\+H_b|combined|composable"; then
    report PASS "C5 generate consolidate emits combination instruction"
  else
    report FAIL "C5 generate consolidate combination" "expected MODE:CONSOLIDATE and combination guidance"
  fi
fi

# ─── Summary ──────────────────────────────────────────────────────────────────
echo ""
TOTAL=$((PASS+FAIL))
if [[ "$FAIL" -eq 0 ]]; then
  echo "ALL GREEN: $PASS/$TOTAL passed"
  exit 0
else
  echo "FAILURES: $FAIL/$TOTAL — $PASS passed"
  exit 1
fi
