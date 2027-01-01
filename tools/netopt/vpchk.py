#!/usr/bin/env python3
"""vpchk.py X.vqm [MAP.RPT]: arm9_mem's store pacing counter (g_vp: vq, vz) in a synthesized netlist against the RTL's next state, on random
register states (NDSPlay098: Quartus built it wrong, no game booted). A simulation reads the RTL and cannot see this.
w_seq, vp_*, w_be... are the netlist's registers; whether W's access is answered (va) and new is read from the netlist's own vp_bst and vp_in.
With A9_RDP bits 25 and 26 (VPA, VDW; from MAP.RPT's parameters, else as the netlist's registers say) also the bus cycles, the display's cycles in
which the count stands still, the store an instruction after a load, and all of nds_vslot but its copies of register bits (c8, n3, md)."""
import sys, random, os, re
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import vqm, nl
cells, alias = vqm.parse(sys.argv[1])
P = 'core_top:ic|nds_top:ds|cpu_domain:u_cpud|arm_cpu:g_one.u_cpu|arm9_mem:u_mem9|'
N = 1 << 15; MASK = (1 << N) - 1; rng = random.Random(4615)
class B:                                         # nl.cell_fn's operations on vectors of N samples
    ite = staticmethod(lambda v, a, b: (v & a if a not in (0, 1) else (v if a else 0)) | (~v & MASK & (b if b not in (0, 1) else (MASK if b else 0))))
    NOT = staticmethod(lambda a: ~(MASK if a == 1 else a) & MASK if a not in (0, 1) else (0 if a else MASK))
    XOR = staticmethod(lambda a, b: vec(a) ^ vec(b)); OR = staticmethod(lambda a, b: vec(a) | vec(b)); AND = staticmethod(lambda a, b: vec(a) & vec(b))
def vec(a): return MASK if a == 1 else a
drv = {}
for n, c in cells.items():
    if c['type'] == 'cyclonev_lcell_comb':
        for o in ('combout', 'sumout', 'cout', 'shareout'):
            if o in c['ports']: drv[c['ports'][o][0]] = (n, o)
ff = {c['ports']['q'][0]: c for c in cells.values() if c['type'] == 'dffeas' and 'q' in c['ports']}
def res(s):
    inv = False
    while s in alias: s, i = alias[s]; inv ^= i
    return s, inv
sys.setrecursionlimit(20000)
def biased(k):
    r = 0
    for i in range(3): u = rng.getrandbits(N); r = (r | u) if (k >> i) & 1 else (r & u)
    return r
src = {}
def source(s):
    if s not in src: src[s] = biased(rng.choice([1, 2, 4, 4, 4, 6, 7]))
    return src[s]
def value(s, memo):
    s, inv = res(s)
    if s in ('gnd', "1'b0"): v = 0
    elif s in ('vcc', "1'b1"): v = MASK
    elif s in memo: v = memo[s]
    elif s in drv:
        n, o = drv[s]; c = cells[n]
        out = nl.cell_fn(B, c, lambda p: value(c['ports'][p][0], memo) if p in c['ports'] else None)
        for k, x in out.items():
            if k in c['ports']: memo[c['ports'][k][0]] = vec(x)
        v = memo[s]
    else: v = memo[s] = source(s)
    return ~v & MASK if inv else v
RST = 'core_top:ic|nds_top:ds|cpu_rst_q'
def nxt(r, memo):                                # a register's next value (ena, sclr, sload)
    c = ff[r]['ports']; g = lambda p, d: value(c[p][0], memo) if p in c else d
    v = g('d', 0); l = g('sload', 0); v = (l & g('asdata', 0)) | (~l & v); v &= ~g('sclr', 0) & MASK
    e = g('ena', MASK); return (e & v) | (~e & MASK & value(r, memo))
have = [P + 'vz' in ff] + [P + f'vq[{i}]' in ff for i in range(7)]
V = 'core_top:ic|nds_top:ds|nds_vslot:g_vslot.u_vslot|'; D = 'core_top:ic|nds_top:ds|nds_disp:u_disp|'; VRST = 'core_top:ic|rst_ds_s'
if len(sys.argv) > 2:
    rdp = {int(x) for x in re.findall(r'^; A9_RDP +; (\d+) +; Signed Integer', open(sys.argv[2], errors='replace').read(), re.M)}
    if len(rdp) != 1: sys.exit(f'RESULT FAIL: A9_RDP is not one value in {sys.argv[2]}: {sorted(rdp)}')
    rdp = rdp.pop(); VPA, VDW = bool(rdp >> 25 & 1), bool(rdp >> 26 & 1)
else: VPA, VDW = P + 'g_vp.g_vpa.vzq[0]' in ff, P + 'g_vp.vt[0]' in ff
new = [V + 'ph'] * (VPA or VDW) + ([P + 'g_vp.g_vpa.' + x for x in ('vzq[0]', 'vzq[1]', 'vlt[0]', 'vlt[1]', 'vlt[2]', 'vlb')] if VPA else []) + (
      [P + x for x in ('g_vp.vt[0]', 'g_vp.vt[1]', 'vp_dm[0]', 'vp_dm[1]')] + [V + f'{x}[{i}]' for x in ('cy', 'dot', 'busy') for i in range(3)] if VDW else [])
gone = [x for x in new if x not in ff]
print(f'VPA (A9_RDP bit 25) {int(VPA)}, VDW (bit 26) {int(VDW)}: {len(new) - len(gone)} of {len(new)} registers', *gone)
if gone: print('RESULT FAIL'); sys.exit(1)
print('registers: vz', have[0], ' vq bits', sum(have[1:]), 'of 7')
def bit(v, i): return (v >> i) & 1
bad = {}; tot = {}; samples = 0
def strs(x): return format(x, f'0{N}b')[::-1]
def count(kind, wrong):
    tot[kind] = tot.get(kind, 0) + 1
    if wrong: bad[kind] = bad.get(kind, 0) + 1
def num(v, i): return sum((x[i] == '1') << b for b, x in enumerate(v))
def after(name, n, m): return [strs(nxt(name + f'[{b}]', m)) for b in range(n)]
def now(name, n, m): return [strs(value(name + f'[{b}]', m)) for b in range(n)]
def vslot(m):                                    # nds_vslot, from its text: the display's cycles
    g = lambda x: strs(value(x, m))
    rst, ls, ph = g(VRST), g(D + 'line_start'), g(V + 'ph'); ph1 = strs(nxt(V + 'ph', m)); R = '1' if vrstv else '0'
    if VDW:
        cy, dot, by = now(V + 'cy', 3, m), now(V + 'dot', 3, m), now(V + 'busy', 3, m); cy1, dot1, by1 = after(V + 'cy', 3, m), after(V + 'dot', 3, m), after(V + 'busy', 3, m)
        hc, vc = [g(D + f'hc[{b}]') for b in (10, 11, 12)], [g(D + f'vc[{b}]') for b in (6, 7, 8)]
        dsh = [now(D + f'dsh[{e}]', 5, m) for e in (0, 1)]; c8 = [now(V + f'c8[{e}]', 4, m) for e in (0, 1)]; n3, md = [g(V + f'n3[{e}]') for e in (0, 1)], [g(V + f'md[{e}]') for e in (0, 1)]
    for i in range(N):
        clear = rst[i] == R or ls[i] == '1'; p = ph[i] == '1'; wrong = (ph1[i] == '1') != (not clear and not p); kind = 'line starts' if clear else 'half cycle'
        if VDW:
            c, d, b = num(cy, i), num(dot, i), num(by, i)
            if clear: c = d = b = 0
            elif p:
                kind = 'bus cycle'; drawn = num(hc, i) < 3 and num(vc, i) < 3; layer = {0: 0, 2: 1, 3: 2, 4: 3}.get(c); b = 4 if drawn and c == 0 else 0      # hc < 3072, line < 192
                for e in (0, 1):
                    ds = num(dsh[e], i)          # DISPCNT 7 (blank), 8..11 (the layers)
                    if drawn and layer is not None and md[e][i] == '1' and not ds & 1 and ds >> (1 + layer) & 1 and not (layer == 0 and n3[e][i] == '1'):
                        if d in ((0, 1, 3, 5, 7) if c8[e][layer][i] == '1' else (0, 1, 5)): b |= 1 << e; kind = 'fetch'
                if c == 5: c, d = 0, (d + 1) & 7
                else: c = (c + 1) & 7
            wrong |= (num(cy1, i), num(dot1, i), num(by1, i)) != (c, d, b)
        count('vslot ' + kind, wrong)
for rnd in range(12):
    src.clear()
    for s, k in (('w_cp', 1), ('vp_a', 6), ('vp_in', 4), ('vp_bst', 4), ('w_seq', 4), ('w_req', 7), ('w_we', 4)): src[P + s] = biased(k)
    if rnd == 0:                                  # the reset's polarity: vz loads 1 in it
        for pol in (0, MASK):
            src[RST] = pol; m = {}
            if nxt(P + 'vp_in', m) == 0 and nxt(P + 'vz', {}) == MASK: rstv = pol
        print('reset value of cpu_rst_q', bool(rstv))
    src[RST] = ~rstv & MASK; rstb = False
    # vq and vz as the RTL can hold them: vz whenever vq is 0, and with any vq behind an answer (vq is not read then)
    q = [rng.choice([0, 0, 1, 2, 3, 4, 6, 8, 9, 12, 13, rng.randrange(128)]) for _ in range(N)]
    for i in range(7): src[P + f'vq[{i}]'] = int(''.join('1' if (x >> i) & 1 else '0' for x in reversed(q)), 2)
    z = [x == 0 or rng.random() < .2 for x in q]
    src[P + 'vz'] = int(''.join('1' if x else '0' for x in reversed(z)), 2)
    for i in range(4): src[P + f'w_be[{i}]'] = biased(6)
    if VPA or VDW:
        for x in ('hc[10]', 'hc[11]', 'hc[12]', 'vc[6]', 'vc[7]', 'vc[8]', 'line_start') + tuple(f'dsh[{e}][0]' for e in (0, 1)): src[D + x] = biased(1)
        for x in ('md[0]', 'md[1]') + tuple(f'c8[{e}][{b}]' for e in (0, 1) for b in range(4)): src[V + x] = biased(4)
        for x in [f'cy[{b}]' for b in range(3)] + [f'dot[{b}]' for b in range(3)] + [f'busy[{b}]' for b in range(3)] + ['ph']: src[V + x] = rng.getrandbits(N)
        if rnd == 0:
            for pol in (0, MASK):
                src[VRST] = pol; src[D + 'line_start'] = 0; src[V + 'ph'] = 0
                if nxt(V + 'ph', {}) == 0: vrstv = pol
            src[V + 'ph'] = rng.getrandbits(N); src[D + 'line_start'] = biased(1)
        src[VRST] = biased(1) ^ (0 if vrstv else MASK)
        for x in ('g_vp.vt[0]', 'g_vp.vt[1]', 'vp_dm[0]', 'vp_dm[1]', 'g_vp.g_vpa.vzq[0]', 'g_vp.g_vpa.vzq[1]', 'g_vp.g_vpa.vlt[0]', 'g_vp.g_vpa.vlt[1]', 'g_vp.g_vpa.vlt[2]', 'g_vp.g_vpa.vlb'): src[P + x] = rng.getrandbits(N)
    m = {}; G = lambda s: value(P + s, m)
    vz1 = nxt(P + 'vz', m); vq1 = [nxt(P + f'vq[{i}]', m) if have[1 + i] else 0 for i in range(7)]; in1 = nxt(P + 'vp_in', m); bst1 = nxt(P + 'vp_bst', m)
    keep = src[P + 'vp_bst']; src[P + 'vp_bst'] = ~keep & MASK; va = ~(bst1 ^ nxt(P + 'vp_bst', {})) & MASK; src[P + 'vp_bst'] = keep
    S = {k: G(k) for k in ('w_seq', 'vp_a', 'vp_in', 'vp_bst', 'w_req', 'w_we', 'w_cnt[0]', 'w_cnt[1]', 'w_cnt[2]', 'w_cnt[3]', 'w_addr[24]', 'w_addr[25]', 'w_be[0]', 'w_be[1]', 'w_be[2]', 'w_be[3]')}
    S = {k: strs(v) for k, v in S.items()}
    va, in1, vz1 = map(strs, (va, in1, vz1)); vq1 = [strs(v) for v in vq1]
    ph = strs(value(V + 'ph', m)) if VPA or VDW else None; ones = '1' * N
    if VDW:
        by, dm, vt = now(V + 'busy', 3, m), now(P + 'vp_dm', 2, m), now(P + 'g_vp.vt', 2, m); vt1 = after(P + 'g_vp.vt', 2, m)
        # vp_dm goes with the access's address (the same enable): what is loaded into it against what is loaded into w_addr and w_be
        en = strs(value(ff[P + 'vp_dm[0]']['ports']['ena'][0], m)) if 'ena' in ff[P + 'vp_dm[0]']['ports'] else ones
        dm1 = after(P + 'vp_dm', 2, m); ad = {b: strs(nxt(P + f'w_addr[{b}]', m)) for b in range(21, 28)}; be1 = after(P + 'w_be', 4, m)
    if VPA: zq, lt = now(P + 'g_vp.g_vpa.vzq', 2, m), now(P + 'g_vp.g_vpa.vlt', 3, m); lb = strs(value(P + 'g_vp.g_vpa.vlb', m)); zq1, lt1 = after(P + 'g_vp.g_vpa.vzq', 2, m), after(P + 'g_vp.g_vpa.vlt', 3, m); lb1 = strs(nxt(P + 'g_vp.g_vpa.vlb', m))
    if VPA or VDW: vslot(m)
    for i in range(N):
        s = {k: v[i] == '1' for k, v in S.items()}; a = va[i] == '1'
        new = (s['vp_a'] and not s['vp_in'] and s['w_req']) if a else (in1[i] == '1' and not s['vp_in'])
        hi, lo = s['w_addr[25]'], s['w_addr[24]']; w = all(s[f'w_be[{b}]'] for b in range(4))
        vl = hi and not lo and not s['w_we']; cnt = sum(s[f'w_cnt[{b}]'] << b for b in range(4))       # (A9_RDP bit 21, DS5)
        vn = 6 if not w else (4 + 4 * cnt if vl and s['w_seq'] else 8) if hi and not lo else (12 if s['w_we'] and s['w_seq'] else 9) if lo and not hi else 6
        vs = 0 if vl else 4 if hi != lo else 2 if s['w_we'] else 0; vd = 0 if z[i] else q[i] - 1
        first = new and not s['vp_bst']; more = []
        if VDW:
            shown = num(dm, i); t = num(vt, i); wait = shown != 0 and by[shown - 1][i] == '1' and t == 0        # engine A's BG VRAM, B's, a palette; from the fourth cycle on
            if wait and not z[i]: vd = q[i]
            t1 = 2 if first else t - 1 if ph[i] == '1' and t else t; more.append(('three cycles', num(vt1, i) != t1))
            if en[i] == '1':
                top = sum((ad[b][i] == '1') << b for b in ad); page = top >> 24
                k = (2 if top >> 21 & 1 else 1) if top >> 22 == 0x06000000 >> 22 else 3 if page == 5 and num(be1, i) != 15 else 0
                more.append((('not shown', "engine A's", "engine B's", 'palette')[k], num(dm1, i) != k))
        if VPA:
            l = num(lt, i); z1, z2 = zq[0][i] == '1', zq[1][i] == '1'; load = a and s['vp_a'] and not s['w_we'] and not s['w_seq'] and z[i]
            behind = s['w_we'] and not s['w_seq'] and (l & 4 or l & 2 and lb[i] == '1')
            behind = behind and vn % 2 == 0
            if vn % 2 == 0: vn -= (ph[i] == '0') + (2 if behind else 0)
            l1 = 0 if rstb else (l << 1 & 6) | (load and (z1 and not z2 or not z1 and not w))
            more.append(('after a load', num(lt1, i) != l1 or num(zq1, i) != (z1 << 1 | z[i]) or (lb1[i] == '1') != (z1 if a else lb[i] == '1')))
        for k, wrong in more: count(k, wrong)
        x = vd if not new else (vd + vs) & 127 if s['vp_bst'] else vn; none = x == 0 or a and not s['w_seq']
        kind = 'answered' if a and not s['w_seq'] else ('idle' if z[i] else 'stands still' if VDW and wait else 'counting') if not new else 'block word' if s['vp_bst'] else 'first word'
        if VPA and kind == 'first word' and behind: kind = 'store behind'
        count(kind, (vz1[i] == '1') != none or sum((vq1[b][i] == '1') << b for b in range(7)) != x)
for k in tot: print(f'  {k:17} {tot[k]:7} states, {bad.get(k, 0):7} wrong')
want = {'first word', 'block word', 'counting', 'idle', 'answered'}
if VPA or VDW: want |= {'vslot line starts', 'vslot half cycle'}
if VPA: want |= {'after a load', 'store behind'}
if VDW: want |= {'vslot bus cycle', 'vslot fetch', 'three cycles', 'stands still', 'not shown', "engine A's", "engine B's", 'palette'}
ok = not bad and set(tot) >= want and min(tot.values()) > 200
print('RESULT', 'PASS' if ok else 'FAIL'); sys.exit(not ok)
