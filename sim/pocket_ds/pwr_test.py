#!/usr/bin/env python3
"""The DS switching itself off and started again (core_top_ds PWR_RESTART, docs/results/pwr-restart-20261222), on the whole
Pocket model with the real boot program and helper firmware.

    sim/pocket_ds/pwr_test.py [--sm64 ROM] [--only TEXT] [--mutants] [--no3d]

rom    pwroff.nds (sw/tests/pwroff): two switch-offs of its own (PM register 0 bit 6 over SPI), the second in the middle of
       card reads, a third by the bench while the Pocket reads the save flush. The program checks each start (no timer, DMA,
       interrupt, main RAM, VRAM or divider setting left; the save's earlier writes kept) and gives the verdict after each;
       the save read out at the end must be byte for byte what the starts wrote; the DS's clock must have run on
fetch  a game switched off while its card read waits for the SD card, twice
lost   as fetch, but the Pocket never answers the read under way (core_top_ds LINK_FIX 31): the time-out ends it, the firmware
       asks again, and the DS starts; with LINK_FIX 30 (no time-out) it must stay in reset
game   a game switched off in the middle of play: every frame after it must be the frame the first start drew
--mutants: planted bugs, each must fail its case."""
from pathlib import Path
import os, re, subprocess, sys
ROOT = Path(__file__).resolve().parents[2]
A = sys.argv[1:]
SM64 = A[A.index('--sm64') + 1] if '--sm64' in A else str(Path.home() / 'Git/NDS_Pocket/roms/sm64.nds')
NO3D = '--no3d' in A         # without the 3D engine (rom, fetch, lost: it draws nothing they look at; about twice as fast)
ONLY = A[A.index('--only') + 1] if '--only' in A else ''
OUT = ROOT / 'build/pwr_test'


def sim(name, rom, frames, plus, defs=(), sav=False, par=()):
    d = OUT / name; d.mkdir(parents=True, exist_ok=True)
    cmd = [sys.executable, str(ROOT / 'sim/pocket_ds/run.py'), '--obj-root', str(OUT / 'obj'), '--out', str(d), '--nodebug', '--rom', str(rom),
           '--frames', str(frames), '--plus', 'skipfw', '--plus', 'timeout_ms=20000']
    if os.environ.get('PWR_BUILD'): cmd.append('--build-only' if os.environ['PWR_BUILD'] == 'only' else '--no-build')   # (built on another machine)
    for p in plus: cmd += ['--plus', p]
    for x in defs: cmd += ['--define', x]
    for x in par: cmd += ['--core-param', x]
    if NO3D:
        cmd += ['--define', 'TB_NO3D']
        for x in ('GPU3D=0', 'CPU_FAST=0'): cmd += ['--core-param', x]
    if sav: cmd += ['--sav-out', str(d / 'out.sav')]
    r = subprocess.run(cmd, capture_output=True, text=True, cwd=ROOT); o = r.stdout + r.stderr
    (d / 'log').write_text(o)
    return o, d


def common(o, n):
    """what every run must show: n restarts and no error"""
    m = re.search(r'pwr: \d+ switched off by the bench, (\d+) restarts, (\d+) errors', o)
    if not m: return ['no report: ' + o[-200:].replace('\n', ' ')]
    e = [x for x in o.splitlines() if 'ERROR' in x or 'STALL' in x or 'Error' in x][:3]
    if int(m[1]) != n: e.append(f'{m[1]} restarts, expected {n}')
    if int(m[2]): e.append(f'{m[2]} errors')
    return e


def sec(s): h, m, x = (int(v, 16) for v in s.split(':')); return sum(int(f'{v:x}') * k for v, k in ((h, 3600), (m, 60), (x, 1)))


def rom(name='rom', defs=()):
    o, d = sim(name, ROOT / 'build/ds-tests/pwroff.nds', 900, ['pwrstop=3', 'pwroff=30', 'pwrwhen=2'], defs, True)
    e = common(o, 3)
    if not re.search(r'^PASS$', o, re.M): e.append('the program says no: ' + ' '.join(re.findall(r'value \d+ (\d+)', o)))
    want = bytearray(b'\xff' * 8192)
    want[0x100:0x110] = bytes((0x40 + 7 * i) & 255 for i in range(16)); want[0x120:0x130] = bytes((0x51 + 7 * i) & 255 for i in range(16)); want[0x200] = 2
    got = (d / 'out.sav').read_bytes() if (d / 'out.sav').exists() else b''
    if got != bytes(want): e.append(f'the save read out: {len(got)} bytes' + (f', first difference at {next(i for i in range(len(got)) if got[i] != want[i]):#x}' if len(got) == 8192 else ''))
    # the clock: from the first release after the program set it (restart 1) to the end, as long as the simulation's time
    t = re.findall(r'\[(\d+)\] pwr: released after [\d.]+ us, clock ([\d:a-f]+)', o); z = re.search(r'errors; at (\d+) clock ([\d:a-f]+)', o)
    if len(t) > 1 and z:
        a, b = (int(z[1]) - int(t[1][0])) / 1e12, sec(z[2]) - sec(t[1][1])
        if abs(a - b) > 1.05: e.append(f'the clock went on {b} s in {a:.2f} s')
    else: e.append('no clock')
    return e


def fetch(name='fetch', defs=()):
    o, _ = sim(name, SM64, 70, ['pwroff=8', 'pwrwhen=1', 'pwragain=8'], defs)
    e = common(o, 2)
    if len(re.findall('in reset, a card read open', o)) != 2: e.append('no card read was open')
    return e


def lost(name='lost', defs=(), fix=31):
    o, _ = sim(name, SM64, 110, ['pwroff=8', 'pwrwhen=1', 'pwrlose=1', 'pwrcrc'], defs, par=(f'LINK_FIX={fix}',) if fix != 31 else ())
    e = common(o, 1); b = {h for r, h in re.findall(r'pwrcrc (\d+) \d+ (\w+)', o) if r == '1'}
    if len(re.findall("a card read's answer lost", o)) != 1: e.append('no answer was lost')
    if not re.search('in reset, a card read open', o): e.append('no card read was open')
    if len(b) < 2: e.append(f'the second start drew {len(b)} different pictures')
    return e


def game(name='game', defs=()):
    o, _ = sim(name, SM64, 130, ['pwroff=55', 'pwrcrc', 'preload'], defs)
    e = common(o, 1); c = {}
    for r, f, h in re.findall(r'pwrcrc (\d+) (\d+) (\w+)', o): c.setdefault(int(r), {})[int(f)] = h
    a, b = c.get(0, c.get(1, {})), c.get(max(c, default=0), {})
    same = [f for f in b if f in a and f > 0]; bad = [f for f in same if a[f] != b[f]]
    print(f'    {len(same)} frames compared, {len(set(b[f] for f in same))} different pictures, {len(bad)} unequal {bad[:8]}')
    if len(same) < 40 or bad: e.append(f'{len(bad)} of {len(same)} frames differ from the first start')
    return e


CASES = [('rom', rom), ('fetch', fetch), ('lost', lost), ('game', game)]
MUT = [('RS_OPEN_MUT', fetch, 'an open card read not waited for'), ('CART_WARM_MUT', rom, 'every start fills the save chip'),
       ('RS_TYPE_MUT', rom, 'the save type forgotten over a restart'), ('RS_RTC_MUT', rom, "the clock set back to the launch's time")]
bad = 0
for n, f in CASES:
    if ONLY and ONLY not in n: continue
    e = f(); bad += bool(e); print(f'{n}: ' + ('PASS' if not e else 'FAIL: ' + '; '.join(e)), flush=True)
if '--mutants' in A:
    if not ONLY or ONLY in 'LINK_FIX_30':
        e = lost('mut_LINK_FIX_30', fix=30); bad += not e; print(f'{"caught" if e else "MISSED"}: no time-out [{"; ".join(e)[:200]}]', flush=True)
    for m, f, t in MUT:
        if ONLY and ONLY not in m: continue
        e = f('mut_' + m, (m,)); bad += not e; print(f'{"caught" if e else "MISSED"}: {t} [{"; ".join(e)[:200]}]', flush=True)
sys.exit(bool(bad))
