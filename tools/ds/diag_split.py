#!/usr/bin/env python3
"""Split an NDSDiag log (.ndg) into late and on-time game frames.

    diag_split.py LOG.ndg [--target N] [--from F] [--to F] [--csv OUT]

A game frame is the run of video frames up to and including one with a 3D swap (g_swap). Its length is the number
of video frames it took; the game's own cadence is the most common length (or --target N, e.g. 2 for a 30 fps game).
A game frame longer than that is late. Per class: how many game frames, then each counter's mean per game frame and
per video frame (the counters are clk_sys clocks or line counts per video frame, as diag_log.py prints them), and
the render-late values (r_first_late: the first late line, r_min_lead: the least lead) as their mean.
--from / --to: only the video frames in that range (the recorder's frame numbers, as diag_log.py --frames prints).
"""
import argparse
import os
import sys
from collections import Counter

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import diag_log as dl  # noqa: E402

VALS = ('r_first_late', 'r_min_lead', 'g_polys', 'g_verts', 'ds_frame')


def game_frames(rows):
    """[(rows of one game frame)], each ending at a frame with a swap; a trailing run without a swap is dropped"""
    out, cur = [], []
    for r in rows:
        cur.append(r)
        if r.get('g_swap', 0) > 0:
            out.append(cur)
            cur = []
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('log')
    ap.add_argument('--target', type=int, help='the game\'s video frames per game frame (default: the most common)')
    ap.add_argument('--from', dest='f0', type=int)
    ap.add_argument('--to', dest='f1', type=int)
    ap.add_argument('--csv')
    a = ap.parse_args()
    lg = dl.Log(a.log)
    rows = dl.play(dl.Log.deltas(lg.frame_recs, lg.ne, lg.nv))
    if a.f0 is not None:
        rows = [r for r in rows if r['frame'] >= a.f0]
    if a.f1 is not None:
        rows = [r for r in rows if r['frame'] <= a.f1]
    gfs = game_frames(rows)
    if not gfs:
        sys.exit('no 3D swap in the recorded frames: no game frames to split')
    lens = [sum(r['span'] for r in g) for g in gfs]
    target = a.target or Counter(lens).most_common(1)[0][0]
    names = dl.event_names(lg.ne)
    evs = [n for n in names if n in rows[0]]
    vals = [v for v in VALS if v in rows[0]]
    print(f'{a.log}: {len(rows)} video frames, {len(gfs)} game frames; cadence {target} video frames per game frame '
          f'({"given" if a.target else "most common"}); lengths {dict(sorted(Counter(lens).items()))}')
    classes = {'on time': [g for g, n in zip(gfs, lens) if n <= target], 'late': [g for g, n in zip(gfs, lens) if n > target]}
    table = {}
    for c, gs in classes.items():
        if not gs:
            continue
        nv = sum(sum(r['span'] for r in g) for g in gs)
        t = {e: sum(r[e] for g in gs for r in g) for e in evs}
        table[c] = (len(gs), nv, t, {v: sum(r[v] for g in gs for r in g) / sum(len(g) for g in gs) for v in vals})
    hdr = f'  {"counter":16s}' + ''.join(f' {c + " /game fr":>18s} {c + " /video fr":>18s}' for c in table)
    print(f'\n  game frames: ' + ', '.join(f'{c} {n} ({nv} video frames)' for c, (n, nv, _, _) in table.items()))
    print(hdr)
    for e in evs:
        print(f'  {e:16s}' + ''.join(f' {t[e] / n:18.1f} {t[e] / nv:18.1f}' for n, nv, t, _ in table.values()))
    for v in vals:
        print(f'  {v:16s}' + ''.join(f' {m[v]:18.1f} {"":18s}' for _, _, _, m in table.values()))
    if 'on time' in table and 'late' in table:
        print('\n  late / on time, per video frame (what grows when the game misses its frame):')
        n0, v0, t0, _ = table['on time']
        n1, v1, t1, _ = table['late']
        for e in evs:
            p0, p1 = t0[e] / v0, t1[e] / v1
            print(f'  {e:16s} {p1 / p0 if p0 else float("inf") if p1 else 1.0:8.2f}')
    if a.csv:
        with open(a.csv, 'w') as f:
            f.write('first_frame,last_frame,video_frames,late,' + ','.join(evs + vals) + '\n')
            for g, n in zip(gfs, lens):
                f.write(f'{g[0]["frame"]},{g[-1]["frame"]},{n},{int(n > target)},' +
                        ','.join(str(sum(r[e] for r in g)) for e in evs) + ',' +
                        ','.join(str(max(r[v] for r in g)) for v in vals) + '\n')


if __name__ == '__main__':
    main()
