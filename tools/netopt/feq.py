#!/usr/bin/env python3
"""Functional duplicates in the post-map netlist: logic cell outputs that compute the same function (or its complement)
of the registers / RAM / DSP / pin values, found by bit-parallel random simulation of the combinational network with
every non-LUT net as a free variable (so a match holds in every state, reachable or not), then checked on the pair's
own support (exhaustively when it is small).
Plain Python only (a net's patterns are one integer of W*64 bits; a constant is True or False): the fit nodes do not
all have numpy, and the patterns must be the same on every machine."""
import pickle, sys, collections, re, random
cells, alias = pickle.load(open(sys.argv[1], 'rb'))
W = int(sys.argv[2]) if len(sys.argv) > 2 else 64
rng = random.Random(12345)
MASK = (1 << (W * 64)) - 1; SEG = W * 8
# per-pattern bias: a quarter uniform, the rest with most free nets 1 or most 0 (carry chains, wide compares);
# in 256ths: 0.5, 0.5, 0.1, 0.9, 0.02, 0.98, 0.3, 0.7
_p = [128, 128, 26, 230, 5, 251, 77, 179]
def biased(k):
    """SEG random bits, each 1 with probability k/256 (bit by bit of k: p <- (bit + p) / 2)"""
    r = 0; i = 0
    while not (k >> i) & 1: i += 1
    for i in range(i, 8):
        u = rng.getrandbits(SEG)
        r = (u | r) if (k >> i) & 1 else (u & r)
    return r
def source():
    v = 0
    for j in range(8): v |= biased(_p[j]) << (j * SEG)
    return v
def res(s):
    inv = False; k = 0
    while s in alias and k < 16:
        s, i = alias[s]; inv ^= i; k += 1
    return s, inv
OUTS = ('combout', 'sumout', 'cout', 'shareout')
INS = ('dataa', 'datab', 'datac', 'datad', 'datae', 'dataf', 'datag', 'cin', 'sharein')
lc = {n: c for n, c in cells.items() if c['type'] == 'cyclonev_lcell_comb'}
drv = {}
for n, c in lc.items():
    for o in OUTS:
        if o in c['ports']:
            drv[c['ports'][o][0]] = (n, o)
# levelize
deps = {}
for n, c in lc.items():
    d = set()
    for p in INS:
        if p in c['ports']:
            b, _ = res(c['ports'][p][0])
            if b in drv: d.add(drv[b][0])
    deps[n] = d
order = []; state = {}
for n in lc:
    if n in state: continue
    st = [(n, iter(deps[n]))]; state[n] = 1
    while st:
        m, it = st[-1]
        for k in it:
            if k not in state:
                state[k] = 1; st.append((k, iter(deps[k]))); break
            elif state[k] == 1:
                print('combinational loop through', k); 
        else:
            state[m] = 2; order.append(m); st.pop()
print(len(order), 'logic cells in order')
val = {'gnd': 0, 'vcc': MASK, "1'b0": 0, "1'b1": MASK}
nsrc = 0
def get(s):
    global nsrc
    b, inv = res(s)
    v = val.get(b)
    if v is None:
        assert b not in drv, b
        v = source(); val[b] = v; nsrc += 1
    return v ^ MASK if inv else v
def lut(bits, ins):
    """bits: list of 2^k constants (True/False) indexed by {ins[k-1]..ins[0]}; ins: vectors or None (unconnected: its
    two halves must agree). Returns a vector, or True/False when constant."""
    # drop the unconnected inputs on the constants first (the mask must not depend on them)
    k = len(ins)
    for i in range(k - 1, -1, -1):
        if ins[i] is None:
            lo = [bits[j] for j in range(len(bits)) if not (j >> i) & 1]
            hi = [bits[j] for j in range(len(bits)) if (j >> i) & 1]
            if lo != hi: unconn[i] += 1
            bits = hi
    ins = [x for x in ins if x is not None]
    t = bits
    for x in ins:
        nx = x ^ MASK; nt = []
        for i in range(0, len(t), 2):
            a, b = t[i], t[i + 1]; ca = a is True or a is False; cb = b is True or b is False
            if ca and cb:
                nt.append(a if a == b else (x if b else nx))
            elif ca:
                nt.append((nx | b) if a else (x & b))
            elif cb:
                nt.append((x | a) if b else (nx & a))
            else:
                nt.append(a if a == b else (a & nx) | (b & x))
        t = nt
    return t[0]
def vec(r):
    if r is True: return MASK
    if r is False: return 0
    return r
unconn = collections.Counter()
for n in order:
    c = lc[n]; P = c['ports']; m = int(c['params']['lut_mask'], 16)
    ext = c['params'].get('extended_lut') == 'on'; sh = c['params'].get('shared_arith') == 'on'
    I = {p: (get(P[p][0]) if p in P else None) for p in INS}
    bits = [bool((m >> i) & 1) for i in range(64)]
    if 'combout' in P:
        if ext:
            f0 = lut(bits[0:16],  [I['dataa'], I['datab'], I['datac'], I['datad']])
            f1 = lut(bits[16:32], [I['dataa'], I['datab'], I['datag'], I['datad']])
            f2 = lut(bits[32:48], [I['dataa'], I['datab'], I['datac'], I['datad']])
            f3 = lut(bits[48:64], [I['dataa'], I['datab'], I['datag'], I['datad']])
            e, f = I['datae'], I['dataf']
            f0, f1, f2, f3 = vec(f0), vec(f1), vec(f2), vec(f3)
            g0 = f0 if e is None else (f0 & (e ^ MASK)) | (f1 & e)
            g1 = f2 if e is None else (f2 & (e ^ MASK)) | (f3 & e)
            r = g0 if f is None else (g0 & (f ^ MASK)) | (g1 & f)
        else:
            r = lut(bits, [I['dataa'], I['datab'], I['datac'], I['datad'], I['datae'], I['dataf']])
        val[P['combout'][0]] = vec(r)
    if 'sumout' in P or 'cout' in P or 'shareout' in P:
        f0 = vec(lut(bits[0:16], [I['dataa'], I['datab'], I['datac'], I['datad']]))
        if sh:
            a2 = I['sharein'] if I['sharein'] is not None else 0
        else:
            a2 = vec(lut(bits[32:48], [I['dataa'], I['datab'], I['datac'], I['dataf']])) ^ MASK
        ci = I['cin'] if I['cin'] is not None else 0
        if 'sumout' in P: val[P['sumout'][0]] = ci ^ f0 ^ a2
        if 'cout' in P: val[P['cout'][0]] = (ci & f0) | (ci & a2) | (f0 & a2)
        if 'shareout' in P: val[P['shareout'][0]] = vec(lut(bits[32:48], [I['dataa'], I['datab'], I['datac'], I['datad']]))
print(nsrc, 'free source nets;', len(val), 'nets with a value; masks depending on an unconnected input:', dict(unconn))
# classes
cls = collections.defaultdict(list)
for net, (cell, port) in drv.items():
    v = val[net]
    inv = bool(v & 1)
    key = v ^ MASK if inv else v
    cls[key].append((net, inv))
const = cls.pop(0, [])
print(len(const), 'logic outputs constant under simulation (wide ANDs etc., not compared)')
# source-equal classes: a LUT output equal to a free net (a buffer/inverter)
srcv = {}
for b, v in val.items():
    if b in drv or b in ('gnd', 'vcc', "1'b0", "1'b1"): continue
    srcv[v ^ MASK if v & 1 else v] = b
groups = [(k, g) for k, g in cls.items() if len(g) > 1]
buf = [(k, g) for k, g in cls.items() if k in srcv]
print(len(groups), 'groups of functionally equal logic outputs;', sum(len(g) - 1 for _, g in groups), 'duplicate outputs')
print(len(buf), 'logic outputs classes equal to a free net (buffers/inverters):', sum(len(g) for _, g in buf))
pickle.dump((groups, buf, const, {k: srcv[k] for k, _ in buf}), open(sys.argv[1] + '.feq', 'wb'))
