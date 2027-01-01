#!/usr/bin/env python3
"""test_graft.py DIR HOT.txt: the short route (graft.py, graftchk.py) on a real base with changes made in the synthesis's netlist.
DIR holds rtl0.pkl, zero.pkl, z0.pkl, xr.pkl and xr.vqm of one build (NETOPT_KEEP=1). Each case makes NEW from z0, runs graft.py and must be proven:
  bit      a counter bit of nds_fetch_hold read three places lower: the time-outs end after an eighth of the time (one constant of the RTL).
           The outputs nothing reads get other numbers, as in any new run of quartus_map
  chain    a carry chain of that counter with one input exchanged: everything above it differs
  alive    a register that was 0 from power-up on is not any more: it comes back with what it drives (without the limit on time)
  tight    a changed input at a fast clock with little time that does not get later
  names    'bit', and the three registers most cells read have other names, as when quartus_map keeps another one of several equal registers: only the
           inputs of 'bit' may count as changed. With two of them exchanged in the result, graftchk.py must say so
  dead     the way back, from the result of 'alive': the register goes, and the result must equal the base over whole cones (wholeeq.py)
These must be refused by graft.py:
  many     more changed inputs than allowed
  open     an input of a DSP block that nothing is connected to any more (graftchk.py must refuse the base as its result, too)
  short    a changed input at a fast clock that gets later and has too little time (and, with the limits off, it must be proven)
Planted bugs, which graftchk.py must catch:
  left out     a changed input that keeps its old logic
  wrong bit    one mask bit of a copied cell, three times
  still 0      the register of 'alive' treated as 0, as it was in the base
  elsewhere    a cell inverted that has nothing to do with the change"""
import sys, os, re, pickle, copy, subprocess, collections, random
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL, LC, DIN, OUTS, CONST, cell_fn
sys.setrecursionlimit(200000)
D, HOT = sys.argv[1], sys.argv[2]; T = os.path.dirname(os.path.abspath(__file__)); at = lambda f: os.path.join(D, f); res = []
def save(N, f): pickle.dump((N.cells, N.alias), open(at(f), 'wb'))
def run(tool, *a, **env):
    r = subprocess.run([sys.executable, '-B', os.path.join(T, tool)] + list(a), capture_output=True, text=True, env={**os.environ, **{k: str(v) for k, v in env.items()}}); return r.returncode, (r.stdout + r.stderr).strip().split('\n')
def graft(new, out, old='z0.pkl', base='xr', **env): return run('graft.py', at(old), at(new), at(base + '.pkl'), at(base + '.vqm'), at(out + '.vqm'), at(out + '.txt'), HOT, **env)
def check(new, out, old='z0.pkl', base='xr.pkl'): n = at(out[:-4] + '.names'); return run('graftchk.py', at(old), at(new), at(base), at(out), *([n] if os.path.exists(n) else []))
def told(name, ok, what): res.append(ok); print('%-10s %s  %s' % (name, 'right' if ok else 'WRONG', what[-230:])); sys.stdout.flush()
class Sim:
    """a netlist under 4,096 random values of every register, block output and pin: seen without the graph and without ABC"""
    W = 4096; ALL = (1 << W) - 1
    def __init__(self, N): self.N = N; self.v = {}
    def full(self, x): return self.ALL if x == 1 else x            # cell_fn's constant 1
    def ite(self, f, g, h): f, g, h = self.full(f), self.full(g), self.full(h); return f & g | (self.ALL ^ f) & h
    def NOT(self, f): return self.ALL ^ self.full(f)
    def AND(self, f, g): return self.full(f) & self.full(g)
    def OR(self, f, g): return self.full(f) | self.full(g)
    def XOR(self, f, g): return self.full(f) ^ self.full(g)
    def of(self, s):
        b, inv = self.N.res(s)
        if b not in self.v:
            d = self.N.drv.get(b)
            if b in CONST: self.v[b] = self.ALL * CONST[b]
            elif d is None: self.v[b] = random.Random(b).getrandbits(self.W)
            else:
                c = self.N.cells[d[0]]
                for o, f in cell_fn(self, c, lambda p: self.of(c['ports'][p][0]) if p in c['ports'] else None).items(): self.v[c['ports'][o][0]] = self.full(f)
        return self.v[b] ^ (self.ALL if inv else 0)
    def end(self, n, p, i):
        P = self.N.cells[n]['ports']; g = lambda q, dflt: self.of(P[q][0]) if q in P else dflt
        if self.N.cells[n]['type'] != 'dffeas': return self.of(P[p][i])
        return self.ite(g('ena', self.ALL), self.ite(g('sclr', 0), 0, self.ite(g('sload', 0), g('asdata', 0), g('d', 0))), self.of(P['q'][0]))
def listed(f): return [(x[0], x[1], int(x[2])) for x in (l.split('\t') for l in open(at(f)))]
def apart(X, Y, L):
    """the ends of the list L that some of the random values tell apart"""
    a, b = Sim(X), Sim(Y); return [e for e in L if a.end(*e) != b.end(*e)]
def made(name, new, out, old='z0.pkl', base='xr', show=12, **env):
    rc, o = graft(new, out, old, base, **env)
    if rc: told(name, False, 'graft.py: ' + o[-1]); return False
    for l in o:
        if re.match(r'  [a-z]', l) and show: print('       ' + l[:200]); show -= 1
    rc2, p = run('vqm.py', at(out + '.vqm'), at(out + '.pkl')); rc3, q = check(new, out + '.pkl', old, base + '.pkl')
    L = listed(out + '.txt'); X, Y, Z = NL(at(new)), NL(at(out + '.pkl')), NL(at(base + '.pkl')); d = apart(X, Y, L); was = apart(X, Z, [e for e in L if e[0] in Z.cells])
    told(name, rc2 == 0 and rc3 == 0 and 'RESULT PASS' in q[-1] and not d, o[-1] + '\n' + ' ' * 18 + q[-1] + '\n' + ' ' * 18 + 'simulated, 4,096 random values: %d of the %d listed inputs differ from the new RTL (in the base %d did)' % (len(d), len(L), len(was))); return rc3 == 0
FH = '|nds_fetch_hold:u_fhold|'
# (core_top_ds T19: the counter is tc, t's bits from 19 up)
N = NL(at('z0.pkl')); Q = [c['ports']['q'][0] for c in N.cells.values() if c['type'] == 'dffeas']; T19 = any(b.endswith(FH + 'tc[0]') for b in Q)
t = lambda k: next(b for b in (c['ports']['q'][0] for c in N.cells.values() if c['type'] == 'dffeas') if b.endswith(FH + ('tc[%d]' % (k - 19 if k >= 19 else k // 2) if T19 else 't[%d]' % k)))
arith = lambda c: any(p in c['ports'] for p in ('sumout', 'cout', 'cin'))
only = os.environ.get('GRAFT_CASES', 'bit,chain,names,tight,alive,dead,many,open,short,bugs').split(',')
# bit
hi, lo = t(29), t(26); k = 0
for n, p, i in sorted(N.rd[hi]):
    if n in N.lc and not arith(N.cells[n]): N.setin(n, p, i, lo, N.res(N.cells[n]['ports'][p][i])[1]); k += 1
print('bit: %d cells read %s in place of %s' % (k, lo.rsplit('|', 1)[1], hi.rsplit('|', 1)[1]))
for n, c in N.cells.items():                                 # another run of quartus_map numbers the outputs nothing reads anew
    for p, ss in c['ports'].items(): c['ports'][p] = [re.sub(r'(unconnected_wire_)(\d+)$', lambda m: m[1] + str(int(m[2]) + 1000), s) if N.unread(s) else s for s in ss]
save(N, 'n_bit.pkl')
if 'bit' in only: made('bit', 'n_bit.pkl', 'g_bit')
# chain
if 'chain' in only:
    N = NL(at('z0.pkl')); n, p, i = next(x for x in sorted(N.rd[t(12)]) if x[0] in N.lc and arith(N.cells[x[0]])); N.setin(n, p, i, t(3), N.res(N.cells[n]['ports'][p][i])[1])
    save(N, 'n_chain.pkl'); made('chain', 'n_chain.pkl', 'g_chain', show=4)
# names
if 'names' in only:
    from graftchk import rename, readnames
    N = NL(at('n_bit.pkl')); q = lambda n: N.cells[n]['ports']['q'][0]
    most = sorted((n for n, c in N.cells.items() if c['type'] == 'dffeas'), key=lambda n: (-len(N.rd[q(n)]), n))[:3]; print('names: ' + ', '.join('%s read by %d' % (q(n).rsplit('|', 1)[-1], len(N.rd[q(n)])) for n in most))
    pickle.dump(rename(N.cells, N.alias, {n: (n + '_other', q(n), q(n) + '_other') for n in most}), open(at('n_names.pkl'), 'wb'))
    if made('names', 'n_names.pkl', 'g_names'):
        n = len(listed('g_names.txt')); v = sorted(readnames(at('g_names.names')).values()); told('found', len(v) == 3 and n < 100, '%d registers under another name, %d changed inputs' % (len(v), n))
        x, y = v[0], v[1]; c = pickle.load(open(at('g_names.pkl'), 'rb'))[:2]
        for t in ({x[0]: ('tmp_cell', x[2], 'tmp_net')}, {y[0]: (x[0], y[2], x[2])}, {'tmp_cell': (y[0], 'tmp_net', y[2])}): c = rename(*c, t)
        pickle.dump(c, open(at('g_swap.pkl'), 'wb')); os.replace(at('g_names.names'), at('g_swap.names')); rc, o = check('n_names.pkl', 'g_swap.pkl'); told('exchanged', rc == 1 and 'RESULT FAIL' in o[-1], o[-1])
# alive
R = NL(at('rtl0.pkl')); zs = pickle.load(open(at('zero.pkl'), 'rb')); zs = list(zs)
if {'alive', 'dead', 'bugs'} & set(only):
    r = max(zs, key=lambda n: (sum(1 for x in R.rd.get(R.cells[n]['ports']['q'][0], ()) if x[0] in R.lc or x[0] not in zs), n)); print('alive: %s, read by %d inputs' % (r[-90:], len(R.rd[R.cells[r]['ports']['q'][0]])))
    for z in zs:
        if z == r: continue
        q = R.cells[z]['ports']['q'][0]
        for rc, rp, ri in list(R.rd.get(q, ())): R.setin(rc, rp, ri, 'vcc' if R.res(R.cells[rc]['ports'][rp][ri])[1] else 'gnd', False)
        for p, ss in R.cells[z]['ports'].items():
            if p != 'q':
                for i, x in enumerate(ss): R.rd[R.res(x)[0]].discard((z, p, i))
        del R.cells[z]
    save(R, 'n_alive.pkl')
if 'alive' in only or 'dead' in only:
    if made('alive', 'n_alive.pkl', 'g_alive', NETOPT_GRAFT_ROOM=-99) and 'dead' in only:
        if made('dead', 'z0.pkl', 'g_dead', 'n_alive.pkl', 'g_alive', NETOPT_GRAFT_ROOM=-99):
            rc, o = run('wholeeq.py', at('xr.pkl'), at('g_dead.pkl')); told('and back', rc == 0 and 'RESULT PASS' in o[-1], 'the base again: ' + o[-1])
# what must be refused
if 'many' in only: rc, o = graft('n_bit.pkl', 'g_x', NETOPT_GRAFT_MAX=1); told('many', rc != 0 and 'more than 1' in o[-1], o[-1])
if 'open' in only:                                           # a DSP block's input that nothing is connected to any more
    N = NL(at('z0.pkl')); n, p, i = next((x, p, i) for x, c in sorted(N.cells.items()) if c['type'] == 'cyclonev_mac' for p, ss in sorted(c['ports'].items()) if p not in OUTS['cyclonev_mac'] and p not in ('clk', 'aclr', 'ena') for i, s in enumerate(ss) if N.res(s)[0] in N.drv)
    N.cells[n]['ports'][p][i] = p + '_unconnected_wire_999999'; save(N, 'n_open.pkl'); rc, o = graft('n_open.pkl', 'g_x'); told('open', rc != 0 and 'neither logic' in o[-1], '%s %s[%d]: %s' % (n[-50:], p, i, o[-1]))
    rc, o = check('n_open.pkl', 'xr.pkl'); told('open', rc == 1 and 'RESULT FAIL' in o[-1], 'the check, with the base as the result: ' + o[-1])
if {'short', 'tight'} & set(only):
    import graft as G
    X = NL(at('xr.pkl')); regs = {n for n, c in X.cells.items() if c['type'] == 'dffeas'}; tm = G.times(X, HOT, regs)
def few(lo, hi):
    """a clk_sys register whose estimate leaves it between LO and HI ns, with logic at its data input: the one with the least"""
    N = NL(at('z0.pkl')); n = min((x for x in tm if x in N.cells and tm[x][2] is not None and lo < tm[x][2] < hi and tm[x][0] == 'clk_sys' and 'd' in N.cells[x]['ports'] and N.res(N.cells[x]['ports']['d'][0])[0] in N.drv), key=lambda x: (tm[x][2], x)); return N, n, N.cells[n]['ports']['d'][0]
if 'tight' in only:
    N, n, d = few(.2, 1); b, inv = N.res(d); N.setin(n, 'd', 0, b, not inv); save(N, 'n_tight.pkl'); print('tight: %s, room %.1f ns' % (n[-80:], tm[n][2])); made('tight', 'n_tight.pkl', 'g_tight')
if 'short' in only:                                          # four cells in a row before a register that has 1.2 to 3 ns
    N, n, d = few(1.2, 3); others = sorted(c['ports']['q'][0] for c in N.cells.values() if c['type'] == 'dffeas')[1000:1004]; net = d
    for k, o in enumerate(others):
        N.cells['graft_test%d_I' % k] = {'type': LC, 'ports': {'dataa': [net], 'datab': [o], 'combout': ['graft_test%d' % k]}, 'params': {'lut_mask': '6' * 16, 'extended_lut': 'off', 'shared_arith': 'off'}}; net = 'graft_test%d' % k
    N.cells[n]['ports']['d'] = [net]; save(N, 'n_short.pkl'); rc, o = graft('n_short.pkl', 'g_x'); told('short', rc != 0 and 'too little time' in o[-1], '%s, room %.1f ns before four more cells: %s' % (n[-60:], tm[n][2], o[-1]))
    made('or not', 'n_short.pkl', 'g_long', NETOPT_GRAFT_ROOM=-99, NETOPT_DEEP=99)
# planted bugs
if 'bugs' in only:
    first = [l.split('\t') for l in open(at('g_bit.txt'))][0]; skip = '%s %s[%s]' % tuple(first[:3])
    rc, o = graft('n_bit.pkl', 'g_left', NETOPT_GRAFT_SKIP=skip); run('vqm.py', at('g_left.vqm'), at('g_left.pkl')); rc, o = check('n_bit.pkl', 'g_left.pkl'); told('left out', rc == 1 and 'RESULT FAIL' in o[-1], skip[-60:] + ': ' + o[-1])
    B, U = NL(at('xr.pkl')), NL(at('g_bit.pkl')); new = sorted(n for n in U.lc if n not in B.lc and U.pure(n)); print('copied cells: %d' % len(new))
    L = listed('g_bit.txt'); pick = random.Random(1); tried = found = 0                  # one bit that some value of the registers shows
    while found < 3 and tried < 60:
        n = pick.choice(new); tried += 1; m = copy.deepcopy(U.cells); used = [k for k, p in enumerate(DIN[:6]) if p in m[n]['ports']]; free = sum(1 << k for k in range(6) if k not in used); w = pick.getrandbits(6) | free
        m[n]['params']['lut_mask'] = '%016X' % (int(m[n]['params']['lut_mask'], 16) ^ 1 << w); d = apart(U, NL((m, U.alias)), L)
        if not d: continue
        found += 1; pickle.dump((m, U.alias), open(at('g_wrong.pkl'), 'wb')); rc, o = check('n_bit.pkl', 'g_wrong.pkl'); told('wrong bit', rc == 1 and 'RESULT FAIL' in o[-1], '%s, bit %d, seen at %d inputs by the simulation: %s' % (n[-50:], w, len(d), o[-1]))
    print('           %d bits tried for these, the others make no difference at any register' % tried)
    rc, o = check('n_alive.pkl', 'xr.pkl'); told('still 0', rc == 1 and 'RESULT FAIL' in o[-1], o[-1])
    n = sorted(x for x in U.lc if '|gpu2d_bg:' in x and U.pure(x))[500]; m = copy.deepcopy(U.cells); m[n]['params']['lut_mask'] = '%016X' % (int(m[n]['params']['lut_mask'], 16) ^ (2 ** 64 - 1)); pickle.dump((m, U.alias), open(at('g_else.pkl'), 'wb'))
    rc, o = check('n_bit.pkl', 'g_else.pkl'); told('elsewhere', rc == 1 and 'RESULT FAIL' in o[-1], n[-60:] + ': ' + o[-1])
print('test_graft: %d of %d right  RESULT %s' % (sum(res), len(res), 'PASS' if all(res) and res else 'FAIL'))
sys.exit(0 if all(res) and res else 1)
