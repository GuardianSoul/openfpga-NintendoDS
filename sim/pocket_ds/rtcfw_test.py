#!/usr/bin/env python3
"""nds_rtc_fw (the DS clock with its calendar in sw/scpu/rtc.h) against nds_rtc: rtcfw_test.cpp. --mutants: each planted bug must show."""
import os, subprocess, sys
from pathlib import Path
ROOT = Path(__file__).resolve().parents[2]
os.environ['PATH'] += ':' + str(Path.cwd() / 'build/tools/oss-cad-suite/bin')
B = ROOT / 'build/rtcfw'; V = ['verilator', '--cc', '--build', '-j', '4', '-O3', '-Wno-fatal', '-Wno-lint']
H = [("(y & 15) == 2 || (y & 15) == 6", "(y & 15) == 2"), ("rt_due = 0;\n    if (rt_rd)", "rt_due = 0; rt_rd &= rt_s1;\n    if (rt_rd)"),
     ("{ rt_rd = 1; return; }  /* a transfer began", "{ rt_due = 0; return; }  /* a transfer began"), ("h >= 0x12 ? 0x40", "h > 0x12 ? 0x40"),
     ("if (rt[2] > rt_dim()) rt_month();           /*", "/*"), ("(v & 15) >= 8 ? 0x18", "(v & 15) > 8 ? 0x18")]


def run(name, defs=(), h=None, seeds=(1, 2, 3)):
    d = B / name; d.mkdir(parents=True, exist_ok=True)
    src = (ROOT / 'sim/pocket_ds/rtcfw_test.cpp').read_text().replace('../../sw/scpu/rtc.h', str(d / 'rtc.h'))
    (d / 'rtc.h').write_text(h or (ROOT / 'sw/scpu/rtc.h').read_text()); (d / 't.cpp').write_text(src)
    old = ROOT / 'build/rtcfw/old'
    if not (old / 'Vnds_rtc__ALL.a').exists():
        subprocess.run(V + ['--Mdir', str(old), '--top-module', 'nds_rtc', '-GSEC_TICKS=100', str(ROOT / 'rtl/ds/nds_rtc.sv')], check=True, capture_output=True)
    subprocess.run(V + ['--exe', '--Mdir', str(d / 'obj'), '--public-flat-rw', '--top-module', 'nds_rtc_fw', *defs, str(ROOT / 'rtl/ds/nds_rtc_fw.sv'), str(d / 't.cpp'),
                        '-CFLAGS', f'-I{old} -O2', '-LDFLAGS', str(old / 'Vnds_rtc__ALL.a')], check=True, capture_output=True)
    out = ''
    for s in seeds:
        r = subprocess.run([str(d / 'obj/Vnds_rtc_fw'), str(s)], capture_output=True, text=True, timeout=300); out += r.stdout
        if r.returncode: return False, out
    return True, out


ok, out = run('new'); print(out, end=''); bad = not ok
if ok and '--mutants' in sys.argv:
    h = (ROOT / 'sw/scpu/rtc.h').read_text()
    for i, m in enumerate(['+define+RTCF_MUT1', '+define+RTCF_MUT2'] + H):
        if isinstance(m, tuple): assert h.count(m[0]) == 1, m[0]
        try: ok, out = run('mut', () if isinstance(m, tuple) else (m,), h.replace(*m) if isinstance(m, tuple) else None)
        except subprocess.TimeoutExpired: ok, out = False, 'hangs'
        print(('MISSED: ' if ok else 'caught: ') + str(m)[:80] + '  ' + out.strip().split('\n')[0][:90], flush=True); bad |= ok
sys.exit(bad)
