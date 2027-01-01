#!/usr/bin/env python3
"""sooner.py IN.pkl IN.vqm OUT.vqm EXC.txt|- ZEROS|- HOT.txt: on the longest paths the late net goes round the logic.

A long path often runs through a chain of cells whose other inputs are ready long before. For a net o at its end and a net
s further up, the cells between them are built twice from what is ready early, once for s = 0 and once for s = 1, and o
becomes one cell in which s chooses:  o = s ? o with s = 1 : o with s = 0.  With s at a constant most of those cells lose
inputs, become wires, are the same for both values or exist already; cells with one reader are taken into it where that
needs six inputs or fewer; what only the old chain needed goes. o keeps its name and its function.

Where two to five nets are late together, no single one can go round. Then the cells near o are taken as one function of up to LEAVES nets, and split
again so that all late ones go straight into o's cell:  o = top(late nets, h1(early nets), h2(early nets)).  That works where the late nets see at most four
different functions, whatever the early ones are (Ashenhurst and Curtis); h1 and h2 say which. The ARM9's instruction tags are the example: a way is picked by four
late comparisons and by what a fill and the valid bit say, which are early; three cells in a row become two.

Which nets. HOT (hotlist.py) names the registers and the block inputs that were short of time in placed fits, each with its
limit: how late the estimate of the delays may find it before a fit has none to spare. The limit less the estimate is an
end's room. In nine fits, each foretold by the others, about 1.3 in 1,000 ends with 1 ns of room failed, and e times fewer
for every 0.65 ns more (ends that failed for the same reason counted as one): most misses are one wire the router led far round,
and the estimate cannot say which, only what an end can bear. risk() is that curve, and a change is worth what it takes off the
sum of the risks of all ends behind o, the added load on the nets it reads counted; an input of a register within 2 ns of its
latest input counts as the latest (the estimate is not good enough to tell which it is).
The estimate is late.py's, but where several inputs of a cell are late it counts them all (a smooth maximum over
NETOPT_SOON_SPREAD, 0.3 ns): a path that is one of two as long as each other is worth shortening, and wires differ from fit
to fit. It goes on through what follows its inputs without a clock: an MLAB's read, a multiplier without registers.
The best by worth for each ALM (the prices of resplit.py) first, as long as NETOPT_SOON_ALMS (60) last and each is worth
NETOPT_SOON_WORTH (0.2) for each ALM. NETOPT_SOON_ROUNDS (12) rounds: a net may be shortened again, round another late net.

Nothing gets later but for a net more or less to drive. No path the timing analysis does not hold to one clock gets worse: a cell
is known where all values of its unknown inputs give the same. Take any mix of 0, 1 and unknown for which the old chain
knows o. Where s is known, the cells built for that value are the old ones with s in place, and the cell that chooses
reads only them. Where s is unknown the old chain knew o whatever s is, so both sides are known and the same, and the
choosing cell gives that. The split round several late nets has no such reason, so each one is tried with every mix of 0, 1 and unknown
on the nets that can be unknown (known3) before it is made. Logic behind an asynchronous input or a pin stays as it is.
seqeq.py proves the result; OUT.vqm.cuts names, for each net, the nets over which old and new are the same."""
import sys, os, re, collections, heapq, itertools, math, time, pickle, multiprocessing
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL, DIN, LOUT, LC, CONST, local_tt, emit
from late import Late, PIN, SETUP, BLOCK, CARRY_IN, CARRY_BIT, CARRY_OUT
import resplit
def setting(k, d): return type(d)(os.environ.get(k, d))
NEED, SPREAD = setting('NETOPT_SOON_NEED', 2.7), setting('NETOPT_SOON_SPREAD', .3)
ALMS, WORTH, ROUNDS = setting('NETOPT_SOON_ALMS', 120.0), setting('NETOPT_SOON_WORTH', .2), setting('NETOPT_SOON_ROUNDS', 12)
STEP, RISK = setting('NETOPT_SOON_STEP', 16.0), setting('NETOPT_SOON_RISK', .65)
LAST, LEAVES = setting('NETOPT_SOON_LAST', 1), setting('NETOPT_SOON_LEAVES', 11)
CELLS, BACK, NEAR, LEAST = setting('NETOPT_SOON_CELLS', 14), setting('NETOPT_SOON_BACK', 16), setting('NETOPT_SOON_NEAR', .8), setting('NETOPT_SOON_LEAST', .1)
cost = resplit.cost; NEVER = 1e6
VAR = {(i, k): sum(1 << a for a in range(1 << k) if (a >> i) & 1) for k in range(max(8, LEAVES + 1)) for i in range(k)}
def slim(names, t):
    """the function without the inputs that do not matter"""
    names = list(names); i = len(names) - 1
    while i >= 0:
        k = len(names); v = VAR[(i, k)]
        if (t & v) >> (1 << i) == t & ~v:
            t = sum(((t >> ((a & ((1 << i) - 1)) | ((a >> i) << (i + 1)))) & 1) << a for a in range(1 << (k - 1))); del names[i]
        i -= 1
    return tuple(names), t
def put(names, t, m):
    """the function with some of its nets replaced: m[net] is 0, 1 or (net, inverted)"""
    src = [m.get(b, (b, False)) for b in names]; new = sorted({x[0] for x in src if not isinstance(x, int)}); pos = {b: j for j, b in enumerate(new)}; r = 0
    how = [(x, 0, 0) if isinstance(x, int) else (None, pos[x[0]], int(x[1])) for x in src]
    for a in range(1 << len(new)):
        i = 0
        for j, (c, p, v) in enumerate(how): i |= (c if c is not None else ((a >> p) & 1) ^ v) << j
        if (t >> i) & 1: r |= 1 << a
    return slim(new, r)
def wide(t, args, full):
    """the function of table t over functions given as tables of one width"""
    if not args: return full if t & 1 else 0
    k = len(args) - 1; h = 1 << (1 << k); a, b = wide(t % h, args[:k], full), wide(t >> (1 << k), args[:k], full); x = args[k]
    return a if a == b else (b & x) | (a & ~x & full)
def rails(t, args, full):
    """(where the cell of table t can be 0, where it can be 1) for inputs given the same way: known only where all values of its unknown inputs agree"""
    at = [full]                                                    # at[a]: where the inputs can be the values a
    for lo, hi in args: at = [x & lo for x in at] + [x & hi for x in at]
    c0 = c1 = 0
    for a, x in enumerate(at):
        if (t >> a) & 1: c1 |= x
        else: c0 |= x
    return c0, c1
def risk(m):
    """how likely an end with m ns of room fails in a fit, against one with 1 ns"""
    return math.exp((1 - max(m, -1.0)) / RISK) + 25 * max(0.0, -1 - m)
def hexmask(t, k):
    assert k <= 6
    return '%016X' % sum(1 << i for i in range(64) if (t >> (i & ((1 << k) - 1))) & 1)
class Smooth(Late):
    """late.py's estimate with a smooth maximum, over all clocks that are in step: START (hotlist.py) says for each clock, and for the outputs
    of some blocks, how long after the start of a path from the main clock theirs start; what starts at no clock named has no time. It goes
    on through the blocks whose outputs follow their inputs without a clock: an MLAB's read address, a multiplier without registers. Its delays
    are those of the slow corner at 85C, which HOT is made from. At 0C wires are a little faster and cells slower: most of the ends that failed
    in nine fits had 0.1 to 0.3 ns more there, those behind a multiplier 0.3 to 0.47 less (#4332: gpu3d_fpass fog_dt, the front's divider). So
    an end's room is worked out with cold = COLD more for each multiplier on the way"""
    THROUGH = {'cyclonev_mlab_cell': .75, 'cyclonev_mac': 4.2}
    COLD = .4
    def __init__(self, N, START, cold=0.0):
        self.N = N; self.fan = {}; self.thru = {}; self.block = {}; self.via = {}; self.first = set(); born = {}
        for n, c in N.cells.items():
            P, t = c['ports'], c['type']
            if t == LC: continue
            if t == 'dffeas': born[P['q'][0]] = START.get(self.clock(P['clk'][0]), -NEVER) if 'clk' in P else -NEVER; continue
            outs = [(p, x) for p, ss in P.items() if 'dataout' in p or p.startswith('result') for x in ss if x not in CONST]
            if t in self.THROUGH and not (t == 'cyclonev_mac' and any(v not in ('NONE', 'none', '-') for k, v in c['params'].items() if k.endswith('_clock'))):
                pins = {p for p in P if (p == 'portbaddr' if t == 'cyclonev_mlab_cell' else not p.startswith(('result', 'clk', 'aclr', 'ena', 'dft', 'scan', 'chain')))}
                ins = [i for i in (N.res(s)[0] for p in P if p in pins for s in P[p]) if i not in CONST and '_unconnected_wire_' not in i]
                if ins and outs: self.block[n] = [x for p, x in outs]; self.via[n] = pins; self.thru.update((x, (ins, self.THROUGH[t] + (cold if t == 'cyclonev_mac' else 0.0))) for p, x in outs); continue
            ck = [START.get(self.clock(P['clk%d' % k][0]), -NEVER) if 'clk%d' % k in P else None for k in (0, 1)] if t != 'cyclonev_mac' else [max((START.get(self.clock(x), -NEVER) for x in P.get('clk', ()) if N.res(x)[0] not in CONST), default=-NEVER)] * 2
            for p, x in outs:
                k = int('clock1' in (c['params'].get('port_b_data_out_clock'), c['params'].get('port_b_address_clock'))) if p == 'portbdataout' and t == 'cyclonev_ram_block' else 0
                born[x] = BLOCK.get(t, 0.0) + START.get(bus(n) + '~' + p[:5], ck[k] if ck[k] is not None else max((x for x in ck if x is not None), default=-NEVER)); self.first.add(x)
        self.at = born
        for b in list(N.drv) + list(self.thru): self.ready(b)
    def ins(self, x):
        """[(input port, net)] of what drives x; None: a register, a clocked block or a pin"""
        d = self.N.drv.get(x)
        if d is not None: return [(p, self.N.res(s)[0]) for p, ss in self.N.cells[d[0]]['ports'].items() if p not in LOUT for s in ss]
        return [(None, i) for i in self.thru[x][0]] if x in self.thru else None
    def wire(self, b):
        if b in CONST or b in self.first: return 0.0
        n = self.fan.get(b)
        if n is None: n = len(self.N.rd.get(b, ()))
        return .60 if n <= 1 else .85 + .12 * math.log2(n)
    def of(self, b): return self.at.get(b, -NEVER)
    def cell(self, nets):
        return soft([t + PIN[min(k, 6)] for k, t in enumerate(sorted((self.of(b) + self.wire(b) for b in nets if b not in CONST), reverse=True))])
    def ready(self, b0):
        N = self.N; at = self.at; stk = [b0]
        while stk:
            x = stk[-1]
            if x in at: stk.pop(); continue
            ins = self.ins(x)
            if ins is None: at[x] = -NEVER; stk.pop(); continue
            need = [i for p, i in ins if i not in at and (i in N.drv or i in self.thru)]
            if need: stk.extend(need); continue
            d = N.drv.get(x)
            if d is None: at[x] = soft([self.of(i) + self.wire(i) for p, i in ins]) + self.thru[x][1]
            elif N.pure(d[0]): at[x] = self.cell([i for p, i in ins])
            else:
                last = d[1] in ('cout', 'shareout')
                at[x] = soft([self.of(i) + ((CARRY_BIT if last else CARRY_OUT) if p in ('cin', 'sharein') else self.wire(i) + CARRY_IN + (0.0 if last else CARRY_OUT)) for p, i in ins if i not in CONST])
            stk.pop()
def soft(v):
    if not v: return -NEVER
    m = max(v); return m + SPREAD * math.log(sum(math.exp((x - m) / SPREAD) for x in v if x > m - 6 * SPREAD))
def bus(n):
    """the name without the bit"""
    n = n[:-2] if n.endswith('~I') else n; m = re.match(r'(.*(?:ram_block\d+a|lutrama))\d+$', n); return m.group(1) + '*' if m else re.sub(r'\[\d+\]$', '', re.sub(r'~\w+$', '', n))
def ends(L):
    """(bus, or bus~port of a block; clock; [(net, setup, is it a register's d)]; cell) of all registers and blocks"""
    N = L.N
    for n, c in N.cells.items():
        P = c['ports']
        if c['type'] == LC: continue
        if c['type'] == 'dffeas':
            if 'clk' in P: yield bus(P['q'][0]), L.clock(P['clk'][0]), [(N.res(P[p][0])[0], v, p == 'd') for p, v in SETUP.items() if p in P and N.res(P[p][0])[0] not in CONST], n
            continue
        ck = [L.clock(P['clk%d' % k][0]) if 'clk%d' % k in P else None for k in (0, 1)]
        for p, ss in P.items():
            if 'dataout' in p or p.startswith(('clk', 'result')): continue
            k = int(c['params'].get('port_b_address_clock') == 'clock1') if p.startswith('portb') and c['type'] == 'cyclonev_ram_block' else 0
            nets = [(N.res(s)[0], 0.0, False) for s in ss if N.res(s)[0] not in CONST and '_unconnected_wire_' not in s]
            if ck[k] is not None and nets and not (n in L.block and p in L.via[n]): yield bus(n) + '~' + p, ck[k], nets, n
SPARE = 3.0
class Limits(dict):
    """{end: (limit, the least room of the bits seen in the fits)}; free: {bus or port: the latest of its ends that no fit listed}"""
    def __init__(self): self.free = {}
    def of(self, q, name, last, low=0.0):
        """how late the end Q of the bus or port NAME may be before a fit is short of time there; None where the fits say nothing about it.
        LAST is what the estimate says now. An end later than those the fits listed is one of the bits they did not list, which had SPARE ns or more
        left at the time they were placed (free), if the bus has such bits. If not, it got later since, and its limit is the bus's. An end no fit
        listed has SPARE ns more than it needed then, however late it is by now; LOW: at least this much"""
        limit, room = self.get(q, self.get(name, (None, 0))); f = self.free.get(name); f = None if f is None else max(f + SPARE, low)
        if limit is None or q != name and q in self or limit - last >= room - .05: return f if limit is None else limit
        if not self.free: return None                                            # (a list from before there were such lines)
        return limit if f is None else max(limit, f)
def hot(f):
    """HOT.txt: (START for Smooth, {clock whose registers count}, Limits)"""
    START, CK, LIMIT = {}, set(), Limits()
    for l in open(f):
        x = l.split(None, 3)
        if x[0] == 'clock': ck = (x[3].strip(), x[2] == '1'); START[ck] = float(x[1]); CK |= {ck} if x[2] == '0' else set()
        elif x[0] == 'start': START[l.split(None, 2)[2].strip()] = float(x[1])
        elif x[0] == 'free': LIMIT.free[l.split(None, 2)[2].strip()] = float(x[1])
        else: LIMIT[x[3].strip()] = float(x[1]), float(x[0])
    return START, CK, LIMIT
def turn(N, fixed):
    """a cell that only inverts a net b goes where the net itself can be turned round: the cell then does the work of the one that gave b, with its
    output o the other way round, and b's other readers, all of them inputs of logic cells, take o inverted. The sum of the last cell of a chain can be
    turned too (Quartus leaves such an inverter between a divider's last carry and the quotient bit). {o: b}, the cells that changed so"""
    gone = {}; at = []
    for n in sorted(N.lc):
        c = N.cells.get(n)
        if c is None or not N.pure(n): continue
        ins, tt = local_tt(c); src = [N.res(c['ports'][p][0]) for p in ins]; live = {b for b, i in src if b not in CONST}
        if len(live) != 1: continue
        b = live.pop(); val = [tt[sum(((v if x == b else CONST[x]) ^ bool(i)) << k for k, (x, i) in enumerate(src))] for v in (0, 1)]; d = N.drv.get(b); o = c['ports']['combout'][0]
        if val != [1, 0] or o in fixed or b in fixed or d is None or d[0] == n or b in N.asink: continue
        e = N.cells[d[0]]; rest = [r for r in N.rd.get(b, ()) if r[0] != n]
        if not (d[1] == 'combout' and N.pure(d[0]) or d[1] == 'sumout' and not any(N.rd.get(x) or x in N.asink for q in ('cout', 'shareout') for x in e['ports'].get(q, ()))): continue
        if not all(r[0] in N.lc and r[1] in DIN for r in rest): continue
        for r in sorted(rest): N.setin(*r, o, not N.res(N.cells[r[0]]['ports'][r[1]][r[2]])[1])
        for q in [q for q in c['ports'] if q not in LOUT]: N.delin(n, q)
        P = {q: list(ss) for q, ss in e['ports'].items() if q not in LOUT}
        for q in P: N.delin(d[0], q)
        m = int(e['params']['lut_mask'], 16) ^ ((1 << 64) - 1 if d[1] == 'combout' else 0xFFFF)
        c['ports'] = {**P, d[1]: [o]}; c['params'] = {**e['params'], 'lut_mask': '%016X' % m}
        for q, ss in P.items():
            for k, x in enumerate(ss): N.rd[N.res(x)[0]].add((n, q, k))
        for q in LOUT:
            for x in e['ports'].get(q, ()): N.drv.pop(x, None)
        del N.cells[d[0]]; N.lc.discard(d[0]); N.drv[o] = (n, d[1]); gone[o] = b; at.append(n)
    return gone, at
class Soon:
    def __init__(self, pkl, hotfile, fixed=(), may=()):
        self.may = set(may)
        START, CK, LIMIT = hot(hotfile); self.N = N = NL(pkl); self.turned, self.at = turn(N, fixed); self.L = L = Smooth(N, START, Smooth.COLD); self.F = {n: self.fn(n) for n in N.lc if N.pure(n)}; self.fixed = set(fixed); self.have = {}; self.ends = collections.defaultdict(list); there = set()
        for name, ck, nets, n in ends(L):
            if not nets or ck not in CK: continue
            reg = '~' not in name; last = max(self.late(*x) for x in nets); q = N.cells[n]['ports']['q'][0] if reg else name; limit = LIMIT.of(q, name, last)
            if limit is None or name not in LIMIT and q not in LIMIT and last <= LIMIT.free[name] + .05: continue      # no fit was short of time there
            if not reg:                                      # the bits of a memory share its address and controls: one input of one block
                if (name, tuple(nets)) in there: continue
                there.add((name, tuple(nets)))
            for b, v, d in nets:
                off = last - self.late(b, v, d)
                if (b in N.drv or b in L.thru) and off < NEVER / 2: self.ends[b].append((limit - v - (off if reg and off < 2 else 0.0), d))
        self.hot = set(self.ends); self.twin = {}; self.twins = {}
        for n in sorted(self.F): self.keep(n)
    def drop(self, f, o):
        """function f is no longer there on net o"""
        for key in (f, (f[0], f[1] ^ ((1 << (1 << len(f[0]))) - 1))):
            if self.have.get(key, (None,))[0] == o: del self.have[key]
    def late(self, b, v, d): return self.L.of(b) + v + (0.0 if d and b in self.N.drv and self.reads(b) == 1 else self.L.wire(b))
    def reads(self, b): n = self.L.fan.get(b); return len(self.N.rd.get(b, ())) if n is None else n
    def fn(self, n):
        c = self.N.cells[n]; ins, tt = local_tt(c); src = [self.N.res(c['ports'][p][0]) for p in ins]
        t = sum(1 << a for a in range(len(tt)) if tt[a]); m = {}; names = list(range(len(ins)))
        return put(names, t, {j: (int(bool(CONST[b]) ^ bool(i)) if b in CONST else (b, bool(i))) for j, (b, i) in enumerate(src)})
    def keep(self, n):
        nets, t = self.F[n]; o = self.N.cells[n]['ports']['combout'][0]
        if 2 <= len(nets) <= 6: self.have.setdefault((nets, t), (o, False)); self.have.setdefault((nets, t ^ ((1 << (1 << len(nets))) - 1)), (o, True))
    def rooms(self, b):
        """how much later each end that net b goes to straight could still be"""
        L = self.L; t = L.of(b); w = t + L.wire(b); own = b in self.N.drv and self.reads(b) == 1
        return [m - (t if d and own else w) for m, d in self.ends[b]]
    def worth(self, b): return sum(risk(m) for m in self.rooms(b)) if b in self.ends else 0.0
    def total(self): return sum(self.worth(b) for b in self.hot)
    def short(self, m): return sum(x < m for b in self.hot for x in self.rooms(b))
    def tails(self):
        """for each net the longest way on from it, less what leaves the end NEED ns: at + tail > 0 is a path to shorten"""
        N, L, tail = self.N, self.L, {}
        for b0 in list(N.drv):
            stk = [b0]
            while stk:
                b = stk[-1]
                if b in tail: stk.pop(); continue
                rd = [(n, p) for n, p, i in N.rd.get(b, ()) if self.outs(n, p)]; need = [x for n, p in rd for x in self.outs(n, p) if x not in tail]
                if need: stk.extend(need); continue
                t = max(NEED - m for m in self.rooms(b)) - L.of(b) if b in self.hot else -1e9
                for n, p in rd:
                    d = L.wire(b) + L.THROUGH[N.cells[n]['type']] if n in L.block else L.wire(b) + .1 if N.pure(n) else .03 if p in ('cin', 'sharein') else L.wire(b) + CARRY_IN
                    for x in self.outs(n, p): t = max(t, tail[x] + d)
                tail[b] = t; stk.pop()
        return tail
    def outs(self, n, p=None):
        """the nets that follow input p of cell n without a clock"""
        if n in self.N.lc: P = self.N.cells[n]['ports']; return [P[q][0] for q in LOUT if q in P]
        return self.L.block[n] if n in self.L.block and p in self.L.via[n] else []
    def path(self, o):
        """the nets on the longest ways into o through plain cells, and on those not NEAR ns shorter, the nearest first"""
        N, L = self.N, self.L; res = []; todo = [o]; seen = {o}
        while todo and len(res) < BACK:
            d = N.drv.get(todo.pop(0))
            if d is None or d[0] not in self.F or not self.F[d[0]][0]: continue
            t = {x: L.of(x) + L.wire(x) for x in self.F[d[0]][0]}; m = max(t.values())
            for x in sorted(t, key=lambda x: (-t[x], x)):
                if t[x] >= m - NEAR and x not in seen: seen.add(x); res.append(x); todo.append(x)
        return res[:BACK]
    def between(self, o, s):
        """the plain cells on the ways from s to o, each after those it reads; None: too many"""
        N, L = self.N, self.L; dep = {s: True}; res = []; seen = 0; stk = [o]; t = L.of(s)
        while stk:
            b = stk[-1]
            if b in dep: stk.pop(); continue
            d = N.drv.get(b)
            if d is None or d[0] not in self.F or L.of(b) <= t: dep[b] = False; stk.pop(); continue
            nets = self.F[d[0]][0]; need = [x for x in nets if x not in dep]
            if need:
                seen += 1
                if seen > 4 * CELLS: return None
                stk.extend(need); continue
            dep[b] = any(dep[x] for x in nets); stk.pop()
            if dep[b]:
                res.append(d[0])
                if len(res) > CELLS: return None
        return res
    def change(self, o, w):
        """the change w of net o on what is there now: (new cells [(name, nets, table)], nets, table of o's cell, the cells whose place they
        take, the nets those read), or None. w: ('round', s), ('copy', x) or ('move', x, y)"""
        if w[0] == 'round': return self.round(o, w[1])
        if w[0] == 'last': return self.last(o, *w[1])
        N, x = self.N, w[1]; d = N.drv.get(x); h = N.drv[o][0]
        if d is None or d[0] not in self.F or x not in self.F[h][0] or d[0] == h or max(len(self.F[h][0]), len(self.F[d[0]][0])) > 6: return None
        y = '\x00copy' if w[0] == 'copy' else w[2]
        if w[0] == 'copy' and self.reads(x) < 2 or w[0] == 'move' and (y not in N.drv or y in self.F[h][0]): return None
        nets, t = put(*self.F[h], {x: (y, False)})
        return [(y,) + self.F[d[0]]] if w[0] == 'copy' else [], nets, t, [d[0], h], sorted((set(self.F[d[0]][0]) | set(self.F[h][0])) - {x})
    def cone(self, o, leaves):
        """the plain cells between the nets LEAVES and o, each after those it reads; None where another net comes in"""
        N = self.N; res = []; seen = set(leaves); stk = [o]
        while stk:
            b = stk[-1]
            if b in seen: stk.pop(); continue
            d = N.drv.get(b)
            if d is None or d[0] not in self.F or len(res) > 8: return None
            need = [x for x in self.F[d[0]][0] if x not in seen]
            if need:
                if len(stk) > 40: return None
                stk.extend(need); continue
            seen.add(b); res.append(d[0]); stk.pop()
        return res
    def table(self, K, names):
        """the function of K's last cell over the nets NAMES (bit i of the row is names[i])"""
        n = len(names); full = (1 << (1 << n)) - 1; val = {}
        for i, b in enumerate(names): w = 1 << i; m = ((1 << w) - 1) << w; val[b] = resplit.again(m, 2 * w, 1 << n) & full
        for c in K: val[self.N.cells[c]['ports']['combout'][0]] = wide(self.F[c][1], [val[x] for x in self.F[c][0]], full)
        return val[self.N.cells[K[-1]]['ports']['combout'][0]]
    def last(self, o, late, early):
        """o with the nets LATE straight into its cell, and one or two cells that say what the nets EARLY make of them; None where that can't be"""
        K = self.cone(o, late + early); j = len(late)
        if K is None or len(K) < 2 or self.N.drv[o][0] != K[-1]: return None
        t = self.table(K, late + early); m = (1 << (1 << j)) - 1; col = [(t >> (e << j)) & m for e in range(1 << len(early))]; kinds = sorted(set(col)); k = (len(kinds) - 1).bit_length()
        if k > 2 or j + k > 6: return None
        inside = {self.N.cells[n]['ports']['combout'][0] for n in K}; got = None
        for code in ([tuple(range(len(kinds)))] if k < 2 else itertools.permutations(range(4), len(kinds))):
            pos = dict(zip(kinds, code)); order = []; put_in = {}; price = 0.0
            for i in range(k):
                nets, h = slim(early, sum(1 << e for e, c in enumerate(col) if (pos[c] >> i) & 1)); y = '\x01%d' % i
                if len(nets) > 6: break
                if len(nets) < 2: put_in[y] = (nets[0], h == 1) if nets else h & 1; continue
                nets, h = put(nets, h, {}); there = self.have.get((nets, h))
                if there is not None and there[0] not in inside: put_in[y] = there; continue
                order.append(('\x00%03d' % i, nets, h)); put_in[y] = ('\x00%03d' % i, False); price += cost(len(nets))
            else:
                if got is not None and price >= got[0]: continue
                use = [next((c for c in (x, x ^ 1, x ^ 2, x ^ 3) if c in code), None) for x in range(1 << k)]; back = {c: q for q, c in pos.items()}
                nets, top = put(late + tuple('\x01%d' % i for i in range(k)), sum(back[use[x]] << (x << j) for x in range(1 << k)), put_in)
                if 2 <= len(nets) <= 6: got = price, order, nets, top
        if got is None: return None
        used = {b for _, ns, _ in got[1] for b in ns} | set(got[2])
        return [c for c in got[1] if c[0] in got[2]], got[2], got[3], K, sorted(set(late + early) & (used | {b for n in K for b in self.F[n][0]}))
    def known3(self, r):
        """whether the change r of a net can leave it unknown, or at a value, only where the cells there now can, for every mix of 0, 1 and unknown on the nets
        that can be unknown at all"""
        order, nets, t, K, leaves = r; may = [b for b in leaves if b in self.may]; n = 3 ** len(may) << (len(leaves) - len(may))
        if not may: return True
        if n > 400000: return False
        full = (1 << n) - 1; val = {}; w = 1
        for b in leaves:
            u = 3 if b in self.may else 2; one = (1 << w) - 1; per = u * w
            val[b] = tuple(resplit.again(sum(one << (x * w) for x in xs), per, n) & full for xs in ((0, 2) if u == 3 else (0,), (1, 2) if u == 3 else (1,))); w = per
        old = dict(val); o = self.N.cells[K[-1]]['ports']['combout'][0]
        for c in K: old[self.N.cells[c]['ports']['combout'][0]] = rails(self.F[c][1], [old[x] for x in self.F[c][0]], full)
        for y, ns, tt in order: val[y] = rails(tt, [val[x] for x in ns], full)
        for x in nets:                                                       # a cell there already that says what the early nets make
            if x not in val: f = self.F[self.N.drv[x][0]]; val[x] = rails(f[1], [val[b] for b in f[0]], full)
        a, b = rails(t, [val[x] for x in nets], full), old[o]
        return not (a[0] & ~b[0] or a[1] & ~b[1])
    def splits(self, o):
        """the (late nets, early nets) worth a try in front of o: its cell's inputs, then the latest of them in place of what they are made of, and so on"""
        N, L = self.N, self.L; res = []; leaves = list(self.F[N.drv[o][0]][0]); t = lambda b: L.of(b) + L.wire(b)
        for step in range(6):
            at = sorted(leaves, key=lambda b: (-t(b), b))
            if step and L.of(o) - t(at[0]) - PIN[0] > LEAST:
                for j in range(2, min(5, len(at) - 1) + 1):
                    if t(at[j - 1]) < t(at[0]) - 2 * NEAR: break
                    if j == len(at) - 1 or t(at[j]) < t(at[0]) - .25: res.append((tuple(at[:j]), tuple(at[j:])))
            x = next((b for b in at if N.drv.get(b, ('',))[0] in self.F and len(self.F[N.drv[b][0]][0]) > 1 and len(set(leaves) - {b} | set(self.F[N.drv[b][0]][0])) <= LEAVES), None)
            if x is None or t(x) < t(at[0]) - 2 * NEAR: break
            leaves = sorted(set(leaves) - {x} | set(self.F[N.drv[x][0]][0]))
        return res
    def round(self, o, s):
        """o as a choice of s"""
        N = self.N; K = self.between(o, s)
        if K is None or len(K) < 2 or N.drv[o][0] != K[-1]: return None
        loc = {}; cells = {}; val = []; inside = {N.cells[n]['ports']['combout'][0] for n in K}
        for v in (0, 1):
            m = {s: v}
            for n in K:
                nets, t = put(*self.F[n], m); x = N.cells[n]['ports']['combout'][0]
                if not nets: m[x] = t & 1; continue
                if len(nets) == 1: m[x] = (nets[0], t == 1); continue
                if len(nets) > 6: return None
                h = self.have.get((nets, t))
                if h is not None and h[0] not in inside: m[x] = h; continue
                key = (nets, t); inv = (nets, t ^ ((1 << (1 << len(nets))) - 1))
                if key in loc: m[x] = (loc[key], False)
                elif inv in loc: m[x] = (loc[inv], True)
                else: y = '\x00%03d' % len(cells); loc[key] = y; cells[y] = key; m[x] = (y, False)
            val.append(m[o])
        top = put((o, '\x01', '\x02'), 0b11001010 if False else sum(1 << a for a in range(8) if ((a >> 2) & 1 if a & 1 else (a >> 1) & 1)), {o: (s, False), '\x01': val[0], '\x02': val[1]})
        # a cell with one reader goes into it where that reads six nets or fewer, the latest first
        cells['o'] = top
        while True:
            use = collections.Counter(b for nets, t in cells.values() for b in nets); live = {'o'}; stk = ['o']
            while stk:
                for b in cells[stk.pop()][0]:
                    if b in cells and b not in live: live.add(b); stk.append(b)
            if len(live) < len(cells): cells = {y: c for y, c in cells.items() if y in live}; continue
            best = None
            for y, (nets, t) in cells.items():
                for x in nets:
                    if x not in cells or use[x] != 1: continue
                    un = (set(nets) - {x}) | set(cells[x][0])
                    if len(un) <= 6 and (best is None or (y == 'o', -len(un), x) > best[0]): best = ((y == 'o', -len(un), x), y, x)
            if best is None: break
            _, y, x = best; nets, t = cells[y]; xn, xt = cells.pop(x); un = sorted((set(nets) - {x}) | set(xn)); r = 0
            for a in range(1 << len(un)):
                e = {b: (a >> j) & 1 for j, b in enumerate(un)}; e[x] = (xt >> sum(e[b] << j for j, b in enumerate(xn))) & 1
                r |= ((t >> sum(e[b] << j for j, b in enumerate(nets))) & 1) << a
            cells[y] = slim(un, r)
        nets, t = cells.pop('o'); order = []; done = set()
        def visit(y):
            if y in done: return
            done.add(y)
            for b in cells[y][0]:
                if b in cells: visit(b)
            order.append((y,) + cells[y])
        for b in nets:
            if b in cells: visit(b)
        return order, nets, t, K, sorted({b for n in K for b in self.F[n][0]} - inside)
    def gone(self, o, K, used):
        """the cells of K nothing reads once o's cell does not"""
        N = self.N; dead = set()
        for n in reversed(K[:-1]):
            x = N.cells[n]['ports']['combout'][0]
            if x not in N.asink and x not in used and all(r[0] in dead or r[0] == K[-1] for r in N.rd.get(x, ())): dead.add(n)
        return dead
    def price(self, r, dead):
        order, nets, t, K, leaves = r
        return sum(cost(len(ns)) for _, ns, _ in order) + (cost(len(nets)) if len(nets) > 1 else 0.0) - sum(cost(len(self.F[n][0])) for n in dead | {K[-1]})
    def trial(self, r):
        """puts r's times into the estimate, those of all it touches too: (worth, price, when o is ready, {new net: time}, the log to undo it)"""
        order, nets, t, K, leaves = r; N, L = self.N, self.L; at = L.at; o = N.cells[K[-1]]['ports']['combout'][0]
        dead = self.gone(o, K, {b for _, ns, _ in order for b in ns} | set(nets)); off = dead | {K[-1]}; reads = collections.Counter(b for _, ns, _ in order for b in ns); reads.update(nets)
        fan = {}; tm = {}; log = {}; loss = 0.0
        for b in set(reads) | {x for n in off for x in self.F[n][0]}:
            if b not in N.drv and b not in at: continue
            old = N.rd.get(b, ()); n = sum(1 for q in old if q[0] not in off) + reads[b]
            if n != len(old): fan[b] = n
        for b in fan: loss -= self.worth(b)
        loss -= self.worth(o) if o not in fan else 0.0; L.fan = fan
        def there(b): return tm[b] + (.60 if reads[b] <= 1 else .85 + .12 * math.log2(reads[b])) if b in tm else L.of(b) + L.wire(b)
        cell = lambda ns: soft([x + PIN[min(k, 6)] for k, x in enumerate(sorted(map(there, ns), reverse=True))])
        for y, ns, _ in order: tm[y] = cell(ns)
        log[o] = at[o]; at[o] = a = cell(nets); loss += self.worth(o) if o not in fan else 0.0
        for b in fan: loss += self.worth(b)
        stk = [o] + list(fan)
        while stk:
            b = stk.pop()
            for n, p, i in N.rd.get(b, ()):
                if n in off: continue
                for x in self.outs(n, p):
                    old = at.pop(x); at[x] = old; w = self.worth(x); del at[x]; L.ready(x)
                    if abs(at[x] - old) < 5e-3: at[x] = old; continue
                    log.setdefault(x, old); loss += self.worth(x) - w; stk.append(x)
        return -loss, self.price(r, dead), a, tm, log
    def undo(self, log): self.L.at.update(log); self.L.fan = {}
    def best(self, o):
        """the changes of net o worth looking at: [(worth for each ALM, w)]"""
        res = []; N, L = self.N, self.L; d = N.drv[o][0]
        if o in self.fixed or d not in self.F: return res
        t = {x: L.of(x) + L.wire(x) for x in self.F[d][0]}; m = max(t.values(), default=0.0); W = [('round', s) for s in self.path(o)] + ([('last', x) for x in self.splits(o)] if LAST else [])
        for x in sorted(t):
            if t[x] >= m - NEAR: W += [('copy', x)] + [('move', x, y) for y in self.twins.get(self.twin.get(x, x), ()) if y != x]
        for w in W:
            r = self.change(o, w)
            if r is None: continue
            was = L.at[o]; won, price, a, tm, log = self.trial(r); self.undo(log)
            if a < was - (LEAST if price > 0 else .02) and won > 0: res.append((won / max(price, .25), w))
        return sorted(res, reverse=True)[:6]
_G = None
def _best(o): return o, _G.best(o)
def main(argv):
    global _G
    t0 = time.time(); may, fixed = resplit.unknowns(argv[1], argv[4], argv[5]) if argv[4] != '-' else ((), ()); G = Soon(argv[1], argv[6], fixed, may); N, L = G.N, G.L; st = collections.Counter(); n0 = len(N.lc) + len(G.at); cuts = {}; made = {}; kinds = {'split': [], 'new': [], 'turned': G.at}; idx = 0; spent = 0.0; way = []
    first = G.total(); short = [G.short(m) for m in (1, 1.5, 2, 2.7)]
    print('%d nets at %d inputs named, %s of them with less than 1, 1.5, 2, 2.7 ns; risk %.1f; the logic of %d nets stays; %.0fs' % (len(G.hot), sum(map(len, G.ends.values())), short, first, len(G.fixed & set(N.drv)), time.time() - t0)); sys.stdout.flush()
    def over(o, K, nets):
        """o is now made of nets in place of its cells K: puts down over which nets of IN.pkl o, and each net built on o where o is new, is the
        same in both, and gives them (the nets inside K are none of them: what they are made of is)"""
        inside = {N.cells[n]['ports']['combout'][0] for n in K} - {o}; new = set().union(*(made[b] if b in made else {b} for b in nets), *(made[x] if x in made else cuts.get(x, ()) for x in inside)) - inside; new = {G.turned.get(x, x) for x in new}
        stk = [o]; seen = {o}
        while stk:
            b = stk.pop(); T = made if b in made else cuts; T[b] = (T.get(b, set()) | new) - inside - {b}
            if b in made:
                for n, p, i in N.rd.get(b, ()):
                    for x in G.outs(n) if n in N.lc else ():
                        if (x in made or x in cuts) and x not in seen: seen.add(x); stk.append(x)
        return new - {o}
    for rnd in range(ROUNDS):
        L.at = {b: t for b, t in L.at.items() if b not in N.drv and b not in L.thru}
        for b in list(N.drv) + list(L.thru): L.ready(b)
        tail = G.tails(); todo = sorted(b for b in N.drv if N.drv[b][0] in G.F and L.of(b) + tail[b] > 0); _G = G; before = left = G.total(); got = 0; there = set(N.drv)
        with multiprocessing.get_context('fork').Pool(int(os.environ.get('NETOPT_WORKERS', '4'))) as pool: heap = [(-ratio, o, w) for o, r in pool.imap(_best, todo, chunksize=8) for ratio, w in r]
        seen = len(heap); heapq.heapify(heap); heads = set(); bar = max(WORTH, -heap[0][0] / STEP) if heap else 0
        while heap and -heap[0][0] >= bar:
            _, o, w = heapq.heappop(heap)
            if o in heads or o not in N.drv or any(b in there and b not in N.drv for b in w[1:]): continue
            r = G.change(o, w)                                   # again, on what is there now
            if r is None: continue
            if w[0] == 'last' and not G.known3(r): st['refused: unknown where it was not'] += 1; continue
            order, nets, t, K, leaves = r; was = L.at[o]; won, price, a, tm, log = G.trial(r); ratio = won / max(price, .25)
            if a > was - (LEAST if price > 0 else .02) or spent + price > ALMS or ratio < bar: G.undo(log); continue
            if heap and ratio < -heap[0][0] * .95: G.undo(log); heapq.heappush(heap, (-ratio, o, w)); continue
            path = K[-1].rsplit('|', 1)[0] if '|' in K[-1] else ''; name = {}; new = over(o, K, set(leaves) | set(w[2:]))
            for y, ns, tt in order:
                while True:
                    net = (path + '|' if path else '') + 'netopt_e%d' % idx; inst = net + '_I'; idx += 1
                    if inst not in N.cells and net not in N.drv and net not in N.alias and not N.rd.get(net): break
                name[y] = net; ns2 = [name.get(b, b) for b in ns]; made[net] = set(new)
                N.cells[inst] = {'type': LC, 'ports': {**{p: [b] for p, b in zip(DIN, ns2)}, 'combout': [net]}, 'params': {'shared_arith': 'off', 'extended_lut': 'off', 'lut_mask': hexmask(tt, len(ns2))}}
                N.lc.add(inst); N.drv[net] = (inst, 'combout'); L.at[net] = tm[y]; kinds['new'].append(inst); st['new cells'] += 1
                for p, b in zip(DIN, ns2): N.rd[b].add((inst, p, 0))
                G.F[inst] = put(ns2, tt, {}); G.keep(inst)
            h = K[-1]; c = N.cells[h]; f = G.F[h]; lost = [N.delin(h, p) for p in DIN if p in c['ports']]; ns2 = [name.get(b, b) for b in nets]; G.drop(f, o)
            for p, b in zip(DIN, ns2): N.rd[b].add((h, p, 0))
            c['ports'] = {**{p: [b] for p, b in zip(DIN, ns2)}, 'combout': [o]}; c['params'].update(lut_mask=hexmask(t, len(ns2)), extended_lut='off'); G.F[h] = put(ns2, t, {}); G.keep(h)
            was = {n: N.cells[n]['ports'].get('combout', [None])[0] for n in N.lc}; N.sweep([b for b in lost if b not in ns2]); L.fan = {}
            for n in was.keys() - N.lc:
                f = G.F.pop(n, None)
                if f is not None: G.drop(f, was[n])
            if w[0] == 'copy': g = G.twin.setdefault(w[1], w[1]); G.twin[name[order[0][0]]] = g; G.twins.setdefault(g, [g]).append(name[order[0][0]])
            heads.add(o); kinds['split'].append(h); spent += price; got += 1; st[w[0]] += 1; left -= won; way.append((spent, left))
        print('round %d: %d nets on long paths, %d of %d changes made; risk %.1f -> %.1f, %.1f ALMs so far; %.0fs' % (rnd + 1, len(todo), got, seen, before, G.total(), spent, time.time() - t0)); sys.stdout.flush()
        if got == 0: break
    print('risk by ALMs spent: ' + ', '.join('%d: %.0f' % (a, min([first] + [r for x, r in way if x <= a])) for a in range(0, int(spent) + 20, 20))); N.loopcheck(); print(emit(N, argv[1], argv[2], argv[3])); kinds = {k: sorted(set(v) & set(N.cells)) for k, v in kinds.items()}
    pickle.dump(kinds, open(argv[3] + '.kinds', 'wb')); pickle.dump({o: sorted(cuts[o]) for o in sorted(cuts) if o in N.drv}, open(argv[3] + '.cuts', 'wb'))
    print('late nets round the logic: %d nets turned round, their inverters gone; %d nets ready sooner (%d times round logic, %d times several late nets straight in, %d copies of a late cell, %d readers moved to a copy), %d new cells, %.0f ALMs more by the prices; inputs with less than 1, 1.5, 2, 2.7 ns %s -> %s, risk %.1f -> %.1f; logic cells %d -> %d; %d splits left out as they could be unknown where the old cells were not'
          % (len(G.at), sum(o in N.drv for o in cuts), st['round'], st['last'], st['copy'], st['move'], st['new cells'], spent, short, [G.short(m) for m in (1, 1.5, 2, 2.7)], first, G.total(), n0, len(N.lc), st['refused: unknown where it was not']))
if __name__ == '__main__': main(sys.argv)
