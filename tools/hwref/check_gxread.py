#!/usr/bin/env python3
"""gxread v1 (sw/hwref/gxread): a DS run against melonDS's, case by case.

    tools/hwref/check_gxread.py DS_DIR [MELONDS_DIR]

MELONDS_DIR defaults to tools/hwref/results/melonds-gxread-v1 (`tools/hwref/run_melonds.sh DIR gxread`,
FRAMES=900). Exit 1 when the DS run is incomplete or unusable: a case missing (a hang skips the case that hung:
gxread_v1_progress.txt shows it as "start" without "done"), a case twice, a timeout/reset/dropped write, a run flag
(idle wait, anchor wait, FIFO not empty, poll timeout, level-drop timeout, writes past VCOUNT 192), a FIFO level over
240, or an input check failing (old = new where the trigger must change the register, or the new value unlike the
one the trigger must give).

Per case (system cycles, 33.51 MHz; ARM9 cycles = 2x): the read's stall (read time - the same access on an idle
engine), the drain still ahead at the read's place (reference run: read place -> GXSTAT busy clear, less the idle
engine's), and the value the read returned: N new, O old (stale), S old = new, X neither (by rep). Then a verdict per
case: "idle" (the read waited for the whole drain), "none" (no wait), or "part" (waited part of it: e.g. until the
matrix command, not the vertices after it), and over the matrix cases the model the DS follows.
"""
import csv, os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
# the controls: the same access with the engine idle
IDLE_OF = {(1, 0x04000640): 'idle_clip0', (1, 0x0400067C): 'idle_clip15', (2, 0x04000640): 'idle_clip_ldm16',
           (1, 0x04000680): 'idle_vec0', (1, 0x040006A0): 'idle_vec8', (1, 0x04000620): 'idle_pos0',
           (4, 0x04000630): 'idle_vecres', (1, 0x04000600): 'idle_gxstat', (3, 0): 'idle_poll0',
           (1, 0x04000670): 'idle_clip0', (1, 0x04000004): 'idle_vcount', (0, 0): 'idle_none'}
# what the trigger must leave in the register read (inputs: setup = projection scale 0.5, the rest identity)
NEW = {('rot', 0x04000640): 0x6ED, ('rot', 0x04000680): 0xDDB, ('trans', 0x04000670): 0x200,
       ('m44x', 0x04000640): 0x1000, ('m44x', 0x04000680): 0x2000, ('pos', 0x04000620): 0x100,
       ('vec', 0x04000630): 0x800}
OLD = {0x04000640: 0x800, 0x04000680: 0x1000, 0x04000670: 0, 0x04000620: 0x200, 0x04000630: 0xFF8}
STOP_FLAGS = 0x5F | 0x100


def load(d):
    rows, dup = {}, []
    with open(os.path.join(d, 'gxread_v1.csv')) as f:
        for r in csv.DictReader(f):
            if r['case'] in rows:
                dup.append(r['case'])
            rows[r['case']] = r
    return rows, dup


def progress(d):
    st, dn = [], set()
    p = os.path.join(d, 'gxread_v1_progress.txt')
    if os.path.exists(p):
        for line in open(p):
            v = line.split()
            if len(v) == 2 and v[0] == 'start':
                st.append(v[1].removeprefix('gxread1_'))
            elif len(v) == 2 and v[0] == 'done':
                dn.add(v[1].removeprefix('gxread1_'))
    return [c for c in st if c not in dn]


def derive(rows):
    """stall, drain ahead and verdict per case."""
    out = {}
    base = int(rows['idle_none']['ref_idle_min']) if 'idle_none' in rows else 0
    for name, r in rows.items():
        kind, addr = int(r['kind']), int(r['addr'], 16)
        ctl = rows.get(IDLE_OF.get((kind, addr), ''))
        rd = int(r['read_min'])
        stall = rd - int(ctl['read_min']) if ctl and kind != 3 else rd - (int(ctl['read_min']) if ctl else 0)
        drain = int(r['ref_idle_min']) - base
        if drain <= 8:
            verdict = 'idle-engine'
        elif stall <= 4:
            verdict = 'none'
        elif stall >= drain - max(16, drain // 10):
            verdict = 'idle'
        else:
            verdict = 'part'
        out[name] = (stall, drain, verdict)
    return out


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    ds_dir = sys.argv[1]
    mel_dir = sys.argv[2] if len(sys.argv) > 2 else os.path.join(HERE, 'results', 'melonds-gxread-v1')
    mel, _ = load(mel_dir)
    ds, dup = load(ds_dir)
    bad = []
    hung = progress(ds_dir)
    if hung:
        bad.append('started but not done (a hang): ' + ', '.join(hung))
    if dup:
        bad.append('cases twice: ' + ', '.join(dup))
    dd, md = derive(ds), derive(mel)
    print(f"{'case':27} {'stall':>6} {'(cpu)':>6} {'drain':>6} {'DS':5} {'value':6} | {'mel st':>6} {'drain':>6} {'value':6}")
    verdicts = {}
    for name, m in mel.items():
        r = ds.get(name)
        if r is None:
            bad.append(f'{name}: missing')
            print(f'{name:27} {"-":>6}')
            continue
        for k in ('timeouts', 'resets', 'dropped'):
            if int(r[k]):
                bad.append(f'{name}: {k} {r[k]}')
        if int(r['flags'], 16) & STOP_FLAGS:
            bad.append(f'{name}: run flags {r["flags"]}')
        if int(r['level0']) > 240 or int(r['ref_level_max']) > 240:
            bad.append(f'{name}: FIFO level over 240')
        trig, addr = r['trigger'], int(r['addr'], 16)
        old, new = int(r['old0'], 16), int(r['new0'], 16)
        if trig in ('boxin', 'boxout'):
            want = (0, 1) if trig == 'boxin' else (1, 0)
            if ((old >> 1) & 1, (new >> 1) & 1) != want:
                bad.append(f'{name}: BOX_TEST old/new result {(old >> 1) & 1}/{(new >> 1) & 1}, expected {want}')
        elif trig != 'none':
            if old == new:
                bad.append(f'{name}: old = new ({old:#x}): the trigger did not change the register')
            if (trig, addr) in NEW and new & 0xFFFF != NEW[(trig, addr)]:
                bad.append(f'{name}: new value {new:#x}, expected {NEW[(trig, addr)]:#x}')
            if addr in OLD and old & 0xFFFF != OLD[addr]:
                bad.append(f'{name}: old value {old:#x}, expected {OLD[addr]:#x}')
        s, dr, v = dd[name]
        ms, mdr, _ = md[name]
        verdicts[name] = (v, r['class'])
        print(f"{name:27} {s:6} {2 * s:6} {dr:6} {v:5} {r['class']:6} | {ms:6} {mdr:6} {m['class']:6}")
    for name in ds:
        if name not in mel:
            bad.append(f'{name}: not in the melonDS run')
    # the model, over the matrix reads with a real backlog
    groups = {'matrix read behind a backlog (q_*_rot_*)': lambda n: n.startswith('q_') and '_rot_' in n and 'tail' not in n,
              'trigger then vertices (tail)': lambda n: 'tail' in n,
              'busy, no matrix change': lambda n: '_none_' in n,
              'SWAP pending': lambda n: n.startswith('pend_'),
              'POS/VEC_TEST results': lambda n: n.startswith('q_') and n.endswith(('_pos', '_vec')),
              'BOX_TEST GXSTAT read': lambda n: n.endswith('_gxstat') and 'box' in n,
              'one command from idle (now_*)': lambda n: n.startswith('now_') and 'box' not in n}
    print()
    for g, f in groups.items():
        vs = sorted({verdicts[n][0] for n in verdicts if f(n)})
        cl = ''.join(sorted({c for n in verdicts if f(n) for c in verdicts[n][1]}))
        print(f'{g:45} verdicts {"/".join(vs) or "-":22} values {cl}')
    if bad:
        print('\nUNUSABLE / INCOMPLETE:\n  ' + '\n  '.join(bad))
        sys.exit(1)
    print('\nCOMPLETE: every case once, no timeouts or run flags, inputs as intended')


if __name__ == '__main__':
    main()
