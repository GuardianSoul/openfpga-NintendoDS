#!/usr/bin/env python3
"""samefind.py IN.pkl WORK > LIST: which nets hold the same value from power-up on? The long search behind same.txt, about 50 minutes, not part of the route.
The whole netlist goes to ABC as one sequential network: the registers of the clock with the most of them that nothing else changes, from power-up on;
other registers, memories, DSP blocks and pins are free inputs; every cell's output and every register is an output. ABC's scorr merges what is
equal in every state the network reaches. LIST gets what is one net afterwards and was not before, as lines for same.txt (the net, then the one it
equals, "~" in front if it is the inverse, or 0 or 1). seqsame.py proves each again on the netlist at hand, so nothing here has to be right.
WORK.* are the files between; those that are there already are used again."""
import sys, os, time, collections, subprocess
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__))); sys.setrecursionlimit(10**6)
import settle
from xrob import Side, whole, short, ASYNC_PORTS
from nl import CONST, LOUT
from aigcec import AIG, ABC
def say(*a): print(*a, '%.0fs' % (time.time() - t0), file=sys.stderr, flush=True)
def network(R, K, nets, out):
    """OUT.blif: the network, its outputs named by po"""
    N = R.N; A = AIG(20000000); e = settle.Abs(R, A, frozenset(K), None); nx = {q: whole(e, R, cells[q])[0] for q in K}
    lit = {b: e.net(b)[0] for b, p in nets}; lat = {e.var(q)[0]: (nx[q], N.cells[cells[q]]['params'].get('power_up', 'low') != 'low') for q in K}
    assert not any(x & 1 for x in lat)
    seen = set(); order = []; st = [l >> 1 for l in lit.values()] + [n >> 1 for n, _ in lat.values()]
    while st:
        x = st[-1]
        if x in seen or A.n[x] is None: seen.add(x); st.pop(); continue
        ch = [y >> 1 for y in A.n[x] if y >> 1 not in seen]
        if ch: st.extend(ch); continue
        seen.add(x); order.append(x); st.pop()
    cur = {q >> 1 for q in lat}; ins = sorted(x for x in seen if x and A.n[x] is None and x not in cur)
    with open(out + '.blif', 'w') as o:
        o.write('.model m\n.inputs %s\n.outputs %s\n.names n0\n' % (' '.join('n%d' % x for x in ins), ' '.join(po)))
        for q, (n, v) in lat.items(): o.write('.names n%d d%d\n%d 1\n.latch d%d l%d 0\n.names l%d n%d\n%d 1\n' % (n >> 1, q >> 1, n & 1 ^ 1 ^ v, q >> 1, q >> 1, q >> 1, q >> 1, 1 - v))
        for x in order: a, b = A.n[x]; o.write('.names n%d n%d n%d\n%d%d 1\n' % (a >> 1, b >> 1, x, a & 1 ^ 1, b & 1 ^ 1))
        for k, b in po.items(): l = lit[b] if b in lit else e.var(b)[0]; o.write('.names n%d %s\n%d 1\n' % (l >> 1, k, l & 1 ^ 1))
        o.write('.end\n')
    say('%d nodes, %d registers, %d inputs, %d outputs' % (len(order), len(lat), len(ins), len(po)))
def drivers(f):
    """each output's node and whether it is its inverse, or '0' or '1'"""
    d = {}; L = open(f).read().replace('\\\n', ' ').split('\n')
    for i, l in enumerate(L):
        t = l.split()[1:] if l.startswith('.names') else ()
        if t and t[-1] in po:
            if len(t) == 1: d[t[-1]] = ('1' if L[i + 1].strip() == '1' else '0', 0)
            elif len(t) == 2: d[t[-1]] = (t[0], 0 if L[i + 1].split()[0] == '1' else 1)
            else: d[t[-1]] = (t[-1], 0)
    return d
t0 = time.time(); R = Side(sys.argv[1], ()); N = R.N; out = sys.argv[2]
cells = {N.res(c['ports']['q'][0])[0]: n for n, c in N.cells.items() if c['type'] == 'dffeas'}; port = lambda q: N.cells[cells[q]]['ports']
main = collections.Counter(N.res(port(q)['clk'][0]) for q in cells).most_common(1)[0][0]
K = [q for q in sorted(cells) if N.res(port(q)['clk'][0]) == main and not any(p in port(q) and N.res(port(q)[p][0])[0] not in CONST for p in ASYNC_PORTS['dffeas'])]
nets = [(c['ports'][p][0], p) for n, c in sorted(N.cells.items()) if c['type'] == 'cyclonev_lcell_comb' for p in LOUT if p in c['ports']]
po = {'c%d' % i: b for i, (b, p) in enumerate(nets)}; po.update({'r%d' % i: q for i, q in enumerate(K)}); kind = dict(nets)
if not os.path.exists(out + '.blif'): network(R, K, nets, out)
for a, b, c in (('', '.f', 'ifraig'), ('.f', '.s', 'scorr -v')):
    if os.path.exists(out + b + '.blif'): continue
    subprocess.run([ABC, '-c', 'read_blif %s.blif; strash; %s; print_stats; write_blif %s.part' % (out + a, c, out + b)], stdout=open(out + b + '.log', 'w'), check=True)
    os.rename(out + b + '.part', out + b + '.blif'); say(c)
F, S = drivers(out + '.f.blif'), drivers(out + '.s.blif'); C = collections.defaultdict(list); n = 0
for k, (x, i) in S.items(): C[x].append((k, i))
for x, v in C.items():
    v = [(k, i) for k, i in v if kind.get(po[k]) not in ('cout', 'shareout')]              # (a carry goes to the next cell only)
    if x in '01':
        for k, i in v:
            if F[k][0] not in ('0', '1'): print(short(po[k]), int(x) ^ i); n += 1
        continue
    if len({F[k][0] for k, i in v}) < 2: continue                                          # (one function in every state: the passes merge it)
    v.sort(key=lambda t: (t[0][0] != 'r', int(t[0][1:]))); k0, i0 = v[0]
    for k, i in v[1:]: print(short(po[k]), ('~' if i ^ i0 else '') + short(po[k0])); n += 1
say(n, 'pairs')
