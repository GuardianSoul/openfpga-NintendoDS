#!/usr/bin/env python3
"""Directed test of the Mark Points walk and the Touch-taps-its-point path (tb_walk.sv): the real firmware
(sw/scpu/cache.c on SERV) against nds_controls FW = 1. Builds the firmware, elaborates the bench with
Verilator and runs it; WALK PASS or WALK FAIL (n).

    sim/pocket_ds/walk_test.py [--seeds N]
"""
import os
from pathlib import Path
import subprocess, time
from concurrent.futures import ThreadPoolExecutor
import sys

ROOT = Path(__file__).resolve().parents[2]
TOOLS = Path(os.environ.get('TOOLS', Path.cwd() / 'build/tools/oss-cad-suite/bin'))
SRCS = ['rtl/pocket/psx_pocket_pad_combo.sv', 'rtl/pocket/nds_controls.sv', 'rtl/pocket/nds_cart_scpu.sv', 'rtl/ds/nds_rtc_fw.sv',
        'sim/pocket_ds/tb_walk.sv', 'sw/scpu/cache.c', 'sw/scpu/rtc.h', 'sw/scpu/start.s', 'sw/scpu/link.ld'] + \
       sorted(str(p.relative_to(ROOT)) for p in (ROOT / 'rtl/serv').glob('*.v'))


def fw_build(d):
    elf, b = d / 'cache.elf', d / 'cache.bin'
    r = subprocess.run(['clang', '--target=riscv32', '-march=rv32i', '-mabi=ilp32', '-O2', '-ffreestanding', '-nostdlib',
                        '-fno-builtin', '-fuse-ld=lld', '-Wl,--relax-gp', f'-Wl,-T,{d}/sw/scpu/link.ld',
                        str(d / 'sw/scpu/start.s'), str(d / 'sw/scpu/cache.c'), '-o', str(elf)], capture_output=True, text=True)
    if r.returncode:
        return None, 'firmware build failed: ' + r.stderr[-400:]
    subprocess.run(['llvm-objcopy', '-O', 'binary', str(elf), str(b)], check=True)
    data = b.read_bytes()
    if len(data) > 12288:
        return None, f'firmware over 12 KiB ({len(data)})'
    data += bytes(-len(data) % 4)
    (d / 'fw.hex').write_text(''.join('%08x\n' % int.from_bytes(data[i:i + 4], 'little') for i in range(0, len(data), 4)))
    return d / 'fw.hex', len(data)


C, F, K = 'sw/scpu/cache.c', 'rtl/pocket/nds_controls.sv', 'rtl/pocket/nds_cart_scpu.sv'
# (file, old, new): each must make the test fail
MUTANTS = [
    (K, 'last_v && last_b == cb', 'last_v && last_b[13:0] == cb[13:0]'),                    # ROM blocks 64 MiB apart taken as one (NDSPlay058sm5-sm9)
    (F, 'if (pen_take) begin pen_yx', 'if (io_we1) begin pen_yx'),                          # the pen moves at the firmware's write (the line from the corner)
    (C, '    pt_load();\n', '    for (u32 b = 0; b < 4; b++) c_pt[b] = PT_NONE;\n'),        # the points forgotten at a restart
    (C, 'if (c_age < 30) c_tog = tog;', 'if (!c_age) c_tog = 1;'),                          # the saved setting of a launch is taken as a press
    (C, 'if (p != PT_NONE && c_tog)', 'if (p != PT_NONE)'),                                 # off at a launch, the file's points are used
    (C, '!tog || c_age == 180 || ', '!tog || '),                                            # turned on with points in the file: no setup
    (C, '                SD(PTS_W) = 0;\n', ''),                                            # points turned off come back at a restart
    (C, 'c_pt[b] = PT_NONE;\n', ';\n'),                                                    # turned off, the points stay
    (C, 'c_card == 5 ? MARK_N', 'c_card == 5 ? 0'),                                         # the picture starts with what was in the buffer
    (C, ': c_mw + 9 * 128;', ': c_mw;'),                                                    # the card stays where it was too
    (C, '(p >> 8) - 4,', '(p >> 8) - 3,'),                                                  # the letters a row low
    (C, 'if (++c_mc == M_DONE) c_on = 1;', '++c_mc; c_on = 1;'),                            # the picture shows before it is drawn
    (C, 'c_end = 90;', ';'),                                                                # no look at all the points
    (C, 'if (c_run && !rate) rate = 2;', ''),                                               # D-Pad Cursor None: no cursor in setup
    (C, 'no ? PT_NONE : c_y << 8 | c_x', 'c_y << 8 | c_x'),                                 # START places a point
    (C, 'c_step = c_act ? ~0u : 0;', 'c_step = 0;'),                                        # a takeover without lifting the pen
    (C, '} else if (!fb && !start && !c_end) {', '} else if (!c_end) {'),                                         # setup ends with the last button still down
    (C, 'rot == 2 ? 1 : rot == 1 ? 3 : 0', 'rot == 2 ? 3 : rot == 1 ? 1 : 0'),              # swipes turned the wrong way
    (C, 'else if (c_run && !(c_set >> 22 & 1)) c_run = 0;', ''),                            # a cancelled setup goes on
    (C, 'ctl |= W_CARD;', ';'),                                                             # no picture: no card, no marks
]


def build(d, mut=None, model=None):
    """model: a built simulator to use for a firmware-only change. tools/verilator-locked takes the machine's build lock for the
    build alone, never a run."""
    subprocess.run(['rm', '-rf', str(d)], check=True)
    for s in SRCS:
        (d / s).parent.mkdir(parents=True, exist_ok=True)
        t = (ROOT / s).read_text()
        if mut and s == mut[0]:
            assert t.count(mut[1]) == 1, mut[1]
            t = t.replace(mut[1], mut[2])
        (d / s).write_text(t)
    hexf, size = fw_build(d)
    if hexf is None: sys.exit(size)
    if model: return [model, f'+fw={hexf}'], size
    obj = d / 'obj'
    cmd = [str(ROOT / 'tools/verilator-locked'), '--binary', '--timing', '-O2', '-Wno-fatal', '-Wno-WIDTHEXPAND', '-Wno-WIDTHTRUNC',
           '-Wno-PINMISSING', '-j', '6', '--top-module', 'tb_walk', '--Mdir', str(obj),
           *[str(d / s) for s in SRCS if s.endswith(('.sv', '.v'))]]
    r = subprocess.run(cmd, capture_output=True, text=True, env={**os.environ, 'TOOLS': str(TOOLS)})
    if r.returncode: sys.exit('build failed: ' + (r.stdout + r.stderr)[-2000:])
    return [str(obj / 'Vtb_walk'), f'+fw={hexf}'], size


def main():
    """walk_test.py [--seeds N] [--card OUT.hex (the help card's picture, for card_test.py)] [--mutants | --mutant N (MUTANTS' index)]"""
    args = sys.argv[1:]
    nseeds = int(args[args.index('--seeds') + 1]) if '--seeds' in args else 3
    card = [f'+card={args[args.index("--card") + 1]}'] if '--card' in args else []
    d = ROOT / 'build/walk_test'
    cmd, size = build(d)
    print(f'firmware {size} bytes')
    bad = 0; good = cmd[0]
    with ThreadPoolExecutor(2) as pool:              # (two runs at a time)
        outs = list(pool.map(lambda s: subprocess.run(cmd + [f'+verilator+seed+{s}', f'+slow={8 * (s - 1)}'] + card, capture_output=True, text=True).stdout, range(1, nseeds + 1)))
    for s, out in enumerate(outs, 1):
        print(''.join(f'  seed {s}: {x}\n' for x in out.splitlines() if not x.startswith('- ')), end='')
        bad += 'WALK PASS' not in out
    one_m = int(args[args.index('--mutant') + 1]) if '--mutant' in args else None
    if ('--mutants' in args or one_m is not None) and not bad:
        def one(a):
            i, m = a; t0 = time.time()
            c, _ = build(ROOT / f'build/walk_test_m{i}', m, good if m[0] == C else None)
            try: out = subprocess.run(c, capture_output=True, text=True, timeout=3600).stdout
            except subprocess.TimeoutExpired: out = 'HANG'
            subprocess.run(['rm', '-rf', str(ROOT / f'build/walk_test_m{i}')])
            first = next((x for x in out.splitlines() if x.startswith('ERROR')), out[-60:].strip())
            ok = 'WALK FAIL' in out or out == 'HANG'   # (nothing at all is no verdict)
            print(('caught: ' if ok else 'MISSED: ') + m[1][:60].strip() + f'  [{first[:90]}] {time.time() - t0:.0f} s', flush=True)
            return ok
        with ThreadPoolExecutor(2) as pool: bad += list(pool.map(one, [m for m in enumerate(MUTANTS) if one_m in (None, m[0])])).count(False)
    subprocess.run(['rm', '-rf', str(d)])
    sys.exit(1 if bad else 0)


if __name__ == '__main__':
    main()
