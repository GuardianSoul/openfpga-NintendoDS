#!/usr/bin/env python3
"""nds_save_read against its version before 2026-12-16, read as the Pocket reads a save (tb_save_read_eq.sv), then
with planted bugs, which must fail."""
from pathlib import Path
import os, subprocess, sys
ROOT = Path(__file__).resolve().parents[2]; BASE = 'b8f5b4b68'
os.environ['PATH'] += ':' + str(Path.cwd() / 'build/tools/oss-cad-suite/bin')
MUT = [("(pos <= AHEAD || pos[8:7] == 2'b11)", "(pos <= 270 || pos[8:7] == 2'b11)"),      # the fill overtakes the word read again
       ("AHEAD = 240", "AHEAD = 258"),                                                    # no room for the word read again
       ("else if (strobe) ra <=", "else if (strobe && bridge_addr[11]) ra <="),
       ("begin gen_b <= gen_c;", "begin gen_b <= gen_c; done <= gen_c;"),                                         # ready before the words are there
       ("gen <= {gen[0], !gen[1]}; ra", "ra"),                                            # no restart
       ("sel2_b <= TWO && sel2_c;", ""),
       ("ring[wp[7:0]] <= m_rdata", "ring[wp[7:0] ^ 8'h80] <= m_rdata")]


def run(src):
    d = ROOT / 'build/save_read_eq'; d.mkdir(parents=True, exist_ok=True)
    old = subprocess.run(['git', 'show', BASE + ':rtl/pocket/nds_save_read.sv'], cwd=ROOT, capture_output=True, text=True, check=True).stdout
    (d / 'old.sv').write_text(old.replace('module nds_save_read', 'module old_save_read')); (d / 'new.sv').write_text(src)
    r = subprocess.run(['verilator', '--binary', '--timing', '-Wno-fatal', '-Wno-lint', '-Wno-style', '-j', '4', '-O3', '--top-module', 'tb_save_read_eq', '--Mdir',
                        str(d / 'obj'), str(ROOT / 'sim/pocket_ds/tb_save_read_eq.sv'), str(ROOT / 'rtl/pocket/nds_cdc.sv'), str(d / 'old.sv'), str(d / 'new.sv')], capture_output=True, text=True)
    if r.returncode: sys.exit('build failed: ' + (r.stdout + r.stderr)[-3000:])
    return subprocess.run([str(d / 'obj/Vtb_save_read_eq')], capture_output=True, text=True).stdout


good = (ROOT / 'rtl/pocket/nds_save_read.sv').read_text()
out = run(good); print('\n'.join(x for x in out.splitlines() if x[:2] != '- ')); bad = 'SAVE PASS' not in out
if not bad and '--no-mutants' not in sys.argv:
    for a, b in MUT:
        assert good.count(a) == 1, a
        ok = 'SAVE PASS' not in run(good.replace(a, b)); print(('caught: ' if ok else 'MISSED: ') + b); bad |= not ok
subprocess.run(['rm', '-rf', str(ROOT / 'build/save_read_eq')]); sys.exit(bad)
