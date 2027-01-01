#!/usr/bin/env python3
"""Cell inputs that make no difference at any register, memory, multiplier or pin: gone, or two and more of them replaced by one net that is there.

obs.py IN.pkl IN.vqm OUT.vqm EXC.txt ZEROS HOT PROGRAM [RTL.pkl]

Writes the logic between the registers as plain functions (OUT.vqm.in), has obs.cpp (PROGRAM, compiled) look for such inputs, and puts what it found into
the netlist. obs.cpp says how it looks and what a change may cost in time; obseq.py proves the result. The proof does not rest on anything done here.

What a register takes in counts only as its next value  ena ? (sclr ? 0 : sload ? asdata : d) : q  does. What a write port of a memory takes in (data,
byte enables, and the address of a port that only writes) counts only while its write enable is on. All other pins of blocks count always, and so do
asynchronous inputs.

EXC, ZEROS: as for xrob.py. Logic whose gates that check holds to those of the RTL synthesis stays (F), and no cell reads a net that can be unknown at a
clock edge (M) unless it did before. HOT (hotsoon.txt): how late the ends of the paths may be, from placed fits.
RTL: the RTL synthesis's netlist: no end may grow so far past it that deep.py stops the build (remap.py's limit; without it one path of card 110 did).
OUT.vqm.kinds: {cell: inputs it has now}, for mutants.py."""
import sys, os, pickle, subprocess, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.setrecursionlimit(1000000)
from nl import NL, cell_fn, emit, DIN, LC, LOUT, CONST, OUTS
IN = DIN + ('cin', 'sharein')
def one(x): return x[0] if isinstance(x, (list, tuple)) else x
class Table:
    """functions of K variables as numbers, for cell_fn; 1 means true there"""
    def __init__(self, k): self.F = (1 << (1 << k)) - 1
    def _(self, f): return self.F if f == 1 else f
    def ite(self, f, g, h): f, g, h = self._(f), self._(g), self._(h); return (f & g) | (self.F & ~f & h)
    def NOT(self, f): return self.F & ~self._(f)
    def XOR(self, f, g): return self._(f) ^ self._(g)
    def AND(self, f, g): return self._(f) & self._(g)
    def OR(self, f, g): return self._(f) | self._(g)
def tables(N, n):
    """{output port: ([nets it depends on], its table)} of logic cell n"""
    c = N.cells[n]; P = c['ports']; ins = {}; nets = []
    for p in IN:
        if p in P:
            b, inv = N.res(one(P[p])); ins[p] = (b, int(bool(inv)))
            if b not in CONST and b not in nets: nets.append(b)
    k = len(nets) + 1; B = Table(k); var = lambda i: sum(1 << m for m in range(1 << k) if m >> i & 1)       # variable 0 is none of them, so that no function is the number 1
    V = {b: var(i + 1) for i, b in enumerate(nets)}
    def I(p):
        if p not in ins: return None
        b, inv = ins[p]
        if b in CONST: return B.F if CONST[b] ^ inv else 0
        return V[b] ^ (B.F if inv else 0)
    r = {}
    for p, t in cell_fn(B, c, I).items():
        t = B._(t); tt = sum(((t >> (2 * m)) & 1) << m for m in range(1 << (k - 1))); use = list(nets); i = 0
        while i < len(use):
            half = [sum(((tt >> (((m >> i) << (i + 1)) | (v << i) | (m & ((1 << i) - 1)))) & 1) << m for m in range(1 << (len(use) - 1))) for v in (0, 1)]
            if half[0] == half[1]: tt = half[0]; use.pop(i)
            else: i += 1
        r[p] = (use, tt)
    return r
def gate(c, p):
    """as in obseq.py: the port of a memory's write enable without which this input does not count; None: it always does"""
    from obseq import gate as g; return g(c, p)
def write(netlist, out, exc, zeros, hot, rtl=None):
    """the netlist as obs.cpp reads it"""
    import remap
    from resplit import unknowns
    N = NL(netlist); C = N.cells; LCS = {n for n, c in C.items() if c['type'] == LC}; ids = {}; names = []
    def nid(net):
        if net not in ids: ids[net] = len(names); names.append(net)
        return ids[net]
    def lit(s):
        net, inv = N.res(s); return -1 - (CONST[net] ^ int(bool(inv))) if net in CONST else nid(net) * 2 + int(bool(inv))
    order = []; mark = set()
    for r in C:                                                  # drivers first
        st = [(r, 0)] if r in LCS else []
        while st:
            n, done = st.pop()
            if done: order.append(n); continue
            if n in mark: continue
            mark.add(n); st.append((n, 1))
            for p in IN:
                if p in C[n]['ports']:
                    d = N.drv.get(N.res(one(C[n]['ports'][p]))[0])
                    if d and d[0] in LCS and d[0] not in mark: st.append((d[0], 0))
    f = open(out, 'w'); say = lambda *a: f.write(' '.join(map(str, a)) + '\n'); functions = 0
    for n in order:
        P = C[n]['ports']; plain = int({p for p in LOUT if p in P} == {'combout'})
        for p, (use, tt) in tables(N, n).items():
            assert len(use) <= 7, (n, p, len(use)); say('N', nid(one(P[p])), len(use), *map(nid, use), '%x' % tt, plain, n + '.' + p); functions += 1
    seen = set(); gated = {}
    for net in {one(C[n]['ports'][p]) for n in LCS for p in LOUT if p in C[n]['ports']}:
        if net in N.asink: seen.add(nid(net))
        for r in N.rd.get(net, ()):
            c = C.get(r[0])
            if r[0] in LCS or c is not None and c['type'] == 'dffeas' and r[1] in ('d', 'ena', 'sclr', 'sload', 'asdata'): continue
            e = gate(c, r[1]) if c is not None else None
            if e is None: seen.add(nid(net)); continue
            we = lit(one(c['ports'][e]))
            if we == -2: seen.add(nid(net))                      # it always writes
            else: gated.setdefault((nid(net), we), (r[0], r[1]))
    registers = 0
    for n, c in C.items():
        if c['type'] != 'dffeas': continue
        P = c['ports']; g = lambda p, d: lit(one(P[p])) if p in P else d; registers += 1
        say('R', g('d', -1), g('ena', -2), g('sclr', -1), g('sload', -1), g('asdata', -1), nid(one(P['q'])) * 2, n)
    for (x, we), (n, p) in sorted(gated.items()):
        if x not in seen: say('R', 2 * x, we, -1, -1, -1, -1, n + '.' + p)
    for o in sorted(seen): say('O', o)
    # time: the estimate of remap.py (sooner.py's), with what HOT says each end can bear
    source = {}; clock = {}
    for n, c in C.items():
        if n not in LCS:
            for p in OUTS.get(c['type'], ()):
                v = c['ports'].get(p, ())
                for x in (v if isinstance(v, (list, tuple)) else [v]): source[x] = n
    def clocks(net):
        d = source.get(net); m = 0
        for p in ('clk', 'clk0', 'clk1', 'clk2'):
            if d and p in C[d]['ports']: m |= 1 << clock.setdefault(N.res(one(C[d]['ports'][p]))[0], len(clock))
        return m or 1 << clock.setdefault('none', len(clock))
    R = remap.Rooms(N, hot); L = R.L; tail = R.tails(); pure = {n for n in LCS if N.pure(n)}
    for x, (ins, d) in L.thru.items():
        if x in ids: v = [ids[y] for y in ins if y in ids]; say('T', ids[x], '%g' % d, len(v), *v)
    deep = remap.deepest(N, L, rtl) if rtl else {}
    for i, net in enumerate(list(names)):
        d = N.drv.get(net); own = d is not None and d[0] in LCS
        if not own: say('A', i, '%.4f' % L.of(net), clocks(net), int(net in L.first))
        o = sum(1 for r in N.rd.get(net, ()) if r[0] not in pure)
        if o: say('B', i, o)
        for m, reg in R.ends.get(net, ()): say('E', i, '%.4f' % m, int(reg))
        if net in R.cap: say('K', i, '%.4f' % R.cap[net])
        if net in deep: say('D', i, '%.4f' % deep[net])
        if net in tail: say('Q', i, '%.4f' % min(-tail[net], 99.0))
        if R.far.get(net, L.of(net) < -remap.NEVER / 2):
            say('V', i)
            if own: say('F', i)
    may, stay = unknowns(netlist, exc, zeros)
    for b in sorted(ids[b] for b in stay if b in ids and N.drv.get(b, ('',))[0] in LCS): say('F', b)
    for b in sorted(ids[b] for b in may if b in ids): say('M', b)
    say('Z', len(names)); f.close()
    with open(out + '.names', 'w') as g: g.write(''.join(s + '\n' for s in names))
    print('%d functions, %d registers, %d nets, %d of them seen as they are; %d inputs of write ports that count while they write; %d nets that can be unknown; risk of the ends %.1f'
          % (functions, registers, len(names), len(seen), len(gated), len([b for b in may if b in ids]), sum(map(R.worth, R.ends)))); sys.stdout.flush()
def put(netlist, vqm, changes, out):
    """what obs.cpp found into the netlist"""
    N = NL(netlist); C = N.cells; n0 = len(N.lc); kinds = {}
    for l in open(changes):
        r = l.rstrip('\n').split('\t')
        if r[0] != 'C': continue                                 # (D: nobody reads it any more; the sweep below finds that by itself)
        n, port = r[1].rsplit('.', 1); k = int(r[2]); nets = r[3:3 + k]; hi, lo = (int(x, 16) for x in r[3 + k].split(':')); assert port == 'combout' and n in N.lc and k <= 6 and not hi, r
        for p, x in zip(DIN, nets): N.rd[x].add((n, p, 0))
        c = C[n]; c['ports'] = {**{p: [x] for p, x in zip(DIN, nets)}, 'combout': c['ports']['combout']}
        c['params'].update(lut_mask='%016X' % sum(1 << a for a in range(64) if lo >> (a & (1 << k) - 1) & 1), extended_lut='off'); kinds[n] = k
    gone = N.final_sweep(); assert not N.loopcheck(), 'a loop'
    for n in [n for n in kinds if n not in C]: del kinds[n]
    emit(N, netlist, vqm, out); pickle.dump(kinds, open(out + '.kinds', 'wb')); return len(kinds), n0, len(N.lc)
def main(argv):
    t0 = time.time(); netlist, vqm, out, exc, zeros, hot, program = argv[1:8]; rtl = argv[8] if len(argv) > 8 else None; pid = os.fork()                                  # (a process of its own: its memory is free again when obs.cpp runs)
    if not pid:
        try: write(netlist, out + '.in', exc, zeros, hot, rtl); os._exit(0)
        except BaseException: import traceback; traceback.print_exc(); os._exit(1)
    if os.waitpid(pid, 0)[1]: sys.exit('obs.py: the netlist could not be written out')
    r = subprocess.run([program, out + '.in', out + '.net'], stdout=subprocess.PIPE); log = r.stdout.decode(); print(log, end='')
    if r.returncode: sys.exit('obs.py: %s ended with %d' % (program, r.returncode))
    n, a, b = put(netlist, vqm, out + '.net', out)
    for x in ('.in', '.in.names', '.net'): os.remove(out + x)
    print('no difference anywhere: %d cells written anew, logic cells %d -> %d; %s; %.0fs' % (n, a, b, log.splitlines()[-1].split('changes ')[-1] if log else '', time.time() - t0))
if __name__ == '__main__': main(sys.argv)
