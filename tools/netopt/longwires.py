#!/usr/bin/env python3
"""longwires.py REPORT...: did a failing path of a fit have too much logic, or one wire far longer than its distance needs?
REPORT is a full-path timing report: a fit's output_files/negative_SETUP_*.rpt, or its timing_detail.log. For each report:
the paths under LONG_BELOW (0) ns of slack, how many of them have one wire LONG_BY (1.0) ns or more over the usual delay for
its distance (0.9 ns and 0.11 for each row or column, about the median of 428 wires on the worst paths of five fits), the
worst slack, and the worst slack with that wire at the usual delay; then those wires."""
import sys, os, re
BELOW, BY = float(os.environ.get('LONG_BELOW', '0')), float(os.environ.get('LONG_BY', '1.0'))
def xy(l):
    m = re.search(r'_X(\d+)_Y(\d+)', l); return (int(m.group(1)), int(m.group(2))) if m else None
def paths(f):
    """[slack, endpoint, [(delay, distance, fan-out, from cell, to cell)]] of the data paths"""
    res = []; cur = prev = None; data = False
    for l in open(f, errors='replace'):
        m = re.match(r'Path #\d+: Setup slack is (-?[\d.]+)', l)
        if m: cur = [float(m.group(1)), '', []]; res.append(cur); prev = None; data = 'timing_detail' in f; continue
        c = [x.strip() for x in l.split(';')[1:-1]]
        if cur is None or len(c) < 2: continue
        if len(c) == 2 and c[0] == 'To Node': cur[1] = c[1]
        if len(c) < 7: continue
        if c[6] == 'data path': data = True; prev = None; continue
        if 'latch edge' in c[6]: data = False
        if data and c[3] == 'IC' and prev and xy(prev[5]) and xy(c[5]):
            a, b = xy(prev[5]), xy(c[5]); cur[2].append((float(c[1]), abs(a[0] - b[0]) + abs(a[1] - b[1]), prev[4], prev[6], c[6]))
        prev = c
    return res
def over(w): return max(0.0, w[0] - (.9 + .11 * w[1]))
def main(argv):
    for f in argv[1:]:
        P = [p for p in paths(f) if p[0] < BELOW]; seen = {}
        if not P: print('%s: no path under %g ns' % (f, BELOW)); continue
        w = [max(p[2], key=over, default=(0, 0, '', '', '')) for p in P]; k = [x for p, x in zip(P, w) if over(x) >= BY]
        print('%s: %d paths under %g ns, %d of them with one wire %g ns or more too long; worst slack %.3f, without the excess of that wire %.3f'
              % (f, len(P), BELOW, len(k), BY, min(p[0] for p in P), min(p[0] + (over(x) if over(x) >= BY else 0) for p, x in zip(P, w))))
        for p, x in zip(P, w):
            if over(x) >= BY: seen.setdefault(x[3:], [x, []])[1].append(p)
        for x, ps in sorted(seen.values(), key=lambda y: min(p[0] for p in y[1])):
            print('   %.2f ns over a distance of %d (fan-out %s): %s -> %s; %d paths, worst %.3f, to %s' % (x[0], x[1], x[2], '|'.join(x[3].split('|')[-4:]), '|'.join(x[4].split('|')[-2:]), len(ps), min(p[0] for p in ps), '|'.join(ps[0][1].split('|')[-2:])))
if __name__ == '__main__': main(sys.argv)
