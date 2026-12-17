#!/usr/bin/env python3
"""A greedy Mario Kart DS driver for census savestates (scene cutting, docs/census.md).

    mkds_drive.py STATE.mln OUTDIR [--steps N] [--seg FRAMES]

From a census savestate in a race, each step tries a few key sets for SEG frames (A held; A+LEFT; A+RIGHT; and
the same with R for a drift hop), scores each by the asphalt in front of the kart on the top screen after the
segment (grey pixels in a box ahead of the kart), keeps the best, saves the state after it and goes on. Writes
OUTDIR/step_NNN.mln, OUTDIR/step_NNN.png (top screen), OUTDIR/route.txt (the key script from STATE) and steps.txt.
"""
import argparse
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
MAIN = Path.home() / 'Git/NDS_Pocket'
ROMS = MAIN / 'roms'
CENSUS = MAIN / 'build/census-melonds/build/census'
KEYSETS = [('A',), ('A', 'LEFT'), ('A', 'RIGHT'), ('A', 'R', 'LEFT'), ('A', 'R', 'RIGHT')]


def ppm_pixels(p):
    d = p.read_bytes()
    e = 0
    for _ in range(3):
        e = d.index(b'\n', e) + 1
    return d[e:]


def score(ppm):
    """asphalt ahead: grey pixels (r, g, b within 18 of each other, 70..190) in the top screen's rows 96-150,
    x 48-208, weighted to the centre"""
    px = ppm_pixels(ppm)
    s = 0.0
    for y in range(96, 151, 2):
        for x in range(48, 209, 2):
            i = (y * 256 + x) * 3
            r, g, b = px[i], px[i + 1], px[i + 2]
            if 70 <= r <= 190 and abs(r - g) < 18 and abs(g - b) < 18 and abs(r - b) < 18:
                s += 1.0 - abs(x - 128) / 160
    return s


def run(state, keys, seg, out, shot):
    script = out.with_suffix('.txt')
    script.write_text(f"0 {seg - 1} {' '.join(keys)}\n")
    d = out.parent / (out.stem + '_d')
    d.mkdir(exist_ok=True)
    subprocess.run([str(CENSUS), '--bios9', str(ROMS / 'bios9.bin'), '--bios7', str(ROMS / 'bios7.bin'),
                    '--firmware', str(ROMS / 'firmware.bin'), '--rom', str(ROMS / 'mkds.nds'), '--load-state', str(state),
                    '--script', str(script), '--frames', str(seg + 1), '--shot-every', str(seg), '--out', str(d),
                    '--save-state', str(out), '--save-state-at', str(seg)],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return d / 'shots' / f'f{seg:06d}.ppm'


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('state'); ap.add_argument('out')
    ap.add_argument('--steps', type=int, default=30); ap.add_argument('--seg', type=int, default=15)
    a = ap.parse_args()
    out = Path(a.out); out.mkdir(parents=True, exist_ok=True)
    cur = Path(a.state); route = []; log = []
    for st in range(a.steps):
        best = None
        for k, keys in enumerate(KEYSETS):
            cand = out / f'try_{st:03d}_{k}.mln'
            shot = run(cur, keys, a.seg, cand, True)
            sc = score(shot)
            if best is None or sc > best[0]:
                best = (sc, keys, cand, shot)
        sc, keys, cand, shot = best
        nxt = out / f'step_{st:03d}.mln'
        cand.rename(nxt)
        try:
            from PIL import Image
            Image.open(shot).crop((0, 0, 256, 192)).save(out / f'step_{st:03d}.png')
        except Exception:
            pass
        f0 = st * a.seg
        route.append(f"{f0} {f0 + a.seg - 1} {' '.join(keys)}")
        log.append(f'step {st}: {"+".join(keys)} score {sc:.0f}')
        print(log[-1], flush=True)
        for p in out.glob(f'try_{st:03d}_*'):
            if p.is_dir():
                subprocess.run(['rm', '-rf', str(p)])
            else:
                p.unlink()
        cur = nxt
    (out / 'route.txt').write_text('\n'.join(route) + '\n')
    (out / 'steps.txt').write_text('\n'.join(log) + '\n')


if __name__ == '__main__':
    main()
