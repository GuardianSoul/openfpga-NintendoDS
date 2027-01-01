#!/usr/bin/env python3
"""Netlist model shared by the post-map passes: cells and aliases as parsed by vqm.py, reader lists kept current,
a small BDD package, the Cyclone V logic cell and register equations (as in the vendor's cyclonev_atoms.v and
altera_primitives.v), and the writer that carries a changed model back into the VQM text."""
import pickle, re, sys, collections, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from vqm import sigs, CELL, PORT
sys.setrecursionlimit(1000000)
DIN = ('dataa', 'datab', 'datac', 'datad', 'datae', 'dataf', 'datag')
LOUT = ('combout', 'sumout', 'cout', 'shareout')
OUTS = {'cyclonev_lcell_comb': LOUT, 'dffeas': ('q',),
        'cyclonev_ram_block': ('portadataout', 'portbdataout'), 'cyclonev_mlab_cell': ('portbdataout',),
        'cyclonev_mac': ('resulta', 'resultb', 'scanout', 'chainout', 'dftout'), 'cyclonev_io_obuf': ('o', 'obar'),
        'cyclonev_ddio_out': ('dataout', 'dfflo', 'dffhi')}
PLL = ('cyclonev_pll_output_counter', 'cyclonev_pll_refclk_select', 'cyclonev_pll_reconfig', 'cyclonev_fractional_pll')
CONST = {"1'b0": 0, 'gnd': 0, "1'b1": 1, 'vcc': 1}
LC = 'cyclonev_lcell_comb'
class Over(Exception): pass
class BDD:
    def __init__(self, limit=2000000):
        self.u = {}; self.n = [None, None]; self.memo = {}; self.limit = limit; self.mlimit = 8 * limit + 100000
    def free(self): self.u.clear(); self.memo.clear(); del self.n[:]
    def mk(self, v, lo, hi):
        if lo == hi: return lo
        k = (v, lo, hi); r = self.u.get(k)
        if r is None:
            r = len(self.n); self.n.append(k); self.u[k] = r
            if r > self.limit: raise Over()
        return r
    def var(self, v): return self.mk(v, 0, 1)
    def ite(self, f, g, h):
        if f == 1: return g
        if f == 0: return h
        if g == h: return g
        if g == 1 and h == 0: return f
        k = (f, g, h); r = self.memo.get(k)
        if r is not None: return r
        n = self.n; v = n[f][0]
        if g > 1 and n[g][0] < v: v = n[g][0]
        if h > 1 and n[h][0] < v: v = n[h][0]
        f0, f1 = (n[f][1], n[f][2]) if n[f][0] == v else (f, f)
        g0, g1 = (n[g][1], n[g][2]) if g > 1 and n[g][0] == v else (g, g)
        h0, h1 = (n[h][1], n[h][2]) if h > 1 and n[h][0] == v else (h, h)
        r = self.mk(v, self.ite(f0, g0, h0), self.ite(f1, g1, h1)); self.memo[k] = r
        if len(self.memo) > self.mlimit: raise Over()        # the cache counts too: it can outgrow the nodes many times over
        return r
    def NOT(self, f): return self.ite(f, 0, 1)
    def XOR(self, f, g): return self.ite(f, self.NOT(g), g)
    def AND(self, f, g): return self.ite(f, g, 0)
    def OR(self, f, g): return self.ite(f, 1, g)
def cell_fn(B, c, I):
    """outputs of one logic cell as BDDs; I(port) -> BDD of that input, None when the port is not connected"""
    P = c['ports']; m = int(c['params']['lut_mask'], 16)
    ext = c['params'].get('extended_lut') == 'on'; sh = c['params'].get('shared_arith') == 'on'
    def lut4(mask16, x):
        t = [(mask16 >> i) & 1 for i in range(16)]
        for v in x:
            t = [t[i] if v is None and False else (t[i + 1] if v is None else B.ite(v, t[i + 1], t[i])) for i in range(0, len(t), 2)]
        return t[0]
    a, b, cc, d, e, f, g = (I(p) for p in DIN)
    m0, m1, m2, m3 = m & 0xFFFF, (m >> 16) & 0xFFFF, (m >> 32) & 0xFFFF, (m >> 48) & 0xFFFF
    out = {}
    if 'combout' in P:
        c1 = g if ext else cc
        f0 = lut4(m0, [a, b, cc, d]); f1 = lut4(m1, [a, b, c1, d]); f2 = lut4(m2, [a, b, cc, d]); f3 = lut4(m3, [a, b, c1, d])
        if ext:
            g0 = f1 if e is None else B.ite(e, f1, f0); g1 = f3 if e is None else B.ite(e, f3, f2)
        else:
            g0 = f1 if e is None else B.ite(e, f1, f0); g1 = f3 if e is None else B.ite(e, f3, f2)
        out['combout'] = g1 if f is None else B.ite(f, g1, g0)
    if any(x in P for x in ('sumout', 'cout', 'shareout')):
        f0 = lut4(m0, [a, b, cc, d]); f2 = lut4(m2, [a, b, cc, d])
        ci = I('cin'); ci = 0 if ci is None else ci
        if sh:
            a2 = I('sharein'); a2 = 0 if a2 is None else a2
        else: a2 = B.NOT(lut4(m2, [a, b, cc, f]))
        if 'sumout' in P: out['sumout'] = B.XOR(f0, B.XOR(a2, ci))
        if 'cout' in P: out['cout'] = B.OR(B.AND(f0, a2), B.OR(B.AND(f0, ci), B.AND(a2, ci)))
        if 'shareout' in P: out['shareout'] = f2
    return out
def local_tt(c):
    """(connected data ports, truth table of combout over them); an unconnected input reads as 1"""
    P = c['ports']; m = int(c['params']['lut_mask'], 16); ext = c['params'].get('extended_lut') == 'on'
    ins = [p for p in DIN if p in P]; tt = []
    for a in range(1 << len(ins)):
        v = {p: 1 for p in DIN}
        for i, p in enumerate(ins): v[p] = (a >> i) & 1
        if ext:
            def l4(mm, x0, x1, x2, x3): return (mm >> (x0 | x1 << 1 | x2 << 2 | x3 << 3)) & 1
            f0 = l4(m & 0xFFFF, v['dataa'], v['datab'], v['datac'], v['datad'])
            f1 = l4((m >> 16) & 0xFFFF, v['dataa'], v['datab'], v['datag'], v['datad'])
            f2 = l4((m >> 32) & 0xFFFF, v['dataa'], v['datab'], v['datac'], v['datad'])
            f3 = l4((m >> 48) & 0xFFFF, v['dataa'], v['datab'], v['datag'], v['datad'])
            g0 = f1 if v['datae'] else f0; g1 = f3 if v['datae'] else f2
            tt.append(g1 if v['dataf'] else g0)
        else:
            tt.append((m >> (v['dataa'] | v['datab'] << 1 | v['datac'] << 2 | v['datad'] << 3 | v['datae'] << 4 | v['dataf'] << 5)) & 1)
    return ins, tt
class NL:
    def __init__(self, pkl):
        self.cells, self.alias = pickle.load(open(pkl, 'rb')) if isinstance(pkl, str) else pkl
        self.new_alias = {}; self.build()
    def res(self, s):
        inv = False; k = 0; al = self.alias
        while s in al and k < 16:
            s, i = al[s]; inv ^= i; k += 1
        return s, inv
    def build(self):
        cells = self.cells
        self.lc = set(n for n, c in cells.items() if c['type'] == LC)
        self.drv = {}; self.rd = collections.defaultdict(set); self.asink = set(); self.inv_alias = {}
        for n, c in cells.items():
            outs = OUTS.get(c['type'], ())
            for p, ss in c['ports'].items():
                if p in outs:
                    if c['type'] == LC: self.drv[ss[0]] = (n, p)
                else:
                    for i, s in enumerate(ss): self.rd[self.res(s)[0]].add((n, p, i))
        for a, (b, i) in self.alias.items():
            # an __ALT_INV__ name is only a name for "not b"; every other alias, plain or inverted, is a reader of its
            # net: a pin (dram_cas_n = ~p_ncas) or a renamed net
            if '__ALT_INV__' in a:
                if i: self.inv_alias[b] = a
            else: self.asink.add(self.res(b)[0])
    def netname(self, b, inv):
        if not inv or b in CONST:
            return b if not inv else ('gnd' if CONST[b] else 'vcc')
        if b in self.inv_alias: return self.inv_alias[b]
        k = b.rfind('|'); a = b[:k + 1] + '__ALT_INV__' + b[k + 1:]
        assert a not in self.alias and a not in self.cells and a not in self.drv, a
        self.inv_alias[b] = a; self.new_alias[a] = b; self.alias[a] = (b, True)
        return a
    def setin(self, cell, port, idx, b, inv):
        ss = self.cells[cell]['ports'][port]; ob = self.res(ss[idx])[0]
        self.rd[ob].discard((cell, port, idx))
        ss[idx] = self.netname(b, inv); self.rd[self.res(ss[idx])[0]].add((cell, port, idx))
        return ob
    def delin(self, cell, port):
        ss = self.cells[cell]['ports'].pop(port); ob = self.res(ss[0])[0]
        self.rd[ob].discard((cell, port, 0)); return ob
    def pure(self, n):
        P = self.cells[n]['ports']
        return 'combout' in P and not any(o in P for o in ('sumout', 'cout', 'shareout')) and 'cin' not in P and 'sharein' not in P
    def unread(self, net): return not self.rd.get(net) and net not in self.asink
    def sweep(self, nets):
        """remove plain LUT cells nobody reads, starting from nets that lost a reader; returns the count"""
        k = 0; st = list(nets)
        while st:
            b = st.pop(); d = self.drv.get(b)
            if d is None or not self.unread(b) or not self.pure(d[0]): continue
            n = d[0]
            for p in list(self.cells[n]['ports']):
                if p not in LOUT: st.append(self.delin(n, p))
            del self.drv[b]; del self.cells[n]; self.lc.discard(n); k += 1
        return k
    def chains(self):
        par = {n: n for n in self.lc}
        def find(x):
            while par[x] != x:
                par[x] = par[par[x]]; x = par[x]
            return x
        for n in self.lc:
            for p in ('cin', 'sharein'):
                P = self.cells[n]['ports']
                if p in P:
                    b = self.res(P[p][0])[0]
                    if b in self.drv: par[find(n)] = find(self.drv[b][0])
        mem = collections.defaultdict(list)
        for n in self.lc: mem[find(n)].append(n)
        return [v for v in mem.values() if len(v) > 1]
    def drop_unread_regs(self):
        """remove registers that nothing reads (no cell input, no pin, no alias): nothing can tell; returns the count"""
        k = 0
        for n in [n for n, c in self.cells.items() if c['type'] == 'dffeas']:
            c = self.cells[n]
            if not self.unread(c['ports']['q'][0]): continue
            for p, ss in c['ports'].items():
                if p == 'q': continue
                for i, x in enumerate(ss): self.rd[self.res(x)[0]].discard((n, p, i))
            del self.cells[n]; k += 1
        return k
    def settle(self):
        """unread logic and unread registers, until nothing more goes; returns (logic cells, registers) removed"""
        a = b = 0
        while True:
            a += self.final_sweep(); r = self.drop_unread_regs(); b += r
            if not r: return a, b
    def final_sweep(self):
        """remove every logic cell with no path to a register, RAM, DSP, pin or alias; a carry chain goes whole or stays"""
        live = set(); st = []
        def use(b):
            d = self.drv.get(b)
            if d and d[0] not in live: live.add(d[0]); st.append(d[0])
        for b, rs in self.rd.items():
            if any(r[0] not in self.lc for r in rs): use(b)
        for b in self.asink: use(b)
        ch = self.chains()
        while True:
            while st:
                n = st.pop()
                for p, ss in self.cells[n]['ports'].items():
                    if p not in LOUT:
                        for s in ss: use(self.res(s)[0])
            grew = False
            for ms in ch:
                if any(m in live for m in ms) and not all(m in live for m in ms):
                    for m in ms:
                        if m not in live: live.add(m); st.append(m)
                    grew = True
            if not grew: break
        dead = [n for n in self.lc if n not in live]
        for n in dead:
            P = self.cells[n]['ports']
            for p in list(P):
                if p in LOUT: self.drv.pop(P[p][0], None)
                else:
                    for i, s in enumerate(P[p]): self.rd[self.res(s)[0]].discard((n, p, i))
            del self.cells[n]; self.lc.discard(n)
        return len(dead)
    def loopcheck(self):
        state = {}
        for n0 in self.lc:
            if n0 in state: continue
            st = [(n0, None)]
            while st:
                n, it = st[-1]
                if it is None:
                    if state.get(n) == 2: st.pop(); continue
                    state[n] = 1
                    ins = [self.res(s)[0] for p, ss in self.cells[n]['ports'].items() if p not in LOUT for s in ss]
                    it = iter([self.drv[b][0] for b in ins if b in self.drv]); st[-1] = (n, it)
                m = next(it, None)
                if m is None: state[n] = 2; st.pop()
                elif state.get(m) == 1: raise SystemExit('LOOP through ' + m)
                elif state.get(m) != 2: st.append((m, None))
    def depth(self):
        dp = {}
        for b0 in list(self.drv):
            st = [b0]
            while st:
                x = st[-1]
                if x in dp: st.pop(); continue
                d = self.drv.get(x)
                if d is None: dp[x] = 0; st.pop(); continue
                ins = [self.res(s)[0] for p, ss in self.cells[d[0]]['ports'].items() if p not in LOUT for s in ss]
                need = [i for i in ins if i not in dp]
                if need: st.extend(need); continue
                dp[x] = 1 + max([dp[i] for i in ins] or [0]); st.pop()
        return dp
    def save(self, path): pickle.dump((self.cells, self.alias, self.new_alias), open(path, 'wb'))
SLOW = {'cyclonev_ram_block': 3.0, 'cyclonev_mlab_cell': 2.0, 'cyclonev_mac': 4.0}
def arrival(N):
    """when each net is ready, in levels of logic: a register's output at 0, a logic cell one level after its latest
    input, a carry a tenth of a level along its chain, a block RAM, MLAB or DSP output as SLOW says"""
    src = {}
    for n, c in N.cells.items():
        w = SLOW.get(c['type'])
        if w is None: continue
        for p, ss in c['ports'].items():
            if 'dataout' in p or p.startswith('result'):
                for x in ss: src[x] = w
    arr = {}
    for b0 in list(N.drv):
        stk = [b0]
        while stk:
            x = stk[-1]
            if x in arr: stk.pop(); continue
            d = N.drv.get(x)
            if d is None: arr[x] = src.get(x, 0.0); stk.pop(); continue
            P = N.cells[d[0]]['ports']; ins = [(p, N.res(sg)[0]) for p, ss in P.items() if p not in LOUT for sg in ss]
            need = [i for p, i in ins if i not in arr]
            if need: stk.extend(need); continue
            t = 0.0
            for p, i in ins:
                a = arr[i] + (0.1 if p in ('cin', 'sharein') and d[1] in ('cout', 'shareout', 'sumout') else 1.0)
                if a > t: t = a
            arr[x] = t; stk.pop()
    return arr
REGPORTS = ('clk', 'd', 'asdata', 'clrn', 'aload', 'sclr', 'sload', 'ena', 'prn', 'q')
PLAIN = re.compile(r'^[A-Za-z_][A-Za-z0-9_$]*(\[\d+\])?$|^\d+\'[bdh][0-9a-fA-F]+$')
# nets of the top level that the netlist declares as escaped names, \count[13]: written without the backslash they would be a bit of a bus `count` that is not there
ESCAPED = set(); BITS = re.compile(r'^wire \\([A-Za-z_][A-Za-z0-9_$]*\[\d+\]) ;$', re.M)
def em(s): return s if PLAIN.match(s) and s not in ESCAPED else '\\' + s + ' '
def ec(s): t = em(s); return t if t.endswith(' ') else t + ' '      # a cell's name: vqm.py needs the blank behind a plain one too
def emit(nl, orig_pkl, fin, fout):
    """write nl as VQM text: the original text with dead cells removed, changed logic cells written anew, changed
    inputs of other cells rewritten, the new inverted aliases declared and new plain logic cells (restruct.py) added
    with their output nets"""
    ocells, oalias = pickle.load(open(orig_pkl, 'rb'))[:2]
    cells = nl.cells; alias = nl.alias
    src = open(fin, errors='replace').read()
    ESCAPED.update(BITS.findall(src))
    src = src.replace('| renamed_net_', '|renamed_net_').replace('__ALT_INV__ renamed_net_', '__ALT_INV__renamed_net_').split('\n')
    deadnets = set()
    for n, c in ocells.items():
        if c['type'] in (LC, 'dffeas') and n not in cells:
            for o in (LOUT if c['type'] == LC else ('q',)):
                if o in c['ports']: deadnets.add(c['ports'][o][0])
    out = []; i = 0; N = len(src); st = collections.Counter(); regen = set()
    newc = sorted(n for n in cells if n not in ocells)
    for n in newc:
        assert cells[n]['type'] == LC and set(cells[n]['ports']) <= set(DIN) | {'combout'} and 'combout' in cells[n]['ports'], n
    def lcell(name, c):
        P = c['ports']; ls = []
        for p in DIN + ('cin', 'sharein') + LOUT:
            if p in P: ls.append('\t.' + p + '(' + em(P[p][0]) + ')')
        out.append('cyclonev_lcell_comb ' + ec(name) + '(\n' + ',\n'.join(ls) + ');')
        for k in ('shared_arith', 'extended_lut', 'lut_mask'):
            out.append('defparam ' + ec(name) + '.' + k + ' = "' + c['params'][k] + '";')
    ASG = re.compile(r'^assign (\S+)\s+= (~ )?(\S+)\s*;$')
    while i < N:
        l = src[i]; m = CELL.match(l)
        if m:
            for n in newc:
                lcell(n, cells[n]); out.append(''); st['cells added'] += 1
            newc = []
            ctype = m.group(1); name = m.group(2).lstrip('\\').strip(); j = i
            while not src[j].endswith(');'): j += 1
            if name not in cells:
                assert ctype in (LC, 'dffeas'), name
                st['cells removed'] += 1; i = j + 1; continue
            c = cells[name]; oc = ocells[name]
            if ctype == LC and (c['ports'] != oc['ports'] or c['params'] != oc['params']):
                lcell(name, c)
                regen.add(name); st['cells written anew'] += 1; i = j + 1; continue
            body = '\n'.join(src[i:j + 1])
            if ctype == 'dffeas' and set(c['ports']) != set(oc['ports']):       # controls added (ctl.py): written anew
                assert set(c['ports']) <= set(REGPORTS), name
                out.append('dffeas ' + ec(name) + '(\n' + ',\n'.join('\t.' + p + '(' + em(c['ports'][p][0]) + ')' for p in REGPORTS if p in c['ports']) + ');')
                st['registers written anew'] += 1; i = j + 1; continue
            if ctype not in PLL and c['ports'] != oc['ports']:
                outs = OUTS[ctype]
                def fix(pm):
                    p = pm.group(1)
                    if p in outs: return pm.group(0)
                    old = sigs(pm.group(2)); new = c['ports'][p]
                    if old == new: return pm.group(0)
                    st['ports rewritten'] += 1
                    if pm.group(2).strip().startswith('{'): return '.' + p + '({' + ','.join(em(s) for s in new) + '})'
                    assert len(new) == 1
                    return '.' + p + '(' + em(new[0]) + ')'
                body = PORT.sub(fix, body)
            out.append(body); i = j + 1; continue
        if l.startswith('defparam '):
            nm = l.split()[1].lstrip('\\')
            if (nm in ocells and nm not in cells) or nm in regen: i += 1; continue
        elif l.startswith('assign '):
            m = ASG.match(l)
            if m:
                a = m.group(1).lstrip('\\'); b = m.group(3).lstrip('\\')
                if b in deadnets and not m.group(2) is None: i += 1; continue
                if b in deadnets: raise SystemExit('a plain alias reads a removed net: ' + a)
                if a in alias and not alias[a][1] and alias[a][0] != b:
                    l = 'assign ' + em(a) + ' = ' + em(alias[a][0]) + ';'; st['aliases rewritten'] += 1
            if l == "assign vcc = 1'b1;":
                out.append(l)
                for a, b in nl.new_alias.items(): out.append('assign ' + em(a) + ' = ~ ' + em(b) + ';')
                i += 1; continue
        elif l == 'wire gnd;':
            for a in nl.new_alias: out.append('wire ' + em(a) + ';')
            for n in newc: out.append('wire ' + em(cells[n]['ports']['combout'][0]) + ';')
        out.append(l); i += 1
    open(fout, 'w').write('\n'.join(out))
    return dict(st)

def memcap(gb):
    """an address-space limit for this process: a runaway raises MemoryError here instead of exhausting the machine"""
    import resource
    resource.setrlimit(resource.RLIMIT_AS, (int(gb * (1 << 30)), int(gb * (1 << 30))))
