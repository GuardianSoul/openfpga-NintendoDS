#!/usr/bin/env python3
"""wholeeq.py OLD.pkl NEW.pkl: the claim seqeq.py proves, proven over whole cones. run.sh calls it where seqeq.py ends
INCOMPLETE, which it can on two equal netlists.

seqeq.py takes a net that has the same name in both netlists and is proven the same function as one variable, in every
later stage. Where restore.py put a copy of the RTL synthesis's logic beside such a net, the old cone is cut at the net
and the copied one runs past it down to what the net reads: over that cut the two are different functions, although they
are the same over the registers (#4423, #4433). Here nothing is ever cut: both netlists are built into one and-inverter
graph over the outputs of the registers, memories, DSP blocks and pins, NEW after OLD. A net with the same name whose
function comes out as another literal is handed to ABC (cec) over its whole cone; if ABC proves the two the same, NEW
goes on with OLD's literal, which is the same function of the same variables, so the logic above it falls together
again and ABC never has to see more than one change at a time.

Checked, as in seqeq.py: the non-logic cells and their parameters are the same; every input of a memory, DSP block, pin
or PLL cell, every alias, every clock and clear of a register is the same function, and every register's next state
ena ? (sclr ? 0 : sload ? asdata : d) : q  is. PASS is a proof. FAIL: ABC has an input pattern where a pair differs, or a
cell differs. INCOMPLETE: ABC did not decide a pair in 120 seconds, or all of them took longer than
NETOPT_PROOF_SECONDS (1,200)."""
import sys, os, time, collections
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL, cell_fn, LOUT, OUTS, CONST, LC
from aigcec import AIG, cec
CONTROLS = ('d', 'ena', 'sclr', 'sload', 'asdata')

def same_cells(X, Y):
    """the cells that are no logic: what differs, by name"""
    bad = []; free = {'ena', 'sclr', 'sload', 'asdata'}
    for n, c in X.cells.items():
        if c['type'] == LC: continue
        d = Y.cells.get(n); f = free if c['type'] == 'dffeas' and 'aload' not in c['ports'] else set()
        if d is None or d['type'] != c['type'] or d['params'] != c['params'] or set(d['ports']) - f != set(c['ports']) - f \
           or any(len(d['ports'][p]) != len(c['ports'][p]) for p in c['ports'] if p in d['ports']) \
           or any(d['ports'][p] != c['ports'][p] for p in OUTS.get(c['type'], ()) if p in c['ports']): bad.append(n)
    bad += [n for n, c in Y.cells.items() if c['type'] != LC and n not in X.cells]
    pa, pb = ({a: b for a, (b, i) in N.alias.items() if '__ALT_INV__' not in a} for N in (X, Y))
    if set(pa) != set(pb) or any(X.alias[a][1] != Y.alias[a][1] for a in pa if a in pb): bad.append('aliases: %d / %d' % (len(pa), len(pb)))
    return bad, pa, pb

class Lits:
    """every net's literal in the shared graph"""
    def __init__(self, A, N): self.A = A; self.N = N; self.fn = {}
    def of(self, s):
        b, inv = self.N.res(s); f = CONST[b] if b in CONST else self.fn[b] if b in self.fn else self.A.var(b)
        return f ^ 1 if inv else f
    def build(self, settle=None):
        """all logic cells, inputs first; settle(net, literal) gives the literal the net goes on with"""
        N = self.N; fn = self.fn; state = {}
        for n0 in sorted(N.lc):
            st = [n0]
            while st:
                n = st[-1]
                if state.get(n) == 2: st.pop(); continue
                P = N.cells[n]['ports']; need = []
                for p, ss in P.items():
                    if p in LOUT: continue
                    d = N.drv.get(N.res(ss[0])[0])
                    if d is not None and state.get(d[0]) != 2:
                        if state.get(d[0]) == 1: raise SystemExit('wholeeq.py: a loop of logic cells at ' + d[0])
                        need.append(d[0])
                if need: state[n] = 1; st.extend(need); continue
                for o, f in cell_fn(self.A, N.cells[n], lambda p: self.of(P[p][0]) if p in P else None).items():
                    b = P[o][0]; fn[b] = settle(b, f) if settle else f
                state[n] = 2; st.pop()

def main(argv):
    t0 = time.time(); X, Y = NL(argv[1]), NL(argv[2]); total = float(os.environ.get('NETOPT_PROOF_SECONDS', '1200'))
    bad, pa, pb = same_cells(X, Y)
    print('non-logic cells: %d, with a different type, parameter, port list or output net: %d' % (sum(1 for c in X.cells.values() if c['type'] != LC), len(bad)))
    for b in bad[:20]: print('    ' + b)
    A = AIG(); LX = Lits(A, X); LY = Lits(A, Y); LX.build(); st = collections.Counter(); known = {}
    def equal(f, g):
        """True, False (ABC has a pattern) or None"""
        if f == g: return True
        k = (min(f, g), max(f, g)) if not (f & 1) else (min(f ^ 1, g ^ 1), max(f ^ 1, g ^ 1))      # f = g and ~f = ~g are one question
        if k not in known:
            if time.time() - t0 > total: return None
            known[k] = cec(A, f, g, 120); st['asked'] += 1
        return known[k]
    def settle(b, f):
        g = LX.fn.get(b)
        if g is None or f == g: return f
        r = equal(g, f); st['nets with the same name built otherwise'] += 1
        st[{True: 'proven the same', False: 'another function', None: 'not decided'}[r]] += 1
        return g if r else f
    LY.build(settle)
    print('nets with the same name built otherwise: %d; %d proven the same function, %d another function, %d not decided; %.0fs'
          % (st['nets with the same name built otherwise'], st['proven the same'], st['another function'], st['not decided'], time.time() - t0)); sys.stdout.flush()
    pairs = []
    def nxt(L, n):
        P = L.N.cells[n]['ports']; g = lambda p, dflt: L.of(P[p][0]) if p in P else dflt
        return A.ite(g('ena', 1), A.ite(g('sclr', 0), 0, A.ite(g('sload', 0), g('asdata', 0), g('d', 0))), A.var(P['q'][0]))
    skip = set(bad)
    for n, c in X.cells.items():
        if c['type'] == LC or n in skip: continue
        d = Y.cells[n]; reg = c['type'] == 'dffeas'
        if reg: pairs.append((n, 'next', 0, nxt(LX, n), nxt(LY, n)))
        for p, ss in c['ports'].items():
            if p in OUTS.get(c['type'], ()) or (reg and p in CONTROLS and not (p == 'asdata' and 'aload' in c['ports'])): continue
            for i, (s, t) in enumerate(zip(ss, d['ports'][p])):
                if 'unconnected_wire' in s and 'unconnected_wire' in t: continue
                pairs.append((n, p, i, LX.of(s), LY.of(t)))
    for a in pa:
        if a in pb: pairs.append((a, 'alias', 0, LX.of(pa[a]), LY.of(pb[a])))
    left = []; same = byabc = 0
    for n, p, i, f, g in pairs:
        if f == g: same += 1; continue
        r = equal(f, g)
        if r: byabc += 1
        else: left.append((n, p, i, 'different' if r is False else 'undecided'))
    for l in left[:200]: print('    %s %s[%d]: %s' % l)
    diff = sum(1 for l in left if l[3] == 'different')
    print('compared over whole cones: %d inputs and next-state functions; %d the same literal, %d by ABC (%d questions), %d different, %d not decided'
          % (len(pairs), same, byabc, st['asked'], diff, len(left) - diff))
    print('%.0fs RESULT %s' % (time.time() - t0, 'FAIL' if bad or diff else 'INCOMPLETE' if left else 'PASS'))
    return 1 if bad or diff else 2 if left else 0
if __name__ == '__main__': sys.exit(main(sys.argv))
