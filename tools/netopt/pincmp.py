#!/usr/bin/env python3
"""pincmp.py REF.fit.rpt NEW.fit.rpt: every pin's drive as the fitter built it must be the same in both fit reports
(direction table, open drain, tri-state, output enable, registers in the pin, I/O standard, strength, termination,
pull-up, bus hold). A netlist-route build is checked against a normal build with this: the netlist writer does not
carry everything about a pin. Exit 1 on any difference."""
import sys
COLS = ('Pin #', 'Output Register', 'Output Enable Register', 'Input Register', 'Slew Rate', 'Open Drain', 'TRI Primitive', 'Bus Hold',
        'Weak Pull Up', 'I/O Standard', 'Current Strength', 'Input Termination', 'Output Termination', 'Termination', 'Output Enable Source', 'Output Enable Group')
def tables(path):
    L = open(path, errors='replace').read().split('\n'); out = {}
    for title in ('Input Pins', 'Output Pins', 'Bidir Pins'):
        i = next(k for k, l in enumerate(L) if l.startswith('; ' + title + ' '))
        hdr = [x.strip() for x in L[i + 2].split(';')[1:-1]]
        for l in L[i + 4:]:
            if not l.startswith(';'): break
            f = [x.strip() for x in l.split(';')[1:-1]]; r = dict(zip(hdr, f))
            out[f[0]] = (title,) + tuple((c, r[c]) for c in COLS if c in r)
    return out
a = tables(sys.argv[1]); b = tables(sys.argv[2]); bad = 0
for p in sorted(set(a) | set(b)):
    if a.get(p) != b.get(p):
        bad += 1
        d = [x for x in set(a.get(p, ())) ^ set(b.get(p, ()))]
        print('PIN DIFFERS %s: %s' % (p, sorted(d, key=str)[:6]))
print('pins compared: %d, differing: %d' % (len(set(a) | set(b)), bad))
sys.exit(1 if bad else 0)
