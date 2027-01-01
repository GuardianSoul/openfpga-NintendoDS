#!/usr/bin/env python3
"""Save states against the save's own I/O (tb_ss_io.sv, docs/state-import.md "Save states and save I/O"): cases 1-6
with the RTL as it is, then with planted bugs, each of which some case must fail.

    sim/pocket_ds/ss_io_test.py [--no-mutants] [--base REF] [--cases 1,6] [-j 2] [--build-only | --no-build]   (REF: nds_ss.sv's version before, default 233b62334;
    --cases: those cases, and only the mutants one of them must catch; -j: runs at once, the builds one at a time;
    --t19: the time-outs from the shared count (core_top_ds GL_CUT2 16), with two planted bugs of their own;
    --mutants A,B: of the planted bugs only these)"""
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor
import os, shutil, subprocess, sys
sys.stdout.reconfigure(line_buffering=True)
ROOT = Path(__file__).resolve().parents[2]
os.environ['PATH'] = str(Path.cwd() / 'build/tools/oss-cad-suite/bin') + ':' + os.environ['PATH']
BASE = sys.argv[sys.argv.index('--base') + 1] if '--base' in sys.argv else '233b62334'
CASES = [int(x) for x in sys.argv[sys.argv.index('--cases') + 1].split(',')] if '--cases' in sys.argv else [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31]
# a case's own runs (+k=N); the cases that need LINK_FIX (a build of their own)
RUNS = {31: ['+k=0', '+k=1', '+k=2'], 28: ['+k=0', '+k=1'], 29: ['+k=0', '+k=1', '+k=2'], 30: ['+k=0', '+k=1', '+k=2', '+k=3'], 14: ['+k=0', '+k=1', '+k=2', '+k=3', '+k=4', '+k=5'], 16: ['+k=0', '+k=1', '+k=2', '+k=3'], 17: ['+k=0', '+k=1'], 22: ['+k=0', '+k=1', '+k=2', '+k=3'], 25: ['+k=0', '+k=1', '+k=2', '+k=3', '+k=4'], 26: ['+k=0', '+k=1', '+k=2', '+k=3', '+k=4'],
        # Sleep without a save: nothing read, then 0x0080 before the request (1, 2, 3, 4, 7), between the answer and the state (8, 16, 24, 32), both (18, 27)
        27: ['+k=0', '+k=1', '+k=2', '+k=3', '+k=4', '+k=7', '+k=8', '+k=16', '+k=24', '+k=32', '+k=18', '+k=27']}
ALL = int(sys.argv[sys.argv.index('--fix') + 1]) if '--fix' in sys.argv else 0      # LINK_FIX for the cases without one of their own
FIX = {14: ALL or 1919, 17: ALL or 31, 21: ALL or 32639, 22: ALL or 32639, 23: ALL or 32639, 24: ALL or 32639, 25: ALL or 32639, 26: ALL or 32639, 27: ALL or 32639, 28: ALL or 32639, 29: ALL or 32639, 30: ALL or 32639, 31: ALL or 32639}
# a planted bug's own LINK_FIX: its line does nothing without that part, or (0, 31) with a later one
MFIX = {'FH_GO_MUT': 16255, 'SS_SVW_MUT': 1919, 'HOST_ON_MUT': 3967, 'SAVE_BACK_MUT': 3967, 'SS_HVS_MUT': 3967, 'SS_BLK_MUT': 0, 'SS_SRV_MUT': 0, 'SS_REARM_MUT': 0, 'FH_PROG_MUT': 0, 'SS_PROG_MUT': 0, 'HOST_WD_MUT': 31}
# (define, the case that must fail)
MUT = [('SAVE_LATE_MUT', 21), ('HOST_RDW_MUT', 31), ('SS_RFLY_MUT', 31), ('SVW_SD_MUT', 30), ('SVW_ACT_MUT', 30), ('FH_TV_MUT', 30), ('FH_GO_MUT', 30), ('SS_WAIT_MUT', 29), ('SS_BOOT_MUT', 28), ('SS_EARLY_MUT', 28), ('SS_BLK_MUT', 1), ('SS_SRV_MUT', 2), ('SS_REARM_MUT', 3), ('SS_HELD_MUT', 4), ('SS_K1_MUT', 5), ('SS_PRQ_MUT', 8),
       ('FH_LAST_MUT', 10), ('FH_PROG_MUT', 10), ('FH_LOAD_MUT', 11), ('FH_ASK_MUT', 11), ('FH_END_MUT', 10), ('SS_PROG_MUT', 15), ('FH_TMR_MUT', 12),
       ('FH_WAIT_MUT', 16), ('FH_GONE_MUT', 16), ('FH_TOOK_MUT', 16), ('FH_AGAIN_MUT', 16), ('SS_LID_MUT', 16), ('HOST_WD_MUT', 17), ('SS_OFF_MUT', 18), ('SS_HV_MUT', 19), ('SS_HVS_MUT', 20),
       ('FH_RR_MUT', 21), ('SS_SVW_MUT', 22), ('FH_LIM_MUT', 22), ('FH_GSV_MUT', 23), ('HOST_OFF_MUT', 22), ('FH_T0_MUT', 24), ('SAVE_DEFER_MUT', 25), ('SAVE_FIRST_MUT', 25), ('HOST_ON_MUT', 25), ('SAVE_ORDER_MUT', 26), ('SAVE_ORDER_MUT', 27), ('SAVE_BACK_MUT', 1)]
# text mutants of nds_ss's unaffected path, for case 6's lockstep
TMUT = [("seen <= (seen || fb == 2'd0) && (busy || held);", "seen <= (seen || fb == 2'd0);"),
        ("if (take) begin ok <= fb[0]; err <= fb[1];", "if (take) begin ok <= fb[0]; err <= fb[0];")]


T19 = '--t19' in sys.argv
OBJ = ROOT / ('build/ss_io_t19' if T19 else 'build/ss_io')
if T19: MUT += [('FH_TK_MUT', 16), ('HOST_TN_MUT', 17)]
if '--mutants' in sys.argv: MUT = [x for x in MUT if x[0] in sys.argv[sys.argv.index('--mutants') + 1].split(',')]; TMUT = []


def build(tag, defines=(), ss_src=None, fix=0):
    d = OBJ / tag
    if '--no-build' in sys.argv:
        return d / 'obj/Vtb_ss_io'
    d.mkdir(parents=True, exist_ok=True)
    old = subprocess.run(['git', 'show', BASE + ':rtl/pocket/nds_ss.sv'], cwd=ROOT, capture_output=True, text=True, check=True).stdout
    (d / 'old_ss.sv').write_text(old.replace('module nds_ss', 'module old_ss'))
    ss = d / 'nds_ss.sv'
    ss.write_text(ss_src if ss_src is not None else (ROOT / 'rtl/pocket/nds_ss.sv').read_text())
    srcs = [ROOT / 'sim/pocket_ds/tb_ss_io.sv', ROOT / 'rtl/pocket/nds_sig.sv', ROOT / 'rtl/pocket/nds_cdc.sv', ROOT / 'rtl/apf/nds_dt_sdp.sv',
            ROOT / 'rtl/apf/core_bridge_cmd_lean.v', ROOT / 'rtl/pocket/nds_apf_host.sv', ROOT / 'rtl/pocket/nds_save_read.sv', ROOT / 'rtl/pocket/nds_fetch_hold.sv', ss, d / 'old_ss.sv']
    r = subprocess.run(['nice', '-n', os.environ.get('NICE', '0'), str(ROOT / 'tools/verilator-locked'), '--binary', '--timing', '-Wno-fatal', '-Wno-lint', '-Wno-style', '-j', '4', '-O2',
                        '--top-module', 'tb_ss_io', '--Mdir', str(d / 'obj'), *[f'+define+{x}' for x in defines], f'-GLINK_FIX={fix}', *(['-GT19=1'] if T19 else []), *map(str, srcs)],
                       capture_output=True, text=True)
    if r.returncode:
        sys.exit(f'build {tag} failed: ' + (r.stdout + r.stderr)[-3000:])
    return d / 'obj/Vtb_ss_io'


def run(exe, c, *more):
    if c in RUNS and not more:
        r = [run(exe, c, k) for k in RUNS[c]]
        return all(p for p, _ in r), ''.join(o for _, o in r)
    out = subprocess.run(['nice', '-n', os.environ.get('NICE', '0'), str(exe), f'+case={c}', *more], capture_output=True, text=True, timeout=1800).stdout
    return 'SSIO PASS' in out, out


exe = build('good', fix=ALL)
fixed = {f: build(f'fix{f}', fix=f) for f in sorted({FIX[c] for c in CASES if c in FIX})}
if '--build-only' in sys.argv:
    for m, c in MUT if '--no-mutants' not in sys.argv else []:
        if c in CASES:
            build(m.lower(), [m], fix=MFIX.get(m, FIX.get(c, ALL)))
    for i, (a, b) in enumerate(TMUT if 6 in CASES and '--no-mutants' not in sys.argv else []):
        build(f't{i}', ss_src=(ROOT / 'rtl/pocket/nds_ss.sv').read_text().replace(a, b))
    sys.exit(0)
ok = True
pool = ThreadPoolExecutor(int(sys.argv[sys.argv.index('-j') + 1]) if '-j' in sys.argv else 2)
for c, (p, out) in zip(CASES, pool.map(lambda c: run(fixed[FIX[c]] if c in FIX else exe, c), CASES)):
    print(f'case {c}: {"PASS" if p else "FAIL"}')
    if not p:
        print(out[-2000:]); ok = False


def mutant(m, c):
    p, _ = run(build(f"{m.lower()}_{c}", [m], fix=MFIX.get(m, FIX.get(c, ALL))), c)
    shutil.rmtree(OBJ / f"{m.lower()}_{c}")
    return f'mutant {m}: case {c}', p


def text(i, a, b):
    src = (ROOT / 'rtl/pocket/nds_ss.sv').read_text()
    assert src.count(a) == 1, a
    p, _ = run(build(f't{i}', ss_src=src.replace(a, b)), 6)
    shutil.rmtree(OBJ / f't{i}')
    return f'mutant {b!r}: case 6', p


if ok and '--no-mutants' not in sys.argv:
    jobs = [pool.submit(lambda: ('planted bug, a block command always waiting: case 9', run(exe, 9, '+fgap=0')[0]))] if 9 in CASES else []
    jobs += [pool.submit(lambda c=c: (f'the core before nds_fetch_hold: case {c}', run(exe, c, '+nohold=1')[0])) for c in (10, 11) if c in CASES]
    jobs += [pool.submit(mutant, m, c) for m, c in MUT if c in CASES]
    jobs += [pool.submit(text, i, a, b) for i, (a, b) in enumerate(TMUT if 6 in CASES else [])]
    for j in jobs:
        n, p = j.result()
        print(f'{n} {"PASS (missed)" if p else "FAIL (caught)"}'); ok &= not p
print('SS_IO ' + ('PASS' if ok else 'FAIL'))
sys.exit(0 if ok else 1)
