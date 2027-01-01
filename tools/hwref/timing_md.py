#!/usr/bin/env python3
"""Write release/TIMING.md: the Pocket core against a real DS, per probe row.

    timing_md.py --ds DSDIR --pocket POCKETDIR --core "NAME" --name 058sr \
                 [--prev OLDDIR --prev-name 0.5.5] --out release/TIMING.md

DSDIR and POCKETDIR are hwref result folders (the DS's SD /hwref/, and the
Pocket's save decoded by sav_extract.py). The same hwref.nds runs on both.
Each probe file has an entry in FILES: its area, the columns that identify a
row, its timing columns (shown as Pocket / DS) and its exact columns (must be
equal, such as read values and polygon counts). Rows are matched on the key
columns; a row only one side has is left out and counted.

The layout follows openfpga-PlayStation's TIMING.md: a headline, the last release beside
this build, every area weighted equally beside the row total, exact checks and
what is not scored. On top of that each area says how many of its rows are
slower than the DS and how many faster: the share within 10 % counts both as
misses, but only the slower ones cost a game time.
"""
import argparse
import csv
from collections import defaultdict
from statistics import median
from pathlib import Path

AREAS = ['CPU', 'Caches and memory', 'Cache misses (inferred from timing)', 'Write buffer',
         'DMA and bus contention', 'Timers', 'VRAM', 'Geometry', '3D rendering', 'Sound']

# file: (area, title, key columns, timing columns, exact columns[, options])
# options: 'workload': columns that must be equal for a row to be compared (the
# same work on both sides); 'timeline': cumulative timestamps, shown but not
# counted in the shares; 'median_over': a repetition column, rows reduced to their
# median (timer reps start at random prescaler phases, so the minimum is a sampling
# extreme: whether one of the reps landed in the lowest poll bucket); 'poll_step':
# also the spacing of the reps' values (the polling loop's period, when they fall on
# an even lattice); 'tick_tol': exact columns where a count read of a running timer
# may differ by 1 (a single read at a tick edge); 'split': (column,
# {value: (area, title, extra options)}) shows a file as one section per value
# of that column, each in its own area (values not listed are left out);
# 'not_implemented': text for a section whose exact checks test a feature the
# core lacks: shown, not counted, and listed under the exact checks.
# 'lead': timing columns that are not times but how far ahead a unit ran (RDLINES_COUNT: the 3D renderer's lines
# of lead): shown beside the DS's, never scored or called faster/slower (a smaller lead is less margin, not speed).
FILES = {
    'cputime.csv': ('CPU', 'ARM9 instruction timing (cycles per op x100)', ['op'], ['cyc_per_op_x100'], []),
    'cputime_timers.csv': ('Timers', 'Timer start, overflow and reload (median over repetitions; poll_step: the '
                           'spacing of the repetitions\' values, the polling loop\'s period)',
                           ['case', 'prescaler', 'reload'], ['value', 'poll_step'], [],
                           {'median_over': 'rep_or_n', 'poll_step': True}),
    'memtime.csv': ('Caches and memory', 'ARM9 memory access per region (cycles per access x100)',
                    ['test', 'region', 'width', 'op'], ['cyc_per_access_x100'], [], {'workload': ['n1', 'n2']}),
    'memtime_gx.csv': ('Geometry', 'DMA into the geometry port (cycles per word x100)',
                       ['test', 'region', 'width', 'op'], ['cyc_per_access_x100'], []),
    'cacheorg.csv': ('Caches and memory', 'Cache organisation: hits, misses, strides',
                     ['cache', 'rr', 'test', 'stride', 'n', 'j'], ['avg_x100', 'misses'], [],
                     {'inferred': {'misses': 'Cache misses (inferred from timing)'}, 'skip_key': ('test', 'calib')}),
    'wbuf.csv': ('Write buffer', 'ARM9 write buffer: issue and drain (x100)',
                 ['case', 'pattern', 'mode', 'op', 'k', 'addr', 'nops', 'delay', 'load', 'reps'],
                 ['issue_x100', 'drained_x100'], []),
    'dmacpu.csv': ('DMA and bus contention', 'DMA against a CPU loop (contention)', ['variant', 'dma', 'k'],
                   ['dma_plus_loop', 'loop_alone', 'dma_alone'], []),
    'dmacpu_collide.csv': ('DMA and bus contention', 'CPU and DMA on the same word (order)', ['case', 'dma', 'offset'], [], ['value']),
    'dmaslip.csv': ('DMA and bus contention', 'DMA start and CPU slip per route', ['route', 'kind', 'n_target', 'n_loops', 'l_loops', 'flag'],
                    ['avg_x100'], []),
    'openq.csv': ('Caches and memory', 'Open questions', ['test', 'case', 'trial'], [], ['value'],
                  {'split': ('test', {
                      'cascade': ('Timers', 'Timer cascade: samples where TM3 counts late after a TM2 overflow', {}),
                      'mpu': ('Caches and memory', 'MPU: instructions run after a CP15 write removes code permission',
                              {'not_implemented': 'MPU protection aborts (the core has no permission checks; -1 is no abort)',
                               'drop_key': ('case', 'info')})})}),
    'tmcnt.csv': ('Timers', 'Timer counter reads', ['case', 'timer'], [], ['written', 'read16', 'read32_hi', 'read32_lo'],
                  {'tick_tol': {'read32_lo': ('case', ('h8_low',))},
                   'note': 'h8_low starts the timer at F/1 with a byte store and reads its count two loads later: one '
                           'read at a 33 MHz tick edge, so it is taken as the same within 1 tick (marked "±1"). The '
                           'probe has no repetitions yet for a median.'}),
    'vramcnt.csv': ('VRAM', 'VRAM bank mapping and access', ['case', 'n', 'kind'], ['mean_cycles_x100'],
                    ['mapped', 'unmapped', 'other', 'first_value']),
    'gxtime_summary.csv': ('Geometry', 'Geometry commands (cycles per command body x100)',
                           ['test', 'writes_per_body', 'prefix_writes'], ['cyc_per_body_x100', 'iso_med'], []),
    'gxtime_swap.csv': ('Geometry', 'SWAP_BUFFERS to the next frame', ['line', 'param', 'rep'], ['cycles'], ['vcount_end']),
    'gxtime_stall.csv': ('Geometry', 'Geometry FIFO stall timeline (cumulative, not counted)', ['test', 'i'], ['t'], [],
                         {'timeline': True}),
    'gxcount.csv': ('Geometry', 'Polygon and vertex counts (RAM_COUNT)', ['probe'], [], ['polys', 'verts', 'overflow', 'polys_late', 'verts_late'],
                    {'note': 'Known difference: no polygons are lost. The probe reads RAM_COUNT when GXSTAT busy clears; '
                             'on the Pocket busy follows the DS timing model while the geometry engine (about 1.7x slower in busy scenes as of 0.5.5) is '
                             'still storing, so the count read is the part stored so far. GXSTAT is not compared: its box-test bit '
                             'keeps the last BOX_TEST result, which depends on what ran before (the DS row comes from a '
                             'partial run without gxtime). polys_late/verts_late (gxcount v5, read once the count is stable) match the '
                             'DS except two known rules: the DS counter keeps counting past a full RAM, and the DS stops '
                             'sharing strip vertices at very large W (2 vertices more).'}),
    'gxmix.csv': ('Geometry', 'Game-like command mixes through DMA', ['mix', 'rep'], ['t_dma', 't_idle'],
                  ['polys', 'verts'], {'workload': ['commands', 'words', 'entries'],
                  'note': 'Polygon counts: see RAM_COUNT above (read before the engine has stored them). t_dma is '
                          'different because on the Pocket the command FIFO holds 512 entries before it stalls the DMA, against 256 on the DS (0.5.5 no longer spills to SDRAM).'}),
    'late3d.csv': ('3D rendering', 'Rendering against the scanline deadline (RDLINES: lines of lead)', ['test'], ['rdlines_min'],
                   ['polys', 'verts'], {'lead': ('rdlines_min',),
                    'note': "RDLINES_COUNT is the 3D renderer's smallest lead in a frame, in lines ahead of the line the "
                            "display composes: not a time. The DS renders into a 48-line buffer and reads 46 when it keeps up. "
                            "The core's raster runs ahead through a ring in SDRAM (up to the whole frame; per line it renders "
                            "at the DS's rate, docs/core-vs-ds.md R240), and its counter takes lines finished minus the line "
                            "composed, so a frame finished early still reads 1 at its last line where the DS reads 46 "
                            "(core-vs-ds J19a). Shown, not scored; whether a line is drawn in time is load3d's underflow check."}),
    'load3d4.csv': ('3D rendering', 'Render load: n quads s px wide on every line, textured or sloped (load3d v4)',
                    ['group', 'n', 's', 'variant'], ['rdlines_min'], ['underflow', 'polys', 'verts'],
                    {'lead': ('rdlines_min',),
                     'note': 'underflow: whether any line was drawn late (DISP3DCNT bit 12), the render-speed check. The DS '
                             'renders about 8.0 system ticks a polygon + 0.99 a pixel per line (R142/R240) and fetches texels '
                             'at no cost; the core draws untextured and shared-texel loads in time but scattered texels (a new '
                             'VRAM block every pixel) reach VRAM too slowly (the texture path, docs/core-vs-ds.md). '
                             'rdlines_min is the lead in lines, shown, not scored (see the rendering against the deadline).'}),
    'late3d_restart.csv': ('3D rendering', 'Renderer restart after an overload', [], [], ['overload_vcount', 'light_vcount']),
    'rules3d_fog_sweep.csv': ('3D rendering', 'Depth values (fog sweep)', ['sub', 'strip', 'target_depth'], [], ['depth']),
    # pocketops.nds (2026-12-22): the DS side of lat2d is docs/results/ds-probes-20261222/ds, of dsunits its DS run
    'gxwords.csv': ('Geometry', 'DMA3 into the GX FIFO, per word by FIFO entries', ['case'], ['dma_x100_8_40'], []),
    'dsunits_gx.csv': ('Geometry', 'Sustained cost of one operation in a long DMA list', ['case'], ['busy_x100', 'last_x100'],
                       ['polys2', 'verts2'],
                       {'note': 'busy ends at GXSTAT idle, which on the Pocket follows the DS timing model; last ends when the '
                                'last polygon is stored, the core\'s own engine.'}),
    'dsunits_gxstr.csv': ('Geometry', 'ARM9 stores to the geometry ports (x100)', ['port', 'nops'], ['x100_per_store'], []),
    'dsunits_dma.csv': ('DMA and bus contention', 'DMA3 copies and fills (cycles per unit x100)', ['src', 'dst', 'bits'],
                        ['x100_per_unit'], []),
    'lat2d_vramload.csv': ('VRAM', 'ARM9 loads from VRAM in display (line 96) and VBlank (line 192) (x100)', ['kernel', 'line'],
                           ['mean_cycles_per_op_x100'], []),
    'lat2d_vramwait.csv': ('VRAM', 'ARM9 loads and stores to VRAM, palette, OAM in display and VBlank (256 of each)',
                           ['target', 'op', 'line'], ['ticks_for_256'], []),
    'lat2d_hblank.csv': ('Timers', 'HBlank flag and interrupt handler after the start of the line', ['line'],
                         ['vcount_to_hblank_flag', 'vcount_to_hblank_irq'], []),
    'lat2d_rows_crc.csv': ('VRAM', '2D register, palette, VRAM and OAM writes at each tick of a line: captured rows (lat2d)',
                           ['row'], [], ['crc16'], {'note': 'Row checksums; 16 rows a test, tests in lat2d_writes.csv\'s order.'}),
    'lat2d_v5_rows_crc.csv': ('VRAM', 'The same, lat2d v5\'s tests', ['row'], [], ['crc16']),
    'lat2d_dma_crc.csv': ('VRAM', 'HBlank DMA of palette entries: the captured first pixel of each line', ['row'], [], ['crc16']),
    'busload.csv': ('DMA and bus contention', 'ARM9 kernels while 3D and capture run', ['load', 'kernel'], ['avg_x100'], []),
    'stress3d.csv': ('Geometry', 'Worst-case lists: DMA start to GXSTAT idle (stress3d)', ['scene'], ['t_geom'], ['polys', 'verts'],
                     {'note': 't_engine is not compared: v3 (the DS run) counted the CPU\'s packing time in it.'}),
    'sndq_index.csv': ('Sound', 'Sound FIFO segments', ['segment', 'unit'], [], ['samples', 'unwritten_words']),
    'sndq_s1_levels.csv': ('Sound', 'PCM16 output levels', ['level_index'], [], ['pcm16']),
}


def rows(path):
    if not path.exists():
        return None
    lines = [l for l in path.read_text(errors='replace').splitlines() if l and not l.startswith('#')]
    return list(csv.DictReader(lines))


def poll_step(vs, gap=3.0):
    """the lattice spacing of repeated polled measurements: the values cluster in buckets one poll apart.
    The span between the outer buckets over the polls in it (each gap a whole number of the smallest gap), when the
    buckets fall evenly (every gap within a quarter poll of a whole number of polls); else None"""
    vs = sorted(vs)
    b = [[vs[0]]]
    for v in vs[1:]:
        (b[-1].append(v) if v - b[-1][-1] < gap else b.append([v]))
    c = [sum(x) / len(x) for x in b]
    if len(c) < 4:
        return None
    d = [y - x for x, y in zip(c, c[1:])]
    s0 = min(d)
    if s0 <= 0 or any(abs(g / s0 - round(g / s0)) > 0.25 for g in d):
        return None
    n = sum(round(g / s0) for g in d)                 # polls between the outer buckets, gap by gap
    return (c[-1] - c[0]) / n if n else None


def reduce_median(rs, key, timing, step=False):
    groups = {}
    for r in rs:
        groups.setdefault(tuple(r.get(c, '') for c in key), []).append(r)
    out = []
    for k, g in groups.items():
        o = dict(g[0])
        for c in timing:
            vs = sorted(v for v in (num(r.get(c)) for r in g) if v is not None)
            if vs:
                m = len(vs) // 2
                o[c] = str(vs[m] if len(vs) % 2 else (vs[m - 1] + vs[m]) / 2)
        if step:
            vs = [v for v in (num(r.get('value')) for r in g) if v is not None]
            ps = poll_step(vs) if len(vs) >= 8 else None
            o['poll_step'] = f'{ps:.2f}' if ps else ''
        out.append(o)
    return out


def num(v):
    try:
        return float(v)
    except (TypeError, ValueError):
        return None


def fmt(v):
    f = num(v)
    if f is None:
        return v or ''
    return f'{f:.0f}' if f == int(f) else f'{f:.2f}'


# file: the key columns that name a group of rows in the lists of slower and faster groups
GROUP = {
    'cputime.csv': ('op',), 'cputime_timers.csv': ('case',), 'memtime.csv': ('test', 'region', 'op'),
    'memtime_gx.csv': ('test', 'region', 'op'), 'cacheorg.csv': ('cache', 'test'), 'wbuf.csv': ('case', 'op'),
    'dmacpu.csv': ('variant', 'dma'), 'dmaslip.csv': ('route', 'kind'), 'vramcnt.csv': ('case',),
    'gxtime_summary.csv': ('test',), 'gxtime_swap.csv': (), 'gxmix.csv': ('mix',), 'late3d.csv': ('test',),
}
# what a timing column is, where its name does not say
COLS = {'cyc_per_access_x100': 'per access', 'cyc_per_op_x100': 'per op', 'avg_x100': 'average', 'mean_cycles_x100': 'mean',
        'iso_med': 'one command alone', 'cyc_per_body_x100': 'sustained', 't_dma': 'DMA until the last word is taken',
        't_idle': 'until the engine is idle', 'dma_plus_loop': 'DMA and loop together', 'loop_alone': 'the loop alone',
        'dma_alone': 'the DMA alone'}


# probes that end on GXSTAT's busy flag or the FIFO's level. On the Pocket these follow the DS's timing while the geometry
# engine is still working, so a ratio under 1 does not mean a faster engine: left out of the list of faster groups
BUSY_FLAG = ('gxtime_summary.csv', 'gxtime_swap.csv', 'gxmix.csv')


def jobs_of():
    """(name, area, title, key, timing, exact, options, row filter)"""
    out = []
    for name, spec in FILES.items():
        area, title, key, timing, exact_cols = spec[:5]
        opt = spec[5] if len(spec) > 5 else {}
        if opt.get('split'):
            col, parts = opt['split']
            for val, (ar, ti, extra) in parts.items():
                out.append((name, ar, ti, key, timing, exact_cols, {**opt, **extra}, (col, val)))
        else:
            out.append((name, area, title, key, timing, exact_cols, opt, None))
    return out


def load(dirs, job):
    """the job's rows on the DS and on the Pocket ({key: row} each) and the keys both ran with the same work; None
    without a result on one side. Second: the notes on rows left out"""
    name, _, _, key, timing, _, opt, filt = job
    notes = []
    d, p = (rows(x / name) for x in dirs)
    if filt:
        keep = lambda r: r.get(filt[0]) == filt[1] and not (
            opt.get('drop_key') and r.get(opt['drop_key'][0]) == opt['drop_key'][1])
        d = [r for r in d if keep(r)] if d else d
        p = [r for r in p if keep(r)] if p else p
    if d and p and opt.get('median_over'):
        tv = [c for c in timing if c != 'poll_step']
        d = reduce_median(d, key, tv, opt.get('poll_step'))
        p = reduce_median(p, key, tv, opt.get('poll_step'))
    if not d or not p:
        if d or p:
            notes.append(f'{name}: {"no Pocket result" if d else "no DS result"}')
        return None, notes
    dk = {tuple(r.get(k, '') for k in key): r for r in d}
    pk = {tuple(r.get(k, '') for k in key): r for r in p}
    common = [k for k in pk if k in dk]
    if len(pk) != len(common) or len(dk) != len(common):
        notes.append(f'{name}: {len(common)} rows on both, {len(dk) - len(common)} DS-only, {len(pk) - len(common)} Pocket-only')
    wl = [c for c in opt.get('workload', []) if c in d[0] and c in p[0]]
    diff_wl = {k for k in common if any(dk[k][c] != pk[k][c] for c in wl)}
    if diff_wl:
        notes.append(f'{name}: {len(diff_wl)} rows ran a different workload ({", ".join(wl)}), left out')
        common = [k for k in common if k not in diff_wl]
    sk = opt.get('skip_key')
    if sk and sk[0] in key:                           # calibration rows: shown elsewhere, not scored
        common = [k for k in common if not k[key.index(sk[0])].startswith(sk[1])]
    if not common:
        return None, notes
    cols = lambda cs: [c for c in cs if c in d[0] and c in p[0]]
    return (dk, pk, common, cols(timing), cols(job[5])), notes


def same_value(job, k, c, dv, pv):
    """'yes', '±1' (a timer read at a tick edge) or '' (different)"""
    key, opt = job[3], job[6]
    if dv == pv or (num(dv) is not None and num(dv) == num(pv)):
        return 'yes'
    tol = opt.get('tick_tol', {}).get(c)
    if tol and k[key.index(tol[0])] in tol[1]:
        try:
            if abs(int(dv, 16) - int(pv, 16)) <= 1:
                return '±1'
        except ValueError:
            pass
    return ''


class Score:
    """one Pocket run against the DS. rows: (file, title, key, column) -> (area, group, DS value, ratio or None),
    the scored timing rows; checks: the same key -> (area, matches)"""

    def __init__(self, ds, pocket):
        self.rows, self.checks, self.notes, self.notimpl, self.data = {}, {}, [], [], []
        for job in jobs_of():
            name, area, title, key, _, _, opt, _ = job
            got, notes = load((ds, pocket), job)
            self.notes += notes
            if not got:
                continue
            self.data.append((job, got))
            dk, pk, common, tcols, ecols = got
            if opt.get('not_implemented') and ecols:
                self.notimpl.append(f'{area}: {opt["not_implemented"]}, {len(common) * len(ecols)} checks')
            for k in common:
                for c in tcols:
                    dv, pv = num(dk[k].get(c)), num(pk[k].get(c))
                    if dv is None or pv is None or opt.get('timeline') or dv == pv == 0 or c in opt.get('lead', ()):
                        continue                      # both zero: shown, not scored (says nothing about timing)
                    g = ' / '.join(k[key.index(x)] for x in GROUP.get(name, key))
                    self.rows[(name, title, k, c)] = (opt.get('inferred', {}).get(c, area), g, dv, pv / dv if dv else None)
                if not opt.get('not_implemented'):
                    for c in ecols:
                        self.checks[(name, title, k, c)] = (area, bool(same_value(job, k, c, dk[k].get(c, ''), pk[k].get(c, ''))))


def verdict(ratio):
    """a zero DS value with a non-zero Pocket one (no ratio) is slower"""
    if ratio is None or ratio > 1.10:
        return 'slower'
    return 'faster' if ratio < 0.90 else ''


def within(rs, lim):
    return sum(r is not None and abs(r - 1) <= lim for r in rs)


def pct(x, n):
    return f'{100 * x / n:.0f}%' if n else '-'


def group_list(new, old, want, limit):
    """the groups with rows on the side want ('slower' or 'faster'), farthest from the DS first: rows on that side of the
    group's rows, the median ratio of those rows, and the group's median ratio in the previous run"""
    g, o = defaultdict(list), defaultdict(list)
    for src, dst in ((new, g), (old, o)):
        for (name, title, _, c), (area, grp, dv, r) in (src.rows if src else {}).items():
            if not area.startswith('Cache misses') and not (want == 'faster' and name in BUSY_FLAG):
                dst[(area, name, grp, c)].append(r)
    got = []
    for key, rs in g.items():
        hit = [r for r in rs if verdict(r) == want and r is not None]
        if hit:
            got.append((median(hit), key, len(hit), len(rs), [r for r in o.get(key, []) if r is not None]))
    got.sort(key=lambda x: (-x[0] if want == 'slower' else x[0], x[1]))
    # groups of one probe and measurement with the same ratios (the byte, halfword and word loads of a region) share a line
    mrg = {}
    for med, (ar, name, grp, c), n, tot, o in got:
        om = f'{median(o):.2f}x' if o else '-'
        m = mrg.setdefault((ar, name, c, f'{med:.2f}x', om), [[], 0, 0])
        m[0].append(grp or '-')
        m[1] += n
        m[2] += tot
    got = [(ar, ', '.join(g), c, n, tot, om, med) for (ar, _, c, med, om), (g, n, tot) in mrg.items()]
    return got, got[:limit]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--ds', type=Path, required=True)
    ap.add_argument('--pocket', type=Path, required=True)
    ap.add_argument('--core', required=True, help='the Pocket build measured, for the header')
    ap.add_argument('--name', default='this build', help='its short name, for the column heads')
    ap.add_argument('--prev', type=Path, help='an earlier Pocket run (the last release) to show beside it')
    ap.add_argument('--prev-name', default='previous')
    ap.add_argument('--prev-core', help='the earlier build, for the header')
    ap.add_argument('--ds-note', default='a real DS', help='the DS measured, for the header')
    ap.add_argument('--note', action='append', default=[], help='a line under the headline (what changed since the run)')
    ap.add_argument('--load', type=Path, help='markdown for the Geometry under load section (the stress3d run)')
    ap.add_argument('--top', type=int, default=25, help='groups in the slower list')
    ap.add_argument('--out', type=Path, required=True)
    a = ap.parse_args()
    new = Score(a.ds, a.pocket)
    old = Score(a.ds, a.prev) if a.prev else None
    nm, pn = a.name, a.prev_name

    def ratios(sc, area=None):
        return [v[3] for v in sc.rows.values() if area in (None, v[0])]
    areas = [x for x in AREAS if ratios(new, x)]

    def counts(rs):
        sl = [r for r in rs if verdict(r) == 'slower']
        return len(sl), sum(r is None or r >= 2 for r in sl), sum(verdict(r) == 'faster' for r in rs)
    al = ratios(new)
    sl, sl2, fa = counts(al)
    ex = [ok for _, ok in new.checks.values()]
    head = (f'Headline. {pct(within(al, 0.10), len(al))} of {len(al):,} timing rows are within 10 % of the DS'
            + (f' ({pn}: {pct(within(ratios(old), 0.10), len(ratios(old)))} of {len(ratios(old)):,})' if old else '')
            + f'. {pct(fa, len(al))} read faster than that, {pct(sl, len(al))} slower ({sl2} rows take twice the DS\'s time or more). '
            f'Exact checks: {sum(ex):,} of {len(ex):,}'
            + (f' ({pn}: {sum(ok for _, ok in old.checks.values()):,} of {len(old.checks):,})' if old else '') + '.')
    out = ['# Timing: the Pocket core against a real DS', '',
           f'{a.core} against {a.ds_note}, with the same test ROM (`hwref.nds`, `sw/hwref`).'
           + (f' The {pn} column is {a.prev_core or pn}, the same test.' if old else '')
           + ' Each probe times its operation with the console\'s own timers. On the Pocket the results go into the '
           'game save (the core has no flashcart SD) and are decoded with `tools/hwref/sav_extract.py`.', '', head, '']
    for n in a.note:
        out += [n, '']
    out += ['Ratios are Pocket / DS: 1.000 is equal, above 1 the Pocket is slower, below 1 faster. '
            'Generated by `tools/hwref/timing_md.py`.', '',
            '## How close, per area', '',
            'Share of timing rows within 2 % / 5 % / 10 % of the DS, then the rows outside 10 % by side. A faster row is a '
            'difference from the DS too, but it costs a game no time (the geometry rows are an exception, see Geometry '
            'under load). These shares describe the probes here, not game '
            'compatibility.', '',
            '| Area | Rows |' + (f' {pn}: ≤10 % |' if old else '') + f' {nm}: ≤2 % / ≤5 % / ≤10 % | Slower | of those 2x or more | Faster |',
            '|---|---:|' + ('---:|' if old else '') + '---|---:|---:|---:|']

    def three(rs, b=''):
        return ' / '.join(pct(within(rs, x), len(rs)) for x in (0.02, 0.05, 0.10))

    def line(name, rs, ors, b=''):
        n1, n2, n3 = counts(rs)
        cells = [name, str(len(rs))] + ([pct(within(ors, 0.10), len(ors))] if old else []) + [
            three(rs), f'{n1} ({pct(n1, len(rs))})', str(n2), f'{n3} ({pct(n3, len(rs))})']
        return '| ' + ' | '.join(f'{b}{c}{b}' for c in cells) + ' |'
    for ar in areas:
        out.append(line(ar, ratios(new, ar), ratios(old, ar) if old else []))
    out.append(line('All', al, ratios(old) if old else [], '**'))

    def eq(sc, f):
        v = [f(ratios(sc, ar)) for ar in areas if ratios(sc, ar)]
        return f'{100 * sum(v) / len(v):.0f}%'
    share = lambda x: (lambda rs: within(rs, x) / len(rs))
    out.append('| Areas weighted equally | - |' + (f' {eq(old, share(0.10))} |' if old else '')
               + ' ' + ' / '.join(eq(new, share(x)) for x in (0.02, 0.05, 0.10))
               + f' | {eq(new, lambda rs: counts(rs)[0] / len(rs))} | - | {eq(new, lambda rs: counts(rs)[2] / len(rs))} |')
    out += ['', 'Exact checks (results that must equal the DS\'s, such as read values and polygon counts):', '',
            '| Area | Checks |' + (f' {pn} matching |' if old else '') + f' {nm} matching |', '|---|---:|' + ('---:|' if old else '') + '---:|']
    for ar in AREAS:
        e = [ok for x, ok in new.checks.values() if x == ar]
        oe = [ok for x, ok in old.checks.values() if x == ar] if old else []
        if e:
            out.append(f'| {ar} | {len(e)} |' + (f' {sum(oe)} of {len(oe)} |' if old else '') + f' {sum(e)} of {len(e)} |')
    miss = defaultdict(lambda: [0, 0])
    for (name, title, _, c), (ar, ok) in new.checks.items():
        miss[(ar, title, name, c)][0] += not ok
        miss[(ar, title, name, c)][1] += 1
    miss = [(k, v) for k, v in miss.items() if v[0]]
    if miss:
        out += ['', 'Which checks differ:', '', '| Area | Probe | Value | Differ |', '|---|---|---|---:|']
        out += [f'| {ar} | {title} (`{name}`) | {c} | {v[0]} of {v[1]} |' for (ar, title, name, c), v in
                sorted(miss, key=lambda x: (AREAS.index(x[0][0]), -x[1][0]))]

    def glist(want, limit, title, text):
        full, top = group_list(new, old, want, limit)
        res = ['', title, '', text + (f' The {len(top)} farthest of {len(full)} groups.' if len(full) > len(top) else ''), '',
               '| Area | What | Measurement | Rows |' + (f' {pn} |' if old else '') + f' {nm} |', '|---|---|---|---:|' + ('---:|' if old else '') + '---:|']
        for ar, what, c, n, tot, om, med in top:
            res.append(f'| {ar} | {what} | {COLS.get(c, c)} | {n} of {tot} |' + (f' {om} |' if old else '') + f' {med} |')
        return res
    if a.load:
        out += ['', '## Geometry under load', '', *a.load.read_text().strip().splitlines()]
    out += glist('slower', a.top, '## Where the Pocket is slower',
                 'Groups of rows more than 10 % slower than the DS, slowest first: the rows of the group that are slower, and '
                 'their median ratio.' + (f' The {pn} column is the median over the whole group.' if old else ''))
    out += glist('faster', 12, '## Where the Pocket is faster',
                 'The same for rows more than 10 % faster. The Pocket\'s main memory answers sooner than the DS\'s, so cache '
                 'fills and uncached accesses to it take less time. The geometry command probes are left out (see Geometry under '
                 'load).')
    out += ['', '## What is not counted', '',
            '- Cumulative timelines, calibration rows and rows where both sides read 0 are shown or left out, not scored. '
            'A DS value of 0 against a non-zero Pocket value counts as slower.',
            '- RDLINES_COUNT (3D rendering) is a lead in lines, not a time: shown beside the DS\'s, not scored.',
            '- Cache misses are inferred from timing, so they have their own row and are not in the two lists above.']
    out += [f'- Not implemented in the core: {n}.' for n in new.notimpl]
    out += [f'- Not compared (a probe version or case only one side ran): {u}.' for u in new.notes]

    sections = defaultdict(list)
    for job, (dk, pk, common, tcols, ecols) in new.data:
        name, area, title, key, _, _, opt, _ = job
        tl = [f'### {title} (`{name}`)', '']
        if opt.get('note'):
            tl += [opt['note'], '']
        if tcols:
            tl += ['| ' + ' / '.join(key) + ' | Measurement | DS |' + (f' {pn} |' if old else '') + f' {nm} | {nm} / DS | |',
                   '|---|---|---:|' + ('---:|' if old else '') + '---:|---:|---|']
            oldpk = next((g[1] for j, g in old.data if j[0] == name and j[2] == title), {}) if old else {}
            for k in common:
                for c in tcols:
                    dv, pv = num(dk[k].get(c)), num(pk[k].get(c))
                    if dv is None or pv is None:
                        continue
                    ratio = pv / dv if dv else (1.0 if pv == 0 else None)
                    mark = verdict(ratio) if (name, title, k, c) in new.rows else ''
                    if c in opt.get('lead', ()):
                        ratio, mark = None, 'same' if dv == pv else 'lead, not scored'
                    ov = fmt(oldpk[k].get(c)) if k in oldpk else ''
                    tl.append(f'| {" / ".join(k) or "-"} | {c} | {fmt(dk[k][c])} |' + (f' {ov or "-"} |' if old else '')
                              + f' {fmt(pk[k][c])} | {"-" if ratio is None else f"{ratio:.3f}"} | {mark} |')
            tl.append('')
        if ecols:
            ni = opt.get('not_implemented')
            if ni:
                tl += [f'Not implemented in the core: {ni}. Shown, not counted.', '']
            tl += ['| ' + (' / '.join(key) or 'check') + ' | Value | DS | Pocket | Same |', '|---|---|---|---|:---:|']
            for k in common:
                for c in ecols:
                    dv, pv = dk[k].get(c, ''), pk[k].get(c, '')
                    mark = same_value(job, k, c, dv, pv) or ('not implemented' if ni else '**no**')
                    tl.append(f'| {" / ".join(k) or "-"} | {c} | {dv} | {pv} | {mark} |')
            tl.append('')
        sections[area] += tl
    for ar in AREAS:
        if sections.get(ar):
            out += ['', f'## {ar}', ''] + sections[ar]
    a.out.write_text('\n'.join(out).rstrip() + '\n')
    print(f'{a.out}: {len(al)} timing rows ({sl} slower, {fa} faster), {len(ex)} exact checks')


if __name__ == '__main__':
    main()
