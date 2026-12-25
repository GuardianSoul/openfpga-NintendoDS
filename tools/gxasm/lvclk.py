#!/usr/bin/env python3
"""Clocks between LIGHT_VECTORs one after another in gpu3d_gxlight3, counted register by register from the source (both clocks), no RTL run.
LVO 0: as it is; 1: the next transform waits for the directions to be taken, not written, and for a division with 14 steps or fewer to go.
  lvclk.py [N]: prints the clocks a LIGHT_VECTOR; LVO 0 must give the 20 of the RTL's list run (docs/results/geo-speed-20261222)"""
import sys
def run(lvo, N=40, dvfast=False, block=lambda t: False, hold=True):
    # clk_2x state
    st = 0; tk = 0; pipe = [0]*5; ntl = 0; dn = 0; lvt = 0; dvt = 0; lvr = 0; nt_a = 0; dq = None; curdiv = None; ntid = None
    # clk state
    s = dict(lvs=0, dvs=0, lvi=0, dvi=0, px=None, lvc=0, sl=0, sd=0, startq=0, rdy=0, dv_v=0, popped=0)
    go = []; writes = []; bad = []; cur = None; ntv = [None]*3
    for t in range(200*N):
        o = dict(s); wr = None
        # --- clk_2x comb
        pend = o['startq'] != nt_a
        lv_bz = (lvr & 1) != (o['lvi'] if lvo else o['sl'])
        dvb = lvr != o['sd'] if not lvo else dn > 14
        go_nt = st == 0 and pend and not lv_bz and not dvb
        # --- clk edge on even t: next values from the old ones
        n = dict(o)
        if t % 2 == 0:
            n['lvs'], n['dvs'] = lvt, dvt
            px = o['px']; ok = (not o['dv_v']) or (dvfast and not block(t))
            pgo = px is not None and (px[0] == 'q' or ok)
            lvis = o['lvs'] != o['lvi'] and (px is None or pgo)
            dvis = o['lvs'] == o['lvi'] and o['dvs'] != o['dvi'] and (px is None or pgo)
            if pgo:
                writes.append((t, px))
                if px[0] == 'd' and px[2] == 2: n['sl'] ^= 1
                if px[0] == 'q': n['sd'] = (o['sd'] + 1) & 3
            if lvis:
                n['px'] = ('d', ntv[o['lvc']], o['lvc']); n['lvc'] = (o['lvc'] + 1) % 3
                if o['lvc'] == 2: n['lvi'] ^= 1
            elif dvis: n['px'] = ('q', dq, 0); n['dvi'] ^= 1
            elif pgo: n['px'] = None
            dvgo = o['dv_v'] and not block(t)
            n['dv_v'] = 1 if (pgo and px[0] == 'd') else (0 if dvgo else o['dv_v'])
            start = o['rdy'] and o['popped'] < N
            if start: n['startq'] ^= 1; n['popped'] += 1
            n['rdy'] = (not start) and o['startq'] == nt_a
        # --- clk_2x edge
        nn = ntl
        ntl = pipe[3]; k = None
        if st == 1:
            k = (tk // 3, tk % 3, cur)
        pipe = [k] + pipe[:3] + [None]
        ntl_new = ntl
        if go_nt: st = 1; tk = 0; cur = len(go); go.append(t)
        elif st == 1:
            if tk == 8: st = 0; nt_a ^= 1; lvr = (lvr + 1) & 3
            else: tk += 1
        # nd/ntl: ntl registered from k4 (pipe index 3 -> after k1..k4)
        if nn and nn[1] == 2: ntv[nn[0]] = nn[2]
        if nn and nn[1] == 2 and nn[0] == 2:
            if dn != 0: bad.append(('div', t, dn))
            dn = 19; lvt ^= 1; curdiv = nn[2]
        elif dn == 19 and lvo and hold and o['dvi'] != dvt: pass
        elif dn:
            if dn == 19 and o['dvi'] != dvt: bad.append(('dq lost', t))
            if dn == 1: dvt ^= 1; dq = curdiv
            dn -= 1
        s = n
        if len([w for w in writes if w[1][0] == 'q']) >= N: break
    exp = [('d', i, c) for i in range(N) for c in range(3)]
    if [w[1] for w in writes if w[1][0] == 'd'] != exp: bad.append('directions')
    if [w[1][1] for w in writes if w[1][0] == 'q'] != list(range(N)): bad.append('quotients')
    # a light's quotient never before its directions
    return (go[-1] - go[4]) / 2 / (len(go) - 5), bad[:3]
if __name__ == '__main__':
    import random
    N = int(sys.argv[1]) if len(sys.argv) > 1 else 40
    for lvo, f in ((0, False), (1, False), (1, True)):
        print(f'LVO {lvo}{" and dv_ok = !dv_v || dv_go" if f else ""}: {run(lvo, N, f)[0]:.2f} clocks a LIGHT_VECTOR, faults {run(lvo, N, f)[1]}')
    r = random.Random(1); worst = []; nohold = 0
    for i in range(400):
        p = r.choice((.1, .3, .6, .9)); m = [r.random() < p for _ in range(200 * N)]
        for lvo in (0, 1):
            b = run(lvo, 12, False, lambda t: m[t % len(m)])[1]
            if b: worst.append((lvo, i, b))
        nohold += bool(run(1, 12, False, lambda t: m[t % len(m)], False)[1])
    print(f'400 random runs with the write port taken by others: faults {worst[:3]}; without the hold {nohold} runs lose a quotient')
