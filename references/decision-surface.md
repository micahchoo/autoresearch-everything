# Decision Surface Reference

Three scalar metrics. Each moves: **+** (improved), **=** (held), **-** (regressed).

## The 27 States

| # | E | $ | S | Decision | Rationale |
|---|---|---|---|----------|-----------|
| 1 | + | + | + | STRONG KEEP | Everything improved |
| 2 | + | + | = | STRONG KEEP | Quality + speed, complexity held |
| 3 | + | = | + | STRONG KEEP | Quality + simpler, cost held |
| 4 | = | + | + | STRONG KEEP | Faster + simpler, quality held |
| 5 | + | = | = | KEEP | Quality improved, nothing worse |
| 6 | = | + | = | KEEP | Faster, nothing worse |
| 7 | = | = | + | KEEP | Simpler, nothing worse |
| 8 | + | - | + | KEEP | Quality + simpler compensates cost |
| 9 | + | + | - | KEEP | Quality + faster compensates complexity |
| 10 | + | - | = | TRADE-OFF | Quality up, cost up → threshold check |
| 11 | + | = | - | TRADE-OFF | Quality up, complexity up → threshold check |
| 12 | + | - | - | TRADE-OFF | Quality up, both worse → needs >5% E gain |
| 13 | = | = | = | DISCARD | No change |
| 14 | = | - | = | DISCARD | Slower, nothing better |
| 15 | = | = | - | DISCARD | More complex, nothing better |
| 16 | = | - | - | DISCARD | Slower + more complex |
| 17 | = | + | - | DISCARD | Faster but more complex (wash) |
| 18 | = | - | + | DISCARD | Simpler but slower (wash) |
| 19 | - | + | + | HARD DISCARD | Quality down |
| 20 | - | + | = | HARD DISCARD | Quality down |
| 21 | - | = | + | HARD DISCARD | Quality down |
| 22 | - | = | = | HARD DISCARD | Quality down |
| 23 | - | - | + | HARD DISCARD | Quality down |
| 24 | - | + | - | HARD DISCARD | Quality down |
| 25 | - | = | - | HARD DISCARD | Quality down |
| 26 | - | - | = | HARD DISCARD | Quality down |
| 27 | - | - | - | HARD DISCARD | Everything worse |

## Rules

1. **Effectiveness regression → always discard.** No combination of efficiency + simplicity gains compensates for quality loss.
2. **Two favorable, zero unfavorable → strong keep.** Unambiguous win.
3. **One favorable, zero unfavorable → keep.** Net positive.
4. **Effectiveness improved + something regressed → trade-off.** Apply threshold: `E_gain% > total_loss% × 2`.
5. **Nothing improved → discard.** Including all-held (wasted iteration).
6. **Efficiency↑ + simplicity↓ (or vice versa) with effectiveness held → discard.** These trade against each other; without an effectiveness gain, it's a wash.

## Threshold Defaults

| Metric | Threshold | Meaning |
|--------|-----------|---------|
| Effectiveness | 1% relative | 0.80 → 0.808 counts as improved |
| Efficiency | 3% relative | 12.0s → 11.64s counts as improved |
| Simplicity | 1% relative or 1 absolute | 450 LOC → 445 counts as improved |

## Trade-Off Resolution

When effectiveness improved but efficiency or simplicity regressed:

```
trade_score = effectiveness_gain_pct / (total_regression_pct × 2)

if trade_score > 1.0 → KEEP (gain outweighs cost)
if trade_score ≤ 1.0 → DISCARD (cost too high)
```

Special case: If effectiveness gain >5%, keep regardless of other regressions (breakthrough).
