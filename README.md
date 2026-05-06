# autoresearch-loop

Autonomous self-improvement loop for any artifact with a measurable quality signal. Designs three scalar metrics (effectiveness, efficiency, simplicity), defines their interaction states as a 27-cell decision surface, then iterates: hypothesis → modify → measure → keep/discard.

This README is the cognitive contract: which decisions the LLM owns, which the scripts own, and where the seam runs between them. If you're modifying the skill, read this first — putting judgment in scripts or determinism in prose violates the central design principle.

---

## The Central Principle

> **Deterministic computation lives in `scripts/`. Judgment lives in `SKILL.md`.**

Every iteration of the loop is a hand-off between the two. The LLM picks hypotheses, articulates mechanisms, interprets divergence, and redesigns metrics when frontiers shift. Scripts run measurements, compute decisions, emit signals, and validate batches. Crossing the seam in either direction breaks the contract: prose that does math becomes drift; scripts that interpret meaning become brittle heuristics.

---

## Thinking Bundles (LLM-owned)

Eleven cognitive units the loop requires from the model. Each has scripts that scaffold it but cannot replace it.

### 1. Metric design — Phase 0
Translate user pain into three scalars. Run the artifact, look at the most skewed observation, propose E (effectiveness) as the smart default. Force the user to accept, modify, or reject. Same for C (efficiency) and S (simplicity). Constraint: ≥5× headroom from baseline to ceiling, otherwise the metric blinds after one keep.

### 2. Train/holdout split — Phase 0 (Package B)
Decide which canonical inputs are training fixtures and which are reserved as holdout. The scripts will measure both; the model decides whether a true holdout exists or whether to skip it (and document why).

### 3. Hypothesis selection — every iteration
Pick from the ranked backlog. Decide when to combine (`H_a+H_b`). Decide when to skip data-gated. Never invent mid-loop — picking is judgment, generating is a different bundle.

### 4. Hypothesis generation — backlog refill (Package C)
When backlog runs out, **mode is dispatched mechanically** by convergence state (`force_cluster→explore`, `keep:N→exploit`, `plateau→consolidate`). The script assembles the prompt with results summary + lever taxonomy + artifact view. The model fills in the JSONL conforming to schema.

### 5. Mechanism articulation — every hypothesis (Package A)
For each hypothesis, state the causal reason the artifact is structurally better, **independent of the metric**. "The score will go up" is rejected. "Caching avoids redundant regex evaluation by storing parsed scan output keyed on file mtime" is accepted. This is the load-bearing anti-Goodhart move.

### 6. Pre-mortem — every hypothesis (Package C)
One sentence predicting the most likely failure mode before dispatch. On discard, compare prediction to actual. Builds an artifact model over time without new infrastructure.

### 7. Discard recovery — after every discard
Script classifies the discard type (`identical`, `data_gated`, `metric_blind`, `noise`, `wrong_lever`, `coupled_regression`, `overshoot`). Model picks the recovery strategy from the taxonomy.

### 8. Convergence response — after every decision
Script emits a signal (`none`, `force_cluster`, `pause`, `sunk_cost`). Model decides: refill in which mode, pause and surface, or hard stop.

### 9. Holdout divergence interpretation — after every keep (Package B)
Script returns `agree` or `suspect`. On `suspect`, model decides whether it's real overfitting (note for between-loops review, keep the commit), or noise (continue). Holdout never auto-discards.

### 10. Inverse canary interpretation — every K iterations (Package B)
Script applies the reverse of the last keep, measures, returns verdict. On `metric_gameable`, model logs a metric_blind warning and flags for next metric-evolution review.

### 11. Metric evolution — between loops
When the frontier shifts, the model redesigns E/C/S. Quality gate (retrodiction + discrimination + null hypothesis + user confirmation) is partially automated; **acceptance is always judgment**.

---

## Deterministic Primitives (script-owned)

Each script does one thing and exits with a verdict. None call models. None branch on interpretation. Reading the source is faster than reading documentation.

| Script | Owns |
|---|---|
| `autoresearch-validate.sh` | Schema check on `autoresearch-metrics.json` |
| `autoresearch-init.sh` | Branch creation, 3-run baseline variance check, null-hypothesis gate |
| `autoresearch-measure.sh` | Runs E/C/S commands; cache clearing; variance accumulation |
| `autoresearch-decide.py` | 27-cell decision surface; six floats → verdict + state triple |
| `autoresearch-classify.sh` | Maps discard to taxonomy bucket; auto-detects `--identical` |
| `autoresearch-convergence.sh` | Tracks decision sequence; emits convergence signal |
| `autoresearch-log.sh` | Appends row to `results.tsv` |
| `autoresearch-iterate.sh` | Chains measure→decide→classify→converge→log into 1 call |
| `autoresearch-results-summary.sh` | Lossy compression of `results.tsv` for refill |
| `autoresearch-refill-check.sh` | Validates a candidate hypothesis batch against the lever taxonomy + schema (Package A) |
| `autoresearch-holdout-check.sh` | Re-measures E on `holdout_paths` after a keep; emits divergence verdict (Package B) |
| `autoresearch-inverse.sh` | Reverses last keep, re-measures, asserts verdict ≠ keep (Package B) |
| `autoresearch-generate.sh` | Builds mode-conditional prompt for hypothesis batch generation (Package C) |
| `test-package-abc.sh` | Smoke suite for Packages A/B/C — 16 tests, no network, no LLM |

---

## The Three Hypothesis-Side Packages

Three orthogonal upgrades to the hypothesis generation surface. Built in dependency order.

### Package A — Hypothesis Schema Hardening
Foundation. Every hypothesis JSONL line now requires: `lever_family` (from enumerated taxonomy), `mechanism` (≥20 chars, non-tautological, references a structural noun), `expected_delta` (predicted E/C/S movement), `pre_mortem` (one-sentence failure prediction). The taxonomy at `references/levers/{prompt,code,config}.json` enumerates 7–9 lever families per artifact type with a `diversity_min` floor. `autoresearch-refill-check.sh` enforces the schema and diversity.

**Cuts enabled:** removed the `availability` cognitive guardrail row (was reactive after 3 keeps; now structurally enforced at refill time). Replaced "Backlog discipline" prose bullet with a schema table.

### Package B — Anti-Goodhart Validation
Two measurement-side guards orthogonal to A. `autoresearch-holdout-check.sh` re-measures E on reserved holdout fixtures after every keep; if train improved but holdout didn't, the change overfit to training signal. `autoresearch-inverse.sh` every K=5 iterations applies the *reverse* of the most recent keep and asserts the metric does NOT also improve — if it does, the metric is bidirectionally gameable.

**Cuts enabled:** none structural. P9 (metric blindness) is now a defended risk rather than an open gap.

### Package C — Pluggable Generator
Versatility layer. `autoresearch-generate.sh <mode>` extracts hypothesis generation from prose into a deterministic prompt builder. Three modes: `explore` (maximize lever diversity), `exploit` (weight by historical keep-rate), `consolidate` (combine past keeps). Mode is selected mechanically by convergence state, not LLM improvisation.

**Cuts enabled:** removed the "When Hypotheses Run Out" force-cluster prose. Replaced with a 4-row mode-dispatch table.

---

## Phase Walkthrough — Who Does What

```
PHASE 0 (Elicitation)
  LLM       → Q1–Q7b questionnaire, smart defaults, user negotiation
  scripts   → autoresearch-validate.sh checks the result
  output    → autoresearch-metrics.json + hypotheses.jsonl

PHASE 2 (Baseline)
  LLM       → confirm clean tree; review null-hypothesis verdict
  scripts   → autoresearch-init.sh: branch, 3-run variance, null gate
  output    → BASELINE_COMMIT, baseline E/C/S, dedicated branch

PHASE 3 (Loop, per iteration)
  LLM       → 1. PICK hypothesis from backlog
  LLM       → 2. data-gated check (judgment call before dispatch)
  LLM       → 3. DISPATCH subprocess (one atomic change, one file)
  scripts   → 4. measure.sh (E, C, S, attribution, override veto)
  scripts   → 5. decide.py (verdict from six floats)
  scripts   → 6. KEEP/DISCARD via git
  scripts   → 6b. holdout-check.sh on KEEP
  scripts   → 6c. inverse.sh every K=5 iterations
  LLM       → interpret 6b/6c verdicts (suspect → log; gameable → flag)
  scripts   → 7. classify.sh (auto-taxonomy on discard)
  LLM       → choose recovery strategy from taxonomy
  scripts   → 8. log.sh (append to results.tsv with calibration delta)
  scripts   → 9. convergence.sh (emit signal)
  LLM       → 9a. respond to signal: refill mode? pause? sunk_cost?
  scripts   → 10. ScheduleWakeup for next iteration

REFILL (when backlog empty)
  scripts   → generate.sh <mode> assembles prompt
  LLM       → emits hypothesis JSONL
  scripts   → refill-check.sh validates schema + diversity
  LLM       → fix and resubmit on FAIL, commit on PASS

LOOP CLOSE / BETWEEN LOOPS
  scripts   → results-summary.sh compresses
  LLM       → restate research question; per-metric review
  LLM       → propose metric redesign if frontier shifted
  scripts   → retrodiction + discrimination + null-with-new-metric
  LLM       → present quality-gate results to user; wait for confirmation
```

---

## File Map

```
autoresearch-loop/
├── README.md                          ← you are here
├── SKILL.md                           ← canonical skill definition (judgment)
├── references/
│   ├── decision-surface.md            ← 27-cell decision table reference
│   └── levers/                        ← Package A: lever taxonomy
│       ├── prompt.json
│       ├── code.json
│       └── config.json
└── scripts/                           ← all deterministic primitives
    ├── autoresearch-validate.sh
    ├── autoresearch-init.sh
    ├── autoresearch-measure.sh
    ├── autoresearch-decide.py
    ├── autoresearch-classify.sh
    ├── autoresearch-convergence.sh
    ├── autoresearch-log.sh
    ├── autoresearch-iterate.sh
    ├── autoresearch-results-summary.sh
    ├── autoresearch-generate.sh        ← Package C
    ├── autoresearch-refill-check.sh    ← Package A
    ├── autoresearch-holdout-check.sh   ← Package B
    ├── autoresearch-inverse.sh         ← Package B
    └── test-package-abc.sh             ← smoke suite
```

---

## Smoke Test

```
bash scripts/test-package-abc.sh        # 16 tests across A/B/C
bash scripts/test-package-abc.sh A      # filter to one package
bash scripts/test-package-abc.sh -v     # verbose
```

The suite runs without network, without LLM calls, and without the measurement loop. It validates schema fidelity, lever-taxonomy enforcement, prompt-assembly correctness, and input gating on the holdout/inverse contracts. Run it after any change to the hypothesis-side surface.

---

## Don't break the contract

- **Don't put math in `SKILL.md`.** Decision logic, classification rules, threshold computations belong in scripts. Prose decays; arithmetic doesn't.
- **Don't put interpretation in scripts.** "Is this overfitting or noise?" is judgment. The script returns `suspect`; the model decides what to do.
- **Don't bypass the schema.** Every hypothesis goes through `refill-check.sh` before becoming backlog. A hypothesis without a mechanism field is a Goodhart trap waiting to spring.
- **Don't skip the smoke suite after editing.** The hypothesis-side surface has 16 invariants; if you broke one, you'll find out at iteration 47, not now.
- **Don't reach across the seam.** Scripts that call LLMs and prose that does math are equivalent failure modes — one direction silently drifts, the other silently breaks.
