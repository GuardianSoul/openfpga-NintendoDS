#!/usr/bin/env python3
"""prog2.py [check [N [SEED]] | same]: the rows of gpu3d_gxcull1's control ROM with FAST (GX_CUF): prog.py's two programs behind a third, short one.
Without an argument it writes them into rtl/gpu3d/gpu3d_gxcull.sv (gpu3d_gxc_rom2, between the marks); "check" and "same" as prog.py's.

The third program starts every polygon and takes 19 clocks (prog.py's 29): it keeps each normal whole, as one word of 27 bits (V takes FL, the sum's
bits 26:0), so the dot is three products, not six, and no normal is taken twice. Row 18 is its last when all three normals fit in 27 bits, signed (and no
vertex is big); the dot runs in the next polygon's rows 0..6 and the verdict is there at 7. If one does not fit, it goes on at row 8 instead (nx | 8): prog.py's
short program from its products on, whose words d0, d2 and v1 are still in O, 25 clocks more, then prog.py's own ways. The next polygon then begins with
the head whose rows 0..6 hold prog.py's end.
Rows: 0..7 the head after a fast polygon, 8..27 the slow way's products, 32..36 and 40.. prog.py's TAIL and LONG, then the head after a slow one, the rest."""
import os, random, sys

TAIL, LONG, HALF = 32, 40, 32                               # the short program's rows from 24 on, the long program's
VM = {'HOLD': 0, 'CLR': 1, 'S': 2, 'HI': 3, 'LO': 4, 'SX': 5, 'FL': 6}
FIELDS = [('rr', 6), ('wr', 6), ('pv', 2), ('pc', 2), ('hi', 1), ('inv', 1), ('vm', 3), ('ea', 1), ('ep', 1), ('ld', 1), ('ng', 1),
          ('cl', 1), ('zt', 1), ('gv', 1), ('f0', 1), ('br', 1), ('bn', 1), ('last', 1), ('nx', 8)]
WIDTH = sum(w for _, w in FIELDS)
X, Y, W, NONE = 0, 1, 3, 2
V2, V0, V1 = 0, 1, 2
ONE = 31                                                    # the row that holds 1 (in both halves, never written)
JUNK = 30


def row(**k):
    r = {n: 0 for n, _ in FIELDS}
    r.update(pc=NONE, vs='CLR', wr=JUNK, rr=ONE)
    r.update(k)
    return r


def short(first):
    """the short program, t 0..28; its rows 21-25 also make the high parts of one component for the long one"""
    P = [row() for _ in range(29)]
    for t in range(9): P[t].update(pv=(V1, V0, V2)[t % 3], pc=(W, Y, X)[t // 3])
    for t in range(1, 28): P[t]['wr'] = t if t <= 9 or t in (12, 13, 16, 17, 20, 21, 27) else JUNK
    for t in (2, 3, 5, 6, 8, 9, 28): P[t]['inv'] = 1
    for t in (1, 4, 7): P[t]['vs'] = 'S'
    for t in (2, 5, 8): P[t]['vs'] = 'HOLD'
    for t in (11, 15, 19): P[t]['vs'] = 'LO'
    for t in (12, 16, 20, 26): P[t]['vs'] = 'HI'
    P[27]['vs'] = 'LO'
    rr = {0: HALF + 13, 1: HALF + 27, 2: ONE, 3: ONE, 4: 3, 5: 3, 6: 5, 7: 6, 8: 2, 9: 2, 10: 9, 11: 8, 12: 3, 13: 3, 14: 6, 15: 5, 16: 9, 17: 9, 18: 7, 19: 12,
          20: 4, 21: 16, 22: 1, 23: 20, 24: 20, 25: 21, 26: 4, 27: 17, 28: 7}
    for t, r in rr.items(): P[t]['rr'] = r
    for t in (0, 2, 4, 7, 9, 10, 12, 16, 19, 21, 23, 27): P[t]['ea'] = 1
    for t in (0, 2, 4, 5, 8, 10, 12, 14, 16, 18, 21, 23, 25, 27): P[t]['ep'] = 1
    for t in (8, 12, 16, 21, 27): P[t]['ld'] = 1
    for t in (5, 10, 14, 18): P[t]['ng'] = 1
    for t in (20, 22, 24): P[t]['cl'] = 1
    P[28].update(zt=1, last=1)
    P[0]['f0'] = 1; P[6]['gv'] = 1
    highs(P, 21, first, {('a1', first): 22, ('e1', first): 24, ('f1', first): 25})
    return P


def highs(P, u, c, at):
    """component c's high parts: V clear at the end of row u, then a1 = v1 (S, kept), -a1, e1 = v0 - a1, f1 = v2 - a1"""
    get = lambda t: P.setdefault(t, row()) if isinstance(P, dict) else P[t]
    get(u).update(pv=V1, pc=c, vs='CLR')
    get(u + 1).update(hi=1, vs='S', wr=at[('a1', c)])
    get(u + 2).update(inv=1, vs='S', pv=V0, pc=c)
    get(u + 3).update(hi=1, vs='HOLD', wr=at[('e1', c)], pv=V2, pc=c)
    get(u + 4).update(hi=1, wr=at[('f1', c)])
    return {('a1', c): u + 1, ('e1', c): u + 3, ('f1', c): u + 4}


CN = {X: 'x', Y: 'y', W: 'w'}
NORMAL = {X: (Y, W), Y: (W, X), W: (X, Y)}                  # N_c = e_a f_b - e_b f_a


def columns(order1, order2, oD):
    """the long program's sums after D0, in order: (name, [(sign, operand, operand)], what is taken of the sum)"""
    c = []
    for n in order1:
        a, b = NORMAL[n]
        c.append((('C1', n), [(1, ('k0', n), '1'), (1, ('e1', a), ('f0', b)), (1, ('e0', a), ('f1', b)), (-1, ('e1', b), ('f0', a)), (-1, ('e0', b), ('f1', a))],
                  [('LO', ('n1', n)), ('HI', ('k1', n))]))
    for n in order2:
        a, b = NORMAL[n]
        c.append((('C2', n), [(1, ('k1', n), '1'), (1, ('e1', a), ('f1', b)), (-1, ('e1', b), ('f1', a))], [('SX', ('n2', n))]))
    c.append((('D1',), [(1, ('d', 0), '1')] + [p for n in (X, Y, W) for p in ((1, ('a0', n), ('n1', n)), (1, ('a1', n), ('n0', n)))], [('HI', ('d', 1)), ('LO', None)]))
    c.append((('D2',), [(1, ('d', 1), '1')] + [p for n in (X, Y, W) for p in ((1, ('a0', n), ('n2', n)), (1, ('a1', n), ('n1', n)))], [('HI', ('d', 2)), ('LO', None)]))
    return c


def long_(b=23, first=W, second=Y, third=X, order1=(X, Y, W), order2=(X, Y, W), oD=(W, Y, X), beam=400):
    """a schedule of the long program from row b + 1 of the short one on. Returns (length, rows by clock, the rows of O)"""
    at = {}
    for i, c in enumerate((W, Y, X)): at[('a0', c)], at[('e0', c)], at[('f0', c)] = 3 * i + 1, 3 * i + 2, 3 * i + 3
    for i, c in enumerate((X, Y, W)): at[('n0', c)], at[('k0', c)] = 12 + 4 * i, 13 + 4 * i
    at[('a1', first)], at[('e1', first)], at[('f1', first)] = 22, 24, 25
    free = iter(HALF + r for r in range(2, 30))
    for c in (second, third): at[('a1', c)], at[('e1', c)], at[('f1', c)] = next(free), next(free), next(free)
    for c in (X, Y, W): at[('n1', c)], at[('k1', c)] = next(free), next(free)
    for c in oD[:2]: at[('n2', c)] = next(free)
    at[('n2', oD[2])] = 13                                  # (where the common end reads X.hi)
    at[('d', 0)], at[('d', 2)], at[('d', 1)], at['1'] = 27, 27, next(free), ONE
    # the clock an operand is written at: readable from the next one on
    w0 = {k: 0 for k in at}
    for c in (X, Y, W): w0[('n1', c)] = w0[('k1', c)] = w0[('n2', c)] = None
    w0[('d', 0)] = 27; w0[('d', 1)] = w0[('d', 2)] = None
    w0.update({('a1', first): 22, ('e1', first): 24, ('f1', first): 25})
    w0.update({('a1', second): 29, ('e1', second): 31, ('f1', second): 32, ('a1', third): 33, ('e1', third): 35, ('f1', third): 36})
    for i, c in enumerate((X, Y, W)): w0[('n0', c)], w0[('k0', c)] = 12 + 4 * i, 13 + 4 * i
    cols = columns(order1, order2, oD)
    # beam search: a state is (last product's clock, A, B, which products of the column are left, written, the log of loads and products)
    vfree = 36                                              # V and S are the high parts' up to here: a sum's end is taken from the end of 36 on
    states = [(25, ('a0', W), ('n0', W), w0, ())]
    for ci, (name, prods, takes) in enumerate(cols):
        gap = 2 if ci == 0 else len(cols[ci - 1][2])        # clocks from a sum's last product to the next one's first
        cur = [(p, A, B, frozenset(range(len(prods))), wr, log) for p, A, B, wr, log in states]
        for k in range(len(prods)):
            new = {}
            for p, A, B, left, wr, log in cur:
                for i in left:
                    sg, x, y = prods[i]
                    if k == 0 and sg < 0: continue
                    if wr[x] is None or wr[y] is None: continue
                    first_p = p + (gap if k == 0 else 1)
                    for xa in (True, False):                # x in A, or in B
                        na, nb = (x, y) if xa else (y, x)
                        need = [(r, s) for r, s, now in (('A', na, A), ('B', nb, B)) if s != now]
                        for order in ([need] if len(need) < 2 else [need, need[::-1]]):
                            e, loads = p - 1, []
                            for r, s in order:
                                e = max(e + 1, wr[s] + 2); loads.append((e, r, s))
                            q = max(first_p, e + 1)
                            key = (q, na, nb, left - {i})
                            if key not in new or len(log) < len(new[key][5]):
                                new[key] = (q, na, nb, left - {i}, wr, log + ((loads, q, sg, k == 0, na, nb),))
            cur = sorted(new.values(), key=lambda s: s[0])[:beam]
            if not cur: return None
        states, seen = [], {}
        for p, A, B, _, wr, log in cur:
            p1 = max(p + 1, vfree if ci == 0 else 0)        # (V's first load)
            wr = dict(wr)
            for j, (how, sym) in enumerate(takes):
                if sym is not None: wr[sym] = p1 + j + 1
            if ci == 0 and p1 != p + 1: p = p1 - 1          # (the sum has to stay: the next product waits)
            if (p, A, B) in seen: continue
            seen[p, A, B] = 1
            states.append((p, A, B, wr, log + (('end', p, name),)))
    # D3 as the short program's end: at q + 2, then the last row q + 3 and rows 0..5
    best = None
    for p, A, B, wr, log in states:
        a, bb, c = oD
        for order in ((('A', ('a1', a)), ('B', ('n2', a))), (('B', ('n2', a)), ('A', ('a1', a)))):
            q = p
            if any(wr[s] + 2 > e for e, s in ((q, order[0][1]), (q + 1, order[1][1]), (q + 2, ('a1', bb)), (q + 3, ('n2', bb)))) or wr[('n2', c)] + 2 > q + 4: continue
            if best is None or q + 3 < best[0]: best = (q + 3, log, order, wr)
    if best is None: return None
    end, log, order, wr = best
    return end, log, order, wr, at, cols, (first, second, third), oD, b


def rows_long(S):
    end, log, order, wr, at, cols, (first, second, third), oD, b = S
    P = {t: row() for t in range(b + 1, end + 1)}
    sh = short(first)
    for t in range(b + 1, 29):                              # what the short program still does up to L's end: V, S and P's side, and L's last product
        for k in ('wr', 'pv', 'pc', 'hi', 'inv', 'vs'): P[t][k] = sh[t][k]
    P[25].update(ep=1)
    P[24].update(ea=0)                                      # (B, N0 of w, was read at 23)
    P[28].update(zt=1)
    highs(P, 28, second, at); highs(P, 32, third, at)
    P[28].update(inv=1)
    take = {}
    loads = {}                                              # the end of clock e: register, operand
    q = 25
    for x in log:
        if x[0] == 'end':
            _, p, name = x
            tk = [c[2] for c in cols if c[0] == name][0]
            for j, (how, sym) in enumerate(tk):
                P[p + 1 + j]['vs'] = how
                n = P[p + 2 + j]
                assert n['pc'] == NONE or P[p + 1 + j]['pc'] == NONE, (p, name)
                P[p + 1 + j].update(pc=NONE)
                if sym is not None: n.update(wr=at[sym], inv=0, hi=0)
                else: n.update(zt=1, inv=1, hi=0)
        else:
            ld, q, sg, fst, A, B = x
            P[q].update(ep=1, ld=int(fst), ng=int(sg < 0))
            sw = any(s == ('n0', X) for _, _, s in ld)      # (X's low part is the word as the fast program took it: read into B, bits 26:25 cleared)
            assert not sw or len(ld) == 2
            for e, r, s in ld:
                assert e not in loads; loads[e] = (r if not sw else 'B' if s == ('n0', X) else 'A', s)
                if s == ('n0', X): P[e]['cl'] = 1
    q = end - 3
    a, bb, c = oD
    P[q + 2].update(ep=1, ld=1)
    for e, (r, s) in zip((q, q + 1, q + 2, q + 3), order + (('A', ('a1', bb)), ('B', ('n2', bb)))):
        assert e not in loads, e; loads[e] = (r, s)
    P[end].update(rr=at[('a1', c)], last=1)                 # (A, at the end of the next row 0)
    now = {'A': ('a0', W), 'B': ('n0', W)}; lastr = 'B'
    for e in range(b + 2, end + 1):                         # (the end of b + 1 loads what the short program's row b read)
        r, s = loads.get(e, (lastr, now[lastr]))
        P[e]['ea'] = int(r == 'A'); P[e - 1]['rr'] = at[s]
        now[r] = s; lastr = r
    return [P[t] for t in range(b + 1, end + 1)]


def search():
    import itertools
    best = None
    for hp in itertools.permutations((X, Y, W)):
        for o1 in itertools.permutations((X, Y, W)):
            for o2 in itertools.permutations((X, Y, W)):
                for oD in ((W, Y, X), (X, Y, W), (Y, W, X)):
                    S = long_(23, *hp, o1, o2, oD, beam=24)
                    if S and (best is None or S[0] < best[0]): best = S; print(S[0], [CN[c] for c in hp + o1 + o2 + oD], file=sys.stderr)
    return best


# the schedule search() finds (prog.py search)
CHOICE = dict(b=23, first=W, second=Y, third=X, order1=(X, Y, W), order2=(X, Y, W), oD=(W, Y, X))


FHEAD, AGAIN, SHEAD, BODY, REST, OLD = 0, 8, 128, 136, 144, 152


def fast():
    """rows 0..18 with the end of a fast polygon before it in 0..7"""
    P = [row() for _ in range(19)]
    for t in range(9): P[t].update(pv=(V1, V0, V2)[t % 3], pc=(W, Y, X)[t // 3])
    for t in range(1, 10): P[t]['wr'] = t
    P[12]['wr'] = 12; P[16]['wr'] = 16; P[0]['wr'] = HALF + 19
    for t in (2, 3, 5, 6, 8, 9): P[t]['inv'] = 1
    for t in (1, 4, 7): P[t]['vs'] = 'S'
    for t in (2, 5, 8): P[t]['vs'] = 'HOLD'
    for t in (11, 15, 18): P[t]['vs'] = 'FL'
    P[12]['vs'] = 'HI'; P[13]['wr'] = 13                    # (X's high part too: prog.py's program can go on from here)
    #        d2w   d0y   d0w   d2y   -     d2x    d0x    d2w    d2y    d0y    d2x    v1x    X       v1y    Y           v1w           Z           1       1
    rr = {5: 3, 6: 5, 7: 2, 8: 6, 9: 6, 10: 9, 11: 8, 12: 3, 13: 6, 14: 5, 15: 9, 16: 7, 17: 12, 18: 4, 0: HALF + 16, 1: HALF + 1, 2: HALF + 19, 3: ONE, 4: ONE}
    for t, q in rr.items(): P[t]['rr'] = q
    for t in (7, 8, 12, 15, 17, 0, 2, 4): P[t]['ea'] = 1    # (the clock after the row's number)
    for t in (8, 10, 12, 14, 15, 17, 0, 2, 4, 6): P[t]['ep'] = 1
    for t in (8, 12, 15, 0): P[t]['ld'] = 1
    for t in (10, 14, 17, 6): P[t]['ng'] = 1
    P[0]['f0'] = 1; P[7]['gv'] = 1; P[12].update(br=1, bn=1); P[18].update(last=1, bn=1)
    return P


def program():
    P = {}
    def put(a, rows, end): 
        for i, r_ in enumerate(rows):
            assert a + i not in P, a + i
            r_ = dict(r_); r_['nx'] = end if i == len(rows) - 1 else a + i + 1; P[a + i] = r_
    s = short(CHOICE['first']); b = CHOICE['b']; f = fast()
    s[b]['br'] = 1
    l = rows_long(long_(**CHOICE))
    put(FHEAD, f[:8], BODY); put(BODY, f[8:13], REST); put(REST, f[13:], FHEAD)
    h = [dict(x) for x in f[:8]]                            # the head after a slow polygon: prog.py's rows 0..6 but for the reads from 4 on
    for t in range(8):
        for k in ('ea', 'ep', 'ld', 'ng', 'gv', 'cl', 'zt'): h[t][k] = s[t][k] if t < 7 else f[t][k] if k == 'ea' else 0
        if t < 4: h[t]['rr'] = s[t]['rr']
        if t == 4: h[t]['rr'] = ONE
        if t == 6: h[t]['ea'] = f[t]['ea']
    h[0]['wr'] = JUNK
    put(SHEAD, h, BODY)
    put(OLD, s[13:b + 1], TAIL)                             # X does not fit, or a big vertex: prog.py's rows from 13 on, the state is the same
    # Y or Z alone does not: Z's high part from the sum, Y once more for its own, then prog.py's rows from 21 on. The low parts are the words
    # as taken, their bits 26:25 cleared as they are read (cl)
    g = [row() for _ in range(7)]
    for t, q in enumerate((2, 9, 8, 3)): g[t]['rr'] = q
    g[0].update(wr=20, vs='HI'); g[1].update(wr=21, ea=1); g[3].update(ea=1, ep=1, ld=1); g[5].update(ep=1, ng=1)
    for t in (4, 5, 6): g[t].update(rr=s[t + 14]['rr'], cl=s[t + 14]['cl'])
    g[5]['ea'] = s[19]['ea']; g[6].update(ea=s[20]['ea'], vs='HI')
    g.append(dict(s[21], wr=17))                            # (row 21 itself, with Y's high part where Z's comes in prog.py's order)
    put(AGAIN, g, OLD + 9); assert s[21]['wr'] == 21 and AGAIN + len(g) == 16
    put(TAIL, s[b + 1:], SHEAD); put(LONG, l, SHEAD)
    assert LONG + len(l) <= SHEAD and TAIL + 28 - b <= LONG == TAIL + 8 and not TAIL & 8 and not REST & 8 and REST | 8 == OLD, len(l)
    P = [P.get(a) or dict(row(), nx=0) for a in range(256)]
    for r_ in P: r_['vm'] = VM[r_['vs']]
    return P, len(l)


# ---- the data path, bit for bit
M27, M64 = (1 << 27) - 1, (1 << 64) - 1
s27 = lambda v: (v & M27) - ((v & 1 << 26) << 1)
s32 = lambda v: (v & 0xFFFFFFFF) - ((v & 1 << 31) << 1)
s64 = lambda v: (v & M64) - ((v & 1 << 63) << 1)


def run(P, polys):
    """polygons (v0, v1, v2; each x, y, w as 32-bit words) back to back: the signs"""
    O = [1 if r % 32 == ONE else random.getrandbits(27) for r in range(64)]
    bk = t = v = acc = A = B = nf = z0 = h0 = bg = nof = 0; slow = 0
    pq = (0, 0); oq = 0; out = []; q = list(polys); cur = None; tv = nv = False; clk = 0; per = []; start = 0
    while True:
        c = P[t]
        if c['f0']:
            nv = bool(q); cur = q.pop(0) if q else None; start = clk
            if not nv and not tv: break
        clk += 1
        p, flag = pq
        x = (s32(p) >> 25) if c['hi'] else s27((p & 0x1FFFFFF) | (0x6000000 if p >> 24 & 1 else 0))
        cin = c['inv'] | (c['hi'] & p >> 24 & 1)
        VMN = c['vs']; low = VMN in ('LO', 'SX', 'FL')
        assert not (c['inv'] and c['hi'] and p)
        s = (x & M27) + ((v ^ (M27 if c['inv'] else 0)) & M27) + cin
        big = bg and not c['f0']
        m = 0; lo = low
        if c['cl']:
            for j in range(5):
                if nf >> j: m |= 15 << 4 * j
            m |= 3 << 25
        bin_ = oq & ~m
        if c['gv'] and tv:
            zero = not h0 and z0 and acc >> 63 & 1
            out.append(0 if zero else 1 if not h0 else -1); tv = False
        nacc = acc
        if c['ep']:
            pr = s27(A) * s27(B)
            assert not (c['ld'] and c['ng'])
            full = (0 if c['ld'] else s64(acc)) + (-pr if c['ng'] else pr)
            assert -(1 << 63) <= full < 1 << 63
            nacc = full & M64
        h0n = acc >> 63 & 1
        if c['gv']: z0 = 1
        elif c['zt']: z0 &= s >> 27
        if c['f0']: nf = 0
        elif lo and not bg:
            top = acc >> 51 & 1
            for j in range(5):
                if acc >> 31 + 4 * j & 15 != (15 if top else 0): nf |= 1 << j
        if VMN not in ('HOLD', 'CLR', 'S') and cur is not None:                              # the sum fits the window it is taken through
            a = s64(acc)
            if VMN == 'HI': assert -(1 << 51) <= a < 1 << 51, (t, a)
            if VMN == 'SX': assert -(1 << 24) <= a < 1 << 24, (t, a)
        nv_ = {'HOLD': v, 'CLR': 0, 'S': s & M27, 'HI': acc >> 25 & M27, 'LO': acc & 0x1FFFFFF, 'SX': (acc & 0x1FFFFFF) | (0x6000000 if acc >> 24 & 1 else 0), 'FL': acc & M27}[VMN]
        chk = VMN == 'FL' and any((acc >> k & 1) != (acc >> 51 & 1) for k in range(26, 51))
        b8 = c['br'] and bg or c['bn'] and (nof or chk); lst = c['last'] and not b8; nof = 0 if c['f0'] else nof or chk
        half = lambda r: (bk ^ r >> 5) << 5 | r & 31
        rd = half(c['rr']); w = half(c['wr'])
        noq = O[rd]
        assert rd != w, t
        assert w % 32 != ONE
        O[w] = s & M27
        npq = (0, 0) if c['pc'] == NONE or cur is None else ((lambda g: (g[{0: 0, 1: 1, 3: 2}[c['pc']]] & 0xFFFFFFFF, isbig(g)))(cur[{V0: 0, V1: 1, V2: 2}[c['pv']]]))
        bgn = 0 if c['f0'] else bg | flag
        if c['ea']: A = oq
        else: B = bin_
        nt = 0 if c['gv'] and not nv else c['nx'] | (8 if b8 else 0)
        slow += c['last'] and b8 and nv
        if lst: bk ^= 1; tv = nv; per.append(clk - start)
        t, v, acc, oq, pq, bg, h0 = nt, nv_, nacc, noq, npq, bgn, h0n
    return out, per


def isbig(v): return int(any(not -(1 << 24) <= s32(c) < 1 << 24 for c in v))


def exact(a, b, c):
    d = b[0] * (a[1] * c[2] - a[2] * c[1]) + b[1] * (a[2] * c[0] - a[0] * c[2]) + b[2] * (a[0] * c[1] - a[1] * c[0])
    return (d > 0) - (d < 0)


def melon(v0, v1, v2):
    d0 = [s32(a - b) for a, b in zip(v0, v1)]; d2 = [s32(a - b) for a, b in zip(v2, v1)]
    N = [s64(d0[1] * d2[2] - d0[2] * d2[1]), s64(d0[2] * d2[0] - d0[0] * d2[2]), s64(d0[0] * d2[1] - d0[1] * d2[0])]
    while any(v != s32(v) for v in N): N = [v >> 4 for v in N]
    d = s64(sum(a * b for a, b in zip(v1, N)))
    return (d > 0) - (d < 0)


def polys(n, R):
    E = [0x7FFFFFFF, -0x80000000, 0, 1, -1, (1 << 24) - 1, 1 << 24, -(1 << 24), -(1 << 24) - 1, (1 << 25) - 1, 1 << 25, -(1 << 25), 0x1000000 * 63 + 0xFFFFFF]
    for _ in range(n):
        k = R.randrange(10); b = R.choice((8, 14, 20, 24, 25, 25, 26, 27, 29, 32))
        w = lambda b: R.randrange(-(1 << b - 1), 1 << b - 1)
        p = [[w(R.choice((b, b, 25, 10))) if R.randrange(8) else R.choice(E) for _ in range(3)] for _ in range(3)]
        if k < 5:                                           # in the plane through the eye, or a hair off it
            i, j, h = R.randrange(-7, 8), R.randrange(-7, 8), R.randrange(4)
            p[2] = [(i * x + j * y >> h) + (R.randrange(-1, 2) if k > 2 else 0) for x, y in zip(p[0], p[1])]
            if not all(-(1 << 31) <= c < 1 << 31 for c in p[2]): p[2] = [s32(c) >> 3 for c in p[2]]
        elif k == 5: p = [[R.choice(E) for _ in range(3)] for _ in range(3)]
        elif k == 6: p[2] = list(p[0])
        elif k == 7: p = [p[0], [p[0][0] + w(R.choice((8, 12, 13, 14))) for _ in range(3)], [p[0][0] + w(R.choice((8, 12, 13, 14))) for _ in range(3)]]; p = [[s32(c) for c in v] for v in p]
        if k > 7 and b == 14: p = [[w(13) for _ in range(3)] for _ in range(3)]
        R.shuffle(p)
        yield p


def check(n, seed):
    R = random.Random(seed); P, ll = program(); bad = nb = ne = nz = 0
    ps = list(polys(n, R)); out, per = run(P, ps)
    assert len(out) == len(ps)
    for p, s in zip(ps, out):
        b = any(map(isbig, p)); e = exact(*p) if b else melon(*p); nb += b; nz += b and e == 0; ne += b and e != melon(*p)
        if s != e: bad += 1; bad < 6 and print('wrong', b, p, s, e)
    print(f'{len(ps)} polygons, {nb} with a big vertex ({nz} of them exactly edge-on, {ne} with another sign than melonDS\'s): {bad} wrong; clocks a polygon {sorted(set(per))}, {per.count(19)} in 19')
    return bad


def emit(same=False):
    P, ll = program(); f = os.path.join(os.path.dirname(__file__), '../../../rtl/gpu3d/gpu3d_gxcull.sv'); t = open(f).read()
    a, z = '    // prog2.py: rows\n', '    // prog2.py: end\n'; assert t.count(a) == 1 and t.count(z) == 1
    L = []
    for i, r in enumerate(P):
        v = o = 0
        for n, w in FIELDS: assert r[n] < 1 << w; v |= r[n] << o; o += w
        L.append(f"r[{i}] = {WIDTH}'h{v:0{(WIDTH + 3) // 4}x};")
    s = '    initial begin\n' + ''.join('        ' + ' '.join(L[i:i + 6]) + '\n' for i in range(0, 256, 6)) + '    end\n'
    u = t[:t.index(a) + len(a)] + s + t[t.index(z):]
    if same: sys.exit(None if u == t else 'prog2.py: gpu3d_gxcull.sv holds other rows')
    open(f, 'w').write(u); print(f'{WIDTH} bits a row; the long program ends at row {LONG + ll - 1}')


if __name__ == '__main__':
    a = sys.argv[1] if len(sys.argv) > 1 else ''
    if a == 'check': sys.exit(check(int(sys.argv[2]) if len(sys.argv) > 2 else 20000, int(sys.argv[3]) if len(sys.argv) > 3 else 1) != 0)
    elif a == 'search': search()
    else: emit(a == 'same')
