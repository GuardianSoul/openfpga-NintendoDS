#!/usr/bin/env python3
"""LINK_FIX 0 is the logic before it: core_bridge_cmd_lean, nds_apf_host and nds_save_read of the working tree against REF's (yosys, sequential
equivalence by induction over every register and output), with the parameters core_top_ds gives them; the new inputs are free, or tied where
core_top_ds ties them with LINK_FIX 0. A planted bug in each must fail.   link_off_eq.py [REF [MODULE..]]"""
import subprocess, sys, os, re, shutil, time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
R = Path(__file__).resolve().parents[2]; ONLY = sys.argv[2:]; REF = sys.argv[1] if len(sys.argv) > 1 else '5940aff9c'
D = R / 'build/off_eq'; shutil.rmtree(D, ignore_errors=True); D.mkdir(parents=True)
os.environ['PATH'] = os.environ.get('TOOLS', str(Path.cwd() / 'build/tools/oss-cad-suite/bin')) + ':' + os.environ['PATH']
HP = '-G FC_RAM=1 -G LOG_POS=4 -G PASS_A=0 -G SAVE_FLUSH=1 -G SAVE_POS=6 -G GBA_ID=13'
SP = '-G TWO=1 -G THREE=1 -G SLOT_ID2=9 -G SLOT_ID3=14'
# module: file, parameters, ports the reference gets as well, planted bug
M = {
  'nds_apf_host': ('rtl/pocket/nds_apf_host.sv', HP, [('    input wire fc_hold,', """    input wire bridge_rd, input wire [3:0] tgt_live, output wire tgt_abort, output wire sv_nm, input wire f_full,
    input wire fc_hold,""")], "    import nds_sig_pkg::*;\n", "    import nds_sig_pkg::*;\n    assign tgt_abort = 0, sv_nm = 0;\n",
        ("wire mark_ok = !bridge_wr &&", "wire mark_ok = (!bridge_wr || f_full) &&")),
  'core_bridge_cmd_lean': ('rtl/apf/core_bridge_cmd_lean.v', '-G DT_SDP=1', [('input   wire    [15:0]  target_dataslot_id,', 'input wire target_abort, output wire [3:0] target_live,\ninput   wire    [15:0]  target_dataslot_id,')],
        "    wire    [31:0]  b_datatable_q;\n", "    assign target_live = {targ_st == 2'd3, targ_lo[2:0]};\n    wire    [31:0]  b_datatable_q;\n",
        ("tstate <= TARG_ST_IDLE;\n    end\n", "tstate <= TARG_ST_IDLE;\n    end\n    if (target_dataslot_ack && bridge_rd && bridge_addr == 32'h1234_5678) target_dataslot_ack <= 0;\n")),
  'nds_save_read': ('rtl/pocket/nds_save_read.sv', SP, [('    input wire fl,  ', '    input wire fnm,\n    input wire fl,  ')], None, None, ("THREE && seln_b, 15'b0", "THREE && selg_b && wp[4], 15'b0")),
}
DEP = ['rtl/pocket/nds_sig.sv', 'rtl/pocket/nds_cdc.sv', 'rtl/apf/nds_dt_sdp.sv', 'rtl/apf/common.v']
def one(a):
    m, mut = a; f, par, ports, at, ins, bug = M[m]; d = D / (m + ('_mut' if mut else '')); d.mkdir()
    old = subprocess.run(['git', 'show', f'{REF}:{f}'], cwd=R, capture_output=True, text=True, check=True).stdout; new = (R / f).read_text()
    for x, y in ports: assert old.count(x) == 1, (m, x, old.count(x)); old = old.replace(x, y)
    if at: assert old.count(at) == 1, (m, at); old = old.replace(at, ins)
    if mut: assert new.count(bug[0]) == 1, (m, bug[0], new.count(bug[0])); new = new.replace(*bug)
    # core_top_ds with LINK_FIX 0 holds these at 0
    if m == 'core_bridge_cmd_lean': new = new.replace('if (target_abort &&', "if (1'b0 &&")
    if m == 'nds_save_read':
        new = new.replace('(flg || fnm)', "(flg || 1'b0)").replace('fl && fnm', "fl && 1'b0")
        # (the bundle's new top bit is that 0: without it the bundles have the same width, and their registers pair up)
        for x, y in (('nds_bundle_cdc #(.W(15))', 'nds_bundle_cdc #(.W(14))'), ('.a_data({THREE && seln, ', '.a_data({'), ('.b_data({seln_c, ', '.b_data({'), ('selg_c, seln_c;', "selg_c; wire seln_c = 1'b0;")):
            assert new.count(x) == 1, x; new = new.replace(x, y)
    ini = lambda s: re.sub(r'(?ms)^initial begin.*?^end', lambda x: x.group(0).replace('<=', '='), s)          # (start values: yosys wants them blocking)
    old, new = ini(old), ini(new)
    (d / 'old.sv').write_text(old); (d / 'new.sv').write_text(new)
    dep = ' '.join(str(R / x) for x in DEP); rd = lambda k: (f'read_slang --allow-use-before-declare -D ALTERA_RESERVED_QIS --top {m} {par} {dep} {d}/{k}.sv\n'
        f'hierarchy -top {m}\nproc\nflatten\nopt -full\nmemory_dff\nmemory_collect\nopt_clean\nrename {m} {k}\ndesign -stash {k}\n')
    (d / 'eq.ys').write_text('plugin -i slang\n' + rd('old') + rd('new') + 'design -copy-from old -as gold old\ndesign -copy-from new -as gate new\n'
        'async2sync\nopt -full gold\nopt -full gate\nequiv_make gold gate eq\nhierarchy -top eq\ncutpoint eq/t:$mem_v2\nequiv_simple\nequiv_induct -seq 2\nequiv_status -assert\n')
    t = time.time(); r = subprocess.run(['nice', '-n', '10', 'yosys', '-Q', '-l', str(d / 'log'), str(d / 'eq.ys')], capture_output=True, text=True)
    txt = (d / 'log').read_text(); ok = r.returncode == 0 and 'Equivalence successfully proven' in txt
    ran = 'Executing EQUIV_STATUS pass' in txt
    l = [x.strip() for x in (txt + r.stderr).splitlines() if 'Of those cells' in x or 'Found' in x and '$equiv' in x or 'ERROR' in x or ': error' in x]
    good = ran and ok != mut
    print(f'{"ok " if good else "BAD"} {m}{" with a planted bug" if mut else ""}: {"equal" if ok else "differs" if ran else "not run"} ({time.time() - t:.0f} s) {" | ".join(l[-3:])[:260]}', flush=True); return good
with ThreadPoolExecutor(6) as ex: g = list(ex.map(one, [(m, x) for m in M for x in (False, True) if not ONLY or m in ONLY]))
print(f'link_off_eq against {REF}: {sum(g)} of {len(g)} as expected'); sys.exit(not all(g))
