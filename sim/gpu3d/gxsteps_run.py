#!/usr/bin/env python3
"""gxsteps_run.py DATA STEP [--jobs N] [--max-load L] [--dry]: a step's whole proof with the programs gxsteps.sh built (build/gxsteps/tb_*).

DATA: the folder with the inputs: lists/ (the DS test's 134 lists), streams/, clip/, mix/ (*.gx.bin), rel.tsv (the release engine's results,
group, name, ok, text), and traces/ (<scene>/gx.bin of the census build).
STEP rel: this tree with 0.6.0's switches against the release's own numbers: every record equal to the model and every clock count the same.
Not in it: dir_cull, dir_rej, dir_begu (newer than the release's runs) and the refusing store: the records alone.
STEP tiny, small, light, full, next, nalu: lists, streams, the streams of STALL with a store that refuses records for long (tb_geom --postall), clip lists, mixes, the light streams' save-state words, the 18 game traces, random streams that must differ
where the release engine does and nowhere else, and last the planted bugs (tb_mlight, tb_mfull, tb_mnext, tb_mnalu: +mut=N, gxsteps.STEP.muts); a bug counts as
caught when a stream differs or a check fires. Results: build/gxsteps/STEP.tsv; a job with a line there is not run again.
A run starts only while the machine's load is below --max-load; each has nice 10."""
import argparse, glob, os, re, subprocess, threading, time
ap = argparse.ArgumentParser(); ap.add_argument('data'); ap.add_argument('step', choices=('rel', 'tiny', 'small', 'light', 'full', 'next', 'nalu', 'dsa'))
ap.add_argument('--jobs', type=int, default=2); ap.add_argument('--max-load', default='24', help='a number, or a file with one, read before every start'); ap.add_argument('--dry', action='store_true')
ap.add_argument('--groups', help='only these, with commas between: list, stream, mix, swords, trace, random, bug, stall')
a = ap.parse_args(); ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '../..'))
D, B, S = os.path.abspath(a.data), ROOT + '/build/gxsteps/', a.step; OUT = B + S + '.tsv'
limit = lambda: float(open(a.max_load).read() if os.path.exists(a.max_load) else a.max_load)
lock, gate = threading.Lock(), threading.Lock()
def run(prog, args, t=900):
    with gate:                                                     # (one start at a time, so that the load is seen)
        while os.getloadavg()[0] >= limit(): time.sleep(5)
        time.sleep(.5)
    try: r = subprocess.run(['nice', '-n', '10', B + prog, *args], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=t); return r.returncode, r.stdout.decode('latin1')
    except subprocess.TimeoutExpired as e: return 124, (e.stdout or b'').decode('latin1')
nm = lambda p: os.path.basename(p)[:-7]
def info(rc, o):
    d, c, l, e = re.findall(r'(\d+) differ', o), re.findall(r'RTL (\d+) cycles', o), re.findall(r'last polygon (\d+)', o), re.findall(r'%Error: (.*)', o)
    ok = rc == 0 and bool(d) and d[-1] == '0' and not e
    return ok, f"rc {rc} RTL {c[-1] if c else '-'} last {l[-1] if l else '-'} {d[-1] if d else '-'} differ {len(e)}err {e[0][:140] if e else ''}".strip()
mr = lambda t: ['--mread', '1'] if 'dir_m32' in t else []
stream = lambda b, t, n, *x: info(*run(b, [*mr(t), *x, '--trace', t, '--frames', str(n)]))
REL = {}
if S == 'rel': REL = {tuple(l.split('\t')[:2]): re.findall(r'RTL \d+ last \S+', l) for l in open(D + '/rel.tsv')}
def same(g, t, n):
    ok, s = stream('tb_rel', t, n); r = REL.get((g, nm(t)))
    if nm(t) in ('dir_cull', 'dir_rej', 'dir_begu'): return ok, s + ' | records alone'
    return ok and bool(r) and r[0] in s, s + (f' | release {r[0]}' if r else ' | not in rel.tsv')
FR = {'burnout/gx-race': 22, 'kh358': 31, 'heartgold': 29}
def trace(b, r):
    rc, o = run(b, ['--fstat', '-v', '--trace', f'{D}/traces/{r}/gx.bin', '--frames', str(FR.get(r, 31 if r.startswith('replay/') else 17))], 3000)
    ok, s = info(rc, o); u = [float(x) for x in re.findall(r'^flush .*util ([\d.]+)', o, re.M)]
    return ok and bool(u), f'{s} util mean {sum(u) / max(len(u), 1):.2f} worst {max(u or [0]):.2f} n {len(u)}'
# the store refuses every record for N to 2N clocks after P% of the headers (four vertices of the front take about 50)
STALL, PO = ('dir_rej', 'dir_begu', 'dir_cull'), (('100', '50'), ('400', '20')); HOLD = ('GXFIN_HOLD_MUT', 'GXFIN_JB_MUT', 'GXFIN_JBR_MUT', 'GXFIN_VNIP_MUT')
def rnd(b, s, w):
    x = [run(k, ['--synth', '30', '--seed', str(s), *(['--wild'] if w else [])])[1] for k in ('tb_rel', b)]
    f = lambda o: sorted(re.findall(r'^frame \d+: .*DIFFER', o, re.M)); n = [re.findall(r'(\d+) differ', o)[-1:] for o in x]; e = [o.count('%Error') for o in x]
    return n[0] == n[1] and [q.split(':')[0] for q in f(x[0])] == [q.split(':')[0] for q in f(x[1])] and e == [0, 0] and bool(n[0]), f'release {n[0]} {e[0]}err, {b} {n[1]} {e[1]}err'
def bug(b, i, L, m):
    P = [(t, ['--postall', *p]) for p in PO for t in L if nm(t) in STALL] if m in HOLD else []       # (a bug of the hold needs the refusing store)
    for t, x in P + [(t, []) for t in L]:
        ok, s = info(*run(b, [f'+mut={i}', *mr(t), *x, *(['--swords'] if 'light' in nm(t) else []), '--trace', t, '--frames', '3'], 300))
        if not ok: return True, f'caught: {nm(t)} {s}'
    return False, 'NOT CAUGHT'
g = lambda p: sorted(glob.glob(f'{D}/{p}/*.gx.bin')); LI, ST, CL, MI = g('lists'), g('streams'), g('clip'), g('mix')
T18 = ('burnout/gx-forest burnout/gx-race ff4-newgame smoke-gx mkds-heavy-ss-gx replay/nsmb hg-goldenrod kh358 mkds-race-ss-gx replay/mkds replay/hg-ow '
       'gsdd-continue gsdd-battle kh-plaza kh-halloween replay/platinum-ow replay/hg-battle heartgold').split()
J = []; b = 'tb_' + S; add = lambda grp, n, f: J.append((grp, n, f))
if S == 'rel':
    for t in LI: add('list', nm(t), lambda t=t: same('list', t, 2))
    for t in ST + CL: add('stream', nm(t), lambda t=t: same('stream', t, 3))
else:
    for t in LI: add('list', nm(t), lambda t=t: stream(b, t, 2))
    for t in ST + CL: add('stream', nm(t), lambda t=t: stream(b, t, 3))
    for t in MI: add('mix', nm(t), lambda t=t: stream(b, t, 2))
    for t in ST:
        if 'light' in nm(t): add('swords', nm(t), lambda t=t: stream(b, t, 3, '--swords'))
    for r in T18: add('trace', r, lambda r=r: trace(b, r))
    for s in range(1, 9):
        for w in (0, 1): add('random', f'{s}{"w" * w}', lambda s=s, w=w: rnd(b, s, w))
    L = [t for t in ST if nm(t).startswith('dir_')] + [t for t in ST if not nm(t).startswith('dir_')] + CL + MI
    for i, m in enumerate(open(f'{ROOT}/sim/gpu3d/gxsteps.{S}.muts').read().split(), 1): add('bug', m, lambda i=i, m=m: bug('tb_m' + S, i, L, m))
for p in PO:
    for t in ST:
        if nm(t) in STALL: add('stall', f'{nm(t)}_{p[0]}_{p[1]}', lambda t=t, p=p: stream(b, t, 3, '--postall', *p))
if a.groups: J = [j for j in J if j[0] in a.groups.split(',')]
n0 = {}
for j in J: n0[j[0]] = n0.get(j[0], 0) + 1
print(S, ', '.join(f'{v} {k}' for k, v in n0.items()), flush=True)
need = ['tb_rel'] if S == 'rel' else [b] + ['tb_rel'] * ('random' in n0) + ['tb_m' + S] * ('bug' in n0)
miss = [p for p in need if not os.path.exists(B + p)] + [r for r in T18 if S != 'rel' and not os.path.exists(f'{D}/traces/{r}/gx.bin')]
if miss: print('missing:', *miss)
if a.dry or miss: raise SystemExit(bool(miss))
done = {tuple(l.split('\t')[:2]) for l in open(OUT)} if os.path.exists(OUT) else set(); J = [j for j in J if j[:2] not in done]
def work():
    while True:
        with lock:
            if not J: return
            j = J.pop(0)
        try: ok, s = j[2]()
        except Exception as e: ok, s = False, 'gxsteps_run.py: ' + repr(e)
        with lock:
            open(OUT, 'a').write(f'{j[0]}\t{j[1]}\t{"ok" if ok else "BAD"}\t{s}\n')
            if not ok: print('BAD', j[0], j[1], s[:200], flush=True)
W = [threading.Thread(target=work) for _ in range(a.jobs)]; [w.start() for w in W]; [w.join() for w in W]
R = [l.split('\t') for l in open(OUT)]
for k in n0: print(f'{k}: {sum(r[0] == k and r[2] == "ok" for r in R)} of {n0[k]} good')
