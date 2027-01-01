#!/usr/bin/env python3
"""hotlate.py timing_endpoints.log timing_receipt.txt OUT.log [negative_SETUP_*.rpt ...]: a fit's endpoint log for hotlist.py and hotmix.py, with its
misses put right in two ways. The log is the slow 85 C corner's alone.
1. Late at 0 C. The receipt lists every end late in a corner; one that is later at 0 C than in the log gets that slack (#4632: the ARM7's shc -0.310
   there, 0.005 in the log).
2. Late by a detour. The router sends some wires a long way round, 3 to 6 ns for a few columns, others in every routing of one placement (README,
   "Detours"). The reports of the late paths name every wire with its place. Where one took more than TIMES what its distance asks for, and DETOUR ns more,
   and the end had been on time by ROOM without that, the fit says nothing about the logic in front of the end: all its rows go. sooner.py would shorten the wrong thing.
Every report of late paths that the receipt names must be given, with as many ends as it says: without it a detour would count as a late end."""
import re, sys
DETOUR, TIMES, ROOM = 1.2, 2, .5          # 44 of the 945 wires in the late paths of 16 fits; of the 163 of 9 columns and rows or more 8
def usual(d): return .45 + .075 * d                 # ns for a wire of d columns and rows, slow corner, from the late paths of ten fits
def late(f):
    """[(slack, start, end, ns the detours took)]"""
    P = None
    for l in open(f, errors='replace'):
        if l.startswith('Path #'): P = {'s': float(re.search(r'slack is (-?[\d.]+)', l).group(1)), 'h': [], 'on': False}; continue
        if P is None: continue
        c = [x.strip() for x in l.split(';')]
        if l.startswith('; From Node'): P['a'] = c[2]
        elif l.startswith('; To Node'): P['b'] = c[2]
        elif l.startswith('; Data Arrival Path'): P['on'] = True
        elif l.startswith('; Data Required Path'):
            h = P['h']; k = max((i for i, x in enumerate(h) if x[0] == 'uTco'), default=0); at = None; more = 0.0
            for t, ns, place in h[k:]:
                m = re.search(r'_X(\d+)_Y(\d+)', place); xy = m and (int(m.group(1)), int(m.group(2)))
                if t == 'IC' and xy and at:
                    u = usual(abs(xy[0] - at[0]) + abs(xy[1] - at[1])); more += ns - u if ns - u > DETOUR and ns > TIMES * u else 0.0
                at = xy or at
            yield P['s'], P['a'], P['b'], more; P = None
        elif P['on'] and len(c) >= 8 and c[4] in ('IC', 'CELL', 'uTco', 'COMP'): P['h'].append((c[4], float(c[2]), c[6]))
if __name__ == '__main__':
    logf, receipt, out = sys.argv[1:4]; short = lambda k: '|'.join(k.split('|')[-2:]); cold = {}
    for l in open(receipt, errors='replace'):
        m = re.match(r'ENDPOINT SETUP \S*_0c .* slack (-?\d+\.\d+) req \S+ from (\S+) to (\S+)', l)
        if m: cold[m.group(3)] = min(cold.get(m.group(3), 99), float(m.group(1)))
    round_ = {}; real = set(); ends = {}
    for f in sys.argv[4:]:
        for s, a, b, more in late(f):
            ends.setdefault(f, set()).add(b)
            if more and s + more >= ROOM: round_[b] = max(more, round_.get(b, 0.0))
            else: real.add(b)
    for l in open(receipt, errors='replace'):
        m = re.match(r'DETAIL SETUP .* output_files/(\S+\.rpt) endpoints (\d+) limit (\d+)', l)
        if not m: continue
        have = max((len(e) for f, e in ends.items() if f.endswith(m.group(1))), default=0); want = min(int(m.group(2)), int(m.group(3)))
        if have < want: sys.exit('%s: %s has %d late ends by the receipt, %d in the files given' % (out, m.group(1), want, have))
    round_ = {b: x for b, x in round_.items() if b not in real}; rows = open(logf, errors='replace').readlines(); best = {}
    for i, l in enumerate(rows):
        c = l.split(';')
        if len(c) > 5 and re.match(r'^ *-?\d+\.\d+ *$', c[1]):
            k = c[3].strip()
            if k in cold and k not in round_ and (k not in best or float(c[1]) < best[k][0]): best[k] = float(c[1]), i
    for k, s in sorted(cold.items()):
        if k in round_: continue
        if k not in best: print('%s: NOT IN THE LOG: %s, %.3f at 0 C' % (out, short(k), s)); continue
        if s < best[k][0]:
            c = rows[best[k][1]].split(';'); c[1] = ' %.3f ' % s; rows[best[k][1]] = ';'.join(c); print('%s: %s %.3f at 0 C, was %.3f' % (out, short(k), s, best[k][0]))
    n = len(rows); rows = [l for l in rows if not (l.count(';') > 5 and l.split(';')[3].strip() in round_)]
    for k, x in sorted(round_.items()): print('%s: %s late by detours of %.1f ns, left out' % (out, short(k), x))
    print('%s: %d late ends counted, %d left out for detours (%d rows)' % (out, len(real), len(round_), n - len(rows)))
    open(out, 'w').writelines(rows)
