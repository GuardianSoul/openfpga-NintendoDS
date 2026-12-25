#!/usr/bin/env python3
"""gxsteps_cmp.py DATA A B [--jobs N] [--max-load L] [--groups list,stream,clip,mix,light,trace] [--seeds FIRST LAST]: two steps' programs (gxsteps.sh, build/gxsteps/tb_A and
tb_B) on the same inputs, records against the model and clocks against each other. Results: build/gxsteps/cmp_A_B.tsv (group, name, A's and B's verdict, then the clocks of
the whole stream, to the last polygon and of the sort, A / B); a stream with a line there is not run again. Last, by group: streams whose records are right on both, and how
many are slower, equal and faster on B, with the worst. light: sim/gpu3d/latecol/rnd.py's random light streams, seeds FIRST to LAST. --base TSV...: A's
results from these older tables, where A's program is older than the table (A is not run again)."""
import argparse, glob, os, re, subprocess, sys, threading, time
ap = argparse.ArgumentParser(); ap.add_argument('data'); ap.add_argument('a'); ap.add_argument('b'); ap.add_argument('--jobs', type=int, default=4); ap.add_argument('--max-load', default='60')
ap.add_argument('--groups', default='list,stream,clip,mix'); ap.add_argument('--seeds', type=int, nargs=2, default=(1, 300)); ap.add_argument('--stop', type=int, default=0, help='stop after so many bad streams')
ap.add_argument('--base', nargs='*', default=[])
o = ap.parse_args(); H = os.path.dirname(os.path.abspath(__file__)); ROOT = os.path.abspath(H + '/../..'); B = ROOT + '/build/gxsteps/'; OUT = f'{B}cmp_{o.a}_{o.b}.tsv'
limit = lambda: float(open(o.max_load).read().split()[0] if os.path.exists(o.max_load) else o.max_load)
lock, gate = threading.Lock(), threading.Lock()
def run(p, t, n, x):
    with gate:
        while os.getloadavg()[0] >= limit(): time.sleep(5)
        time.sleep(.2)
    try: r = subprocess.run(['nice', '-n', '10', f'{B}tb_{p}', '+verilator+error+limit+1000000', *x, '--trace', t, '--frames', str(n)], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=3000); s = r.stdout.decode('latin1'); rc = r.returncode
    except subprocess.TimeoutExpired: return 'timeout', '-', '-', '-', ''
    d, e = re.findall(r'(\d+) differ', s), re.findall(r'%Error: (.*)', s); g = lambda q: (re.findall(q, s) or ['-'])[-1]
    return ('ok' if rc == 0 and d and d[-1] == '0' and not e else f'BAD(rc {rc}, {d[-1] if d else "-"} differ, {len(e)} errors)'), g(r'RTL (\d+) cycles'), g(r'last polygon (\d+)'), g(r'so_done\): (.*)'), (e or [''])[0][:160]
FR = {'burnout/gx-race': 22, 'kh358': 31, 'heartgold': 29}; J = []; nm = lambda p: os.path.basename(p)[:-7]
for g in o.groups.split(','):
    if g == 'light': J += [(g, str(s), None, 3, []) for s in range(o.seeds[0], o.seeds[1] + 1)]
    elif g == 'trace': J += [(g, r, f'{o.data}/traces/{r}/gx.bin', FR.get(r, 31 if r.startswith('replay/') else 17), []) for r in ('burnout/gx-forest burnout/gx-race ff4-newgame smoke-gx mkds-heavy-ss-gx '
        'replay/nsmb hg-goldenrod kh358 mkds-race-ss-gx replay/mkds replay/hg-ow gsdd-continue gsdd-battle kh-plaza kh-halloween replay/platinum-ow replay/hg-battle heartgold').split()]
    else: J += [(g, nm(t), t, 2 if g in ('list', 'mix') else 3, ['--mread', '1'] if 'dir_m32' in t else []) for t in sorted(glob.glob(f'{o.data}/{dict(list="lists", stream="streams").get(g, g)}/*.gx.bin'))]
BA = {}
for f in o.base:
    if os.path.exists(f) and os.path.getmtime(f) > os.path.getmtime(f'{B}tb_{o.a}'):
        for l in map(lambda l: l.rstrip('\n').split('\t'), open(f)):
            if l[2] == 'ok': BA[l[0], l[1]] = ('ok', *(l[i].split(' / ')[0] for i in (4, 5, 6)), '')
done = {tuple(l.split('\t')[:2]) for l in open(OUT)} if os.path.exists(OUT) else set(); J = [j for j in J if j[:2] not in done]; bad = [0]
def work():
    while True:
        with lock:
            if not J or o.stop and bad[0] >= o.stop: return
            g, n, t, f, x = J.pop(0)
        if t is None: t = f'{B}light_{o.a}_{o.b}_{n}.bin'; subprocess.run([sys.executable, H + '/latecol/rnd.py', n, t], check=True)
        r = [BA.get((g, n)) or run(o.a, t, f, x), run(o.b, t, f, x)]
        if g == 'light': os.remove(t)
        with lock:
            open(OUT, 'a').write('\t'.join([g, n, r[0][0], r[1][0], *(f'{r[0][i]} / {r[1][i]}' for i in (1, 2, 3)), r[0][4] or r[1][4]]) + '\n')
            if r[1][0] != 'ok': bad[0] += 1; print(g, n, f'{o.a} {r[0][0]}, {o.b} {r[1][0]} {r[1][4]}', flush=True)
W = [threading.Thread(target=work) for _ in range(o.jobs)]; [w.start() for w in W]; [w.join() for w in W]
R = [l.rstrip('\n').split('\t') for l in open(OUT)] if os.path.exists(OUT) else []
for g in o.groups.split(','):
    r = [l for l in R if l[0] == g]; ok = [l for l in r if l[2] == l[3] == 'ok']; print(f'{g}: {len(r)} run, records right on {o.a} {sum(l[2] == "ok" for l in r)}, on {o.b} {sum(l[3] == "ok" for l in r)}')
    for i, w in ((4, 'whole stream'), (5, 'to the last polygon')):
        c = [(int(b) - int(a), int(a), l[1]) for l in ok for a, b in [l[i].split(' / ')] if a.isdigit() and b.isdigit()]
        if c: print(f'  clocks, {w}: {o.b} slower on {sum(x[0] > 0 for x in c)}, equal on {sum(x[0] == 0 for x in c)}, faster on {sum(x[0] < 0 for x in c)}; sum {sum(x[1] for x in c)} -> {sum(x[0] + x[1] for x in c)}'
                    + (f'; worst {", ".join(f"{x[2]} {x[0]:+d} of {x[1]}" for x in sorted(c, reverse=True)[:4])}' if max(c)[0] > 0 else ''))
