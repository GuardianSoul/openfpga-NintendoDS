#!/usr/bin/env python3
"""nds_apf_host LINK_FIX against a Pocket that answers late, twice, half, with an error or never (tb_link.sv), with planted bugs.
  link_test.py [--out DIR] [--only NAME,..] [-j 2] [--mutants: only the planted bugs, the good cases passed elsewhere] [--build-only | --no-build]
Every good case must pass on every seed; every planted bug must fail on one of its seeds. Exit 1 otherwise."""
import subprocess, sys, shutil
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
R = Path(__file__).resolve().parents[2]
def get(k, d): return sys.argv[sys.argv.index(k) + 1] if k in sys.argv else d
OUT = Path(get('--out', R / 'build/link')); ONLY = get('--only', ''); J = int(get('-j', '2'))
H, B = 'rtl/pocket/nds_apf_host.sv', 'rtl/apf/core_bridge_cmd_lean.v'
SRC = ['rtl/pocket/nds_cdc.sv', 'rtl/apf/nds_dt_sdp.sv', B, H, 'rtl/pocket/nds_save_read.sv', 'rtl/pocket/nds_sig.sv']
S = [['+verilator+seed+1'], ['+verilator+seed+2', '+p=70'], ['+verilator+seed+3', '+stall=1']]
# name: (LINK_FIX, must pass, runs, [(file, old, new)])
CASES = {
    'on':      (127, True, S + [['+verilator+seed+1', '+svbad=7']], []),
    'dry_on':  (127, True, S + [['+verilator+seed+1', '+svbad=7']], []),                                          # SAVE_DRY 1: the same faults, a store that keeps up
    'm_stop':  (95, False, S[2:], []),                                                                            # (mask without 32: a block with a gap is read while it lands)
    'm_keep':  (63, False, [['+verilator+seed+1', '+svbad=7']], []),                                              # (without 64: a save is given up after four tries)
    'parts145':(25, True, S, []),
    'off':     (0, True, [['+verilator+seed+1', '+p=0']], []),
    'off_bad': (0, False, [['+verilator+seed+1']], []),
    'm_num':   (127, False, S, [(H, "num <= &num ? 3'd1 : num + 1'b1;", "num <= 3'd1;")]),                       # every repeat has the same number
    'm_whole': (127, False, S, [(H, "(last || opn || x_named || tgt_live[2:0] != 0)", "1'b1")]),                  # a late "ok" ends the next command
    'm_live':  (127, False, S, [(H, "tgt_live[3] && (last", "(last")]),                                           # an old "done" is enough
    'm_once':  (127, False, S, [(H, ": sv_try != 0) begin", ": 1'b0) begin")]),                                   # no write after a success that followed a failure
    'm_save':  (125, False, S, []),                                                                                # (mask without the save's bit; the bench checks the file: +file)
    'm_cmd':   (127, False, S, [(H, "!(tgt_sv && tgt_ack) || word_v)", "!(tgt_sv && tgt_ack))")]),            # the time-out counts from the command
    'm_lost':  (127, False, [['+verilator+seed+3', '+stall=1'], ['+verilator+seed+4', '+stall=1']], [(H, "else if (f_wr && f_full) lost <= 1;", "")]),
    'm_mark':  (127, False, [['+verilator+seed+3', '+stall=1'], ['+verilator+seed+4', '+stall=1']], [(H, "!f_wr && !f_full", "1'b1")]),
    'm_tmo':   (126, False, S, []),                                                                                # no time-out: a lost answer stays open
    'm_short': (127, False, S, [(H, " || tgt_length[20:2] == 0)", ")")]),                                       # a last block of 1 to 3 bytes is never done after an error
    'm_due':   (127, False, S, [(H, "if (tst == T_RUN && tgt_sv) sv_due", "if (tst == T_RUN) sv_due")]),        # the save's next try waits for a turn on an idle link
    'm_wok':   (127, False, [['+verilator+seed+3', '+stall=1'], ['+verilator+seed+4', '+stall=1'], ['+verilator+seed+5', '+stall=1']], [(H, "err == 0 && !x_bad;", "err == 0;")]),
    'm_few':   (127, False, S, [(H, "(lost || x_rd && !last)", "(lost)")]),                                       # a GBA save block that ends "ok" with too few words
    'm_abort': (127, False, S, [(B, "if (target_abort &&", "if (1'b0 &&")]),                                      # the bridge does not let go
}
def build(n):
    fix, good, runs, muts = CASES[n]; d = OUT / n; shutil.rmtree(d, ignore_errors=True); (d / 'src').mkdir(parents=True)
    for f in SRC:
        t = (R / f).read_text()
        for g, a, b in muts:
            if g == f:
                assert t.count(a) == 1, f'{n}: {t.count(a)} x {a}'
                t = t.replace(a, b)
        (d / 'src' / Path(f).name).write_text(t)
    c = ['tools/verilator-locked', '--binary', '--timing', '-Wno-fatal', '-Wno-lint', '-Wno-style', '-j', '4', '-O3', f'-GLINK_FIX={fix}', f'-GSAVE_DRY={int(n[:3] == "dry")}', '--top-module', 'tb_link',
         '--Mdir', str(d / 'obj'), 'sim/pocket_ds/tb_link.sv'] + [str(d / 'src' / Path(f).name) for f in SRC]
    r = subprocess.run(c, cwd=R, capture_output=True, text=True)
    if r.returncode: raise SystemExit(f'{n}: build failed\n' + '\n'.join(x for x in (r.stdout + r.stderr).splitlines() if '%Error' in x)[:1500])
def run(n):
    fix, good, runs, _ = CASES[n]; ok = True; note = ''
    for a in runs:
        try: o = subprocess.run(['nice', '-n', '10', str(OUT / n / 'obj/Vtb_link'), '+n=120' if good else '+n=40'] + a + (['+file=1'] if n == 'm_save' else []) + ([] if good else ['+stop=1']), capture_output=True, text=True, timeout=5400).stdout
        except subprocess.TimeoutExpired:       # (a slow machine, not a caught bug: seed 2 takes 40 minutes on a busy one)
            print(f'BAD {n} {" ".join(a)}: no verdict, time-out of the run', flush=True); return False
        p = 'LINK PASS' in o; ok = ok and p
        l = [x for x in o.splitlines() if 'ERROR' in x or 'blocks good' in x or 'time-out' in x or (good and 'differs' in x)]
        note = ' | '.join(l[:1] + l[-1:] if len(l) > 1 else l)[:330]
        if good: print(f'   {n} {" ".join(a)}: {"PASS" if p else "FAIL"} {note}', flush=True)
        if not p: break
    print(f'{"ok " if ok == good else "BAD"} {n}: {"passes" if ok else "fails"}{"" if good else " (" + note + ")"}', flush=True)
    return ok == good
names = [n for n in CASES if (not ONLY or n in ONLY.split(',')) and not (CASES[n][1] and '--mutants' in sys.argv)]
bad = 0
with ThreadPoolExecutor(J) as ex:
    for good in (True, False):          # the planted bugs only once the good cases pass
        fs = []
        for n in names:
            if CASES[n][1] != good or bad: continue
            if '--no-build' not in sys.argv: build(n)
            if '--build-only' not in sys.argv: fs.append(ex.submit(run, n))
        bad += sum(not f.result() for f in fs)
if bad: print('stopped: the planted bugs did not run, or one was missed')
print(f'link_test: {bad} of {len(names)} not as expected'); sys.exit(bad != 0)
