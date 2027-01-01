#!/usr/bin/env python3
"""sssnd.py REC.txt: where the channels of sw/tests/sssnd are at each of its rounds (970 steps of timer 1), from a +sndrec recording.
A channel's place at round n less n rounds' worth of samples must stay what it was, through a save and a load, within TOL of the channel."""
import sys, collections
# (a fetch is a burst of up to 8 words. ss7.c's place is good to four engine steps: the looks at the channels are up to 3 apart, and with several
# played fast at once the engine runs behind timer 0. Channel 6, 400,000 samples, goes at 256 a step: +867 with the last look's time, -669 with
# the middle of the two, 0.2 % of it. A buffer of 16,384 samples goes at 8 a step: 32)
TOL = {4: 24, 5: 24, 6: 1024}
# channel: buffer, samples a word, loop start and length in samples (0: none), samples a step
CH = {4: (0x02320000, 2, 0, 1920, 1.0), 5: (0x02324000, 8, 256, 5744, .5), 6: (0x02200000, 4, 0, 0, .5)}
F = collections.defaultdict(list); R = []
for l in open(sys.argv[1]):
    p = l.split()
    if len(p) < 3: continue
    if p[0] == 'W': R.append((int(p[1]), int(p[3], 16)))
    elif p[0] == 'F':
        a = int(p[2], 16)
        for c, (b, s, ls, ll, r) in CH.items():
            if b <= a < b + (max(ls + ll, 0) or 400000) // s * 4: F[c].append((int(p[1]), (a - b) // 4 * s))
# (the load puts main RAM back, the last round's number with it: not a round)
R = [x for i, x in enumerate(R) if not (i and x[1] <= R[i - 1][1])]
bad = 0; print(len(R), 'rounds')
print('jumps:', [(x, y, u - t) for (t, x), (u, y) in zip(R, R[1:]) if y != x + 1 or abs(u - t - 970) > 2])
for c, (b, s, ls, ll, r) in CH.items():
    out = []; i = 0
    for k, (t, n) in enumerate(R):
        while i < len(F[c]) and F[c][i][0] <= t: i += 1
        if i == 0 or t - F[c][i - 1][0] > 200: continue
        q, p = F[c][i - 1]; out.append((k, p + (t - q) * r - n * 970 * r))
    if ll: out = [(n, v % ll) for n, v in out]
    ref = out[2][1] if len(out) > 2 else 0
    d = [(n, round(((v - ref + ll / 2) % ll - ll / 2) if ll else v - ref)) for n, v in out]
    wrong = [x for x in d if abs(x[1]) > TOL[c]]; bad += len(wrong) > 0 or len(d) < 10
    print(f'channel {c}: {len(d)} rounds seen, off by', sorted({x[1] for x in d})[:12], 'WRONG from round %d' % wrong[0][0] if wrong else 'ok')
print('FAIL' if bad else 'PASS'); sys.exit(bad > 0)
