#!/usr/bin/env python3
"""Longer prefetch runs and block-by-block arrival for sw/scpu/cache.c's streams, over census --cart-trace 1 traces.

    cart_stream.py NAME ROM TRACE [NAME ROM TRACE ...]

As cart_policy.py's sim_streams (cold cache, one command at a time), with the Pocket's measured command curve in place
of the straight line: 4 KiB 4.3 ms (NDSPlay19 log), 8 KiB 7.7 ms (phase 1 pass B), 32 KiB 21.4 ms with its first word
at 3.95 ms and 1.92 MB/s after it (docs/sd-probe.md). 256 KiB 150 ms. 3 to 7 and 9 to 63 blocks are interpolated, not measured.
A due run goes out when the link frees, not at the client's next read. FW: the firmware's time for a miss or a run.
Policies: (pfmax, landed): blocks past a prefetch run's first; landed: a block can be read once its own words are in
SDRAM, not at the command's end; 2: a read once its own bytes are (the block's words from its start on). Columns: total stall s / worst 60 frames ms / worst frame ms / commands."""
import sys
from multiprocessing import Pool
from cart_policy import load, SYS, BLK
DONE = {1: 4.3e-3, 2: 7.7e-3, 8: 21.4e-3, 64: 150e-3}
PER = BLK / 1.92e6; TAIL = 0.4e-3; FW = 0.15e-3
def done(k):
    if k in DONE: return DONE[k]
    if k > 8: return DONE[8] + (k - 8) * (DONE[64] - DONE[8]) / 56
    return DONE[2] + (k - 2) * (DONE[8] - DONE[2]) / 6
def sim(n, ra, tr, pfmax, landed, ns=4):
    at = {}                                     # block -> the time it can be read (absolute)
    link = 0.0; shift = 0.0; t0 = tr[0][1] / SYS; byfr = {}; cmds = 0; tick = 0
    S = [dict(next=None, trig=None, ahead=0, due=None, used=-1) for _ in range(ns)]
    ramp = lambda a: min(pfmax, 2 * a + 1)
    def send(run, t):
        nonlocal link, cmds
        st = max(t, link) + FW; link = st + done(len(run)); cmds += 1
        for i, b in enumerate(run): at[b] = link - TAIL - PER * (len(run) - 1 - i) if landed else link
    def ready(b, ad, ln):
        # landed 2: the read's last byte in this block
        if landed < 2: return at[b]
        return at[b] - PER * (1 - (min(ad + ln, (b + 1) * BLK) - b * BLK) / BLK)
    def pump(t):
        """due runs, each sent at the later of its due time and the link's end, up to time t"""
        while link <= t:
            s = next((s for s in S if s['due'] is not None), None)
            if s is None: return
            d = s['due']; s['due'] = None; b = s['next']
            for i in range(8):
                if b not in at: break
                if ra[b] == 0 or b + 1 >= n: b = None; break
                if i == 7: break
                b += 1
            if b is None: s['next'] = s['trig'] = None; continue
            if b in at: s['trig'] = b; s['next'] = b + 1; continue
            run = [b]
            while len(run) <= s['ahead'] and ra[run[-1]] and run[-1] + 1 < n and run[-1] + 1 not in at: run.append(run[-1] + 1)
            send(run, d)
            s['trig'] = b; s['next'] = run[-1] + 1 if ra[run[-1]] and run[-1] + 1 < n else None
            s['end'] = run[-1] + 1
    for fr, cyc, ad, ln in tr:
        now = cyc / SYS - t0 + shift
        for b in range(ad // BLK, (ad + ln - 1) // BLK + 1):
            pump(now); tick += 1; w = 0.0
            if b not in at:
                now2 = max(now, link)           # behind the command in flight
                f = next((s for s in S if s['next'] == b), None)
                if f: f['ahead'] = ramp(f['ahead'])
                else: f = min(S, key=lambda s: s['used']); f['ahead'] = 0
                send([b], now2); w = ready(b, ad, ln) - now
                f['used'] = tick; f['trig'] = None
                f['next'] = b + 1 if ra[b] and b + 1 < n else None
                f['due'] = link if f['next'] is not None else None
            else:
                w = max(0.0, ready(b, ad, ln) - now)
                for s in S:
                    if s['trig'] is not None and s['next'] is not None and s['trig'] <= b < s['next']:
                        s['trig'] = None; s['used'] = tick; s['ahead'] = ramp(s['ahead']); s['due'] = now + w
            shift += w; now += w; byfr[fr] = byfr.get(fr, 0) + w
    ws = max((sum(byfr.get(f, 0) for f in range(s, s + 60)) for s in byfr), default=0)
    return shift, ws, max(byfr.values(), default=0), cmds
POL = [(1, 0), (4, 1), (4, 2), (7, 2), (15, 2), (31, 2)]
def one(a):
    name, rom, trace = a
    n, (ra, st), tr = load(rom, trace)
    return name, [sim(n, ra, tr, *p) for p in POL]
if __name__ == '__main__':
    a = sys.argv[1:]; jobs = [tuple(a[i:i + 3]) for i in range(0, len(a), 3)]
    print('%-14s' % 'trace' + ''.join('%-24s' % f'runs {p[0] + 1}{("", " landed", " bytes")[p[1]]}' for p in POL))
    with Pool(2) as pool:
        for name, r in pool.imap(one, jobs):
            print('%-14s' % name + ''.join('%-24s' % f'{t:.2f}/{w * 1e3:.0f}/{f * 1e3:.0f}/{c}' for t, w, f, c in r), flush=True)
