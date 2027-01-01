#!/usr/bin/env python3
"""gxcmp.py A B DATA CENSUS [--jobs N] [--quick] [--only KIND:NAME,...]: two builds of the engine's bench (gxsteps.sh build STEP, renamed to
build/gxsteps/tb_A and tb_B) on the same inputs: all that they print (the clocks too) and every output record (--podump) must be equal,
and B must print no %Error line that A doesn't.

DATA: a folder with lists/, mix/, streams/ (*.gx.bin); CENSUS: build/census (the games' traces). --quick: one stream in nine and three traces.
A model without the newest rules (CLTU, CLRF, LFR) returns 2 on such streams for both: that counts as equal if all else is."""
import sys, os, glob, subprocess, hashlib, threading, re
a = [x for x in sys.argv[1:] if not x.startswith('--')]; o = sys.argv[1:]
if len(a) < 4: sys.exit(__doc__)
A, B, DATA, CEN = a[:4]; J = int(o[o.index('--jobs') + 1]) if '--jobs' in o else 2; Q = '--quick' in o
R = os.path.abspath(os.path.dirname(os.path.abspath(__file__)) + '/../..'); T = R + '/build/gxsteps/tmp'
os.makedirs(T, exist_ok=True); jobs = []
for g, n in (('lists', 2), ('mix', 2), ('streams', 3)):
    fs = sorted(glob.glob(f'{DATA}/{g}/*.gx.bin')); fs = fs[::9] if Q else fs
    jobs += [(g, os.path.basename(f)[:-7], ['--trace', f, '--frames', str(n)] + (['--mread', '1'] if 'dir_m32' in f else [])) for f in fs]
for k, x in (('synth', []), ('wild', ['--wild']), ('edge', ['--edge']), ('packed', ['--packed'])):
    jobs += [(k, str(s), ['--synth', '12', '--seed', str(s), *x]) for s in range(101, 106 if Q else 141)]
FR = {'burnout/gx-race': 22, 'kh358': 31, 'heartgold': 29}                      # (a trace's frames; the others 17, replay/ 31)
for r in ('burnout/gx-race kh358 mkds-race-ss-gx' if Q else 'burnout/gx-forest burnout/gx-race ff4-newgame smoke-gx mkds-heavy-ss-gx replay/nsmb '
          'hg-goldenrod kh358 mkds-race-ss-gx replay/mkds replay/hg-ow gsdd-continue gsdd-battle kh-plaza kh-halloween replay/platinum-ow '
          'replay/hg-battle heartgold').split():
    f = f'{CEN}/{r}/gx.bin'
    if os.path.exists(f): jobs.append(('trace', r, ['--trace', f, '--frames', '5' if Q else str(FR.get(r, 31 if r.startswith('replay/') else 17))]))
    else: print('no trace', r, flush=True)
if '--only' in o: w = set(o[o.index('--only') + 1].split(',')); jobs = [j for j in jobs if f'{j[0]}:{j[1]}' in w]
L = threading.Lock(); res = []; ctr = [0]
def run(p, x, k):
    d = f'{T}/po_{os.getpid()}_{k}_{p}'
    s = subprocess.run(['nice', '-n', '10', f'{R}/build/gxsteps/tb_{p}', '+verilator+error+limit+1000000', *x, '--podump', d], stdout=subprocess.PIPE, stderr=subprocess.PIPE, cwd=R, timeout=3000)
    h = hashlib.sha256(); n = 0
    with open(d, 'rb') as f:
        for c in iter(lambda: f.read(1 << 20), b''): h.update(c); n += c.count(b'\n')
    os.remove(d)                                                                # (without the source's line numbers: the two builds' sources differ)
    t = [re.sub(r'\.sv:\d+', '.sv', l) for l in (s.stdout.decode(errors='replace') + '\n' + s.stderr.decode(errors='replace')).split('\n')]
    return s.returncode, h.hexdigest(), n, [l for l in t if '%Error' not in l and not l.startswith('- ') and 'Verilog' not in l], [l for l in t if '%Error' in l]
def work():
    while True:
        with L:
            if not jobs: return
            g, n, x = jobs.pop(0); ctr[0] += 1; k = ctr[0]
        try: r, s = run(A, x, k), run(B, x, k)
        except Exception as ex: r = s = None; why = f'exception {ex}'
        if r:
            why = '' if r[:4] == s[:4] else f'rc {r[0]} / {s[0]}, records {"equal" if r[1] == s[1] else "DIFFER"} ({r[2]} / {s[2]}), print {"equal" if r[3] == s[3] else "DIFFERS"}'
            new = [l for l in s[4] if l not in set(r[4])]
            if new: why += f' {len(new)} new errors, first: {new[0][:170]}'
        with L:
            cy = [int(m.group(1)) for l in (r[3] if r else []) for m in [re.search(r'RTL (\d+) cycles', l)] if m]
            res.append((g, n, why, r[2] if r else 0, cy[-1] if cy else 0))
            if why: print('BAD', g, n, why, flush=True)
W = [threading.Thread(target=work) for _ in range(J)]; [w.start() for w in W]; [w.join() for w in W]
for g in dict.fromkeys(x[0] for x in res):
    r = [x for x in res if x[0] == g]; print(f'{g}: {len(r)} streams, {sum(not x[2] for x in r)} equal, {sum(x[3] for x in r)} records, {sum(x[4] for x in r)} clocks')
b = sum(bool(x[2]) for x in res); print(f'{A} against {B}: {len(res)} streams, {b} not equal: {"FAIL" if b or not res else "PASS"}'); sys.exit(bool(b or not res))
