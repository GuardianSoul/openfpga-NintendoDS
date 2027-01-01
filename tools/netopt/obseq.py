#!/usr/bin/env python3
"""obseq.py OLD.pkl NEW.pkl: the claim of seqeq.py and wholeeq.py, for changes that show inside the logic but not behind it (obs.cpp): both netlists go
into one and-inverter graph over the outputs of the registers, memories, DSP blocks and pins, and all inputs and next-state functions that did not come
out as the same literal go to ABC at once (&cec: it finds the inner nets that are equal again behind each change and proves those first).
Checked as there: the cells that are no logic are the same, with the same parameters; every input of a memory, DSP block, pin or PLL cell, every alias,
every clock and clear is the same function, and every register's next state  ena ? (sclr ? 0 : sload ? asdata : d) : q  is. What a memory's write
port takes in (data, byte enables, the address of a port that only writes) is compared where its write enable, the same function in both, is on.
PASS is a proof. FAIL: a cell differs, or ABC has an input pattern where a pair does. INCOMPLETE: ABC did not decide in NETOPT_PROOF_SECONDS (1,200)."""
import sys, os, re, time, subprocess, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL, OUTS, LC
from aigcec import AIG, ABC
from wholeeq import Lits, same_cells, CONTROLS
def gate(c, p):
    """the write enable without which nothing at this input of a memory counts: the data and byte enables of a write port, the address of one that only writes
    (an M10K's port A in mode dual_port, an MLAB's port A, whose enable is its clock's: ena0); None for every other input"""
    t = c['type']; P = c['ports']; e = None
    if t == 'cyclonev_mlab_cell': e = 'ena0' if p in ('portaaddr', 'portadatain', 'portabyteenamasks') else None
    elif t == 'cyclonev_ram_block':
        if p in ('portadatain', 'portabyteenamasks') or (p == 'portaaddr' and c['params'].get('operation_mode') == 'dual_port'): e = 'portawe'
        elif p in ('portbdatain', 'portbbyteenamasks'): e = 'portbwe'
    return e if e in P else None
def aiger(A, outs, path):
    """the functions outs over all variables of A, as a binary AIGER file"""
    need = set(); st = [f >> 1 for f in outs]
    while st:
        x = st.pop()
        if x in need or A.n[x] is None: continue
        need.add(x); a, b = A.n[x]; st.append(a >> 1); st.append(b >> 1)
    ix = {0: 0}
    for v in A.vars.values(): ix[v >> 1] = len(ix)
    I = len(ix) - 1; order = sorted(need)
    for x in order: ix[x] = len(ix)
    lit = lambda f: 2 * ix[f >> 1] | f & 1
    def num(d, o):
        while d >= 128: o.append(d & 127 | 128); d >>= 7
        o.append(d)
    with open(path, 'wb') as h:
        h.write(b'aig %d %d 0 %d %d\n' % (I + len(order), I, len(outs), len(order)))
        for f in outs: h.write(b'%d\n' % lit(f))
        o = bytearray()
        for x in order:
            a, b = sorted(map(lit, A.n[x]), reverse=True); l = 2 * ix[x]; assert l > a >= b; num(l - a, o); num(a - b, o)
        h.write(bytes(o))
    return len(order)
def main(argv):
    t0 = time.time(); X, Y = NL(argv[1]), NL(argv[2]); total = float(os.environ.get('NETOPT_PROOF_SECONDS', '1200')); bad, pa, pb = same_cells(X, Y)
    print('non-logic cells: %d, with a different type, parameter, port list or output net: %d' % (sum(1 for c in X.cells.values() if c['type'] != LC), len(bad)))
    for b in bad[:20]: print('    ' + b)
    A = AIG(); LX = Lits(A, X); LY = Lits(A, Y); LX.build(); n0 = len(A.n); LY.build(); pairs = []; gated = 0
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
                f, g = LX.of(s), LY.of(t); e = gate(c, p)
                if e and f != g: f = A.AND(f, LX.of(c['ports'][e][0])); g = A.AND(g, LY.of(d['ports'][e][0])); gated += 1
                pairs.append((n, p, i, f, g))
    for a in pa:
        if a in pb: pairs.append((a, 'alias', 0, LX.of(pa[a]), LY.of(pb[a])))
    if gated: print('%d inputs of write ports built otherwise are compared where their port writes' % gated)
    ask = [x for x in pairs if x[3] != x[4]]; print('compared: %d inputs and next-state functions; %d the same literal, %d for ABC; graph of %d and %d more nodes; %.0fs' % (len(pairs), len(pairs) - len(ask), len(ask), n0, len(A.n) - n0, time.time() - t0)); sys.stdout.flush()
    res = 'PASS'
    if ask:
        with tempfile.TemporaryDirectory() as t:
            aiger(A, [x[3] for x in ask], t + '/a.aig'); aiger(A, [x[4] for x in ask], t + '/b.aig')
            left = max(60, int(total - (time.time() - t0)))
            try: out = subprocess.run([ABC, '-c', '&r %s/a.aig; &ps; &r %s/b.aig; &ps; &r %s/a.aig; &cec -C 1000000 -T %d %s/b.aig' % (t, t, t, left, t)], cwd=t, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=left + 120).stdout.decode()
            except subprocess.TimeoutExpired: out = 'time'
        for l in out.splitlines()[-6:]: print('    abc: ' + re.sub(r'\x1b\[[0-9;]*m', '', l)[:200])
        res = 'PASS' if re.search(r'Networks are equivalent', out) else 'FAIL' if re.search(r'NOT EQUIVALENT|not equivalent', out, re.I) else 'INCOMPLETE'
    if bad: res = 'FAIL'
    print('%.0fs RESULT %s' % (time.time() - t0, res)); return {'PASS': 0, 'FAIL': 1}.get(res, 2)
if __name__ == '__main__': sys.exit(main(sys.argv))
