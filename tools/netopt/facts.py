#!/usr/bin/env python3
"""facts.py RTL.pkl: are firstedge.py's FACTS true? Each says: in this state (a few registers at given values) the launch registers it names stood still at
the clock edge before. That is proven here on the RTL synthesis's netlist, for every sequence of clocks from power-up on: in a model of the registers round
them no edge both changes one of the launch registers and leads into the state. ABC's pdr finds what must be known for that. A register outside
the model, one with an asynchronous clear, one of another clock, a memory's output and a pin can have any value at every edge, so a proof
holds for the whole design. Without one the fact may still be true (the model lacks something), or it is wrong: then the constraint that rests on it is.
The model starts with the state's own registers and grows by what its functions read, in the units concerned (for the fabric's request also nds_io and
nds_vram, which answer it); of a bus of more than WIDE bits only the launch registers themselves come in. That at most one state of a machine is on (ONE)
is proven first and used. Exit 1 when a fact is not proven. NETOPT_FACT_SECONDS (200): the time for the
largest model, a quarter of it for each smaller one."""
import sys, os, re, time, subprocess, tempfile, collections, random
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__))); sys.setrecursionlimit(1000000)
import firstedge, settle
from xrob import Side, whole, short, ASYNC_PORTS
from nl import CONST
from aigcec import AIG, ABC
WIDE = 8; SECONDS = int(os.environ.get('NETOPT_FACT_SECONDS', '200'))
def pdr(A, latches, bad, seconds):
    """latches: {current literal: (next literal, power-up value)}; True: bad never is 1; a number: it is, that many clocks after power-up; None: not decided.
    How long a proof takes hangs on the order of the registers, by a factor of ten and more: up to four orders at the same time, and the first answer counts"""
    seen = set(); order = []; st = [bad >> 1] + [n >> 1 for n, _ in latches.values()]
    while st:
        x = st[-1]
        if x in seen or A.n[x] is None: seen.add(x); st.pop(); continue
        ch = [y >> 1 for y in A.n[x] if y >> 1 not in seen]
        if ch: st.extend(ch); continue
        seen.add(x); order.append(x); st.pop()
    cur = {q >> 1 for q in latches}; ins = sorted(x for x in seen if x and A.n[x] is None and x not in cur)
    with tempfile.TemporaryDirectory() as t:
        runs = []; t0 = time.time()
        try:
            for k in range(max(1, min(4, int(os.environ.get('NETOPT_WORKERS', '4'))))):
                regs = list(latches.items())
                if k: random.Random(k).shuffle(regs)
                with open('%s/%d.blif' % (t, k), 'w') as o:
                    o.write('.model m\n.inputs %s\n.outputs bad\n.names n0\n' % ' '.join('n%d' % x for x in ins))
                    for q, (n, v) in regs:                                # (one that powers up 1 is stored inverted: every latch starts at 0)
                        o.write('.names n%d d%d\n%d 1\n.latch d%d l%d 0\n.names l%d n%d\n%d 1\n' % (n >> 1, q >> 1, n & 1 ^ 1 ^ v, q >> 1, q >> 1, q >> 1, q >> 1, 1 - v))
                    for x in order: a, b = A.n[x]; o.write('.names n%d n%d n%d\n%d%d 1\n' % (a >> 1, b >> 1, x, a & 1 ^ 1, b & 1 ^ 1))
                    o.write('.names n%d bad\n%d 1\n.end\n' % (bad >> 1, bad & 1 ^ 1))
                out = open('%s/%d.log' % (t, k), 'w')
                runs.append((k, subprocess.Popen([ABC, '-c', 'read_blif %s/%d.blif; strash; scleanup; dc2; scorr; dc2; pdr -T %d' % (t, k, seconds)], cwd=t, stdout=out, stderr=out)))
            while runs and time.time() - t0 < seconds + 120:
                time.sleep(0.1)
                for k, p in list(runs):
                    if p.poll() is None: continue
                    runs.remove((k, p)); r = open('%s/%d.log' % (t, k)).read(); m = re.search(r'was asserted in frame (\d+)', r)
                    if 'Property proved' in r: return True
                    if m: return int(m[1])
            return None
        finally:
            for k, p in runs: p.kill(); p.wait()
def main(argv):
    t0 = time.time(); R = Side(argv[1], ()); N = R.N; named = firstedge.shortnames(N); nm = {q: n for n, q in named.items()}; ok = there = 0
    cells = {N.res(c['ports']['q'][0])[0]: n for n, c in N.cells.items() if c['type'] == 'dffeas'}; port = lambda q: N.cells[cells[q]]['ports']
    clk = lambda q: N.res(port(q)['clk'][0]); asyn = lambda q: any(p in port(q) and N.res(port(q)[p][0])[0] not in CONST for p in ASYNC_PORTS['dffeas'])
    stem = lambda q: re.sub(r'(\[\d+\])+(~\w+)?$', '', nm[q]); bus = collections.Counter(stem(q) for q in nm); one = firstedge.onestate(R, named, t0)
    def reads(q):
        """the registers a register's next value depends on"""
        s = set()
        for p, x in port(q).items():
            if p in ('q', 'clk'): continue
            for b in (N.res(b)[0] for b in x):
                if b not in CONST: s |= R.cone(b)[1] if b in N.drv and b not in cells else {b}
        return s
    for rx, cubes, why in firstedge.FACTS:
        why = why.split(':')[0]; cube = next((c for c in ({firstedge.net(named, t): v for t, v in cu.items()} for cu in cubes) if None not in c), None)
        if cube is None: print('  (not in this netlist: %s)' % why); continue
        there += 1; L = [q for q in cells if re.search(rx, '|' + short(q))]                          # as firstedge.py applies it
        ck = {clk(q) for q in [*cube, *L]}; res = None; log = []
        if len(ck) == 1 and not any(asyn(q) for q in [*cube, *L]):
            unit = {nm[q].rsplit('|', 1)[0] for q in [*cube, *L]}; unit |= {u[:-5] + x for u in list(unit) if u.endswith('u_fab') for x in ('u_io', 'u_vram')}
            can = {q for q in cells if clk(q) in ck and not asyn(q) and nm[q].rsplit('|', 1)[0] in unit}; K = set(cube)
            grow = lambda K: {q for q in set().union(*(reads(q) for q in K | set(L))) & can - K if bus[stem(q)] <= WIDE} | set(L) - K; new = grow(K)
            while new and res is not True:
                K |= new; new = grow(K); A = AIG(8000000); e = settle.Abs(R, A, frozenset(K), None); order = sorted(K); nx = {q: whole(e, R, cells[q])[0] for q in order}; bad = 0
                for q in sorted(L): bad = A.OR(bad, A.XOR(nx[q], e.var(q)[0]))
                for q, v in cube.items(): bad = A.AND(bad, nx[q] ^ 1 - v)
                for M in one:                                             # not two states of a machine at a time, before the edge and after it
                    now = [e.var(q)[0] ^ 1 - v for q, v in M.items()]; then = [whole(e, R, cells[q])[0] ^ 1 - v for q, v in M.items()]
                    for i in range(len(now)):
                        for j in range(i): bad = A.AND(bad, A.AND(A.AND(now[i], now[j]) ^ 1, A.AND(then[i], then[j]) ^ 1))
                lat = {e.var(q)[0]: (nx[q], N.cells[cells[q]]['params'].get('power_up', 'low') != 'low') for q in order}; assert not any(x & 1 for x in lat)
                res = pdr(A, lat, bad, SECONDS // 4 if new else SECONDS) if bad else True
                log.append('%d registers: %s' % (len(K), 'proven' if res is True else 'open' if res is None else 'not so %d clocks after power-up' % res))
        else: log.append('clocks or an asynchronous clear')
        ok += res is True; print('  %s: %s (%s), %.0fs' % ('proven' if res is True else 'NOT PROVEN', why, '; '.join(log), time.time() - t0), flush=True)
    print('facts: %d of %d states in which a launch register is known to stand still are proven; %.0fs  RESULT %s' % (ok, there, time.time() - t0, 'PASS' if ok == there else 'FAIL')); return ok != there
if __name__ == '__main__': sys.exit(main(sys.argv))
