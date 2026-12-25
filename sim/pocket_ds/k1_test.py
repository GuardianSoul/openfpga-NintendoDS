#!/usr/bin/env python3
"""The card's KEY1 start on SERV (tb_k1.sv): the real firmware (sw/scpu/cache.c card()) in nds_cart_scpu K1 = 1,
every answer and secure-area slot against sim/ds/key1_model.h (k1_ref.cpp, from a melonDS fwtrace of the same ROM).
K1 PASS or K1 FAIL (n); --mutants: each planted bug must fail.

    sim/pocket_ds/k1_test.py --rom ROM --trace TRACE [--bios7 F] [--seeds N] [--mutants] [--bin FIRMWARE]
"""
import os
from pathlib import Path
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor

sys.path.insert(0, str(Path(__file__).resolve().parent))
from walk_test import fw_build  # noqa: E402  (the same firmware build)

ROOT = Path(__file__).resolve().parents[2]
TOOLS = Path(os.environ.get('TOOLS', Path.cwd() / 'build/tools/oss-cad-suite/bin'))
SRCS = ['rtl/pocket/nds_cart_scpu.sv', 'sim/pocket_ds/tb_k1.sv',
        'sw/scpu/cache.c', 'sw/scpu/rtc.h', 'sw/scpu/start.s', 'sw/scpu/link.ld'] + \
       sorted(str(p.relative_to(ROOT)) for p in (ROOT / 'rtl/serv').glob('*.v'))
C, K = 'sw/scpu/cache.c', 'rtl/pocket/nds_cart_scpu.sv'
# (file, old, new): each must make the test fail
MUTANTS = [
    (C, 'u32 z = kb[17 - n] ^ x;', 'u32 z = kb[16 - n] ^ x;'),                            # decryption's key order off by one
    (C, '#define KB_W   0x10000u', '#define KB_W   0x10400u'),                            # the keys from the wrong place
    (C, '#define SA_W   (KB_W + 0x800u)', '#define SA_W   (KB_W + 0x804u)'),              # the secure area from the wrong place
    (C, '&& rom_word(a9 + 0x10) != 0xE7FFDEFFu ? a9 : 0;', '&& rom_word(a9 + 0x10) != 0xE7FFDEFFu ? 0 : 0;'),   # never put in
    (C, 'SD(KB_W + i) = SD(0x240000u + 12u + i);', 'SD(KB_W + i) = SD(0x240000u + 11u + i);'),   # F0: the table off by a word
    (C, 'if (c0 == 0x9Fu) kind = 3;', 'if (c0 == 0x9Fu) kind = 2;'),                        # 9F answered with zeros
    (C, 'kind = 0; a = d[1] & 0xF000u;', 'kind = 0; a = d[1] & 0xE000u;'),                  # the block's address loses bit 12
    (C, 'if (c0 == 0xF0u && !(K_BYTE(1) | K_BYTE(2) | K_BYTE(3))) k_mode = 0;', ''),         # a second start taken for more of the first
    (C, '} else if (k == 0xA) { dm = 1;', '} else if (k == 0xA) { dm = 0;'),                # no data mode at A
    (K, 'assign k1_sel = db_adr[7:5];', 'assign k1_sel = db_adr[6:4];'),                    # the command's bytes from the wrong reads
    (K, "{SLOTS[13:8], SLOTS[7:0] | k1_b, last_b}", "{SLOTS[13:8], SLOTS[7:0] | {k1_b[6:0], 1'b0}, last_b}"),   # the byte a bit off
    (K, 'wire event_v = miss || pf_seen || hold || c_pend || k1_v;', 'wire event_v = miss || pf_seen || hold || c_pend;'),   # no event: waits forever
]


# the read-ahead at every controls frame, for tb_k1 +frames; and card() that does not wait for its command
FILL = [(C, '#define FILL_T 6', '#define FILL_T 1'), (C, '#define FILL_P 300', '#define FILL_P 3')]
FLY = (C, '#ifndef CARD_FLY_MUT', '#if 0')


def build(d, mut=None, also=(), name='src'):
    subprocess.run(['rm', '-rf', str(d / name)], check=True)
    s_d = d / name
    for s in SRCS:
        (s_d / s).parent.mkdir(parents=True, exist_ok=True)
        t = (ROOT / s).read_text()
        if mut and s == mut[0]:
            assert t.count(mut[1]) == 1, mut[1]
            t = t.replace(mut[1], mut[2])
        for f, old, new in also:
            if s == f:
                assert t.count(old) == 1, old
                t = t.replace(old, new)
        if s == C:                                              # (K1_DEFS: the firmware file's own options, as FILL_SSW,ERR_LOG)
            t = ''.join(f'#define {x} 1\n' for x in os.environ.get('K1_DEFS', '').split(',') if x) + t
        (s_d / s).write_text(t)
    hexf, size = fw_build(s_d)
    if hexf is None:
        sys.exit(size)
    if name != 'src' and not (mut and mut[0] == K):         # only the firmware differs: the first build's model
        return [str(d / 'src/obj/Vtb_k1'), f'+fw={hexf}'], size
    obj = s_d / 'obj'
    cmd = [str(ROOT / 'tools/verilator-locked'), '--binary', '--timing', '-O2', '-Wno-fatal', '-Wno-WIDTHEXPAND', '-Wno-WIDTHTRUNC',
           '-Wno-PINMISSING', '-j', '6', '--top-module', 'tb_k1', f"-GOPTS={os.environ.get('OPTS', '0')}", '--Mdir', str(obj),
           *[str(s_d / s) for s in SRCS if s.endswith(('.sv', '.v'))]]
    r = subprocess.run(cmd, capture_output=True, text=True, env={**os.environ, 'TOOLS': str(TOOLS)})
    if r.returncode:
        sys.exit('build failed: ' + (r.stdout + r.stderr)[-2000:])
    return [str(obj / 'Vtb_k1'), f'+fw={hexf}'], size


def main():
    a = sys.argv[1:]
    get = lambda k, dflt=None: a[a.index(k) + 1] if k in a else dflt
    rom, trace = get('--rom'), get('--trace')
    bios7 = get('--bios7', str(Path.home() / 'Git/NDS_Pocket/roms/bios7.bin'))
    nseeds = int(get('--seeds', 3))
    if not rom or not trace:
        sys.exit(__doc__)
    d = ROOT / os.environ.get('K1_OUT', 'build/k1_test')
    d.mkdir(parents=True, exist_ok=True)
    subprocess.run(['c++', '-O2', '-std=c++17', str(ROOT / 'sim/pocket_ds/k1_ref.cpp'), '-o', str(d / 'k1_ref')], check=True)
    ref = subprocess.run([str(d / 'k1_ref'), bios7, rom, trace, str(d)], capture_output=True, text=True, check=True).stdout
    print(ref.strip())
    rsize = ref.split()[1]
    cmd, size = build(d)
    if get('--bin'):                # this firmware file as it is, for the first runs
        data = Path(get('--bin')).read_bytes(); size = len(data); data += bytes(-len(data) % 4)
        (d / 'bin.hex').write_text(''.join('%08x\n' % int.from_bytes(data[i:i + 4], 'little') for i in range(0, len(data), 4)))
        cmd = [cmd[0], f"+fw={d / 'bin.hex'}"]
    print(f'firmware {size} bytes')
    args = [f'+dir={d}', f'+rom_size={rsize}']
    bad = 0
    for s in range(1, nseeds + 1) if '--fly' not in a else ():      # (--fly: only the runs with the read-ahead, and their planted bug)
        out = subprocess.run(cmd + args + [f'+verilator+seed+{s}', f'+slow={8 * (s - 1)}'], capture_output=True, text=True).stdout
        print(''.join(f'  seed {s}: {x}\n' for x in out.splitlines() if not x.startswith('- ')), end='')
        bad += 'K1 PASS' not in out
    for cut in (0, 3, 6, 9) if '--fly' not in a else ():                        # a second start after a complete one and after one cut short (PWR_RESTART)
        out = subprocess.run(cmd + args + ['+starts=2', f'+cut={cut}'], capture_output=True, text=True).stdout
        print(''.join(f'  second start, the first {f"cut after {cut} commands" if cut else "complete"}: {x}\n' for x in out.splitlines() if not x.startswith('- ')), end='')
        bad += 'K1 PASS' not in out
    cmd, size = build(d, None, FILL, 'fill')
    fr = ['+frames=200000']          # (the controls' work of a frame takes the firmware tens of thousands of clocks)
    for s in range(1, nseeds + 1):
        out = subprocess.run(cmd + args + fr + [f'+verilator+seed+{s}'], capture_output=True, text=True).stdout
        print(''.join(f'  read-ahead, seed {s}: {x}\n' for x in out.splitlines() if not x.startswith('- ')), end='')
        bad += 'K1 PASS' not in out
    if '--mutants' in a and not bad:
        def one(i):
            m = ([FLY] + MUTANTS)[i]
            cmd, _ = build(d, m, FILL if i == 0 else (), f'm{i}')
            outs = []
            for s in range(1, nseeds + 1) if i == 0 else (1,):
                try:
                    outs.append(subprocess.run(cmd + args + (fr if i == 0 else ['+starts=2']) + [f'+verilator+seed+{s}'], capture_output=True, text=True, timeout=900).stdout)
                except subprocess.TimeoutExpired:
                    outs.append('K1 FAIL (hang)')
            out = next((o for o in outs if 'K1 PASS' not in o), outs[0])
            first = next((x for x in out.splitlines() if x.startswith('ERROR') or 'FAIL' in x), out[-60:].strip())
            caught = 'K1 PASS' not in out
            subprocess.run(['rm', '-rf', str(d / f'm{i}')])
            return caught, f'  mutant {"no wait for the background command" if i == 0 else repr(m[1][:50])}: {"caught" if caught else "NOT CAUGHT"} ({first[:90]})'
        with ThreadPoolExecutor(int(os.environ.get('K1_J', 2))) as ex:
            for caught, l in ex.map(one, range(1 if '--fly' in a else len(MUTANTS) + 1)):
                print(l, flush=True)
                bad += not caught
    print('K1 TEST PASS' if not bad else f'K1 TEST FAIL ({bad})')
    sys.exit(1 if bad else 0)


if __name__ == '__main__':
    main()
