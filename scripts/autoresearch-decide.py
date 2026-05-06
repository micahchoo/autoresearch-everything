#!/usr/bin/env python3
"""Decision surface for autoresearch-loop.

3 scalar metrics → one of 6 verdicts.
27-state exhaustive mapping: effectiveness (E), efficiency ($), simplicity (S).

Usage:
    python3 autoresearch-decide.py <E_baseline> <E_current> <C_baseline> <C_current> <S_baseline> <S_current> [thresholds.json]

Output (stdout, one line):
    <verdict> <E_state> <C_state> <S_state> <e_gain_pct> <c_delta_pct> <s_delta_pct>

Verdicts: strong_keep | keep | trade_keep | trade_discard | discard | hard_discard

Exit codes:
    0 = success
    1 = invalid input
    2 = thresholds file not found
"""
import sys
import json


def state(old, new, threshold, direction):
    """Classify metric movement as +, =, or -."""
    if old == 0:
        delta_pct = 1.0 if (new > 0 if direction == 'higher' else new < 0) else 0.0
    elif direction == 'higher':
        delta_pct = (new - old) / abs(old)
    else:
        delta_pct = (old - new) / abs(old)

    if delta_pct > threshold:
        return '+', delta_pct
    if delta_pct < -threshold:
        return '-', delta_pct
    return '=', delta_pct


def decide(e_base, e_cur, c_base, c_cur, s_base, s_cur, thresholds=None):
    thresholds = thresholds or {}
    e_thresh = thresholds.get('effectiveness', 0.01)
    c_thresh = thresholds.get('efficiency', 0.03)
    s_thresh = thresholds.get('simplicity', 0.01)

    e, e_delta = state(e_base, e_cur, e_thresh, 'higher')
    c, c_delta = state(c_base, c_cur, c_thresh, 'lower')
    s, s_delta = state(s_base, s_cur, s_thresh, 'lower')

    # Hard discard: effectiveness regressed
    if e == '-':
        verdict = 'hard_discard'
    else:
        favorable = sum(1 for x in [e, c, s] if x == '+')
        unfavorable = sum(1 for x in [e, c, s] if x == '-')

        if favorable >= 2 and unfavorable == 0:
            verdict = 'strong_keep'
        elif favorable >= 1 and unfavorable == 0:
            verdict = 'keep'
        elif e == '+' and unfavorable > 0:
            e_gain = abs(e_cur - e_base) / abs(e_base) if e_base != 0 else 0
            total_loss = 0
            if c == '-':
                total_loss += abs(c_cur - c_base) / abs(c_base) if c_base != 0 else 0
            if s == '-':
                total_loss += abs(s_cur - s_base) / max(abs(s_base), 1)
            verdict = 'trade_keep' if e_gain > total_loss * 2 else 'trade_discard'
        else:
            verdict = 'discard'

    return verdict, e, c, s, e_delta, c_delta, s_delta


def main():
    if len(sys.argv) < 7:
        print("Usage: autoresearch-decide.py E_base E_cur C_base C_cur S_base S_cur [thresholds.json]", file=sys.stderr)
        sys.exit(1)

    try:
        e_base, e_cur, c_base, c_cur, s_base, s_cur = (float(x) for x in sys.argv[1:7])
    except ValueError as exc:
        print(f"Invalid numeric input: {exc}", file=sys.stderr)
        sys.exit(1)

    thresholds = None
    if len(sys.argv) > 7:
        try:
            with open(sys.argv[7]) as f:
                thresholds = json.load(f)
        except FileNotFoundError:
            print(f"Thresholds file not found: {sys.argv[7]}", file=sys.stderr)
            sys.exit(2)

    verdict, e, c, s, e_delta, c_delta, s_delta = decide(e_base, e_cur, c_base, c_cur, s_base, s_cur, thresholds)
    print(f"{verdict}\t{e}\t{c}\t{s}\t{e_delta:.4f}\t{c_delta:.4f}\t{s_delta:.4f}")


if __name__ == '__main__':
    main()
