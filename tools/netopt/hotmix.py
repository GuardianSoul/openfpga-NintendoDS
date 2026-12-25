#!/usr/bin/env python3
"""hotmix.py OLD.txt NEW.txt CUT|- LOG... > hot.txt: OLD's limits, and NEW's where OLD has none, where they are higher, and, for the buses and
ports that were late in one of the fits LOG (timing_endpoints.log), where they are lower. Both lists are hotlist.py's.

Why not NEW alone. An end's limit is the estimate of the netlist that was placed plus the slack it had. sooner.py makes the ends
with little room shorter, and the fitter then gives them longer wires, since they are no longer the worst: their slack stays
near where it was and the limit made from such a fit drops by what sooner.py won. From #4500 to #4512 (NDSPlay080 to 085) hotlist.py
gives 118 buses below 0 that way, most of them in the 2D unit, whose paths were on time in all of those fits. An end that was late is another matter: there
the fitter tried and had nothing left. A higher limit needs no such care: the fits had that end as late as that, and on time (a two-clock path
the RTL has got since, most often).
The `free` lines, the ends no fit listed, are NEW's: made with the fits of all netlists the limits come from.
CUT: a file with a piece of a name on each line; ends with it are left as OLD has them (paths cut in the RTL since those fits)."""
import sys, os, re
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from hotlist import rows, port
def base(n): return re.sub(r'(ram_block1a|lutrama)\d+', r'\1*', re.sub(r'(\[\d+\])+$', '', n))
def end(t):
    """the list's name for the report's node: without the bit, a block's register as the netlist's port"""
    h, _, k = t.rpartition('~'); p = port(k) if h else None
    return base(h + '~' + p) if p else base(t)
def load(f):
    head, E = [], {}; free = []
    for l in open(f):
        x = l.split(None, 3)
        if x[0] in ('clock', 'start'): head.append(l)
        elif x[0] == 'free': free.append(l)
        elif len(x) == 4: E[x[3].strip()] = float(x[0]), float(x[1]), int(x[2])
    return head, E, free
if __name__ == '__main__':
    head, old, _ = load(sys.argv[1]); _, new, free = load(sys.argv[2]); cut = [] if sys.argv[3] == '-' else [l.strip() for l in open(sys.argv[3]) if l.strip()]
    late = {end(b) for f in sys.argv[4:] for s, a, b, *_ in rows(f) if s < 0}; n = 0
    was = dict(old); more = 0
    for k, v in new.items():
        if any(c in k for c in cut): continue
        o = was.get(k, was.get(base(k)))
        if o is None or v[1] > o[1] or base(k) in late: old[k] = v; n += 1; more += o is not None and v[1] > o[1]
    print('%d buses and ports late in %d fits; %d lines of the new list taken, %d of them higher than before' % (len(late), len(sys.argv) - 4, n, more), file=sys.stderr)
    sys.stdout.write(''.join(head) + ''.join(' %5.2f %6.2f %4d  %s\n' % (*v, k) for k, v in sorted(old.items(), key=lambda x: x[1][0])) + ''.join(free))
