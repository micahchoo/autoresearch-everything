---
name: autoresearch-loop
description: >-
  Autonomous self-improvement loop for any repo. Designs three scalar metrics
  (effectiveness, efficiency, simplicity), defines their interaction states as a
  decision surface, then iterates: hypothesis → modify → measure → keep/discard.
  Use when: you want autonomous overnight optimization of code, prompts, configs,
  or any artifact with measurable quality. Inspired by karpathy/autoresearch.
  NOT for: one-shot tasks, interactive work, tasks without a measurable metric.
metadata:
  version: "1.0.0"
  domain: workflow
  triggers: research loop, autonomous research, iterative research, self-directed research
  role: orchestrator
  scope: analysis
  output-format: analysis
  related-skills: hybrid-research, domain-codebooks
---

# Autoresearch Loop

Autonomous iteration on hypotheses using three scalar metrics and a known decision surface. The agent runs across ScheduleWakeup boundaries, modifying code, measuring outcomes, and keeping only improvements.

**Pattern**: Elicit metrics → Establish baseline → [Modify → Measure → Decide → Log → Converge check] → Next hypothesis or pause.

All deterministic computation lives in `scripts/`. This file contains only judgment-requiring decisions, the questionnaire, hypothesis strategy, and invocation wisdom for each script.

---

## Scripts Reference

All scripts live in `skills/autoresearch-loop/scripts/`. Each is self-contained with `--help` via header comments.

| Script | Input | Output | When |
|--------|-------|--------|------|
| `autoresearch-validate.sh <metrics.json>` | metrics file | stderr errors, exit 0/1 | After Phase 0, before anything runs |
| `autoresearch-init.sh <metrics.json>` | metrics file | BASELINE vars + branch name | Phase 2 start (runs validate + measure + null hypothesis) |
| `autoresearch-measure.sh <metrics.json> [--baseline-commit sha]` | metrics file | `E\tC\tS\tattributable\toverride_veto\tfiles_changed` | Each iteration, after subprocess commits |
| `autoresearch-decide.py E_b E_c C_b C_c S_b S_c [thresholds.json]` | 6 floats | `verdict\tE_state\tC_state\tS_state\tdeltas...` | After measurement |
| `autoresearch-classify.sh <9 args> [--identical] [--data-gated]` | metrics + states + flags | discard type string | After any discard decision |
| `autoresearch-convergence.sh <decision> <E_state> <C_state> <S_state> [state_file]` | decision + states | convergence signal | After every decision |
| `autoresearch-log.sh <results.tsv> <hypo> <E> <C> <S> <decision> <attributable> [discard_type]` | values | appends row | After every decision |
| `autoresearch-iterate.sh <metrics> <results> <hypo> <E_b> <C_b> <S_b> <baseline_commit> [--data-gated]` | all loop state | full iteration result (1 call instead of 5) | **Default for each iteration** |
| `autoresearch-results-summary.sh <results.tsv>` | results file | structured summary | Before hypothesis refill |
| `autoresearch-generate.sh <mode> <metrics> <results> <artifact_type> <target> [--n N]` | mode + state + artifact | model-ready prompt for hypothesis batch | Hypothesis refill (replaces force-cluster prose) |
| `autoresearch-refill-check.sh <candidate.jsonl> <levers.json> [--min-families N]` | candidate batch | OK + family histogram, or FAIL diagnostic | After agent emits batch, before committing as backlog |
| `autoresearch-holdout-check.sh <metrics> <train_E_base> <train_E_cur>` | metrics + train E | holdout deltas + divergence verdict | After every KEEP (Goodhart canary) |
| `autoresearch-inverse.sh <metrics> <last_keep_commit> <pre_keep_base>` | last keep state | inverse deltas + verdict | Every K iterations (metric-integrity canary) |

**Invocation wisdom:**
- **Use `autoresearch-iterate.sh` for each iteration** — it chains measure→decide→classify→converge→log into 1 tool call instead of 5. Only call individual scripts when debugging a specific step.
- `autoresearch-init.sh` exercises 5 of 8 scripts (validate, measure×2, decide). If init passes, the pipeline is proven.
- `autoresearch-classify.sh` auto-detects `--identical` when all 3 metrics exactly equal baseline. Only `--data-gated` requires LLM judgment (see Hypothesis Source below).
- `autoresearch-results-summary.sh` is the ONLY way to read results.tsv. Never read raw TSV directly — the summary script is the single source of truth for hypothesis refill.
- `autoresearch-convergence.sh` persists state in a file between iterations. The state file path should be included in LOOP_STATE (see Wakeup State below).
- **When a decision surprises you**, read the individual script source before accepting it. Scripts are short. Don't treat them as black boxes.

---

## Phase 0: Elicitation & Metric Derivation

Metrics and hypotheses are **co-derived** from a conversation with the user. The skill does not autonomously guess what matters — it asks.

### The Questionnaire

Before asking each question, read the artifact and its output to generate a **smart default**. The user can accept, modify, or reject the default. Every question must either **constrain the metric space** or **generate a hypothesis**. If it does neither, it's dead weight.

**1. What's the artifact?** (constrains: target file + scope)
*Default*: Infer from context — the file the user mentioned, or the script producing the output.
→ Also derives simplicity default: `wc -l <target_file>`

**2. What's wrong, and what one number would prove it's fixed?** (derives: effectiveness scalar + hypotheses)
*Default*: Run the artifact, analyze output. Propose the metric that maps to the most skewed observation.
The question forces both the complaint AND the scalar in one answer.
→ Generates: effectiveness metric + first hypothesis candidates from the complaint
→ **Headroom** ≥5× baseline-to-ceiling. Binary/saturating metrics blind after one keep; ceiling-in-one-iter = metric too coarse, not work done. <5×: refine before Phase 2.

**3. What must NOT regress?** (constrains: hypothesis space)
*Default*: Identify highest-signal outputs and propose as protected.
→ Becomes a hard constraint: effectiveness regression on protected outputs → HARD DISCARD

**3.5. Is there a qualitative check that should override the numbers?** (derives: override metrics)
*Default*: Identify if the domain has a visual, auditory, or experiential dimension the scalars can't capture.
→ Optional. If yes, record in `overrides` key of `autoresearch-metrics.json`. Override metrics are veto-only (can force discard, never force keep) and run AFTER quantitative metrics. If quantitative metrics are identical to baseline, override checks are skipped automatically.

**4. What's the cost?** (derives: efficiency scalar)
*Default*: Map the most obvious cost from the artifact — runtime, output volume, resource usage.
→ Derives: efficiency scalar + measurement command

**5. Simplicity check:** (derives: simplicity scalar — confirmation, not open question)
*Default*: "`wc -l <target_file>` = N lines. Use line count as simplicity? Or something else?"
→ Derives: simplicity scalar + measurement command

**6. What's already been tried?** (constrains: discard history)
*Default*: Check git log + mulch for prior modifications.
→ Prunes hypothesis space: already-tried approaches go to discard history

**7a. What are the canonical training inputs?** (constrains: measurement reproducibility)
*Default*: Identify the input file(s) the artifact operates on.
→ Record in `quality_test_inputs.train_paths`. Every iteration's measurement runs on these.

**7b. What are the holdout inputs?** (constrains: anti-Goodhart validation)
*Default*: Reserve 20–30% of canonical inputs OR identify a structurally similar second set the agent has not seen.
→ Record in `quality_test_inputs.holdout_paths`. After every KEEP, `autoresearch-holdout-check.sh` re-measures effectiveness on holdout. If train improved but holdout did not (`divergence=suspect`), the change overfit to the training signal — log and review at metric-evolution time. Skip holdout only when no second input set exists; document why in `notes`.

### Metrics JSON Contract

Save to `autoresearch-metrics.json` in the repo root. Run `autoresearch-validate.sh` to verify.

```json
{
  "effectiveness": {
    "name": "<from Q2>", "command": "<automated>",
    "direction": "higher", "derived_from": "<user quote>", "baseline": null
  },
  "efficiency": {
    "name": "<from Q4>", "command": "<automated>",
    "direction": "lower", "derived_from": "<user quote>", "baseline": null
  },
  "simplicity": {
    "name": "<from Q5>", "command": "<automated>",
    "direction": "lower", "derived_from": "<user quote>", "baseline": null
  },
  "quality_test_inputs": {
    "train_paths": ["<canonical inputs measured every iteration>"],
    "holdout_paths": ["<reserved inputs measured only on KEEP>"],
    "discovered_at": "Phase 0",
    "notes": "<how identified — hash, path, version, why holdout was skipped if applicable>"
  },
  "overrides": [{
    "name": "<from Q3.5>", "command": "<render + compare>",
    "veto_on": "fail", "skip_when": "quantitative metrics identical to baseline"
  }],
  "constraints": ["<from Q3>"],
  "discard_history": ["<from Q6>"]
}
```

Every derived metric must be: **scalar** (single number), **deterministic** (same input → same number within 5%), **automated** (shell command, no human), **bounded** (known direction), **traceable** (links to user answer).

### Co-Derivation: Hypotheses

Each user complaint (Q2) implies change directions. Each constraint (Q3) bounds the space. Each prior attempt (Q6) prunes it. Pattern: complaint → hypotheses, "don't sacrifice X" → hard constraint, "already tried Y" → discard + adjacent hypothesis.

### When Hypotheses Run Out

Refill via `autoresearch-generate.sh <mode> <metrics> <results> <artifact_type> <target_file>`. The script emits a model-ready prompt; pipe to the LLM of your choice; validate the returned JSONL with `autoresearch-refill-check.sh` before committing as the new backlog.

**Mode selection** is driven by convergence state, not agent improvisation:

| State | Mode | Why |
|-------|------|-----|
| `force_cluster` (3+ flat) | `explore` | Maximize lever-family diversity; the current family is exhausted |
| `keep:N` streak (N≥2) | `exploit` | Bias toward the winning family using historical keep-rate |
| Plateau after multiple keeps | `consolidate` | Combine past keeps that hit different bottlenecks (`H_a+H_b`) |
| First refill (cold) | `explore` | No history to weight |

The lever taxonomy at `references/levers/<artifact_type>.json` enumerates families; `autoresearch-refill-check.sh` enforces that any batch covers at least `diversity_min` distinct families and that every hypothesis carries a non-tautological `mechanism` field. The diversity rule replaces the prior `availability` guardrail (which only fired after 3 keeps, reactively).

---

## Phase 1: Decision Surface

Three metrics, each in three states: **↑** improved, **=** held, **↓** regressed. 3³ = 27 states → 4 decisions.

**Thresholds** (override in metrics JSON): E: 1% relative, $: 3% relative, S: 1 unit absolute.

**Key rules:**
- E regression → always hard discard
- All favorable (2+ improved, none regressed) → strong keep
- One improved, none regressed → keep
- E improved but $ or S regressed → trade-off: keep if `E_gain% > total_loss% × 2`
- No improvement or net negative → discard

The full 27-state table and decision function are in `autoresearch-decide.py`. Read the script header for exact semantics.

---

## Phase 2: Isolation & Baseline

Run `autoresearch-init.sh <metrics.json>`. It handles:
1. Verifying clean working tree (refuses if dirty)
2. Checking python3 is available
3. Validating metrics JSON schema
4. Creating dedicated branch (`autoresearch/YYYYMMDD-HHMM`)
5. Measuring baseline (3-run variance check per metric)
6. Running null hypothesis gate (re-measure, confirm decision surface returns discard)

If init fails, it cleans up the branch and exits with a diagnostic code.

**Rules:**
- The loop operates ONLY on the dedicated branch. Main/master is never touched.
- On KEEP: baseline advances to the new commit.
- On DISCARD: `git reset --hard $BASELINE_COMMIT` returns to last known-good.
- On interruption: `git reset --hard $BASELINE_COMMIT` recovers.

---

## Phase 3: The Loop

Each iteration follows this pipeline. Scripts handle the deterministic parts; the agent handles judgment.

### Per-Iteration Pipeline

```
1. PICK hypothesis from backlog (agent judgment)
2. CHECK if data-gated — does quality_test_inputs exercise this code path?
   → If no: log as null_discard via autoresearch-log.sh, skip to step 8
3. DISPATCH subprocess to implement + commit (opencode-noninteractive)
4. MEASURE: bash autoresearch-measure.sh metrics.json --baseline-commit $BASELINE_COMMIT
   → Produces: E C S attributable override_veto files_changed
5. DECIDE: python3 autoresearch-decide.py $E_BASE $E_CUR $C_BASE $C_CUR $S_BASE $S_CUR
   → Produces: verdict E_state C_state S_state
6. KEEP or DISCARD:
   - If override_veto=true: force discard regardless of verdict
   - If verdict is *_keep: advance BASELINE_COMMIT, update baselines
   - If verdict is *_discard: git reset --hard $BASELINE_COMMIT
6b. ON KEEP — HOLDOUT CHECK: bash autoresearch-holdout-check.sh metrics.json $E_BASELINE_PRE $E_CUR
    → If divergence=suspect, log as Goodhart suspect in results.tsv notes (do NOT discard — keep the commit but mark for between-loops review)
    → Skipped automatically if no holdout_paths configured
6c. EVERY K ITERATIONS — INVERSE CANARY: bash autoresearch-inverse.sh metrics.json $LAST_KEEP_COMMIT $PRE_KEEP_BASE
    → If verdict=metric_gameable, log a metric_blind warning for next metric-evolution review. K=5 default.
7. CLASSIFY (if discard): bash autoresearch-classify.sh <9 args> [--data-gated]
   → --identical is auto-detected; --data-gated only if checked in step 2
8. LOG: bash autoresearch-log.sh results.tsv $HYPO $E $C $S $DECISION $ATTRIBUTABLE [$DISCARD_TYPE]
   → Also append predicted-vs-actual delta from hypothesis.expected_delta for calibration tracking
9. CONVERGE: bash autoresearch-convergence.sh $DECISION $E_STATE $C_STATE $S_STATE
   → Read signal, act on it (see Convergence below)
10. SCHEDULE next wakeup (see Pacing below)
```

### Hypothesis Source

Hypotheses come from Phase 0 as a **structured backlog** (`hypotheses.jsonl`). Required fields per entry:

| Field | Purpose |
|-------|---------|
| `id` | Fresh identifier, e.g. `H17` |
| `description` | Short, action-oriented |
| `expected_metric` | One of E, C, S — which metric this targets |
| `lever` | Concrete code/text mechanism — what changes |
| `lever_family` | One of the keys in `references/levers/<artifact_type>.json`, or `other` with `other_justification` |
| `mechanism` | Causal explanation INDEPENDENT of the metric. Why the artifact is structurally better, not why the number moves. ≥20 chars, must reference a structural noun (cache, loop, branch, etc.). Tautological mechanisms ("the score will go up") are rejected by `autoresearch-refill-check.sh`. |
| `expected_delta` | `{"E": "+5%", "C": "-10%", "S": "+0"}` — predicted movement. Used post-measurement to compute calibration error; large prediction-vs-actual gaps flag possible metric gaming. |
| `pre_mortem` | One sentence: most likely failure mode if this hypothesis fails. Compared against actual failure on discard to build an artifact model over time. |
| `priority` | Integer rank, 1=highest |

**Discipline:** pick from the ranked list, never invent mid-loop. Refill happens via the mode dispatch above. **Combined hypotheses** (H_a+H_b) are first-class — preferred form for the `consolidate` mode. **Data-gated check**: before dispatch, verify the hypothesis touches a code path the `train_paths` exercise; if not, mark `null_discard`. **Never blind**: every hypothesis traces to a user answer, result pattern, or lever-family entry.

### Subprocess: Implement & Commit

```bash
OC_MODEL="${OC_MODEL:-kimi-for-coding/kimi-k2-thinking}"
OPENCODE_PERMISSION='{"*":"allow"}' \
  timeout 600 opencode run \
    --model "$OC_MODEL" --agent build \
    --title "autoresearch-${HYPO_ID}" \
    "<hypothesis prompt — one atomic change to one file>"
```

The subprocess ONLY implements. The orchestrator ONLY measures. They never cross.

### Convergence

Read the signal from `autoresearch-convergence.sh` and act:

| Signal | Meaning | Action (agent judgment) |
|--------|---------|------------------------|
| `none` / `keep:N` / `discard:1` / `flat:1-2` | Normal | Continue to next hypothesis |
| `pause` | 2+ consecutive discards | **STOP the loop.** Present discard taxonomy, what was tried, and ask the user for new hypothesis direction. Do NOT schedule another wakeup. |
| `force_cluster` | 3+ flat iterations | Run force-cluster analysis (see Phase 0 refill). Switch hypothesis family. **Also check for metric blindness** — see Metric Evolution § Detection Signals. If sub-metrics are moving while any of E/C/S stays flat, log per-metric divergence; this may be metric blindness, not hypothesis exhaustion. |
| `sunk_cost` | 5+ consecutive discards | Hard stop. Invoke `/cognitive-guardrails sunk-cost`. |

### Per-Task Diagnostic Before New Hypothesis

Aggregates hide architectural gaps — a whole input class returning zero looks like a small metric dip. When aggregate plateaus, write a ~30-line script, one row per task, raw (no aggregation).

**I/O**: input = `quality_test_inputs`; output = `task_id<TAB>rank<TAB>source<TAB>score<TAB>matched`.

**Triggers**: `force_cluster`, 2 consecutive `metric_blind` discards, or stalled refill. Keep in-repo, not `/tmp`.

### Discard Taxonomy

Classification routes to recovery. `autoresearch-classify.sh` handles the math; these are the recovery strategies:

| Type | Recovery (agent judgment) |
|------|--------------------------|
| **identical** | Change is a provably no-op. Don't retry variants of the same lever. |
| **data_gated** | Input doesn't hit code path. Fix: expand fixtures with missing input class. |
| **metric_blind** | Code path runs but metric can't see the effect. Fix: redesign metric. Distinguish from `data_gated` by instrumenting — path runs + metric flat = blind, not starved. |
| **noise** | Re-measure with 5-run average; widen threshold if persistent. |
| **wrong_lever** | Switch to adjacent code path or different parameter in same subsystem. |
| **coupled_regression** | Identify the coupling; next hypothesis must resolve the tension. Or pair with a complementary H. |
| **overshoot** | `/failure-capture`; add to hard constraints; avoid this hypothesis family. |

---

## Pacing: ScheduleWakeup

The loop does NOT run as a tight bash loop. Each iteration is paced by `ScheduleWakeup`.

**Pacing rules:**
- After dispatching subprocess: schedule wakeup for expected completion time (use prior iteration durations, default 270s to stay within prompt cache TTL)
- After measurement + decision: schedule next iteration immediately (60s minimum)
- After convergence `pause` or `sunk_cost`: do NOT schedule. Loop is paused.

### Wakeup State Contract

State must survive across wakeup boundaries in a structured JSON blob passed via the `prompt` parameter. This is the fragile seam — if any value is dropped or garbled (especially BASELINE_COMMIT), `git reset --hard` targets the wrong commit.

```json
{
  "loop_state": {
    "baseline_commit": "<sha — CRITICAL, git reset target>",
    "branch": "<autoresearch/YYYYMMDD-HHMM>",
    "origin_branch": "<original branch name>",
    "iteration": 3,
    "e_baseline": 0.84,
    "c_baseline": 11.8,
    "s_baseline": 455,
    "metrics_json": "autoresearch-metrics.json",
    "results_tsv": "results.tsv",
    "convergence_state_file": "/tmp/autoresearch-convergence.state",
    "current_hypothesis": "H12",
    "last_decision": "keep",
    "last_duration_seconds": 245
  }
}
```

Include this blob in every ScheduleWakeup `prompt`. On wakeup, parse it and verify `baseline_commit` still exists (`git cat-file -t $sha`). If verification fails, refuse to continue — stale state is worse than a stopped loop.

---

## Autonomy Rules

Never stop — the human might be asleep. Crashes are data — log, discard, move on. Simpler is better — a small E gain that adds ugly complexity isn't worth it. One change per iteration. If stuck — run `autoresearch-results-summary.sh`, check what worked, combine near-misses.

---

## Enhancers (Wired Infrastructure)

- **characterization-testing** (Phase 2): Lock current behavior before first modification.
- **failure-journal-hook.sh** (Phase 3, automatic): PostToolUse:Bash captures metric command stderr.
- **eval-capture-hook.sh** (Phase 3, automatic): PostToolUse:Skill extracts `[eval:]` checkpoints.
- **failure-capture** (on hard discard): Invoke `/failure-capture` with git diff + metric delta.
- **cognitive-guardrails sunk-cost** (5 consecutive discards): "Would a fresh agent continue?"
- **record-extractor** (loop close / every 10 iterations): Consolidate from results.tsv + git log.
- **metric evolution review** (loop close): Check for frontier shift — see Metric Evolution § Between loops.
- **dream detect-gaps** (10+ iterations): Promote recurring discard patterns to prevention rules.

### Wiring Summary

```
Phase 0 → 1 gate      → autoresearch-validate.sh + eval-protocol
Phase 2 (baseline)     → autoresearch-init.sh + characterization-testing
Phase 3 (each iter)    → measure.sh → decide.py → classify.sh → log.sh → convergence.sh
Phase 3 (on KEEP)      → holdout-check.sh (Goodhart canary; flag suspect, don't discard)
Phase 3 (every K iter) → inverse.sh (metric-integrity canary; K=5)
Phase 3 (each iter)    → [automatic] failure-journal-hook, eval-capture-hook
Phase 3 (2 discards)   → convergence signal "pause" → stop loop, surface to user
Phase 3 (3 flat)       → convergence signal "force_cluster" → generate.sh explore + refill-check.sh
Phase 3 (keep streak)  → generate.sh exploit + refill-check.sh
Phase 3 (plateau+keeps)→ generate.sh consolidate + refill-check.sh
Phase 3 (hard discard) → /failure-capture
Phase 3 (5 discards)   → convergence signal "sunk_cost" → /cognitive-guardrails
Loop close             → record-extractor + results-summary.sh + metric evolution review
Loop-to-loop           → if frontier shifted: re-run Q2+Q3.5 → new metrics.json → re-init
Loop close (10+ iters) → /dream detect-gaps
```

---

## Cognitive Guardrails Integration

| Trigger | Guardrail | Question |
|---------|-----------|----------|
| After metric derivation | `criteria-precommit` | Are metrics measuring what matters, not what's easy? |
| After null hypothesis | `overconfidence` | One null pass ≠ deterministic. |
| On TRADE-OFF decision | `substitution` | Am I keeping because E gain is real, or because I want it to have been worth it? |
| After 2 consecutive DISCARDs | `decompose` | Is the discard taxonomy correct? |
| After 3 flat iterations | `invert` | What force cluster is blocking? What guarantees this CAN'T improve? |
| Holdout divergence=suspect | `substitution` | Did this change improve the artifact, or just exploit the train fixtures? |
| Inverse canary verdict=metric_gameable | `criteria-precommit` | Is the metric measuring direction-of-improvement or just sensitivity to change? |
| After 5 consecutive DISCARDs | `sunk-cost` | Would a fresh agent continue this hypothesis family? |
| On hypothesis generation | `wysiati` | What's missing from my hypothesis space? |
| On measurement timeout | `pivot-or-persist` | Is measurement hung or just slow? |
| Before reporting results | `operationalize` | Am I claiming specific numbers, or vague "it got better"? |

---

## Known Pitfalls

Hard-won from the first real deployment (Label Studio / SAM3 mask refinement). These are the seams where the system breaks.

**P1. `--data-gated` flag is a judgment call at a script boundary.** The classify script auto-detects `--identical` (metrics exactly equal), but `--data-gated` requires the LLM to decide during hypothesis selection (step 2), not post-measurement. If you're unsure whether test data exercises a code path, run measurement anyway — a noise or identical discard tells you the same thing with proof.

**P2. State across ScheduleWakeup boundaries.** BASELINE_COMMIT is life-or-death — `git reset --hard` with a wrong sha destroys work. Always pass the structured LOOP_STATE JSON. On wakeup, verify the sha exists before proceeding. If state is garbled, stop the loop and surface to the user.

**P3. Scripts are untested until init runs.** `autoresearch-init.sh` exercises validate + measure + decide (5 of 8 scripts). If init passes, the pipeline is proven. The remaining 3 (classify, convergence, log) are simple enough to trust on first use, but watch for the convergence state file path surviving across wakeups.

**P4. results-summary.sh vs raw TSV.** The summary script is a lossy compression of results.tsv. It shows distribution, keeps, trajectory, and recent streak — but it can miss patterns the LLM would catch in raw data (e.g., all keeps share a specific cloth pattern). If hypothesis generation stalls after a refill based solely on the summary, read the raw TSV once as a diagnostic. But default to the summary — it prevents context bloat.

**P5. Convergence signals are same-turn.** The script emits a signal on stdout; the agent reads it immediately. But if the agent forgets to call the convergence script (context compaction mid-loop), convergence is invisible. Mitigation: steps 4-9 of the pipeline are a fixed sequence. Never skip a step, even if the decision seems obvious.

**P6. python3 dependency.** Several scripts shell out to python3 for numeric comparisons. `autoresearch-init.sh` checks for python3 upfront. If the target repo doesn't have it, measurement crashes. The decide script is pure Python and requires it directly.

**P7. Efficiency metric contamination from resource contention.** If the measurement command shares a backend resource (GPU, API, database) with other processes, efficiency measurements are noisy. Option 1: enforce sequential runs (simple). Option 2: track contention level and normalize (complex, brittle). Default to option 1 — queue hypothesis runs, never overlap on the same backend.

**P8. Visual/override judgment is a false positive risk.** (continued below)

**P9. Metrics go blind when the frontier shifts.** Phase 0 designs E/C/S for the dominant signals at that moment. When any dimension saturates, improvements happen on dimensions that metric can't see. The loop keeps running but iterations look "flat" — convergence fires `force_cluster` when the real problem is metric blindness, not hypothesis exhaustion. This applies to all three metrics: E (effectiveness frontier shifts from count to quality), C (cost frontier shifts from runtime to memory), S (complexity frontier shifts from LOC to coupling depth). See Metric Evolution section for detection, quality-gated redesign, and override promotion.

### Meta-Pitfalls (Determinism Separation Risks)

These are regressions caused by the script extraction itself, not bugs in the scripts.

**M1. Comprehension regression — you no longer understand the decision surface.** The old skill had the full 27-state table and Python function inline. You read it, internalized it, and could predict outcomes ("would this trade-off keep?"). Now you run a script and read a verdict string. The risk: you stop predicting outcomes during hypothesis design and become a script operator.

*Mitigation*: The key decision rules stay in this file (E regression → hard discard, 2x trade-off rule). The iterate script's output includes `E_DELTA`, `C_DELTA`, `S_DELTA` — read those percentages and reason about them. Before designing a combined hypothesis (H_a+H_b), mentally simulate: "H_a gave E+19% C+15%. The 2x rule requires E_gain% > C_loss% × 2. 19 > 30? No. So I need H_b to reduce C by at least 8% to cross the threshold." If you can't do this math, you've lost the comprehension this skill requires.

**M2. Debugging opacity — scripts are black boxes when they fail.** With inline code you could read the logic and spot errors. With scripts, a surprising discard type or wrong verdict requires reading the script source. Don't accept surprising results — read the script, understand why, fix if wrong.

**M3. Pipeline rigidity — the 10-step sequence becomes cargo cult.** The fixed pipeline prevents bugs (P5) but kills adaptability. Escape hatch: when a hypothesis modifies measurement infrastructure itself (metric command, test inputs, thresholds), break out of the pipeline. Re-run `autoresearch-validate.sh` and the null hypothesis before resuming. The pipeline is a default, not a cage.

**M4. Context budget — 5 tool calls per iteration vs 1.** Solved by `autoresearch-iterate.sh` which chains the pipeline into 1 call. Use iterate.sh by default; call individual scripts only when debugging.

**M5. Skill portability — SKILL.md alone is incomplete.** The skill needs its `scripts/` directory. If scripts are missing, `autoresearch-init.sh` fails with a clear error. Don't copy just the SKILL.md.

**P8. Visual/override judgment is a false positive risk.** Override metrics can flag regressions that don't exist (task 2188 pattern: visual overlay looked wrong, but masks were identical). Always run quantitative comparison FIRST. The measure script skips overrides when metrics are identical to baseline. Trust the numbers over the visual unless the numbers are proven blind to the failure mode.

---

## Metric Evolution

Any metric — E, C, or S — can go blind when the optimization frontier shifts. Phase 0 designs metrics for the dominant signals at that moment. As the loop improves the artifact, those dimensions saturate and the frontier moves to dimensions the metrics weren't built to capture.

**Principle:** Metrics evolve between loops, never mid-loop. Mid-loop changes invalidate comparability with earlier iterations. Detect blindness during the loop, redesign between loops, quality-check the redesign before the next loop starts.

### Detection Signals

Any metric can exhibit these. Track per-metric, not just E.

| Signal | Where detected | Meaning |
|--------|----------------|---------|
| **Override divergence** | Phase 3, step 5 | Override veto fires when quantitative metrics say "keep", OR qualitative check shows clear improvement but metrics say "same". The override sees something the scalar can't. |
| **Force cluster: all-flat** | Convergence `force_cluster` | 3+ flat iterations despite structurally different hypotheses. One or more metrics are saturated on their current dimension. |
| **User feedback** | Between loops | User reports improvement a metric didn't capture, or reports a regression a metric didn't flag. |
| **Decoupled movement** | Phase 3, step 4 | Sub-metrics in the raw measurement output move while the composite stays flat. The composite formula is averaging away real signal. |
| **Threshold exhaustion** | Phase 3, step 5 | Repeated `=` states on a metric where the agent expects movement. The threshold may be too coarse for the current frontier's scale. |

### Evolution Protocol

**During a loop** — detect, don't act:
1. On force_cluster (all-flat): check each metric's raw output for sub-metric movement. Log which metric is blind and what dimension is actually moving.
2. On override divergence: log which metric the override contradicts, the direction, and the specific dimension.
3. On user feedback: record which metric(s) missed the signal and what the user observed.
4. On decoupled movement: log the sub-metric deltas vs the composite delta.

All observations go in the results.tsv notes column. They're evidence for the between-loops review, not action items.

**Between loops** — redesign:
1. Run `autoresearch-results-summary.sh` from the completed loop.
2. **Restate the research question.** Rounds advance the frontier, not re-iterate the goal. Unchanged question = grinding a local optimum. Write the new question first; it constrains the metric redesign.
3. **Per-metric review.** For each of E, C, S ask: "Is this metric still measuring the dimension that matters most for its role?" The answer may have shifted.
   - E: "What one number would prove the artifact is better?" (Q2 revisited)
   - C: "What's the dominant cost now?" (Q4 revisited — may have shifted from runtime to memory, from latency to throughput)
   - S: "What complexity dimension matters now?" (Q5 revisited — may have shifted from LOC to cyclomatic complexity, from file count to dependency depth)
3. For each metric that needs evolution, redesign the measurement command. Common patterns:
   - **Count → quality**: Add penalty terms: `count - α*defect_count - β*(threshold_violations)`
   - **Aggregate → distribution**: Replace mean with p90 or min-of-worst
   - **Single dimension → composite**: Combine the saturated dimension (becomes a floor) with the new frontier dimension
   - **Threshold recalibration**: Tighten thresholds when the frontier is fine-grained (1% relative → 0.1%)

### Quality Gate on Metric Redesign

Metric redesign is itself a hypothesis — "this new formula better captures what matters." It needs validation, not just substitution.

**Before accepting a redesigned metric:**

1. **Retrodiction test.** Run the new metric against the last loop's kept and discarded commits. Does the new metric agree with the old decisions on clear cases? If the new metric would have discarded a commit the user verified as good, the redesign is wrong.
2. **Discrimination test.** Does the new metric produce different values for commits the old metric scored identically? If it can't discriminate where the old one was flat, it hasn't actually evolved — it's a lateral move.
3. **Null hypothesis with new metric.** Re-run `autoresearch-init.sh` with the updated metrics.json. The null hypothesis must still return DISCARD. If the new metric is so noisy that identical code scores differently between runs, it fails the determinism requirement from Phase 0.
4. **User confirmation.** Present the metric change, the retrodiction results, and the discrimination results. The user confirms or rejects. Never silently evolve a metric.

If any gate fails, the metric stays as-is for the next loop. A bad metric redesign is worse than a blind one — it actively misleads the decision surface.

### Override Promotion

When an override dimension (Q3.5) consistently provides signal that a metric misses, promote it:

1. The override was veto-only. Promotion makes it load-bearing in the relevant metric (E, C, or S — whichever it's proxying for).
2. Derive a scalar from the override's qualitative check.
3. Add as a penalty or bonus term in the metric's measurement command.
4. Demote the old saturated dimension to a constraint (Q3 — "must not regress").
5. Run the quality gate (retrodiction + discrimination + null hypothesis + user confirmation).

**Metric lifecycle:** hypothesis dimension → metric → saturated → constraint. Each loop advances the frontier; what was the target becomes the floor.

### Guardrail Integration

| Trigger | Guardrail | Question |
|---------|-----------|----------|
| force_cluster on all-flat | `criteria-precommit` | Which metric(s) are still measuring what matters vs what they were designed for at Phase 0? |
| Override divergence (2+ occurrences) | `substitution` | Am I trusting the number because it's right, or because it's the number I have? |
| Between loops, before metric redesign | `wysiati` | What dimensions am I NOT measuring that the user cares about? |
| After metric redesign, before next loop | `overconfidence` | How confident am I that retrodiction + discrimination actually validated this change? |
| Metric redesign touches E specifically | `criteria-precommit` | Does the new E formula still produce a single scalar that's deterministic, automated, bounded, and traceable? |

---

## Escape Hatches & Templates

### Environment Variable Overrides

Modify script behavior without editing scripts. Set before running `autoresearch-init.sh` or `autoresearch-iterate.sh`.

| Variable | Script | Default | Purpose |
|----------|--------|---------|---------|
| `AUTORESEARCH_METRIC_TIMEOUT` | measure | `120` | Per-command timeout in seconds |
| `AUTORESEARCH_VARIANCE_RUNS` | measure | `3` | Number of runs for variance check |
| `AUTORESEARCH_VARIANCE_THRESHOLD` | measure | `0.05` | Max relative deviation before using mean |
| `AUTORESEARCH_EXTRA_CACHE_CLEAR` | measure | (none) | Extra glob to clear, e.g. `/tmp/my-project-cache-*` |
| `AUTORESEARCH_SKIP_CACHE_CLEAR` | measure | `false` | Set `true` to skip all cache clearing |
| `AUTORESEARCH_SUNK_COST_THRESHOLD` | convergence | `5` | Consecutive discards before sunk_cost signal |
| `AUTORESEARCH_FORCE_CLUSTER_THRESHOLD` | convergence | `3` | Consecutive flat iterations before force_cluster |
| `AUTORESEARCH_PAUSE_THRESHOLD` | convergence | `2` | Consecutive discards before pause signal |

**decide.py** uses a different mechanism: pass a `thresholds.json` as an optional 7th argument with custom E/C/S thresholds.

### When to Use Env Vars vs Templates

**Env vars** when: tuning a numeric parameter for a specific project (noisy metrics need `VARIANCE_RUNS=5`, slow backend needs `METRIC_TIMEOUT=300`, aggressive convergence wants `PAUSE_THRESHOLD=3`).

**Templates** when: the script's logic doesn't fit — different cache paths hardcoded, different output format needed, additional columns in the log, a project-specific override check. Fork the script, don't patch it.

### Template Workflow

1. Copy scripts to project-local path: `cp -r ~/.claude/skills/autoresearch-loop/scripts/ ./autoresearch-scripts/`
2. Edit the local copy. The iterate wrapper calls siblings by relative path (`$SCRIPT_DIR/`), so the chain stays intact.
3. Point the skill at local scripts by setting `SCRIPT_DIR` before invocation, or pass full paths to individual scripts.
4. When upstream scripts update, diff against your fork: `diff -r ~/.claude/skills/autoresearch-loop/scripts/ ./autoresearch-scripts/`

---

## When NOT to Use

- **No measurable metric exists.** If "better" isn't three numbers, wrong skill.
- **Interactive work.** The loop is autonomous.
- **One-shot tasks.** No iteration needed.
- **Stochastic metrics without averaging.** If measurement varies >10% between identical runs, fix the metric.

---

## Eval Checkpoints

`[eval: metric-scalar]` All three metrics are single numbers.
`[eval: decision-deterministic]` Same three scalars always produce same decision.
`[eval: autonomy]` Loop never paused to ask for human input during iteration.
`[eval: no-contamination]` Caches cleared before measurement; no untracked files.
`[eval: null-validated]` Null hypothesis ran before loop entry and returned DISCARD.
`[eval: discard-classified]` Every discard has a taxonomy type in results.tsv.
`[eval: convergence-gated]` 2+ consecutive discards triggered pause before next hypothesis.
`[eval: state-verified]` BASELINE_COMMIT verified via git cat-file on every wakeup.
`[eval: backlog-discipline]` Every hypothesis came from the ranked backlog, none invented mid-loop.
