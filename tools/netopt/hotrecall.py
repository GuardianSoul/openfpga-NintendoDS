#!/usr/bin/env python3
"""hotrecall.py PLACED.pkl LOG,LOG... LIST.txt...: would the list have named what was short of time in fits it has not seen?
PLACED.pkl is the netlist (vqm.py) the fits placed, LOG their timing_endpoints.log, LIST.txt lists of hotlist.py made from fits of earlier netlists. All registers
and block inputs are put in order by the room the list foretells, bus by bus; the table says how many of the buses with less than 0, .3, .6
and 1 ns of slack in one of the fits are among the first 50 to 800. The first line is the order by the estimate of the delays alone."""
import sys, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import hotlist as H
from sooner import Smooth, hot
FIRST = (50, 100, 200, 400, 800)
def main(argv):
    X = H.Netlist(argv[1]); fits = [(list(H.rows(f)), X) for f in argv[2].split(',')]; START, CK, at, T = H.clocks(fits); X.table(START, CK, Smooth.COLD); least = {}
    for R, _ in fits:
        for e, s in H.slack(R, X, START, at, T)[0].items(): n = X.E[e][0]; least[n] = min(s, least.get(n, 99.0))
    sets = [(k, [b for b, s in least.items() if s < k]) for k in (0, .3, .6, 1)]
    print('%d buses and ports; least slack in the fits %s' % (len({n for n, _ in X.E.values()}), ', '.join('under %g ns: %d' % (k, len(v)) for k, v in sets)))
    for f in [None] + argv[3:]:
        room = {}; LIMIT = f and hot(f)[2]
        for e, (name, est) in X.E.items():
            limit = LIMIT.of(X.N.cells[e[0]]['ports']['q'][0] if e[1] is None else name, name, est) if f else 0.0
            if limit is not None: room[name] = min(limit - est, room.get(name, 99.0))
        at_ = {b: i for i, b in enumerate(sorted(room, key=room.get))}
        print('%-20s' % (os.path.basename(f) if f else 'estimate alone') + '   '.join('under %g: %s' % (k, ' '.join('%d' % sum(at_.get(b, 1e9) < n for b in v) for n in FIRST)) for k, v in sets))
if __name__ == '__main__': main(sys.argv)
