#!/usr/bin/env python3
"""tiezero.py IN.pkl IN.vqm OUT.vqm ZERO.pkl: the netlist with the registers of ZERO.pkl (seqconst.py: 0 from power-up
on) removed and every input that read one of them tied to the constant it then sees. seqcheck.py proves the result."""
import sys, os, pickle
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL, emit
pkl, fin, fout, zf = sys.argv[1:5]
N = NL(pkl); zs = pickle.load(open(zf, 'rb'))
for r in zs:
    q = N.cells[r]['ports']['q'][0]
    for (rc, rp, ri) in list(N.rd.get(q, ())):
        inv = N.res(N.cells[rc]['ports'][rp][ri])[1]
        N.setin(rc, rp, ri, 'vcc' if inv else 'gnd', False)
    assert not N.rd.get(q) and q not in N.asink, r
    for p, ss in N.cells[r]['ports'].items():
        if p != 'q':
            for i, x in enumerate(ss): N.rd[N.res(x)[0]].discard((r, p, i))
    del N.cells[r]
print(emit(N, pkl, fin, fout))
print('registers tied to 0 and removed: %d' % len(zs))
