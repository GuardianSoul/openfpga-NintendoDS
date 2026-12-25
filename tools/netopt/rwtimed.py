#!/usr/bin/env python3
"""rwtimed.py IN.vqm OUT.vqm LIST.txt: have Quartus time the way write clock -> stored word -> read at chosen small memories.

A memory in logic cells (MLAB) that is read without a clock can hand a word on in the clock after its write. Quartus gives
such a cell the mode "Dont Care" when the RTL says no_rw_check, and then no path starts at the stored word: neither the fitter
nor the timing analyzer looks at that way (086: 1,150 cells in 50 memories). In the mode "Constrained Dont Care" the cell works
the same and the way is timed like any other. LIST names the memories; only this one setting of their cells changes, no cell,
net or other setting. A name that finds no cell, or a cell in another mode, is an error."""
import re, sys
want = [w for w in (l.split('#')[0].strip() for l in open(sys.argv[3])) if w]
pat = re.compile(r'^defparam (\\\S+) \.mixed_port_feed_through_mode = "([^"]*)";$')
hit = dict.fromkeys(want, 0); other = []; n = 0
with open(sys.argv[2], 'w') as f:
    for l in open(sys.argv[1]):
        m = pat.match(l) if '.mixed_port_feed_through_mode' in l else None
        w = [x for x in want if x in m.group(1)] if m else []
        if w:
            if m.group(2).lower() != 'dont care': other.append((m.group(1), m.group(2)))
            l = 'defparam %s .mixed_port_feed_through_mode = "Constrained Dont Care";\n' % m.group(1); n += 1
            for x in w: hit[x] += 1
        f.write(l)
for x in want: print('%5d cells  %s' % (hit[x], x))
for x in other[:5]: print('in another mode:', *x)
if other or not want or not all(hit.values()): print('RESULT FAIL: a memory of the list has no cell, or a cell has another mode'); sys.exit(1)
print('RESULT PASS: %d cells of %d memories are timed from the write to the read in the next clock' % (n, len(want)))
