#!/usr/bin/env python3
"""Replays an SDRAM request trace (+sdtrace, sd_own.svh) through a model of nds_sdram_bus + nds_sdram_mc (OPEN, AHEAD, BMAP, WRAP, OUT_REG).
sd_replay.py TRACE FIRST_FRAME LAST_FRAME
First what the trace itself says of the 3D's blocks: the row's state when each was taken, the clocks from the bus being free for it to its take.
Then the model at the card's settings against the trace's takes (the model has to give the trace's times before its variants mean anything),
On candidate 2 (Burnout +170) it waits 18 % less than the trace: a ranking, no more.
The variants: other bank/row maps (one-to-one), idle rows closed early, and every block a row hit (the bound).
Each port keeps its own think time (a request comes as long after the port's last take as in the trace), so a faster bus moves later requests."""
import sys
from collections import Counter, defaultdict


def load(fn, f0, f1):
    ev, fr = [], 0
    for l in open(fn):
        w = l.split()
        if w[0] == 'V': fr += 1; continue
        if not f0 <= fr <= f1: continue
        t = int(w[1])
        if w[0] in 'RW': ev.append((w[0], t, int(w[2]), int(w[3], 16), int(w[4]), int(w[6]), int(w[7])))   # kind take port addr n tex since
        elif w[0] == 'C': ev.append(('C', t, 9, int(w[2], 16), 0, 0, t))
        elif w[0] == 'E' and ev and ev[-1][0] == 'C': ev[-1] = ev[-1][:4] + (t - ev[-1][1],) + ev[-1][5:]   # a chain's clocks
        elif w[0] == 'F': ev.append(('F', t, 8, 0, 0, 0, t))
    return ev, f1 - f0 + 1


def bmap(a): return (a >> 8) & 3, (a >> 21 & 3) << 11 | (a >> 10 & 0x7FF)
def hashed(*sh):
    def m(a):
        b, r = bmap(a)
        for s in sh: b ^= (r >> s) & 3
        return b, r
    return m


def classes(ev, frames, mp=bmap):
    """the trace's own takes: the state of the block's bank, by what the block before it on the bus was"""
    row, last, free = {}, None, 0
    n, clk, over = Counter(), Counter(), Counter()
    for k, t, p, a, c, tex, since in ev:
        if k == 'F': row.clear(); free = t + 10; continue
        b, r = mp(a)
        if k == 'C': row.pop(b, None); last = b; free = t + c + 5; continue
        if k == 'W': row.pop(b, None); last = b; free = t + 8; continue
        if tex:
            s = 'hit' if row.get(b) == r else 'closed' if b not in row else 'conflict'
            o = 'queued' if since < free - 3 else 'alone'
            s += ' ' + o + (' same bank' if s == 'conflict' and b == last else '')
            n[s] += 1; clk[s] += t - max(since, free)
        row[b] = r; last = b; free = t + 2 * c
    print('the 3D blocks as taken (a frame):  blocks   clocks from "bus free and asked" to the take, each')
    for s in sorted(n, key=n.get, reverse=True): print(f'  {s:28s} {n[s] / frames:9.0f} {clk[s] / n[s]:8.2f}   total {clk[s] / frames:8.0f}')
    print(f'  all {sum(n.values()) / frames:33.0f} {sum(clk.values()) / sum(n.values()):8.2f}   total {sum(clk.values()) / frames:8.0f}')


def replay(ev, mp=bmap, close=0, ideal=False, ahead=True, prio=(0, 2, 6, 1, 3, 4, 5)):
    """returns {tex: [blocks, wait from asked to take, asked to last data]}, end time, model takes of the reads in trace order"""
    q = defaultdict(list)
    for i, e in enumerate(ev): q[e[2]].append((i, e))
    pos = Counter(); shift = Counter(); ot, nt = {}, {}
    row, act, use = {}, defaultdict(lambda: -99), defaultdict(lambda: -99)
    idle, lastrd, grant = 0, -99, -99                                 # the engine's next decision, the last READ, the last take
    st = {0: [0, 0, 0], 1: [0, 0, 0]}; takes = {}
    def arr(p):
        i, e = q[p][pos[p]]
        return nt[p] + (e[6] - ot[p]) if p in ot else e[6]            # as long after the port's last take as in the trace
    end = 0
    while True:
        c = [(arr(p), p) for p in q if pos[p] < len(q[p])]
        if not c: break
        now = max(idle, min(c)[0])
        rd = sorted((prio.index(p), p) for a, p in c if p < 8 and a <= max(now - 2, min(c)[0]))
        if 8 in q and pos[8] < len(q[8]) and arr(8) <= now: p = 8
        elif rd: p = rd[0][1]
        else: p = min(c)[1]
        a0 = arr(p); i, e = q[p][pos[p]]; k, t0, _, a, n, tex, since = e; pos[p] += 1
        if k == 'F':
            s = max(now, a0); s = max(s, lastrd + 2) + 3 if row else s
            row.clear(); idle = s + 10; ot[p], nt[p] = t0, s; continue
        b, r = mp(a)
        if close and b in row and row[b] != r and use[b] + close <= max(a0, idle): row.pop(b)    # closed while nothing used the bank
        if k in 'CW':
            s = max(now, a0, lastrd + 5)
            if b in row: s = max(s, lastrd + 2, act[b] + 5) + 3; row.pop(b)
            idle = s + (n + 5 if k == 'C' else 8); act[b] = s; ot[p], nt[p] = t0, s; end = idle; 
            if k == 'W': grant = s
            continue
        dec = max(a0, grant + 1) + 2                                  # granted a clock after the last take, the row decision registered
        hit = ideal and tex or row.get(b) == r
        if hit: T = max(dec, idle)
        else:
            free = b not in row
            if ahead and dec < idle and not (idle <= now and False) and lastb[0] != b:      # its row opened under the current burst
                s = dec + ((dec ^ slot[0]) & 1)
                if not free: s = max(s, act[b] + 5); s += (s ^ slot[0]) & 1; s += 4
                if s < idle: act[b] = s; T = max(idle, s + 2)
                else: T = max(s, idle); act[b] = T; T += 0
                late = s >= idle
            else:
                s = max(dec, idle)
                if not free: s = max(s, lastrd + 2, act[b] + 5) + 3
                T = s; act[b] = T; late = True
            row[b] = r
        r0 = T + 1 if hit or not late else T + 2                      # the first READ
        lastrd = r0 + 2 * (n - 1); idle = lastrd + 1; slot[0] = r0 + 1; lastb[0] = b; use[b] = lastrd; grant = T
        ot[p], nt[p] = t0, T; takes[i] = T
        s = st[1 if tex else 0]; s[0] += 1; s[1] += T - a0; s[2] += lastrd + 7 - a0
        end = idle
    return st, end, takes


slot, lastb = [0], [None]
if __name__ == '__main__':
    f0, f1 = int(sys.argv[2]), int(sys.argv[3]); ev, frames = load(sys.argv[1], f0, f1)
    print(f'{len(ev)} events in {frames} frames'); classes(ev, frames)
    tr = [(e[1] - e[6]) for e in ev if e[0] == 'R' and e[5]]
    print(f'trace: a 3D block waits {sum(tr) / len(tr):.2f} clk_mem from asked to taken, {sum(tr) / frames / 1.5:.0f} clk_sys a frame')
    V = [('model, the card', {}), ('bank ^ row[1:0]', dict(mp=hashed(0))), ('bank ^ row[3:2]', dict(mp=hashed(2))), ('bank ^ row[5:4]', dict(mp=hashed(4))),
         ('bank ^ row[1:0] ^ row[3:2]', dict(mp=hashed(0, 2))), ('bank ^ row[2:1] ^ row[5:4]', dict(mp=hashed(1, 4))),
         ('rows closed after 16 idle', dict(close=16)), ('rows closed after 48 idle', dict(close=48)), ('without AHEAD', dict(ahead=False)), ('every 3D block a row hit', dict(ideal=True))]
    base = None
    for n, kw in V:
        s, end, tk = replay(ev, **kw); t = s[1]; w = t[1] / frames / 1.5
        base = base or w
        print(f'{n:30s} wait {t[1] / t[0]:6.2f} clk_mem a block, {w:8.0f} clk_sys a frame ({100 * (w / base - 1):+5.1f} %)   others {s[0][1] / s[0][0]:6.2f}   end {end}')
