#!/usr/bin/env python3
"""ctl.py IN.pkl IN.vqm OUT.vqm: registers take part of their data logic into their own control inputs.
A register has a synchronous clear, a synchronous load with a data input of its own, and an enable:
its next value is  ena ? (sclr ? 0 : sload ? asdata : d) : q.  Where a plain cell that only the register's D reads is, for
some states c of one or two of its inputs, 0, or one net or constant a, or the register itself, those states go to the
clear, to the load (asdata = a) or to the enable; the cell then need not be right in them and reads fewer nets. Where
that leaves a wire the cell goes. A control the register has already is joined with the new one (clear or c, enable and
not c, load or c where it loads the same net). The control net is one of the cell's inputs, a cell the netlist has, or
one new cell for all registers that use it.
The synthesis does this for its own cells, by the form of the source; here it is decided by the function of the cells as
they are after the simplification.
Rules:
- A register on a late path, or fed from another clock, stays as it is, and so does its data cell (late.py: an estimate of
  the delays that finds every register with less than 0.6 ns of slack in five placed fits). A net becomes a control only
  where it is ready early: a load or clear pin needs its net 1.07 ns before the clock edge, a data pin 0.31 (#4317,
  #4318: the first version had no such rule and gave the ARM9's store data a load behind its longest path; both failed).
- A LAB has one synchronous clear and one synchronous load, so a net becomes a new control only for NETOPT_CTL_MIN (8)
  registers or more and NETOPT_CTL_GAIN (1.0) ALMs or more, a new cell's own price included; a net that is such a
  control already takes any register. (The synthesis option that moves every clear, FORCE_SYNCH_CLEAR, frees 281 cells
  with 400 new clears, most of them for one to three registers, and costs LABs: #4189.)
- A move must be worth NETOPT_CTL_EACH (0.1) ALMs at the prices below. They are the mean of three estimates: a regression
  over the entities of #4317 and #4318; one over the differences to #4305 and #4306, the same source without this
  step (18,334 and 18,258 ALMs needed, 18,102 with it); the synthesis's estimate, with the loads priced so that it gives
  that difference. A register with a load costs more than one without: its data comes through a logic cell in any case,
  because the load data takes the ALM's direct input to the register.
seqeq.py proves the result against the input, register by register, and xrob.py checks the registers behind relaxed
paths, each as a whole. Every net that stays keeps its function."""
import sys, os, collections, itertools
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL, DIN, LC, CONST, BDD, Over, local_tt, emit, cell_fn as bdd_fn
from late import Late
GMIN = int(os.environ.get('NETOPT_CTL_MIN', '8')); GAIN = float(os.environ.get('NETOPT_CTL_GAIN', '1.0'))
KINDS = os.environ.get('NETOPT_CTL', 'ena,sclr,sload').split(','); SMAX = int(os.environ.get('NETOPT_CTL_INPUTS', '2'))
TURN = os.environ.get('NETOPT_CTL_TURN', '1') == '1'; UNLOAD = int(os.environ.get('NETOPT_CTL_UNLOAD', '4'))
EACH = float(os.environ.get('NETOPT_CTL_EACH', '0.1'))
CELL = (0.0, .34, .35, .35, .33, .45, .65, .73)         # ALMs of a cell by inputs
LOAD = {'bare': .22, 'cell': .155}                      # what a register with a load costs more, by what feeds its data pin
VAR = {(i, k): sum(1 << a for a in range(1 << k) if (a >> i) & 1) for k in range(8) for i in range(k)}
def full(k): return (1 << (1 << k)) - 1
def either(m, i, k):
    """m with input i left open (true where m is for one of its values)"""
    v = VAR[(i, k)]; return (m & v) | ((m & v) >> (1 << i)) | (m & ~v) | ((m & ~v) << (1 << i))
def least(on, off, k):
    """(inputs, table over them): the fewest inputs that tell on from off; 0 where neither says"""
    best = None
    def rec(on, off, left, start):
        nonlocal best
        if best is None or len(left) < len(best[0]): best = (left, on)
        for j in range(start, k):
            a, b = either(on, j, k), either(off, j, k)
            if not a & b: rec(a, b, [x for x in left if x != j], j + 1)
    rec(on, off, list(range(k)), 0); left, on = best; t = 0
    for a in range(1 << len(left)):
        if (on >> sum(((a >> j) & 1) << i for j, i in enumerate(left))) & 1: t |= 1 << a
    return left, t
def table(names, f):
    """f, a function of {name: value}, as (sorted names it depends on, table)"""
    names = sorted(names); k = len(names)
    on = sum(1 << a for a in range(1 << k) if f({x: (a >> j) & 1 for j, x in enumerate(names)}))
    left, t = least(on, full(k) & ~on, k); return tuple(names[i] for i in left), t
def cell_fn(N, n):
    """(nets, table) of a plain cell over the nets themselves, or None"""
    P = N.cells[n]['ports']; ins, tt = local_tt(N.cells[n]); nets = []; flip = 0
    for i, p in enumerate(ins):
        b, inv = N.res(P[p][0]); nets.append(b); flip |= (1 << i) if inv else 0
    if len(set(nets)) != len(nets) or any(b in CONST for b in nets): return None
    return nets, sum(1 << a for a in range(len(tt)) if tt[a ^ flip])
def hexmask(t, k): return '%016X' % sum(1 << i for i in range(64) if (t >> (i & ((1 << k) - 1))) & 1)
def turned(N, L, st):
    """groups of registers with one load exchange data and load data, the load inverted, where that needs fewer wires"""
    G = collections.defaultdict(list); at = collections.Counter(); P = lambda n: N.cells[n]['ports']; R = lambda n, p: N.res(P(n)[p][0]) if p in P(n) else None
    for n, c in sorted(N.cells.items()):
        if c['type'] == 'dffeas' and 'd' in c['ports'] and 'asdata' in c['ports'] and R(n, 'sload') and R(n, 'sload')[0] not in CONST:
            at[R(n, 'd')[0]] += 1
            if 'aload' not in P(n): G[tuple(R(n, p) or ('', False) for p in ('clk', 'sload', 'sclr', 'ena', 'clrn', 'prn'))].append(n)
    # a register with a load gets its data through a logic cell. The one that computes it can do that for one register;
    # every other register, and data from anywhere else, takes a cell as a wire
    need = lambda b, k: max(k - 1, 0) if b in N.drv else k
    todo = sorted(G)
    todo = [g for g in todo if not any(L.fixed(n) for n in G[g])]
    while todo:
        best = None
        for g in todo:
            ch = collections.Counter()
            for n in G[g]: ch[R(n, 'd')[0]] -= 1; ch[R(n, 'asdata')[0]] += 1
            v = sum(need(b, at[b]) - need(b, at[b] + k) for b, k in ch.items())
            if v >= 2 and (best is None or v > best[0]): best = (v, g, ch)
        if best is None: break
        v, g, ch = best; todo.remove(g); at.update(ch); st['load and data exchanged: groups'] += 1; st['load and data exchanged: registers'] += len(G[g]); st['load and data exchanged: wire cells saved'] += v
        for n in G[g]:
            (d, i), (a, j), (l, k) = R(n, 'd'), R(n, 'asdata'), R(n, 'sload')
            N.setin(n, 'd', 0, a, j); N.setin(n, 'asdata', 0, d, i); N.setin(n, 'sload', 0, l, not k)
def idle(N, n, levels=2):
    """does the load of register n never change what it takes? Seen over the cells up to LEVELS below its pins"""
    P = N.cells[n]['ports']; pins = [N.res(P[p][0]) for p in ('d', 'sload', 'asdata')]; seen = set(); fr = {b for b, i in pins}; B = BDD(20000); fn = dict(CONST); vid = {}
    for _ in range(levels):
        fr = {b for b in fr if b in N.drv and b not in seen and N.pure(N.drv[b][0])}; seen |= fr
        fr = {N.res(ss[0])[0] for b in fr for p, ss in N.cells[N.drv[b][0]]['ports'].items() if p in DIN}
    def get(b, i=False):
        if b not in fn:
            if b in seen: c = N.cells[N.drv[b][0]]; fn[b] = bdd_fn(B, c, lambda p: get(*N.res(c['ports'][p][0])) if p in c['ports'] else None)['combout']
            else: fn[b] = B.var(vid.setdefault(b, len(vid)))
        return B.NOT(fn[b]) if i else fn[b]
    try: d, l, a = (get(*x) for x in pins); return B.ite(l, a, d) == d
    except Over: return False
def unload(N, L, st):
    """a register whose load changes nothing (its data is the load data there) loses the load; so does one whose own D cell
    can take load and load data too, in at most UNLOAD inputs"""
    P = lambda n: N.cells[n]['ports']
    for b, d in N.drv.items():                          # a cell without inputs: the net ~GND, most loads' data
        if N.pure(d[0]) and not any(p in P(d[0]) for p in DIN): CONST.setdefault(b, int(N.cells[d[0]]['params']['lut_mask'], 16) & 1)
    for n in sorted(n for n, c in N.cells.items() if c['type'] == 'dffeas' and 'd' in c['ports'] and 'asdata' in c['ports'] and 'sload' in c['ports'] and 'aload' not in c['ports']):
        (l, li), (a, ai), (b, bi) = (N.res(P(n)[p][0]) for p in ('sload', 'asdata', 'd')); d = N.drv.get(b)
        if l in CONST or d is None or b in N.asink or not N.pure(d[0]) or len(N.rd.get(b, ())) != 1 or L.fixed(n): continue
        if idle(N, n): N.sweep([N.delin(n, 'sload'), N.delin(n, 'asdata')]); st['loads that change nothing, taken away'] += 1; continue
        f = cell_fn(N, d[0])
        if f is None: continue
        nets, t = f; ac = (CONST[a] ^ int(ai)) if a in CONST else None
        val = lambda v: (ac if ac is not None else v[a] ^ int(ai)) if v[l] ^ int(li) else ((t >> sum(v[x] << i for i, x in enumerate(nets))) & 1) ^ int(bi)
        names = set(nets) | {l} | ({a} if ac is None else set())
        if len(names) > UNLOAD: continue
        left, t2 = table(names, val)
        if not left or (len(left) == 1 and t2 == 2): continue
        c = N.cells[d[0]]; o = c['ports']['combout']; lost = [N.delin(d[0], p) for p in DIN if p in c['ports']] + [N.delin(n, 'sload'), N.delin(n, 'asdata')]
        for p, x in zip(DIN, left): N.rd[x].add((d[0], p, 0))
        c['ports'] = {**{p: [x] for p, x in zip(DIN, left)}, 'combout': o}; c['params'].update(lut_mask=hexmask(t2, len(left)), extended_lut='off')
        if bi: N.setin(n, 'd', 0, o[0], False)
        N.sweep(lost); st['loads taken back into the D cell'] += 1
def main(argv):
    N = NL(argv[1]); st = collections.Counter(); P = lambda n: N.cells[n]['ports']; late = Late(N); used = collections.Counter()
    def pin(n, p, dflt):
        """a register's input: 0 or 1, or (net, inverted)"""
        if p not in P(n): return dflt
        b, i = N.res(P(n)[p][0]); return int(bool(CONST[b]) ^ bool(i)) if b in CONST else (b, bool(i))
    regs = sorted(n for n, c in N.cells.items() if c['type'] == 'dffeas' and 'd' in c['ports'])
    for n in regs:
        for p in ('sclr', 'sload'):
            x = pin(n, p, 0)
            if x not in (0, 1): used[(p,) + x] += 1
    G = {}; owned = set()
    for n in regs:
        if 'aload' in P(n) or 'prn' in P(n): continue
        b, inv = N.res(P(n)['d'][0]); d = N.drv.get(b)
        if d is None or b in N.asink or not N.pure(d[0]) or len(N.rd.get(b, ())) != 1: continue
        f = cell_fn(N, d[0]); E, S, L = pin(n, 'ena', 1), pin(n, 'sclr', 0), pin(n, 'sload', 0)
        if f is None or E == 0 or S == 1 or L == 1: continue
        if late.fixed(n): st['registers left as they are: late, or fed from another clock'] += 1; continue
        nets, t = f; left, t = least(t, full(len(nets)) & ~t, len(nets))
        G[n] = {'nets': [nets[i] for i in left], 't': t ^ full(len(left)) if inv else t, 'ena': E, 'sclr': S, 'sload': L, 'asdata': pin(n, 'asdata', 0) if L != 0 else None,
                'q': P(n)['q'][0], 'ck': late.ck[n], 'cell': d[0], 'new': set()}
        owned.add(d[0])
    have = {}                               # what plain cells compute, either way up: (nets, table) -> (net, inverted)
    for n in sorted(N.lc):
        if n in owned or not N.pure(n): continue
        f = cell_fn(N, n)
        if f is None or not 2 <= len(f[0]) <= 5: continue
        nets, t = f; key = table(nets, lambda v, nets=nets, t=t: (t >> sum(v[x] << i for i, x in enumerate(nets))) & 1)
        if len(key[0]) < 2: continue
        have.setdefault(key, (P(n)['combout'][0], False)); have.setdefault((key[0], key[1] ^ full(len(key[0]))), (P(n)['combout'][0], True))
    def source(key):
        """(net, inverted) that is this function, or None when a cell must be made; and when it is ready"""
        nets, t = key[1:]
        if len(nets) == 1: return (nets[0], t == 1), late.of(nets[0])
        x = have.get((nets, t))
        return (x, late.of(x[0])) if x else (None, late.cell(nets))
    memo = {}
    def options(n):
        """the controls register n could use: (kind, nets, table) -> (the states of the D cell they take, asdata)"""
        s = G[n]; nets = s['nets']; t = s['t']; k = len(nets); F = full(k); E, S, L, A = s['ena'], s['sclr'], s['sload'], s['asdata']; out = {}
        free = [i for i in range(k) if nets[i] != s['q']]
        for sz in range(1, min(SMAX, len(free)) + 1):
            for T in itertools.combinations(free, sz):
                un = collections.defaultdict(list); names = tuple(nets[i] for i in T); part = {}
                for v in range(1 << sz):
                    m = F
                    for j, i in enumerate(T): m &= VAR[(i, k)] if (v >> j) & 1 else ~VAR[(i, k)]
                    part[v] = m; c = t & m
                    if c == 0: un[0].append(v)
                    elif c == m: un[1].append(v)
                    else:
                        for i in range(k):
                            if i not in T and c == m & VAR[(i, k)]: un[(nets[i], False)].append(v); break
                for a, vs in un.items():
                    if len(vs) == 1 << sz: continue
                    kinds = []
                    if a == 0: kinds.append('sclr')
                    if a == (s['q'], False): kinds.append('ena')
                    elif L == 0 or A == a: kinds.append('sload')
                    for kd in kinds:
                        if kd not in KINDS: continue
                        mk = (kd, names, tuple(vs), E, S, L); key = memo.get(mk)
                        if key is None:
                            hit = lambda v: sum(v[x] << j for j, x in enumerate(names)) in vs
                            on = lambda v, x: x if x in (0, 1) else v[x[0]] ^ x[1]
                            more = {'sclr': (S, L), 'sload': (L,), 'ena': (E, S, L)}[kd]
                            f = {'sclr': lambda v: on(v, S) or (hit(v) and not on(v, L)), 'sload': lambda v: on(v, L) or hit(v),
                                 'ena': lambda v: on(v, E) and (not hit(v) or on(v, S) or on(v, L))}[kd]
                            key = (kd,) + table(set(names) | {x[0] for x in more if x not in (0, 1)}, f)
                            if not 1 <= len(key[1]) <= 5: key = 0
                            memo[mk] = key
                        if key == 0: continue
                        dc = 0
                        for v in vs: dc |= part[v]
                        if key not in out or bin(out[key][0]).count('1') < bin(dc).count('1'): out[key] = (dc, a)
        return out
    def cost(nets, t, load):
        wire = len(nets) == 0 or (len(nets) == 1 and t == 2); bare = wire and not (nets and nets[0] in N.drv)
        return (0.0 if wire else CELL[len(nets)]) + (LOAD['bare' if bare else 'cell'] if load else 0.0)
    gmemo = {}
    def gain(n, key):
        """(ALMs register n saves with this control, its new D function), or None when the control would be late"""
        r = gmemo.get((n, key))
        if r is None:
            s = G[n]; nets, t = s['nets'], s['t']; k = len(nets); dc, a = opt[n][key]; src, at = source(key)
            if not late.control(src[0] if src else None, at, s['ck']): r = (0.0, None)
            else:
                left, t2 = least(t & ~dc, full(k) & ~t & ~dc, k); new = [nets[i] for i in left]; load = s['sload'] != 0
                r = (cost(nets, t, load) - cost(new, t2, load or key[0] == 'sload'), (new, t2))
            gmemo[(n, key)] = r
        return r
    opt = {n: options(n) for n in G}; by = collections.defaultdict(set); total = {}
    for n, o in opt.items():
        for key in o: by[key].add(n)
    def value(key):
        """(ALMs, registers) of a control, or None when it is not worth a net"""
        src, at = source(key); old = src is not None and (key[0],) + src in used
        if len(by[key]) < (1 if old else GMIN): return None
        ns = [n for n in sorted(by[key]) if gain(n, key)[0] >= EACH]; g = sum(gain(n, key)[0] for n in ns) - (CELL[len(key[1])] if src is None else 0.0)
        return (g, ns) if (old and ns) or (len(ns) >= GMIN and g >= GAIN) else None
    dirty = set(by); idx = 0
    while True:
        for key in dirty:
            v = value(key)
            if v is None: total.pop(key, None)
            else: total[key] = v
        dirty = set()
        if not total: break
        key = max(total, key=lambda x: (round(total[x][0], 9), x)); g, ns = total.pop(key); kd, nets, t = key; src, at = source(key); how = 'one net' if len(nets) == 1 else 'a cell the netlist has'
        if src is None:
            path = ns[0].rsplit('|', 1)[0] if '|' in ns[0] else ''; how = 'a new cell'
            while True:
                net = (path + '|' if path else '') + 'netopt_c%d' % idx; inst = net + '_I'; idx += 1
                if inst not in N.cells and net not in N.drv and net not in N.alias and not N.rd.get(net): break
            N.cells[inst] = {'type': LC, 'ports': {**{p: [b] for p, b in zip(DIN, nets)}, 'combout': [net]}, 'params': {'shared_arith': 'off', 'extended_lut': 'off', 'lut_mask': hexmask(t, len(nets))}}
            N.lc.add(inst); N.drv[net] = (inst, 'combout'); late.at[net] = at; src = (net, False); st['new cells'] += 1
            for p, b in zip(DIN, nets): N.rd[b].add((inst, p, 0))
            have[(nets, t)] = src; have[(nets, t ^ full(len(nets)))] = (net, True)
        if kd != 'ena': used[(kd,) + src] += len(ns)
        st['%s: %s' % (kd, how)] += 1; st['%s registers: %s' % (kd, how)] += len(ns); st['ALMs'] += g
        for n in ns:
            s = G[n]; a = opt[n][key][1]; s['nets'], s['t'] = gain(n, key)[1]
            for k2 in opt[n]: by[k2].discard(n); dirty.add(k2); gmemo.pop((n, k2), None)
            s[kd] = src; s['new'].add(kd)
            if kd == 'sload': s['asdata'] = a; s['new'].add('asdata')
            opt[n] = options(n) if s['nets'] else {}
            for k2 in opt[n]: by[k2].add(n); dirty.add(k2)
    gone = 0; name = lambda x: ('vcc' if x else 'gnd') if x in (0, 1) else N.netname(*x)
    lost = []
    for n in sorted(G):
        s = G[n]
        if not s['new']: continue
        for p in sorted(s['new']):
            if p in P(n): lost.append(N.delin(n, p))
            P(n)[p] = [name(s[p])]; N.rd[N.res(P(n)[p][0])[0]].add((n, p, 0))
        h = s['cell']; nets, t = s['nets'], s['t']; c = N.cells[h]
        if not nets or (len(nets) == 1 and t == 2):
            lost.append(N.setin(n, 'd', 0, nets[0] if nets else ('vcc' if t & 1 else 'gnd'), False)); gone += 1; continue
        lost += [N.delin(h, p) for p in DIN if p in c['ports']]; o = c['ports']['combout']
        for p, b in zip(DIN, nets): N.rd[b].add((h, p, 0))
        c['ports'] = {**{p: [b] for p, b in zip(DIN, nets)}, 'combout': o}; c['params'].update(lut_mask=hexmask(t, len(nets)), extended_lut='off')
        if N.res(P(n)['d'][0])[1]: N.setin(n, 'd', 0, o[0], False)                   # the new function is the D input itself
    swept = N.sweep(lost); assert swept >= gone, (swept, gone)
    if UNLOAD: unload(N, late, st)
    if TURN: turned(N, late, st)
    N.loopcheck()
    for k in sorted(st): print('%8.1f  %s' % (st[k], k))
    print(emit(N, argv[1], argv[2], argv[3])); num = lambda p: sum(v for k, v in st.items() if k.startswith(p))
    print('register controls: %d registers (clear %d, load %d, enable %d) by %d nets, %d of them new cells; %d cells gone, logic cells now %d'
          % (sum(bool(s['new']) for s in G.values()), num('sclr registers'), num('sload registers'), num('ena registers'), num('sclr: ') + num('sload: ') + num('ena: '), st['new cells'], swept, len(N.lc)))
if __name__ == '__main__': main(sys.argv)
