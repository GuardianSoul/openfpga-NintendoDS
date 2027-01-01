#!/usr/bin/env python3
"""pathcmp.py LIST A.pkl B.pkl [LOG...]: has a change made a path longer? For every room batch, before its fit or on the fit's first netlist (z0).

A and B are netlists of the same stage (vqm.py's), without and with the change. Per bus of registers, memory pins and ports: the room, which is what LIST (hotsoon.txt) lets
the end bear less the estimated arrival. Listed is each bus that lost LOSS ns or more (.3) and has less than ROOM (1) left, the worst first:

  lost   room before and now
  adder  carry-chain cells on the longest way: K, KK and S move no logic across an adder, so a loss there stays
  placed the bus's least slack in the timing_endpoints.log files of placed fits, and with the loss taken off it: below 0 the fit misses if no later step repairs the end
         ("-": not among the ends logged)

Then the buses only B has. LIST knows no time for them, so they are measured by the buses A has too: arrival (the estimate, ns), how many of those come later in A, and the
middle placed slack of those that come as late (within .4 ns). A bus near the top with few later ones is a new long path: block fit first. (Fit #4704 missed by 1.7 ns
at one, the raster's depth step from the table through the multiplier and an adder: 18.9 ns, 4 later. This list then took each new end's own time for its limit and said nothing.)

The estimate knows no placement: it is for comparing, not for passing a source. LOSS and ROOM are environment variables.
The first netlist still holds ways that K and mfs.py take out: of NDSPlay111's DMA size into the fabric's grant, 2.1 ns there, nothing is left behind S. So a loss seen
on z0 is looked at again on e1 (behind S) before anyone changes the RTL for it."""
import bisect, collections, os, re, sys
sys.path.insert(0, os.environ.get('NETOPT', os.path.dirname(os.path.abspath(__file__)))); import remap
from nl import NL
LOSS, ROOM = float(os.environ.get('LOSS', '.3')), float(os.environ.get('ROOM', '1'))
def bus(n):
    n = re.sub(r'(core_top:)?ic\|(nds_top:)?ds\|', '', n.strip()); h, _, t = n.rpartition('|')
    return h + '|' + re.sub(r'\[\d+\]|_\d+_?$', '', t.split('~')[0])
def table(net):
    R = remap.Rooms(NL(net), sys.argv[1]); N, L = R.N, R.L; best = {}; when = {}; CK = remap.hot(sys.argv[1])[1]
    for _, ck, nets, n in remap.ends(L):                                               # {bus: (its latest bit, clock)}, a memory's bits as one
        if ck in CK and nets: k = re.sub(r'(ram_block\d+a|lutrama)\d+$', r'\1*', bus(str(n))); when[k] = max(when.get(k, (-99., ck)), (max(R.late(*x) for x in nets), ck))
    for b, ends in R.ends.items():
        t = L.of(b); w = t + L.wire(b); own = b in N.drv and len(N.rd.get(b, ())) == 1
        r = min(m - (t if d and own else w) for m, d in ends)
        for e in (N.rd.get(b) or ()):
            n = e[0] if isinstance(e, tuple) else e
            if n in N.cells and N.cells[n]['type'] == 'cyclonev_lcell_comb': continue
            k = bus(str(n))
            if k not in best or r < best[k][0]: best[k] = (r, b)
    def adders(b):                                                                     # on the longest way to net b
        c = 0
        for _ in range(60):
            d = N.drv.get(b); c += bool(d) and d[1] in ('sumout', 'cout')
            q = [(p, i) for p, i in (L.ins(b) or ()) if L.of(i) > -50]
            if not q: return c
            b = max(q, key=lambda x: L.of(x[1]) + L.wire(x[1]) + (0 if x[0] in ('cin', 'dataf') else .3))[1]
        return c
    return best, adders, when
A, _, wasat = table(sys.argv[2]); B, adders, isat = table(sys.argv[3])
placed = {}
for f in sys.argv[4:]:
    for l in open(f, errors='replace'):
        c = l.split(';')
        if len(c) < 9 or not re.match(r' -?\d', c[1]): continue
        k = bus(c[3]); s = float(c[1]); placed[k] = min(placed.get(k, 99.), s)
print('%d buses in both; with less than 0, .5, 1 ns of room: %s before, %s now' % (len(set(A) & set(B)), *(str([sum(v[0] < m for v in T.values()) for m in (0, .5, 1)]) for T in (A, B))))
rows = sorted((B[k][0], A[k][0], k) for k in B if k in A and A[k][0] - B[k][0] >= LOSS and B[k][0] < ROOM)
print('%d lost %.1f ns or more and have less than %.1f' % (len(rows), LOSS, ROOM)); print('  lost  before    now  adder  placed  with the loss  bus (and others of its unit with the same figures)')
seen = collections.OrderedDict()
for now, was, k in rows:
    g = (k.rpartition('|')[0], round(now, 1), round(was, 1)); seen.setdefault(g, []).append((now, was, k))
for g, L in seen.items():
    p = [placed[k] for _, _, k in L if k in placed]; now, was, k = min(L, key=lambda x: placed.get(x[2], 99.))
    print('%6.2f  %6.2f %6.2f  %5d  %6s  %13s  %s%s' % (was - now, was, now, adders(B[k][1]), '%.2f' % min(p) if p else '-', '%.2f' % (min(p) - was + now) if p else '-', k[-120:], ' +%d' % (len(L) - 1) if len(L) > 1 else ''))
known = collections.defaultdict(list)
for k, (t, ck) in wasat.items(): known[ck].append((t, min((v for q, v in placed.items() if q == k or k[-1] == '*' and q.startswith(k[:-1])), default=None) if k[-1] == '*' else placed.get(k)))
for ck in known: known[ck].sort(key=lambda x: x[0])
new = sorted(((t, k, ck) for k, (t, ck) in isat.items() if k not in wasat), reverse=True)
print('%d buses only in the second netlist; the latest\narrival  later in the first  placed slack of those as late (middle, of how many)  bus' % len(new))
for t, k, ck in new[:int(os.environ.get('NEW', '15'))]:
    K = known[ck]; T = [x[0] for x in K]; like = sorted(v for _, v in K[bisect.bisect_left(T, t - .4):bisect.bisect_right(T, t + .4)] if v is not None)
    print('%7.2f  %5d  %8s %5d  %s' % (t, len(T) - bisect.bisect_right(T, t), '%.2f' % like[len(like) // 2] if like else '-', len(like), k[-120:]))
