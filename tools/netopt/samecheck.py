#!/usr/bin/env python3
"""samecheck.py OLD.pkl NEW.pkl PAIRS.txt [GONE.txt]: does NEW do what OLD does from power-up on, although nets that always hold the same value were merged in it?
PAIRS.txt (written by seqsame.py) has a line for each net of OLD it takes as always equal to another one: the net, then the other one ("~" in front: its
inverse) or 0 or 1; and lines "never A a B b": the registers A and B are never at the levels a and b together. Nothing of it is believed; it is proven
here with other code:
  1. A pair is of two registers that one edge of one clock changes and nothing else does (no clear, preset or load at once), or of logic with only
     registers and memories of one clock behind it; the two registers of a "never" line are of one clock, too. On OLD, with every net of the list read as
     the one it equals and memories, DSP blocks, pins and the other clocks' registers free: every line about registers holds at power-up, and after any
     edge if all lines held before it. Every pair with a cell holds in each state in which the lines about registers and the pairs behind it do, or it
     holds at power-up and after any edge like those of registers. So every line holds from power-up on.
  2. NEW has the cells of OLD but for logic and registers, with the same types, parameters and output nets, and no new register. With the pairs of 1,
     every input of a memory, DSP block, pin or PLL cell, every alias, every clock and clear of a register, and what every register of NEW
     holds after an edge, is the same function of the state in both. So no register, memory or pin of NEW ever differs from OLD's.
Functions are and-inverter graphs over whole cones, equal as literals or by ABC (cec). Exit 1 unless all of it holds; if it does, GONE.txt gets the
registers (output nets) of OLD that NEW does not have: settle.py is told that nothing starts from them any more."""
import sys, os, time, threading
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL, CONST, LC, LOUT, OUTS, cell_fn
from aigcec import AIG, cec
OFF = {'clrn': 1, 'prn': 1, 'aload': 0}
class View:
    """the functions of a netlist's nets: eq[net] = (the net it equals or None, inverted or the constant); leaf(net) for what no logic cell drives"""
    def __init__(self, N, A, eq, leaf): self.N = N; self.A = A; self.eq = eq; self.leaf = leaf; self.m = {}
    def at(self, s): b, i = self.N.res(s); return self.of(b) ^ int(i)
    def of(self, b):
        r = self.m.get(b)
        if r is None:
            self.m[b] = -1
            if b in CONST: r = CONST[b]
            elif b in self.eq: k, v = self.eq[b]; r = v if k is None else self.of(k) ^ v
            else: r = self.own(b) if b in self.N.drv else self.leaf(b)
            self.m[b] = r
        if r < 0: raise SystemExit('samecheck.py: a loop at ' + b)
        return r
    def own(self, b):
        n, o = self.N.drv[b]; P = self.N.cells[n]['ports']; return cell_fn(self.A, self.N.cells[n], lambda p: self.at(P[p][0]) if p in P else None)[o]
    def after(self, cell):
        """what a register holds after an edge of its clock"""
        P = self.N.cells[cell]['ports']; g = lambda p, d: self.at(P[p][0]) if p in P else d; A = self.A
        return A.ite(g('ena', 1), A.ite(g('sclr', 0), 0, A.ite(g('sload', 0), g('asdata', 0), g('d', 0))), self.of(P['q'][0]))
def main(argv):
    t0 = time.time(); X, Y = NL(argv[1]), NL(argv[2]); A = AIG(40000000); bad = []; eq = {}; nev = []; asked = [0]
    for l in open(argv[3]):
        w = l.split()
        if w[0] == 'never': nev.append((w[1], int(w[2]), w[3], int(w[4]))); continue
        o = w[1].lstrip('~'); eq[w[0]] = (None, int(o)) if o in '01' else (o, int(w[1][0] == '~'))
    regs = {c['ports']['q'][0]: n for n, c in X.cells.items() if c['type'] == 'dffeas'}; by = {}
    for n, c in X.cells.items():
        if c['type'] != LC:
            for p in OUTS.get(c['type'], ()):
                for s in c['ports'].get(p, ()): by[X.res(s)[0]] = (n, p)
    port = lambda q, p: X.res(X.cells[regs[q]]['ports'][p][0]); up = lambda q: int(X.cells[regs[q]]['params'].get('power_up', 'low') != 'low')
    def plain(b): return b in regs and all(p not in X.cells[regs[b]]['ports'] or port(b, p)[0] in CONST and CONST[port(b, p)[0]] ^ port(b, p)[1] == v for p, v in OFF.items())
    def edges(b0):
        """the clock edges that can change a net: {(clock net, inverted)}; None among them: something else can"""
        seen = {b0}; st = [b0]; r = set()
        while st:
            b = st.pop(); more = []
            if b in CONST: continue
            if b in X.drv: P = X.cells[X.drv[b][0]]['ports']; more = [s for p, ss in P.items() if p not in LOUT for s in ss]
            elif b in regs: r.add(port(b, 'clk') if plain(b) else None)
            elif b in by:
                n, p = by[b]; c = X.cells[n]; P = c['ports']; t = c['type']
                if t == 'cyclonev_mlab_cell': r.add(X.res(P['clk0'][0])); more = P.get('portbaddr', ())
                elif t == 'cyclonev_ram_block': r |= {X.res(P[q][0]) for q in ('clk0', 'clk1') if q in P and X.res(P[q][0])[0] not in CONST} | ({None} if any(q in P and X.res(P[q][0])[0] not in CONST for q in ('clr0', 'clr1')) else set())
                elif t == 'cyclonev_mac':
                    r |= {X.res(s) for s in P.get('clk', ()) if X.res(s)[0] not in CONST} | ({None} if any(X.res(s)[0] not in CONST for s in P.get('aclr', ())) else set())
                    more = [s for q, ss in P.items() if q not in OUTS[t] and q not in ('clk', 'aclr') for s in ss]
                else: r.add(None)
            else: r.add(None)
            for s in more:
                x = X.res(s)[0]
                if x not in seen: seen.add(x); st.append(x)
        return r
    def same(f, g, what):
        if f == g: return
        asked[0] += 1; r = cec(A, f, g, 120)
        if not r: bad.append('%s: %s' % (what, 'different' if r is False else 'not decided'))
    # 1. the lines
    now = View(X, A, eq, lambda b: A.var(('0', b))); start = View(X, A, eq, lambda b: up(b) if plain(b) else A.var(('0', b))); then = {}; clock = {}; must = []; logic = []
    for b in eq.values():
        if b[0] in eq: bad.append('a chain of pairs: ' + b[0])
    for x, (k, v) in sorted(eq.items()):
        e = {port(q, 'clk') if plain(q) else None for q in (x, k) if q in regs}
        for q in (x, k):
            if q is not None and q not in regs: e |= edges(q)
        if len(e) != 1 or None in e: bad.append('not one clock: ' + x); continue
        clock[x] = next(iter(e))
        if x in regs:
            if up(x) != (v if k is None else up(k) ^ v if k in regs else -1): bad.append('not so at power-up: ' + x)
            must.append(('a pair: ' + x, A.XOR(now.after(regs[x]), v if k is None else now.after(regs[k]) ^ v if k in regs else 0)))
        else: logic.append(x)
    for a, pa, b, pb in nev:
        w = 'a "never": %s %d %s %d' % (a, pa, b, pb)
        if not (plain(a) and plain(b) and port(a, 'clk') == port(b, 'clk')): bad.append('not two registers of one clock, ' + w); continue
        if (up(a), up(b)) == (pa, pb): bad.append('not so at power-up, ' + w)
        must.append((w, A.AND(now.after(regs[a]) ^ (1 - pa), now.after(regs[b]) ^ (1 - pb))))
    C = 1
    for a, pa, b, pb in nev: C = A.AND(C, A.AND(now.of(a) ^ (1 - pa), now.of(b) ^ (1 - pb)) ^ 1)
    def never(L):
        """which of these cannot be 1 in a state in which all lines hold? All at once, halves where that is not so"""
        L = [(w, f) for w, f in L if f != 0]
        if not L: return []
        o = 0
        for w, f in L: o = A.OR(o, f)
        asked[0] += 1
        if cec(A, A.AND(o, C), 0, 120): return []
        if len(L) == 1: return [L[0][0]]
        return never(L[:len(L) // 2]) + never(L[len(L) // 2:])
    bad += never(must)
    def gap(F, x): k, v = eq[x]; return A.XOR(F.own(x), v if k is None else F.of(k) ^ v)
    late = never([(x, gap(now, x)) for x in logic if x in clock])                 # not in every state: then from power-up on
    for x in late:
        c = clock[x]
        if c not in then: then[c] = View(X, A, eq, lambda b, c=c: now.after(regs[b]) if plain(b) and port(b, 'clk') == c else A.var(('1', b)))
        if gap(start, x) and not cec(A, gap(start, x), 0, 120): bad.append('not so at power-up: ' + x)
        bad += never([('a pair: ' + x, gap(then[c], x))])
    n1 = len(bad); print('1. %d pairs (%d with a cell, %d of them not in every state) and %d "never" of %d clocks: %d not proven; %d questions to ABC; %.0fs' % (len(eq), len(logic), len(late), len(nev), len(set(clock.values())), n1, asked[0], time.time() - t0)); sys.stdout.flush()
    for b in bad[:10]: print('   ', b)
    # 2. NEW against OLD, one state of both
    VX = View(X, A, eq, lambda b: A.var(b)); new = {c['ports']['q'][0] for c in Y.cells.values() if c['type'] == 'dffeas'}
    def leaf(b):
        if b in regs and b not in new: bad.append('NEW reads a register it does not have: ' + b)
        return VX.of(b) if b not in X.drv else A.var(('?', b))
    class New(View):
        def own(self, b):
            """a net of the list that NEW still has: if it is the same function of the state as in OLD, it equals what it equals there"""
            f = View.own(self, b)
            if b in eq and b in X.drv:
                g = VX.own(b)
                if f == g or cec(A, f, g, 120): return VX.of(b)
            return f
    VY = New(Y, A, {}, leaf); cmp_ = []; gone = []
    for n, c in X.cells.items():
        if c['type'] == LC: continue
        d = Y.cells.get(n); reg = c['type'] == 'dffeas'
        if d is None:
            if reg: gone.append(c['ports']['q'][0])
            else: bad.append('a cell is missing: ' + n)
            continue
        if d['type'] != c['type'] or d['params'] != c['params'] or any(d['ports'].get(p) != c['ports'].get(p) for p in OUTS.get(c['type'], ())): bad.append('a cell differs: ' + n); continue
        ps = ('clk', 'clrn', 'prn', 'aload') if reg else [p for p in set(c['ports']) | set(d['ports']) if p not in OUTS.get(c['type'], ())]
        if reg: cmp_.append((n + ' after an edge', VX.after(n), VY.after(n)))
        for p in ps:
            if (p in c['ports']) != (p in d['ports']) or p in c['ports'] and len(c['ports'][p]) != len(d['ports'][p]): bad.append('a port differs: %s.%s' % (n, p)); continue
            for s, t in zip(c['ports'].get(p, ()), d['ports'].get(p, ())):
                if not ('unconnected_wire' in s and 'unconnected_wire' in t): cmp_.append((n + '.' + p, VX.at(s), VY.at(t)))
        if reg and 'aload' in c['ports'] and 'asdata' in c['ports']: cmp_.append((n + '.asdata', VX.at(c['ports']['asdata'][0]), VY.at(d['ports'].get('asdata', ['gnd'])[0])))
    bad += ['a cell only in NEW: ' + n for n, c in Y.cells.items() if c['type'] != LC and n not in X.cells]
    pa, pb = ({a for a in N.alias if '__ALT_INV__' not in a} for N in (X, Y))
    if pa != pb: bad.append('the pins and renamed nets differ')
    cmp_ += [('pin ' + a, VX.at(a), VY.at(a)) for a in sorted(pa & pb)]
    a1 = asked[0]
    for w, f, g in cmp_: same(f, g, w)
    print('2. %d registers gone, %d inputs and next values compared: %d the same literal, %d by ABC, %d differences' % (len(gone), len(cmp_), sum(f == g for w, f, g in cmp_), asked[0] - a1, len(bad) - n1))
    for b in bad[n1:n1 + 20]: print('   ', b)
    if len(argv) > 4 and not bad: open(argv[4], 'w').write(''.join(q + '\n' for q in sorted(gone)))
    print('%.0fs RESULT %s' % (time.time() - t0, 'FAIL' if bad else 'PASS')); R[0] = 1 if bad else 0
if __name__ == '__main__':
    R = [1]; sys.setrecursionlimit(10**6); threading.stack_size(1 << 29); t = threading.Thread(target=main, args=(sys.argv,)); t.start(); t.join(); sys.exit(R[0])
