#!/usr/bin/env python3
"""graftchk.py OLD.pkl NEW.pkl BASE.pkl OUT.pkl [NAMES.txt]: is OUT the netlist of the new RTL?

The short route (graft.py) puts a small change of the RTL onto a netlist an earlier build has finished. Four netlists, all without the
registers that are 0 from power-up on (seqconst.py, each proven for its own RTL):
  OLD   the synthesis of the RTL the finished netlist was made from
  BASE  that finished netlist. Its build proved it equal to OLD, step by step
  NEW   the synthesis of the new RTL
  OUT   what graft.py made of BASE
Every register, memory, DSP block, pin and alias of OUT must be NEW's, with the same parameters and pins, and for each of their inputs, a
register's next state ena ? (sclr ? 0 : sload ? asdata : d) : q taken as one, one of these must hold:
  direct    OUT has the function NEW has
  kept      NEW has the function OLD has, and OUT the function BASE has. OLD and BASE have the same one: the earlier build's proofs. They say so
            for registers both have, so a function that reads a register BASE does not have any more is never taken this way
All are functions of the same variables, the outputs of registers, memories, DSP blocks and pins by name, in one and-inverter graph; what is
not the same literal there is a question for ABC (cec). Nothing graft.py says is used here but NAMES: registers that OLD and BASE call by
another name than NEW does. Both get the new names here, one to one, which changes no function; a wrong pair only makes the second way fail.
PASS is a proof, as far as the earlier build's proofs go. FAIL names the inputs. INCOMPLETE: ABC did not decide one of them."""
import sys, os, time, collections
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL, LC, OUTS
from aigcec import AIG, cec
from wholeeq import Lits, same_cells, CONTROLS
TOTAL = float(os.environ.get('NETOPT_PROOF_SECONDS', '1200'))

def load(f):
    """a netlist to compare. An output nothing reads has a name that quartus_map numbers anew in every run; here it is called by its cell"""
    N = NL(f)
    for n, c in N.cells.items():
        for p in OUTS.get(c['type'], ()) if c['type'] != LC else ():
            if p in c['ports']: c['ports'][p] = ['unconnected_wire of %s %s[%d]' % (n, p, i) if 'unconnected_wire' in s and N.unread(s) else s for i, s in enumerate(c['ports'][p])]
    return N
def rename(cells, alias, names):
    """a netlist with registers called by other names, NAMES {cell: (new cell name, output net, that one's new name)}. Every name may be there once"""
    cn = {g: a for g, (a, x, y) in names.items()}; nn = {x: y for a, x, y in names.values()}
    there = {s for c in cells.values() for ss in c['ports'].values() for s in ss} | set(alias) | {b for b, i in alias.values()}
    odd = [a for a in cn.values() if a in cells] + [y for y in nn.values() if y in there] + [g for g, (a, x, y) in names.items() if g in cells and (cells[g]['type'] != 'dffeas' or cells[g]['ports']['q'] != [x])]
    if odd or len(set(cn.values())) < len(names) or len(set(nn.values())) < len(names) or len(nn) < len(names): raise SystemExit('names that cannot be given: ' + ', '.join(odd[:3] or ['one twice']))
    return {cn.get(n, n): dict(c, ports={p: [nn.get(s, s) for s in ss] for p, ss in c['ports'].items()}) for n, c in cells.items()}, {a: (nn.get(b, b), i) for a, (b, i) in alias.items()}
def readnames(f): return {l[0]: tuple(l[1:]) for l in (x.rstrip('\n').split('\t') for x in open(f)) if len(l) == 4}
def opened(N):
    """the pins of blocks that nothing is connected to"""
    return {(n, p, i) for n, c in N.cells.items() if c['type'] != LC for p, ss in c['ports'].items() if p not in OUTS.get(c['type'], ()) for i, s in enumerate(ss) if 'unconnected_wire' in s}

class Shared:
    """netlists in one graph; equal() says whether two literals are the same function (None: not decided)"""
    def __init__(self): self.A = AIG(); self.t0 = time.time(); self.known = {}; self.asked = 0
    def equal(self, f, g):
        if f == g: return True
        k = (min(f, g), max(f, g)) if not (f & 1) else (min(f ^ 1, g ^ 1), max(f ^ 1, g ^ 1))
        if k not in self.known:
            if time.time() - self.t0 > TOTAL: return None
            self.known[k] = cec(self.A, f, g, 120); self.asked += 1
        return self.known[k]
    def lits(self, N, like=None):
        """N's nets; with LIKE a net of the same name and function goes on as LIKE's, so that what lies above falls together again"""
        L = Lits(self.A, N)
        def settle(b, f):
            g = like.fn.get(b); return g if g is not None and self.equal(g, f) else f
        L.build(settle if like is not None else None); return L

def inputs(N):
    """(cell, port, index) of every input that counts; a register's next state is ('next', 0)"""
    for n, c in N.cells.items():
        if c['type'] == LC: continue
        reg = c['type'] == 'dffeas'
        if reg: yield n, 'next', 0
        for p, ss in c['ports'].items():
            if p in OUTS.get(c['type'], ()) or (reg and p in CONTROLS and not (p == 'asdata' and 'aload' in c['ports'])): continue
            for i, s in enumerate(ss):
                if 'unconnected_wire' not in s: yield n, p, i
def lit(L, n, p, i):
    """the function of an input, or None where the netlist has no such input"""
    c = L.N.cells.get(n)
    if c is None: return None
    P = c['ports']
    if p == 'next':
        if c['type'] != 'dffeas': return None
        g = lambda q, dflt: L.of(P[q][0]) if q in P else dflt
        return L.A.ite(g('ena', 1), L.A.ite(g('sclr', 0), 0, L.A.ite(g('sload', 0), g('asdata', 0), g('d', 0))), L.A.var(P['q'][0]))
    return L.of(P[p][i]) if p in P and i < len(P[p]) and 'unconnected_wire' not in P[p][i] else None
def twin(X, Y, n):
    """is cell n the same kind of cell in both netlists, so that the same function of an input means the same?"""
    c, d = X.cells.get(n), Y.cells.get(n)
    if c is None or d is None or c['type'] != d['type'] or c['params'] != d['params']: return False
    free = {'ena', 'sclr', 'sload', 'asdata'} if c['type'] == 'dffeas' and 'aload' not in c['ports'] else set()
    return set(c['ports']) - free == set(d['ports']) - free and all(d['ports'][p] == c['ports'][p] for p in OUTS.get(c['type'], ()) if p in c['ports'])

def unread(X, Y, bad):
    """registers of X that Y has not and nothing in Y reads: Y's functions do not depend on them, so if every other input has the same
    function in X and Y, nothing in X can tell them either (the passes drop such registers)"""
    q = {n: X.cells[n]['ports']['q'][0] for n in bad if n in X.cells and n not in Y.cells and X.cells[n]['type'] == 'dffeas'}
    return {n for n, b in q.items() if Y.unread(b) and b not in Y.drv and b not in Y.alias}

def readers(A, lits):
    """the nodes of the graph that depend on one of these variables"""
    dep = {f >> 1 for f in lits}
    for x, y in enumerate(A.n):                                    # a node's inputs come before it
        if y is not None and (y[0] >> 1 in dep or y[1] >> 1 in dep): dep.add(x)
    return dep

def main(argv):
    t0 = time.time(); O, W, B, U = (load(f) for f in argv[1:5]); S = Shared(); names = readnames(argv[5]) if len(argv) > 5 else {}
    if names: O, B = (NL(rename(X.cells, X.alias, names)) for X in (O, B)); print('%d registers of the finished netlist go by their new names' % len(names))
    bad, pw, pu = same_cells(W, U); idle = unread(W, U, bad); bad = [b for b in bad if b not in idle]
    bad += sorted({x[0] for x in opened(W) ^ opened(U)} - set(bad))
    wrong, po, pb = same_cells(O, B); wrong = [b for b in wrong if b not in unread(O, B, wrong)]
    print('cells that are no logic: %d in the new RTL\'s netlist, %d that the result does not have the same way, %d registers nothing in it reads left out; the finished netlist and its own RTL\'s: %d different'
          % (sum(1 for c in W.cells.values() if c['type'] != LC), len(bad), len(idle), len(wrong)))
    for b in bad[:20]: print('    result: ' + b)
    for b in wrong[:20]: print('    finished netlist: ' + b)
    LO = S.lits(O); LW = S.lits(W); LK = S.lits(W, LO); LB = S.lits(B); LU = S.lits(U); LV = S.lits(U, LB); st = collections.Counter(); left = []
    print('%d nodes, %d questions to ABC; %.0fs' % (len(S.A.n), S.asked, time.time() - t0)); sys.stdout.flush()
    skip = set(bad) | idle
    wrongs = set(wrong)
    lost = readers(S.A, [S.A.var(c['ports']['q'][0]) for n, c in O.cells.items() if c['type'] == 'dffeas' and n not in B.cells]) if any(n not in B.cells for n, c in O.cells.items() if c['type'] == 'dffeas') else set()
    def judge(name, w, u, kept):
        """w, u: the input's function in NEW and in OUT; kept(): the four literals of the second way, or None"""
        if w == u: st['direct'] += 1; return
        k = kept()
        if k is not None and k[0] == k[1] and k[2] == k[3]: st['kept'] += 1; return
        r = S.equal(w, u)
        if r: st['direct'] += 1; st['direct, by ABC'] += 1; return
        if k is not None:
            a, b = S.equal(k[0], k[1]), S.equal(k[2], k[3])
            if a and b: st['kept'] += 1; st['kept, by ABC'] += 1; return
            if r is None or a is None or b is None: st['not decided'] += 1; left.append((name, 'not decided')); return
        elif r is None: st['not decided'] += 1; left.append((name, 'not decided')); return
        st['different'] += 1; left.append((name, 'different'))
    for n, p, i in inputs(W):
        if n in skip: continue
        w, u = lit(LW, n, p, i), lit(LU, n, p, i)
        if w is None or u is None: st['different'] += 1; left.append((('%s %s[%d]' % (n, p, i)), 'an input one of the two does not have')); continue
        def kept():
            if n in wrongs or not (twin(O, W, n) and twin(O, B, n) and twin(B, U, n)): return None
            k = [lit(L, n, p, i) for L in (LO, LK, LB, LV)]; return None if None in k or k[0] >> 1 in lost else k
        judge('%s %s[%d]' % (n, p, i), w, u, kept)
    for a in pw:
        if a not in pu: continue                                   # same_cells() has said so
        judge('alias ' + a, LW.of(pw[a]), LU.of(pu[a]), lambda: (LO.of(po[a]), LK.of(pw[a]), LB.of(pb[a]), LV.of(pu[a])) if a in po and a in pb and LO.of(po[a]) >> 1 not in lost else None)
    for name, why in left[:40]: print('    %s: %s' % (name, why))
    fail = bad or wrong or st['different']
    print('graftchk: %d inputs and next states: %d kept as they were in both, %d the new RTL\'s directly (%d by ABC), %d different, %d not decided; %.0fs  RESULT %s'
          % (st['kept'] + st['direct'] + st['different'] + st['not decided'], st['kept'], st['direct'], st['direct, by ABC'], st['different'], st['not decided'], time.time() - t0,
             'FAIL' if fail else 'INCOMPLETE' if st['not decided'] else 'PASS'))
    return 1 if fail else 2 if st['not decided'] else 0
if __name__ == '__main__': sys.exit(main(sys.argv))
